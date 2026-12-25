import SwiftUI
import MapKit
import UIKit
import CoreLocation
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import Speech
import AVFoundation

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
    @StateObject private var speech = SpeechManager()
    @State private var pickerSource: UIImagePickerController.SourceType = .camera
    @State private var showPicker = false
    @State private var parsedAddress: ParsedAddress?
    @State private var isScanning = false
    @FocusState private var focused: Bool

    private let plateBlue = Color(red: 0.04, green: 0.32, blue: 0.78)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    header
                    searchCard
                    pasteCard
                    smartCard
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
            .sheet(isPresented: $showPicker) {
                ImagePicker(sourceType: pickerSource) { image in
                    if let image { scanPlate(image) }
                }
            }
            .sheet(item: $parsedAddress) { parsed in
                ConfirmAddressView(parsed: parsed) { zone, street, building in
                    vm.zoneText = zone
                    vm.streetText = street
                    vm.buildingText = building
                    parsedAddress = nil
                    Task { await vm.search() }
                }
                .environment(\.layoutDirection, .rightToLeft)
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


    // MARK: Smart input (camera scan + voice)
    private var smartCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Menu {
                    Button {
                        pickerSource = .camera
                        showPicker = true
                    } label: { Label("تصوير اللوحة", systemImage: "camera.fill") }
                    Button {
                        pickerSource = .photoLibrary
                        showPicker = true
                    } label: { Label("اختيار صورة", systemImage: "photo.on.rectangle") }
                } label: {
                    Label(isScanning ? "جاري القراءة…" : "امسح اللوحة الزرقاء",
                          systemImage: "camera.viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(plateBlue)
                .disabled(isScanning)

                Button {
                    toggleVoice()
                } label: {
                    Label(speech.isListening ? "إيقاف" : "إدخال صوتي",
                          systemImage: speech.isListening ? "stop.circle.fill" : "mic.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(speech.isListening ? .red : plateBlue)
            }
            if speech.isListening || !speech.transcript.isEmpty {
                HStack(spacing: 8) {
                    if speech.isListening {
                        Image(systemName: "waveform").foregroundColor(.red)
                    }
                    Text(speech.transcript.isEmpty ? "عم بسمعك… قول: منطقة 55 شارع 950 مبنى 234" : speech.transcript)
                        .font(.subheadline)
                    Spacer()
                }
            }
            Text("صوّر اللوحة الزرقاء أو قول العنوان بصوتك، وبنقرأ الأرقام عنك")
                .font(.caption).foregroundColor(.secondary)
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func scanPlate(_ image: UIImage) {
        isScanning = true
        PlateOCR.recognize(image) { text in
            isScanning = false
            let parsed = AddressTextParser.parse(text, source: "من الصورة")
            if parsed.zone.isEmpty && parsed.street.isEmpty && parsed.building.isEmpty {
                vm.showToast("ما قدرت أقرأ أرقام من الصورة، جرّب صورة أوضح")
            } else {
                parsedAddress = parsed
            }
        }
    }

    private func toggleVoice() {
        if speech.isListening {
            speech.stop()
            let text = speech.transcript
            guard !text.isEmpty else { return }
            let parsed = AddressTextParser.parse(text, source: "من الصوت")
            if parsed.zone.isEmpty && parsed.street.isEmpty && parsed.building.isEmpty {
                vm.showToast("ما فهمت العنوان، جرّب تقوله مرة ثانية")
            } else {
                parsedAddress = parsed
            }
        } else {
            speech.start { message in
                vm.showToast(message)
            }
        }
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
        Text("البيانات من نظام العناوين الرسمي في قطر (QARS) • نسخة 2.1")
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


// MARK: - Smart input support (OCR + speech + parsing)

struct ParsedAddress: Identifiable {
    let id = UUID()
    var zone: String
    var street: String
    var building: String
    var rawText: String
    var source: String
}

struct ConfirmAddressView: View {
    let parsed: ParsedAddress
    var onConfirm: (String, String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var zone: String
    @State private var street: String
    @State private var building: String

    init(parsed: ParsedAddress, onConfirm: @escaping (String, String, String) -> Void) {
        self.parsed = parsed
        self.onConfirm = onConfirm
        _zone = State(initialValue: parsed.zone)
        _street = State(initialValue: parsed.street)
        _building = State(initialValue: parsed.building)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("العنوان \(parsed.source)") {
                    field("المنطقة", text: $zone)
                    field("الشارع", text: $street)
                    field("المبنى", text: $building)
                }
                if !parsed.rawText.isEmpty {
                    Section("النص المقروء") {
                        Text(parsed.rawText).font(.footnote).foregroundColor(.secondary)
                    }
                }
                Section {
                    Button {
                        onConfirm(zone, street, building)
                    } label: {
                        Label("ابحث عن هالعنوان", systemImage: "magnifyingglass")
                            .font(.headline)
                    }
                    .disabled(zone.isEmpty || street.isEmpty || building.isEmpty)
                }
            }
            .navigationTitle("تأكيد العنوان")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("0", text: text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.leading)
                .font(.headline.monospacedDigit())
                .frame(width: 120)
        }
    }
}

struct ImagePicker: UIViewControllerRepresentable {
    var sourceType: UIImagePickerController.SourceType
    var onPick: (UIImage?) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(sourceType) ? sourceType : .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: ImagePicker
        init(_ parent: ImagePicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            parent.onPick(info[.originalImage] as? UIImage)
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

enum PlateOCR {
    static func recognize(_ image: UIImage, completion: @escaping (String) -> Void) {
        guard let cgImage = image.cgImage else {
            DispatchQueue.main.async { completion("") }
            return
        }
        let orientation = CGImagePropertyOrientation(image.imageOrientation)
        let request = VNRecognizeTextRequest { req, _ in
            let observations = (req.results as? [VNRecognizedTextObservation]) ?? []
            let text = observations
                .compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: "\n")
            DispatchQueue.main.async { completion(text) }
        }
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ar-SA", "en-US"]
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        DispatchQueue.global(qos: .userInitiated).async {
            try? handler.perform([request])
        }
    }
}

extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .upMirrored: self = .upMirrored
        case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}

@MainActor
final class SpeechManager: ObservableObject {
    @Published var transcript = ""
    @Published var isListening = false

    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let recognizer: SFSpeechRecognizer? =
        SFSpeechRecognizer(locale: Locale(identifier: "ar-QA")) ??
        SFSpeechRecognizer(locale: Locale(identifier: "ar-SA")) ??
        SFSpeechRecognizer(locale: Locale(identifier: "ar"))

    func start(onError: @escaping (String) -> Void) {
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            DispatchQueue.main.async {
                guard let self else { return }
                switch status {
                case .authorized:
                    self.begin(onError: onError)
                case .denied, .restricted:
                    onError("فعّل إذن التعرف على الصوت من الإعدادات")
                default:
                    onError("ما قدرنا نشغّل الإدخال الصوتي")
                }
            }
        }
    }

    private func begin(onError: @escaping (String) -> Void) {
        guard let recognizer, recognizer.isAvailable else {
            onError("التعرف على الصوت غير متاح حاليًا")
            return
        }
        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                guard granted else {
                    onError("فعّل إذن الميكروفون من الإعدادات")
                    return
                }
                do {
                    try self.startEngine(recognizer: recognizer)
                } catch {
                    onError("ما قدرنا نشغّل الميكروفون")
                }
            }
        }
    }

    private func startEngine(recognizer: SFSpeechRecognizer) throws {
        stopEngine()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.request = request
        transcript = ""

        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        audioEngine.prepare()
        try audioEngine.start()
        isListening = true

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let result {
                    self.transcript = result.bestTranscription.formattedString
                }
                if error != nil || (result?.isFinal ?? false) {
                    self.stopEngine()
                }
            }
        }
    }

    func stop() {
        stopEngine()
    }

    private func stopEngine() {
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        isListening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

enum AddressTextParser {
    static func parse(_ raw: String, source: String) -> ParsedAddress {
        let normalized = normalizeDigits(raw)
        // QARS 10-digit shortcut
        let groups = numberGroups(normalized)
        if groups.count == 1, groups[0].count == 10 {
            let g = groups[0]
            return ParsedAddress(zone: String(Int(g.prefix(2)) ?? 0),
                                 street: String(Int(g.dropFirst(2).prefix(4)) ?? 0),
                                 building: String(Int(g.suffix(4)) ?? 0),
                                 rawText: raw, source: source)
        }

        var zone = labeledValue(in: normalized, labels: ["zone", "المنطقة", "منطقة", "منطقه"])
        var street = labeledValue(in: normalized, labels: ["street", "الشارع", "شارع"])
        var building = labeledValue(in: normalized, labels: ["building", "المبنى", "المبني", "مبنى", "مبني", "بناية", "عمارة"])

        // Spoken Arabic number words per labeled segment
        if zone == nil { zone = spokenValue(in: normalized, keywords: ["المنطقة", "منطقة", "منطقه", "zone"]) }
        if street == nil { street = spokenValue(in: normalized, keywords: ["الشارع", "شارع", "street"]) }
        if building == nil { building = spokenValue(in: normalized, keywords: ["المبنى", "المبني", "مبنى", "مبني", "بناية", "عمارة", "building"]) }

        // Fill gaps from remaining plain number groups, in order
        var used = Set([zone, street, building].compactMap { $0 })
        var remaining = groups.filter { !used.contains($0) }
        func fill(_ value: String?) -> String {
            if let value { return value }
            if !remaining.isEmpty { return remaining.removeFirst() }
            return ""
        }
        // Only use positional fallback when nothing was labeled, or to complete a partial parse
        let z = fill(zone), s = fill(street), b = fill(building)
        _ = used
        return ParsedAddress(zone: z, street: s, building: b, rawText: raw, source: source)
    }

    static func normalizeDigits(_ text: String) -> String {
        String(text.map { ch -> Character in
            if ch.isNumber, let v = ch.wholeNumberValue { return Character(String(v)) }
            return ch
        })
    }

    static func numberGroups(_ text: String) -> [String] {
        text.split(whereSeparator: { !$0.isNumber }).map(String.init)
    }

    private static func labeledValue(in text: String, labels: [String]) -> String? {
        let lower = text.lowercased()
        for label in labels {
            guard let range = lower.range(of: label) else { continue }
            let after = String(lower[range.upperBound...])
            // First number group shortly after the label
            let window = String(after.prefix(30))
            if let first = numberGroups(window).first {
                return first
            }
        }
        return nil
    }

    // MARK: Spoken Arabic numbers
    private static let wordValues: [String: Int] = [
        "صفر": 0, "واحد": 1, "احد": 1, "أحد": 1, "اثنين": 2, "اتنين": 2, "اثنان": 2, "تنين": 2,
        "ثلاثه": 3, "ثلاثة": 3, "تلاته": 3, "تلاتة": 3, "اربعه": 4, "أربعة": 4, "خمسه": 5, "خمسة": 5,
        "سته": 6, "ستة": 6, "سبعه": 7, "سبعة": 7, "ثمانيه": 8, "ثمانية": 8, "تمانيه": 8, "تمانية": 8,
        "تسعه": 9, "تسعة": 9, "عشره": 10, "عشرة": 10,
        "عشرين": 20, "ثلاثين": 30, "تلاتين": 30, "اربعين": 40, "أربعين": 40, "خمسين": 50,
        "ستين": 60, "سبعين": 70, "ثمانين": 80, "تمانين": 80, "تسعين": 90,
        "ميه": 100, "مئة": 100, "مائه": 100, "مائة": 100, "ميتين": 200, "مائتين": 200,
        "ثلاثميه": 300, "تلاتميه": 300, "ثلاثمئة": 300, "اربعميه": 400, "أربعمئة": 400,
        "خمسميه": 500, "خمسمئة": 500, "ستميه": 600, "ستمئة": 600, "سبعميه": 700, "سبعمئة": 700,
        "ثمانميه": 800, "تمانميه": 800, "ثمانمئة": 800, "تسعميه": 900, "تسعمئة": 900,
        "الف": 1000, "ألف": 1000, "الفين": 2000, "ألفين": 2000
    ]

    private static func spokenValue(in text: String, keywords: [String]) -> String? {
        let tokens = tokenize(text)
        let allKeywords = ["المنطقة", "منطقة", "منطقه", "الشارع", "شارع", "المبنى", "المبني", "مبنى", "مبني", "بناية", "عمارة", "zone", "street", "building"]
        guard let start = tokens.firstIndex(where: { keywords.contains($0) }) else { return nil }
        var segment: [String] = []
        for token in tokens[(start + 1)...] {
            if allKeywords.contains(token) { break }
            segment.append(token)
        }
        guard let value = numberFromWords(segment), value > 0 else { return nil }
        return String(value)
    }

    private static func tokenize(_ text: String) -> [String] {
        let cleaned = text.lowercased().map { ch -> Character in
            ch.isLetter || ch.isNumber ? ch : " "
        }
        return String(cleaned).split(separator: " ").map(String.init)
    }

    private static func numberFromWords(_ tokens: [String]) -> Int? {
        var values: [Int] = []
        var digitString = ""
        var sawWord = false
        for rawToken in tokens {
            var token = rawToken
            if wordValues[token] == nil, token.hasPrefix("و"), token.count > 1 {
                let stripped = String(token.dropFirst())
                if wordValues[stripped] != nil { token = stripped }
            }
            if let v = wordValues[token] {
                sawWord = true
                values.append(v)
            } else if token.allSatisfy({ $0.isNumber }), let v = Int(token) {
                if token.count == 1 {
                    digitString += token
                } else {
                    values.append(v)
                }
            } else if token == "الاف" || token == "آلاف" || token == "الآف" {
                sawWord = true
                let last = values.popLast() ?? 1
                values.append(last * 1000)
            }
            // ignore filler words
        }
        if !digitString.isEmpty, values.isEmpty {
            return Int(digitString)
        }
        if !digitString.isEmpty, let extra = Int(digitString) {
            values.append(extra)
        }
        guard sawWord || !values.isEmpty else { return nil }
        // Sequence of single units like "خمسة خمسة" means 55
        if values.count > 1, values.allSatisfy({ $0 < 10 }) {
            return Int(values.map(String.init).joined())
        }
        return values.reduce(0, +)
    }
}
