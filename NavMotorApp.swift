// NavMotor: layar navigasi motor untuk iPhone 8 (iOS 16)
// Info.plist wajib:
//   NSLocationWhenInUseUsageDescription  (Privacy - Location When In Use)
//   NSAppleMusicUsageDescription         (Privacy - Media Library)
import SwiftUI
import MapKit
import AVFoundation
import MediaPlayer

@main
struct NavMotorApp: App {
    var body: some Scene {
        WindowGroup { Dashboard().preferredColorScheme(.dark).statusBarHidden() }
    }
}

struct Step: Decodable {
    let type: Int
    let begin_shape_index: Int
    let street_names: [String]?
    let roundabout_exit_count: Int?

    var text: String {
        var t: String
        switch type {
        case 4...6: return "Sampai di tujuan"
        case 9, 18, 23: t = "Serong kanan"
        case 10, 11, 20: t = "Belok kanan"
        case 16, 19, 24: t = "Serong kiri"
        case 14, 15, 21: t = "Belok kiri"
        case 12, 13: t = "Putar balik"
        case 26: t = "Masuk bundaran, keluar ke-\(roundabout_exit_count ?? 1)"
        default: t = "Lurus"
        }
        if let s = street_names?.first { t += " ke \(s)" }
        return t
    }
    var icon: String {
        switch type {
        case 4...6: return "flag.checkered"
        case 9...11, 18, 20, 23: return "arrow.turn.up.right"
        case 14...16, 19, 21, 24: return "arrow.turn.up.left"
        case 12, 13: return "arrow.uturn.down"
        case 26, 27: return "arrow.triangle.2.circlepath"
        default: return "arrow.up"
        }
    }
}

struct BookRow: Identifiable {
    let id: Int
    let step: Step
    let at: Double
    let part: Double
}

struct RallyView: View {
    @ObservedObject var nav: Nav

    private func km(_ m: Double) -> String { String(format: "%.2f", m / 1000) }

    // hanya baris yang belum dilewati
    private var rows: [BookRow] {
        guard let n = nav.next else { return [] }
        return nav.book.filter { $0.step.begin_shape_index >= n.begin_shape_index }
    }

    var body: some View {
        HStack(spacing: 8) {
            VStack(spacing: 6) {
                Text("TRIP").font(.headline).foregroundColor(.yellow)
                Text(km(nav.trip))
                    .font(.system(size: 68, weight: .heavy, design: .monospaced))
                    .minimumScaleFactor(0.5).lineLimit(1)
                HStack {
                    key("-10 m") { nav.adjust(-10) }
                    key("Nol") { nav.trip = 0 }
                    key("+10 m") { nav.adjust(10) }
                }
                Divider()
                row("TOTAL", km(nav.total) + " km")
                row("CAP", String(format: "%03d°", nav.course))
                row("RATA-RATA", "\(Int(nav.moving > 0 ? nav.total / nav.moving * 3.6 : 0)) km/j")
                Text("Tahan untuk reset semua")
                    .font(.caption).foregroundColor(.secondary)
                    .padding(6)
                    .onLongPressGesture(minimumDuration: 1.5) { nav.resetAll() }
            }
            .frame(maxWidth: .infinity)

            VStack(spacing: 2) {
                if rows.isEmpty {
                    Spacer()
                    Text("Pilih tujuan untuk membuat roadbook").multilineTextAlignment(.center)
                    Spacer()
                }
                ForEach(Array(rows.prefix(3).enumerated()), id: \.element.id) { i, r in
                    HStack {
                        VStack {
                            Text(km(i == 0 ? nav.distance : r.part)).font(.title.bold())
                            Text("km " + km(r.at)).font(.caption)
                        }
                        .frame(width: 80)
                        Image(systemName: r.step.icon)
                            .font(.system(size: 46, weight: .black)).frame(width: 60)
                        Text(r.step.text).font(.footnote.bold()).lineLimit(3)
                        Spacer(minLength: 0)
                    }
                    .foregroundColor(.black)
                    .padding(6)
                    .frame(maxHeight: .infinity)
                    .background(i == 0 ? Color.yellow : Color.white)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(8)
        .background(Color.black)
    }

    private func key(_ t: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(t).frame(maxWidth: .infinity, minHeight: 40) }
            .buttonStyle(.bordered)
    }
    private func row(_ a: String, _ b: String) -> some View {
        HStack {
            Text(a).foregroundColor(.secondary)
            Spacer()
            Text(b).font(.title2.bold().monospacedDigit())
        }
    }
}

struct RouteResponse: Decodable {
    struct Trip: Decodable { let legs: [Leg]; let summary: Summary }
    struct Leg: Decodable { let shape: String; let maneuvers: [Step] }
    struct Summary: Decodable { let length: Double; let time: Double }
    let trip: Trip
}

// Polyline Valhalla memakai presisi 6 desimal
func decode(_ s: String) -> [CLLocationCoordinate2D] {
    let b = Array(s.utf8)
    var i = 0, lat = 0, lon = 0
    var out: [CLLocationCoordinate2D] = []
    func next() -> Int {
        var result = 0, shift = 0, byte = 0
        repeat {
            byte = Int(b[i]) - 63; i += 1
            result |= (byte & 0x1f) << shift; shift += 5
        } while byte >= 0x20 && i < b.count
        return (result & 1) != 0 ? ~(result >> 1) : result >> 1
    }
    while i < b.count {
        lat += next(); lon += next()
        out.append(.init(latitude: Double(lat) / 1e6, longitude: Double(lon) / 1e6))
    }
    return out
}

@MainActor
final class Nav: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var speed = 0
    @Published var path: [CLLocationCoordinate2D] = []
    @Published var routeID = UUID()
    @Published var next: Step?
    @Published var distance = 0.0
    @Published var info = "Pilih tujuan"
    @Published var results: [MKMapItem] = []
    @Published var destination: MKMapItem?

    // mode rally
    @Published var trip = 0.0        // meter
    @Published var total = 0.0
    @Published var course = 0
    @Published var book: [BookRow] = []
    @Published var moving = 0.0      // detik bergerak
    private var last: CLLocation?

    func resetAll() { trip = 0; total = 0; moving = 0 }
    func adjust(_ m: Double) { trip = max(0, trip + m) }

    private func odometer(_ loc: CLLocation) {
        if loc.speed >= 0 && Int(loc.course) >= 0 { course = Int(loc.course) }
        guard loc.horizontalAccuracy < 20 else { return }
        if let a = last {
            guard loc.speed > 1 else { last = loc; return }
            let d = loc.distance(from: a)
            trip += d; total += d
            moving += min(5, loc.timestamp.timeIntervalSince(a.timestamp))
        }
        last = loc
    }

    private func makeBook() {
        var cum = [0.0]
        for i in 1..<max(path.count, 1) {
            cum.append(cum[i - 1] + MKMapPoint(path[i - 1]).distance(to: MKMapPoint(path[i])))
        }
        var previous = 0.0
        book = steps.enumerated().map { n, st -> BookRow in
            let at = cum[min(st.begin_shape_index, cum.count - 1)]
            defer { previous = at }
            return BookRow(id: n, step: st, at: at, part: at - previous)
        }
    }

    private let manager = CLLocationManager()
    private let voice = AVSpeechSynthesizer()
    private var steps: [Step] = []
    private var location: CLLocation?
    private var spoken = Set<String>()
    private var lastRequest = Date.distantPast

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.duckOthers])
    }

    func search(_ query: String) {
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = query
        if let c = location?.coordinate {
            req.region = .init(center: c, latitudinalMeters: 30000, longitudinalMeters: 30000)
        }
        MKLocalSearch(request: req).start { r, _ in
            self.results = Array((r?.mapItems ?? []).prefix(8))
            if self.results.isEmpty { self.info = "Tempat tidak ditemukan / cek internet" }
        }
    }

    func go(to item: MKMapItem) {
        destination = item; results = []
        Task { await route() }
    }

    func stop() {
        destination = nil; path = []; steps = []; next = nil; book = []
        routeID = UUID(); info = "Pilih tujuan"
    }

    func route() async {
        guard let from = location?.coordinate, let dest = destination else {
            info = "Menunggu GPS, pilih tujuan lagi"; return
        }
        let to = dest.placemark.coordinate
        lastRequest = Date(); info = "Mencari rute..."
        // motor_scooter: menghindari jalan tol
        let body: [String: Any] = [
            "locations": [["lat": from.latitude, "lon": from.longitude],
                          ["lat": to.latitude, "lon": to.longitude]],
            "costing": "motor_scooter",
            "costing_options": ["motor_scooter": ["use_primary": 1.0, "top_speed": 60]],
            "units": "kilometers"]
        var req = URLRequest(url: URL(string: "https://valhalla1.openstreetmap.de/route")!)
        req.httpMethod = "POST"
        req.setValue("NavMotor-pribadi/1.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let trip = try JSONDecoder().decode(RouteResponse.self, from: data).trip
            guard destination == dest, let leg = trip.legs.first else { return }
            path = decode(leg.shape); steps = leg.maneuvers
            spoken = []; routeID = UUID(); makeBook()
            info = String(format: "%.1f km, sekitar %d menit",
                          trip.summary.length, Int(trip.summary.time / 60))
            if let l = location { progress(l) }
        } catch {
            info = "Rute gagal. Cek internet lalu pilih lagi"
        }
    }

    private func progress(_ loc: CLLocation) {
        guard path.count > 1 else { return }
        // cari segmen rute terdekat
        let p = MKMapPoint(loc.coordinate)
        var best = Double.infinity, index = 0
        for i in 0..<(path.count - 1) {
            let a = MKMapPoint(path[i]), b = MKMapPoint(path[i + 1])
            let dx = b.x - a.x, dy = b.y - a.y
            let len = dx * dx + dy * dy
            let t = len > 0 ? max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len)) : 0
            let d = p.distance(to: MKMapPoint(x: a.x + t * dx, y: a.y + t * dy))
            if d < best { best = d; index = i }
        }
        if best > 60 && Date().timeIntervalSince(lastRequest) > 15 {
            say("Menghitung ulang rute")
            Task { await route() }
            return
        }
        guard let n = steps.first(where: { $0.begin_shape_index > index }) ?? steps.last else { return }
        let end = min(n.begin_shape_index, path.count - 1)
        var meters = p.distance(to: MKMapPoint(path[min(index + 1, end)]))
        if index + 1 < end {
            for i in (index + 1)..<end {
                meters += MKMapPoint(path[i]).distance(to: MKMapPoint(path[i + 1]))
            }
        }
        next = n; distance = meters
        let key = "\(n.begin_shape_index)"
        if meters < 60 && spoken.insert(key + "near").inserted {
            spoken.insert(key + "far"); say(n.text)
        } else if meters < 300 && spoken.insert(key + "far").inserted {
            say("\(Int(meters / 10) * 10) meter lagi, \(n.text)")
        }
    }

    private func say(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "id-ID")
        voice.speak(u)
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) {
        guard let loc = l.last, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy < 50 else { return }
        Task { @MainActor in
            location = loc
            speed = Int(max(0, loc.speed) * 3.6)
            odometer(loc)
            progress(loc)
        }
    }
}

struct MapView: UIViewRepresentable {
    let path: [CLLocationCoordinate2D]
    let routeID: UUID
    let recenter: Int

    final class Coordinator: NSObject, MKMapViewDelegate {
        var routeID: UUID?
        var recenter = -1
        func mapView(_ m: MKMapView, rendererFor o: MKOverlay) -> MKOverlayRenderer {
            let r = MKPolylineRenderer(overlay: o)
            r.strokeColor = .systemCyan; r.lineWidth = 9
            return r
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> MKMapView {
        let m = MKMapView()
        m.delegate = context.coordinator
        m.showsUserLocation = true
        return m
    }
    func updateUIView(_ m: MKMapView, context: Context) {
        let c = context.coordinator
        if c.routeID != routeID {
            c.routeID = routeID
            m.removeOverlays(m.overlays)
            if !path.isEmpty { m.addOverlay(MKPolyline(coordinates: path, count: path.count)) }
        }
        if c.recenter != recenter {
            c.recenter = recenter
            m.setUserTrackingMode(.followWithHeading, animated: true)
        }
    }
}

struct Dashboard: View {
    @StateObject private var nav = Nav()
    @State private var query = ""
    @State private var searching = false
    @State private var recenter = 0
    @State private var rally = false
    private let player = MPMusicPlayerController.systemMusicPlayer

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 8) {
                TimelineView(.periodic(from: .now, by: 1)) { c in
                    Text(c.date, style: .time).font(.title2.bold())
                }
                Text("\(nav.speed)").font(.system(size: 64, weight: .heavy, design: .rounded))
                Text("km/jam").foregroundColor(.secondary)
                Spacer()
                button("magnifyingglass") { searching = true }
                HStack(spacing: 4) {
                    button("location.fill") { recenter += 1 }
                    button(rally ? "map.fill" : "flag.checkered") { rally.toggle() }
                }
                HStack(spacing: 4) {
                    button("backward.fill") { player.skipToPreviousItem() }
                    button("playpause.fill") {
                        player.playbackState == .playing ? player.pause() : player.play()
                    }
                    button("forward.fill") { player.skipToNextItem() }
                }
            }
            .padding(8)
            .frame(width: 170)

            ZStack {
                MapView(path: nav.path, routeID: nav.routeID, recenter: recenter)
                VStack {
                    if let s = nav.next {
                        HStack(spacing: 14) {
                            Image(systemName: s.icon).font(.system(size: 44, weight: .bold))
                            VStack(alignment: .leading) {
                                Text(nav.distance < 1000 ? "\(Int(nav.distance)) m"
                                     : String(format: "%.1f km", nav.distance / 1000))
                                    .font(.system(size: 36, weight: .heavy))
                                Text(s.text).font(.headline).lineLimit(2)
                            }
                            Spacer()
                        }
                        .padding(12).background(Color.black.opacity(0.85)).cornerRadius(14)
                    }
                    Spacer()
                    HStack {
                        Text(nav.info).font(.headline)
                        Spacer()
                        if nav.destination != nil {
                            Button("Selesai") { nav.stop() }.buttonStyle(.borderedProminent).tint(.red)
                        }
                    }
                    .padding(10).background(Color.black.opacity(0.85)).cornerRadius(12)
                }
                .padding(8)
                if rally { RallyView(nav: nav) }
            }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .sheet(isPresented: $searching) { searchSheet }
    }

    var searchSheet: some View {
        NavigationStack {
            List(nav.results, id: \.self) { item in
                Button {
                    nav.go(to: item); searching = false
                } label: {
                    VStack(alignment: .leading) {
                        Text(item.name ?? "Tanpa nama").font(.title3.bold())
                        Text(item.placemark.title ?? "").font(.caption).foregroundColor(.secondary)
                    }
                }
                .swipeActions {
                    Button("Google Maps") {
                        let c = item.placemark.coordinate
                        let s = "https://www.google.com/maps/dir/?api=1&destination=\(c.latitude),\(c.longitude)&travelmode=two-wheeler"
                        if let u = URL(string: s) { UIApplication.shared.open(u) }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Mau ke mana?")
            .onSubmit(of: .search) { nav.search(query) }
            .navigationTitle("Tujuan")
            .toolbar { Button("Tutup") { searching = false } }
        }
    }

    func button(_ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title2).frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
    }
}
