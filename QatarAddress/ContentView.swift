import SwiftUI
import MapKit
import UIKit

struct AddressResult: Identifiable, Codable, Equatable {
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
    var coordsText: String {
        String(format: "%.8f, %.8f", latitude, longitude)
    }
}

enum SearchState {
    case idle
    case loading
    case found(AddressResult)
    case notFound
    case error(String)
}

@MainActor
final class AddressViewModel: ObservableObject {
    @Published var zoneText = ""
    @Published var streetText = ""
    @Published var buildingText = ""
    @Published var state: SearchState = .idle
    @Published var recent: [AddressResult] = []
    @Published var toast: String? = nil

    private let recentKey = "recentSearches"

    init() {
        if let data = UserDefaults.standard.data(forKey: recentKey),
           let decoded = try? JSONDecoder().decode([AddressResult].self, from: data) {
            recent = decoded
        }
    }

    func fillExample() {
        zoneText = "55"
        streetText = "950"
        buildingText = "234"
    }

    func fill(_ item: AddressResult) {
        zoneText = String(item.zone)
        streetText = String(item.street)
        buildingText = String(item.building)
        state = .found(item)
    }

    func clearRecent() {
        recent = []
        UserDefaults.standard.removeObject(forKey: recentKey)
    }

    private func saveRecent(_ item: AddressResult) {
        recent.removeAll { $0.id == item.id }
        recent.insert(item, at: 0)
        recent = Array(recent.prefix(10))
        if let data = try? JSONEncoder().encode(recent) {
            UserDefaults.standard.set(data, forKey: recentKey)
        }
    }

    func search() async {
        let zone = zoneText.trimmingCharacters(in: .whitespaces)
        let street = streetText.trimmingCharacters(in: .whitespaces)
        let building = buildingText.trimmingCharacters(in: .whitespaces)

        guard let z = Int(zone), let s = Int(street), let b = Int(building),
              z > 0, s > 0, b > 0,
              zone.allSatisfy(\.isNumber), street.allSatisfy(\.isNumber), building.allSatisfy(\.isNumber) else {
            state = .error("أدخل أرقامًا صحيحة في الخانات الثلاث")
            return
        }

        state = .loading

        var components = URLComponents(string: "https://services.gisqatar.org.qa/server/rest/services/Vector/QARS_wgs84/MapServer/0/query")!
        components.queryItems = [
            URLQueryItem(name: "where", value: "ZONE_NO=\(z) AND STREET_NO=\(s) AND BUILDING_NO=\(b)"),
            URLQueryItem(name: "outFields", value: "ZONE_NO,STREET_NO,BUILDING_NO,X_COORD,Y_COORD,QARS"),
            URLQueryItem(name: "returnGeometry", value: "true"),
            URLQueryItem(name: "f", value: "json")
        ]

        guard let url = components.url else {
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
            guard let feature = decoded.features.first else {
                state = .notFound
                return
            }
            let attrs = feature.attributes
            let result = AddressResult(
                zone: attrs.ZONE_NO,
                street: attrs.STREET_NO,
                building: attrs.BUILDING_NO,
                latitude: attrs.Y_COORD,
                longitude: attrs.X_COORD,
                qars: attrs.QARS ?? ""
            )
            state = .found(result)
            saveRecent(result)
        } catch {
            state = .error("تعذّر الاتصال بالخدمة، تحقق من الإنترنت وحاول مرة أخرى")
        }
    }
}

struct QARSResponse: Decodable {
    struct Feature: Decodable {
        struct Attributes: Decodable {
            let ZONE_NO: Int
            let STREET_NO: Int
            let BUILDING_NO: Int
            let X_COORD: Double
            let Y_COORD: Double
            let QARS: String?
        }
        let attributes: Attributes
    }
    let features: [Feature]
}

struct ContentView: View {
    @StateObject private var vm = AddressViewModel()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    header
                    inputCard
                    resultSection
                    if !vm.recent.isEmpty {
                        recentSection
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("عنوان قطر")
            .overlay(alignment: .bottom) {
                if let toast = vm.toast {
                    Text(toast)
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.85))
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                        .padding(.bottom, 24)
                        .transition(.opacity)
                }
            }
        }
    }

    private var header: some View {
        VStack(spacing: 6) {
            Image(systemName: "mappin.and.ellipse")
                .font(.system(size: 40))
                .foregroundColor(.blue)
            Text("ابحث عن أي عنوان في قطر")
                .font(.headline)
            Text("أدخل أرقام اللوحة الزرقاء: المنطقة والشارع والمبنى")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 8)
    }

    private var inputCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                numberField(title: "المنطقة", text: $vm.zoneText)
                numberField(title: "الشارع", text: $vm.streetText)
                numberField(title: "المبنى", text: $vm.buildingText)
            }

            Button {
                Task { await vm.search() }
            } label: {
                HStack {
                    if case .loading = vm.state {
                        ProgressView().tint(.white)
                    }
                    Text("ابحث عن الموقع")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isLoading)

            Button("جرّب مثالًا: 55 / 950 / 234") {
                vm.fillExample()
                Task { await vm.search() }
            }
            .font(.subheadline)
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var isLoading: Bool {
        if case .loading = vm.state { return true }
        return false
    }

    private func numberField(title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline)
                .foregroundColor(.secondary)
            TextField("0", text: text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.center)
                .font(.title3.monospacedDigit())
                .padding(.vertical, 10)
                .background(Color(.tertiarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .onChange(of: text.wrappedValue) { newValue in
                    let filtered = newValue.filter(\.isNumber)
                    if filtered != newValue { text.wrappedValue = filtered }
                }
        }
    }

    @ViewBuilder
    private var resultSection: some View {
        switch vm.state {
        case .idle:
            EmptyView()
        case .loading:
            HStack(spacing: 10) {
                ProgressView()
                Text("جارٍ البحث…")
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 8)
        case .notFound:
            messageCard(icon: "magnifyingglass", color: .orange,
                        text: "ما لقينا هالعنوان، تأكد من الأرقام وحاول مرة أخرى")
        case .error(let message):
            messageCard(icon: "exclamationmark.triangle", color: .red, text: message)
        case .found(let result):
            resultCard(result)
        }
    }

    private func messageCard(icon: String, color: Color, text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundColor(color)
            Text(text).font(.subheadline)
            Spacer()
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func resultCard(_ result: AddressResult) -> some View {
        VStack(spacing: 12) {
            MapView(coordinate: result.coordinate)
                .frame(height: 240)
                .clipShape(RoundedRectangle(cornerRadius: 14))

            VStack(spacing: 4) {
                Text("المنطقة \(result.zone) · الشارع \(result.street) · المبنى \(result.building)")
                    .font(.headline)
                Text(result.coordsText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundColor(.secondary)
                    .environment(\.layoutDirection, .leftToRight)
                if !result.qars.isEmpty {
                    Text("QARS: \(result.qars)")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.secondary)
                        .environment(\.layoutDirection, .leftToRight)
                }
            }

            HStack(spacing: 10) {
                navButton(title: "Apple Maps", icon: "map") {
                    open("https://maps.apple.com/?q=\(result.latitude),\(result.longitude)")
                }
                navButton(title: "Google Maps", icon: "globe") {
                    open("https://www.google.com/maps/search/?api=1&query=\(result.latitude),\(result.longitude)")
                }
                navButton(title: "Waze", icon: "car") {
                    open("https://waze.com/ul?ll=\(result.latitude),\(result.longitude)&navigate=yes")
                }
            }

            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = result.coordsText
                    showToast("تم نسخ الإحداثيات")
                } label: {
                    Label("نسخ الإحداثيات", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)

                ShareLink(item: shareText(result)) {
                    Label("مشاركة الموقع", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func navButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
        .buttonStyle(.bordered)
    }

    private func shareText(_ result: AddressResult) -> String {
        "العنوان: المنطقة \(result.zone)، الشارع \(result.street)، المبنى \(result.building)\n" +
        "الموقع: https://www.google.com/maps/search/?api=1&query=\(result.latitude),\(result.longitude)"
    }

    private func open(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        UIApplication.shared.open(url)
    }

    private func showToast(_ message: String) {
        withAnimation { vm.toast = message }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            withAnimation { vm.toast = nil }
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("عمليات بحث سابقة")
                    .font(.headline)
                Spacer()
                Button("مسح الكل") { vm.clearRecent() }
                    .font(.subheadline)
                    .foregroundColor(.red)
            }
            ForEach(vm.recent) { item in
                Button {
                    vm.fill(item)
                } label: {
                    HStack {
                        Image(systemName: "clock.arrow.circlepath")
                            .foregroundColor(.blue)
                        Text("المنطقة \(item.zone) · الشارع \(item.street) · المبنى \(item.building)")
                            .foregroundColor(.primary)
                        Spacer()
                        Image(systemName: "chevron.left")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

struct MapView: UIViewRepresentable {
    let coordinate: CLLocationCoordinate2D

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.isScrollEnabled = true
        map.isZoomEnabled = true
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        map.removeAnnotations(map.annotations)
        let pin = MKPointAnnotation()
        pin.coordinate = coordinate
        map.addAnnotation(pin)
        let region = MKCoordinateRegion(
            center: coordinate,
            latitudinalMeters: 600,
            longitudinalMeters: 600
        )
        map.setRegion(region, animated: false)
    }
}
