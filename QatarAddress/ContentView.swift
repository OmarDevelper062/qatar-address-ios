import SwiftUI
import MapKit
import UIKit
import CoreLocation
import CoreImage
import CoreImage.CIFilterBuiltins

// MARK: - Models

struct AddressResult: Identifiable, Codable, Equatable, Hashable {
    var id: String { "\(zone)-\(street)-\(building)" }
    let zone: Int
    let street: Int
    let building: Int
    let latitude: Double
    let longitude: Double
    let qars: String

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
    var coordsText: String { String(format: "%.8f, %.8f", latitude, longitude) }
    var plateText: String { "منطقة \(zone) • شارع \(street) • مبنى \(building)" }
    var googleLink: String { "https://www.google.com/maps/search/?api=1&query=\(latitude),\(longitude)" }
    var appleLink: String { "https://maps.apple.com/?ll=\(latitude),\(longitude)&q=\(plateText.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")" }
    var fullText: String {
        """
        العنوان: \(plateText)
        رقم QARS: \(qars)
        الإحداثيات: \(coordsText)
        الموقع: \(googleLink)
        """
    }
}

struct Favorite: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var result: AddressResult
}

enum SearchState: Equatable {
    case idle
    case loading
    case found(AddressResult)
    case notFound
    case error(String)
}

struct QARSResponse: Decodable {
    struct Feature: Decodable { let attributes: Attributes }
    struct Attributes: Decodable {
        let ZONE_NO: Int
        let STREET_NO: Int
        let BUILDING_NO: Int
        let X_COORD: Double
        let Y_COORD: Double
        let QARS: String?
    }
    let features: [Feature]
}

// MARK: - Location

@MainActor
final class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var location: CLLocation?
    @Published var denied = false
    var onLocation: ((CLLocation) -> Void)?
    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    func requestOnce() {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            denied = true
        default:
            manager.requestLocation()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                self.manager.requestLocation()
            } else if status == .denied || status == .restricted {
                self.denied = true
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in
            self.location = loc
            self.onLocation?(loc)
            self.onLocation = nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

// MARK: - View Model

@MainActor
final class AddressViewModel: ObservableObject {
    @Published var zoneText = ""
    @Published var streetText = ""
    @Published var buildingText = ""
    @Published var pasteText = ""
    @Published var state: SearchState = .idle
    @Published var recent: [AddressResult] = []
    @Published var favorites: [Favorite] = []
    @Published var toast: String?

    private let recentKey = "recentSearches"
    private let favoritesKey = "favorites"
    private let endpoint = "https://services.gisqatar.org.qa/server/rest/services/Vector/QARS_wgs84/MapServer/0/query"

    init() {
        if let data = UserDefaults.standard.data(forKey: recentKey),
           let decoded = try? JSONDecoder().decode([AddressResult].self, from: data) {
            recent = decoded
        }
        if let data = UserDefaults.standard.data(forKey: favoritesKey),
           let decoded = try? JSONDecoder().decode([Favorite].self, from: data) {
            favorites = decoded
        }
    }

    var currentResult: AddressResult? {
        if case .found(let r) = state { return r }
        return nil
    }

    func fillExample() {
        zoneText = "55"; streetText = "950"; buildingText = "234"
    }

    func fill(_ item: AddressResult) {
        zoneText = String(item.zone)
        streetText = String(item.street)
        buildingText = String(item.building)
        state = .found(item)
    }

    func clearInputs() {
        zoneText = ""; streetText = ""; buildingText = ""; pasteText = ""
        state = .idle
    }

    // MARK: Favorites
    func isFavorite(_ r: AddressResult) -> Bool { favorites.contains { $0.result.id == r.id } }

    func addFavorite(name: String, result: AddressResult) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        favorites.removeAll { $0.result.id == result.id }
        favorites.insert(Favorite(name: trimmed.isEmpty ? result.plateText : trimmed, result: result), at: 0)
        persistFavorites()
        showToast("انحفظ في المفضلة ⭐")
    }

    func removeFavorite(_ fav: Favorite) {
        favorites.removeAll { $0.id == fav.id }
        persistFavorites()
    }

    func removeFavorite(result: AddressResult) {
        favorites.removeAll { $0.result.id == result.id }
        persistFavorites()
        showToast("انشال من المفضلة")
    }

    private func persistFavorites() {
        if let data = try? JSONEncoder().encode(favorites) {
            UserDefaults.standard.set(data, forKey: favoritesKey)
        }
    }

    // MARK: Recent
    func clearRecent() {
        recent = []
        UserDefaults.standard.removeObject(forKey: recentKey)
    }

    func removeRecent(_ item: AddressResult) {
        recent.removeAll { $0.id == item.id }
        if let data = try? JSONEncoder().encode(recent) {
            UserDefaults.standard.set(data, forKey: recentKey)
        }
    }

    private func saveRecent(_ item: AddressResult) {
        recent.removeAll { $0.id == item.id }
        recent.insert(item, at: 0)
        recent = Array(recent.prefix(15))
        if let data = try? JSONEncoder().encode(recent) {
            UserDefaults.standard.set(data, forKey: recentKey)
        }
    }

    func showToast(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if toast == text { toast = nil }
        }
    }

    // MARK: Paste / parse
    func parsePasted() {
        let normalized = pasteText.map { ch -> Character in
            if let v = ch.wholeNumberValue, ch.isNumber { return Character(String(v)) }
            return ch
        }
        let text = String(normalized)
        let groups = text.split(whereSeparator: { !$0.isNumber }).map(String.init)
        if groups.count == 1, groups[0].count == 10 {
            // QARS: zone(2) street(4) building(4)
            let g = groups[0]
            zoneText = String(Int(g.prefix(2)) ?? 0)
            streetText = String(Int(g.dropFirst(2).prefix(4)) ?? 0)
            buildingText = String(Int(g.suffix(4)) ?? 0)
        } else if groups.count >= 3 {
            zoneText = groups[0]; streetText = groups[1]; buildingText = groups[2]
        } else {
            state = .error("ما قدرت أقرأ العنوان، الصق المنطقة والشارع والمبنى أو رقم QARS")
            return
        }
        Task { await search() }
    }

    // MARK: Search
    func search() async {
        let zone = zoneText.trimmingCharacters(in: .whitespaces)
        let street = streetText.trimmingCharacters(in: .whitespaces)
        let building = buildingText.trimmingCharacters(in: .whitespaces)
        guard let z = Int(zone), let s = Int(street), let b = Int(building),
              z > 0, s > 0, b > 0 else {
            state = .error("أدخل أرقامًا صحيحة في الخانات الثلاث")
            return
        }
        state = .loading
        var components = URLComponents(string: endpoint)!
        components.queryItems = [
            URLQueryItem(name: "where", value: "ZONE_NO=\(z) AND STREET_NO=\(s) AND BUILDING_NO=\(b)"),
            URLQueryItem(name: "outFields", value: "ZONE_NO,STREET_NO,BUILDING_NO,X_COORD,Y_COORD,QARS"),
            URLQueryItem(name: "returnGeometry", value: "false"),
            URLQueryItem(name: "f", value: "json")
        ]
        await perform(url: components.url, pickNearestTo: nil)
    }

    func reverseSearch(at coordinate: CLLocationCoordinate2D) async {
        state = .loading
        var components = URLComponents(string: endpoint)!
        let geometry = "{\"x\":\(coordinate.longitude),\"y\":\(coordinate.latitude),\"spatialReference\":{\"wkid\":4326}}"
        components.queryItems = [
            URLQueryItem(name: "geometry", value: geometry),
            URLQueryItem(name: "geometryType", value: "esriGeometryPoint"),
            URLQueryItem(name: "inSR", value: "4326"),
            URLQueryItem(name: "spatialRel", value: "esriSpatialRelIntersects"),
            URLQueryItem(name: "distance", value: "500"),
            URLQueryItem(name: "units", value: "esriSRUnit_Meter"),
            URLQueryItem(name: "outFields", value: "ZONE_NO,STREET_NO,BUILDING_NO,X_COORD,Y_COORD,QARS"),
            URLQueryItem(name: "returnGeometry", value: "false"),
            URLQueryItem(name: "resultRecordCount", value: "100"),
            URLQueryItem(name: "f", value: "json")
        ]
        await perform(url: components.url, pickNearestTo: coordinate)
    }

    private func perform(url: URL?, pickNearestTo target: CLLocationCoordinate2D?) async {
        guard let url else {
            state = .error("حدث خطأ غير متوقع، حاول مرة أخرى")
            return
        }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                state = .error("تعذّر الاتصال بالخدمة، تحقق من الإنترنت وحاول مرة أخرى")
                return
            }
            let decoded = try JSONDecoder().decode(QARSResponse.self, from: data)
            var results = decoded.features.map { f in
                AddressResult(zone: f.attributes.ZONE_NO, street: f.attributes.STREET_NO,
                              building: f.attributes.BUILDING_NO, latitude: f.attributes.Y_COORD,
                              longitude: f.attributes.X_COORD, qars: f.attributes.QARS ?? "")
            }
            if let target {
                let origin = CLLocation(latitude: target.latitude, longitude: target.longitude)
                results.sort {
                    origin.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) <
                    origin.distance(from: CLLocation(latitude: $1.latitude, longitude: $1.longitude))
                }
            }
            guard let result = results.first else {
                state = .notFound
                return
            }
            fill(result)
            saveRecent(result)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            state = .error("تعذّر الاتصال بالخدمة، تحقق من الإنترنت وحاول مرة أخرى")
        }
    }
}

// MARK: - Helpers

func qrImage(for text: String) -> UIImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage else { return nil }
    let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
    let context = CIContext()
    guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
    return UIImage(cgImage: cg)
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - Main View

struct ContentView: View {
    @StateObject private var vm = AddressViewModel()
    @StateObject private var locationManager = LocationManager()
    @State private var region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 25.2854, longitude: 51.5310),
        span: MKCoordinateSpan(latitudeDelta: 0.08, longitudeDelta: 0.08))
    @State private var showFavoriteAlert = false
    @State private var favoriteName = ""
    @State private var shareItems: [Any]?
    @State private var showShare = false
    @FocusState private var focused: Bool

    private let plateBlue = Color(red: 0.04, green: 0.32, blue: 0.78)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    header
                    searchCard
                    pasteCard
                    resultSection
                    if !vm.favorites.isEmpty { favoritesCard }
                    if !vm.recent.isEmpty { recentCard }
                    footer
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("عنوان قطر")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { vm.clearInputs() } label: { Image(systemName: "arrow.counterclockwise") }
                }
            }
            .overlay(alignment: .bottom) {
                if let toast = vm.toast {
                    Text(toast)
                        .font(.subheadline.bold())
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 20)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut, value: vm.toast)
            .alert("حفظ في المفضلة", isPresented: $showFavoriteAlert) {
                TextField("اسم المكان (البيت، الدوام…)", text: $favoriteName)
                Button("حفظ") {
                    if let r = vm.currentResult { vm.addFavorite(name: favoriteName, result: r) }
                    favoriteName = ""
                }
                Button("إلغاء", role: .cancel) { favoriteName = "" }
            }
            .sheet(isPresented: $showShare) {
                if let shareItems { ShareSheet(items: shareItems) }
            }
            .onChange(of: vm.state) { newState in
                if case .found(let r) = newState {
                    withAnimation {
                        region = MKCoordinateRegion(center: r.coordinate,
                            span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01))
                    }
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }

    // MARK: Header (blue plate style)
    private var header: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "mappin.circle.fill").font(.largeTitle)
                VStack(alignment: .leading, spacing: 2) {
                    Text("عنوان قطر").font(.title2.bold())
                    Text("اللوحة الزرقاء ← الموقع على الخريطة").font(.subheadline).opacity(0.9)
                }
                Spacer()
            }
            HStack {
                plateChip("المنطقة", vm.zoneText.isEmpty ? "—" : vm.zoneText)
                plateChip("الشارع", vm.streetText.isEmpty ? "—" : vm.streetText)
                plateChip("المبنى", vm.buildingText.isEmpty ? "—" : vm.buildingText)
            }
        }
        .foregroundColor(.white)
        .padding()
        .background(LinearGradient(colors: [plateBlue, Color(red: 0.02, green: 0.18, blue: 0.5)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.5), lineWidth: 2).padding(4))
    }

    private func plateChip(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption).opacity(0.85)
            Text(value).font(.headline.monospacedDigit())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: Search
    private var searchCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                numberField("المنطقة", text: $vm.zoneText)
                numberField("الشارع", text: $vm.streetText)
                numberField("المبنى", text: $vm.buildingText)
            }
            Button {
                focused = false
                Task { await vm.search() }
            } label: {
                Label("ابحث عن الموقع", systemImage: "magnifyingglass")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(plateBlue)
            HStack(spacing: 10) {
                Button {
                    vm.fillExample()
                    Task { await vm.search() }
                } label: { Label("جرّب مثال", systemImage: "sparkles").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered)
                Button {
                    locationManager.onLocation = { loc in
                        Task { await vm.reverseSearch(at: loc.coordinate) }
                    }
                    locationManager.requestOnce()
                    if locationManager.denied {
                        vm.showToast("فعّل إذن الموقع من الإعدادات")
                    }
                } label: { Label("عنواني الحالي", systemImage: "location.fill").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func numberField(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundColor(.secondary)
            TextField("0", text: text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.center)
                .font(.title3.bold().monospacedDigit())
                .padding(.vertical, 10)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                .focused($focused)
        }
    }

    private var pasteCard: some View {
        HStack(spacing: 10) {
            TextField("الصق عنوانًا أو رقم QARS…", text: $vm.pasteText)
                .padding(.vertical, 10).padding(.horizontal, 12)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
            Button("لصق وبحث") {
                if let clip = UIPasteboard.general.string, vm.pasteText.isEmpty {
                    vm.pasteText = clip
                }
                focused = false
                vm.parsePasted()
            }
            .buttonStyle(.borderedProminent).tint(plateBlue)
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: Result
    @ViewBuilder
    private var resultSection: some View {
        switch vm.state {
        case .idle:
            EmptyView()
        case .loading:
            HStack { ProgressView(); Text("جاري البحث…") }
                .padding()
        case .notFound:
            messageCard(icon: "questionmark.circle", text: "ما لقينا هالعنوان، تأكد من الأرقام من اللوحة الزرقاء")
        case .error(let msg):
            messageCard(icon: "exclamationmark.triangle", text: msg)
        case .found(let r):
            resultCard(r)
        }
    }

    private func messageCard(icon: String, text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundColor(.orange)
            Text(text).font(.subheadline)
            Spacer()
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func resultCard(_ r: AddressResult) -> some View {
        VStack(spacing: 14) {
            ZStack {
                Map(coordinateRegion: $region, showsUserLocation: true,
                    annotationItems: [r]) { item in
                    MapMarker(coordinate: item.coordinate, tint: plateBlue)
                }
                .frame(height: 260)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                Image(systemName: "plus")
                    .font(.title3.bold())
                    .foregroundColor(.red)
                    .shadow(radius: 2)
            }
            Button {
                Task { await vm.reverseSearch(at: region.center) }
            } label: {
                Label("ابحث عن أقرب عنوان لمركز الخريطة", systemImage: "scope")
                    .font(.subheadline)
            }

            VStack(spacing: 4) {
                Text(r.plateText).font(.headline)
                Text("QARS: \(r.qars)").font(.subheadline.monospacedDigit()).foregroundColor(.secondary)
                Text(r.coordsText).font(.subheadline.monospacedDigit()).foregroundColor(.secondary)
                if let loc = locationManager.location {
                    let d = loc.distance(from: CLLocation(latitude: r.latitude, longitude: r.longitude))
                    Text(d < 1000 ? "يبعد عنك \(Int(d)) متر" : String(format: "يبعد عنك %.1f كم", d / 1000))
                        .font(.subheadline).foregroundColor(.secondary)
                }
            }

            HStack(spacing: 10) {
                directionButton("Apple Maps", "map.fill") { open(r.appleLink) }
                directionButton("Google", "globe") { open(r.googleLink) }
                directionButton("Waze", "car.fill") {
                    open("https://waze.com/ul?ll=\(r.latitude),\(r.longitude)&navigate=yes")
                }
            }

            HStack(spacing: 10) {
                Menu {
                    Button("نسخ الإحداثيات") { copy(r.coordsText) }
                    Button("نسخ رابط Google Maps") { copy(r.googleLink) }
                    Button("نسخ العنوان كامل") { copy(r.fullText) }
                    Button("نسخ رقم QARS") { copy(r.qars) }
                } label: {
                    Label("نسخ", systemImage: "doc.on.doc").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    shareItems = [r.fullText]
                    showShare = true
                } label: { Label("مشاركة", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered)

                Button {
                    if vm.isFavorite(r) { vm.removeFavorite(result: r) }
                    else { showFavoriteAlert = true }
                } label: {
                    Label(vm.isFavorite(r) ? "محفوظ" : "مفضلة",
                          systemImage: vm.isFavorite(r) ? "star.fill" : "star")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.orange)
            }

            if let qr = qrImage(for: r.googleLink) {
                VStack(spacing: 8) {
                    Image(uiImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 150, height: 150)
                        .padding(10)
                        .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    Text("امسح الرمز لفتح الموقع").font(.caption).foregroundColor(.secondary)
                    Button {
                        shareItems = [qr, r.fullText]
                        showShare = true
                    } label: { Label("مشاركة رمز QR", systemImage: "qrcode") }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func directionButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.subheadline).frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(plateBlue)
    }

    // MARK: Favorites & Recent
    private var favoritesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("المفضلة", systemImage: "star.fill").font(.headline).foregroundColor(.orange)
            ForEach(vm.favorites) { fav in
                HStack {
                    Button {
                        vm.fill(fav.result)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fav.name).font(.subheadline.bold()).foregroundColor(.primary)
                            Text(fav.result.plateText).font(.caption).foregroundColor(.secondary)
                        }
                    }
                    Spacer()
                    Button(role: .destructive) { vm.removeFavorite(fav) } label: {
                        Image(systemName: "trash")
                    }
                }
                if fav.id != vm.favorites.last?.id { Divider() }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var recentCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("آخر عمليات البحث", systemImage: "clock.arrow.circlepath").font(.headline)
                Spacer()
                Button("مسح الكل", role: .destructive) { vm.clearRecent() }.font(.subheadline)
            }
            ForEach(vm.recent) { item in
                HStack {
                    Button {
                        vm.fill(item)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.plateText).font(.subheadline).foregroundColor(.primary)
                            Text(item.coordsText).font(.caption.monospacedDigit()).foregroundColor(.secondary)
                        }
                    }
                    Spacer()
                    Button {
                        showFavoriteAlert = true
                        vm.fill(item)
                    } label: { Image(systemName: "star") }
                    .tint(.orange)
                    Button(role: .destructive) { vm.removeRecent(item) } label: {
                        Image(systemName: "trash")
                    }
                }
                if item.id != vm.recent.last?.id { Divider() }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var footer: some View {
        Text("البيانات من نظام العناوين الرسمي في قطر (QARS) • نسخة 2.0")
            .font(.caption).foregroundColor(.secondary)
            .multilineTextAlignment(.center)
    }

    private func open(_ link: String) {
        if let url = URL(string: link) { UIApplication.shared.open(url) }
    }

    private func copy(_ text: String) {
        UIPasteboard.general.string = text
        vm.showToast("اننسخ ✓")
    }
}
