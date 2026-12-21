import BluetoothMessaging
import MapKit
import Network
import SwiftUI

extension Place {
    var title: String { label.isEmpty ? "Location" : label }
    /// What chat list and notifications say.
    var summary: String { label.isEmpty ? "Location" : "Location: " + label }
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    var coordinates: String { String(format: "%.5f, %.5f", locale: Locale(identifier: "en_US_POSIX"), latitude, longitude) }
}

/// Whether a map can be asked for at all. Everything about places works without.
@MainActor @Observable
final class Net {
    static let shared = Net()
    private(set) var online = false
    @ObservationIgnored private let monitor = NWPathMonitor()
    private init() {
        if UserDefaults.standard.bool(forKey: "offline") { return } // for automated tests
        monitor.pathUpdateHandler = { p in Task { @MainActor in Net.shared.online = p.status == .satisfied } }
        monitor.start(queue: .main)
    }
}

/// Small map pictures, kept on the phone so that they are still there without internet.
enum MapPictures {
    private static let directory: URL = {
        let u = URL.cachesDirectory.appendingPathComponent("Maps", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    private static func file(_ p: Place, _ size: CGSize, _ dark: Bool) -> URL {
        directory.appendingPathComponent("\(p.coordinates)_\(Int(p.accuracy ?? 0))_\(Int(size.width))x\(Int(size.height))\(dark ? "_dark" : "").jpg")
    }
    static func stored(_ p: Place, _ size: CGSize, dark: Bool) -> UIImage? { UIImage(contentsOfFile: file(p, size, dark).path) }

    /// Asks the map service, which thereby learns of the place.
    static func load(_ p: Place, _ size: CGSize, dark: Bool) async -> UIImage? {
        let o = MKMapSnapshotter.Options(), span = max(600, 4 * (p.accuracy ?? 0))
        o.region = MKCoordinateRegion(center: p.coordinate, latitudinalMeters: span, longitudinalMeters: span)
        o.size = size
        o.traitCollection = UITraitCollection { $0.userInterfaceStyle = dark ? .dark : .light; $0.displayScale = 3 }
        guard let image = try? await MKMapSnapshotter(options: o).start().image, !isBlank(image) else { return nil }
        try? image.jpegData(compressionQuality: 0.85)?.write(to: file(p, size, dark))
        return image
    }
    /// With Wi-Fi but no internet behind it the service answers with an empty grid. Our own drawing says more than that.
    static func isBlank(_ i: UIImage) -> Bool {
        let n = 24
        var b = [UInt8](repeating: 0, count: n * n * 4)
        guard let cg = i.cgImage, let c = CGContext(data: &b, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return true }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        let green = stride(from: 1, to: b.count, by: 4).map { Int(b[$0]) }
        return green.max()! - green.min()! < 12
    }
}

extension View {
    /// Whether a part of it can be seen in the scroll view. A stack prepares all its rows, also those far away.
    func onVisible(_ change: @escaping (Bool) -> Void) -> some View {
        onGeometryChange(for: Bool.self) { g in g.bounds(of: .scrollView)?.intersects(CGRect(origin: .zero, size: g.size)) ?? true } action: { change($0) }
    }
}

/// A shared place in a chat: a small map, or our own drawing when there is none.
struct PlaceBubble: View {
    let place: Place
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var picture: UIImage?
    @State private var visible = false
    @State private var open = false
    private static let size = CGSize(width: 250, height: 160)
    private var key: String { "\(visible && model.active)\(Net.shared.online)\(scheme)" }

    private var distance: String { model.finder.words(to: place) ?? place.coordinates }

    var body: some View {
        Button { open = true } label: { card }
            .buttonStyle(.plain)
            .accessibilityLabel(place.summary + ", " + distance).accessibilityHint("Opens the map")
            .onVisible { visible = $0 }
            .onAppear { model.finder.refresh() }
            .task(id: key) { await load() }
            .fullScreenCover(isPresented: $open) { PlaceView(place: place) }
    }
    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            map.frame(width: Self.size.width, height: Self.size.height).clipped()
            VStack(alignment: .leading, spacing: 2) {
                Text(place.title).font(.headline)
                Text(distance).font(.subheadline).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading).padding(.horizontal, 12).padding(.vertical, 8)
        }
        .frame(width: Self.size.width)
        .background(Color(.secondarySystemBackground)).clipShape(.rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color(.separator), lineWidth: 0.5))
    }
    @ViewBuilder private var map: some View {
        if let picture {
            ZStack {
                Image(uiImage: picture).resizable().scaledToFill()
                Image(systemName: "mappin.circle.fill").font(.system(size: 30)).foregroundStyle(.white, Color.accentColor).shadow(radius: 2)
            }
        } else { PlaceDrawing(place: place, me: model.finder.fix) }
    }
    private func load() async {
        let dark = scheme == .dark
        picture = MapPictures.stored(place, Self.size, dark: dark)
        if picture == nil && visible && model.active && Net.shared.online { picture = await MapPictures.load(place, Self.size, dark: dark) }
    }
}

/// North is up: the place, ourselves, how far it is, and a scale. Needs no map and no internet.
struct PlaceDrawing: View {
    let place: Place, me: Position.Fix?
    var body: some View {
        Canvas { c, s in draw(c, s) }.background(Color(.tertiarySystemBackground)).accessibilityHidden(true)
    }
    private func draw(_ c: GraphicsContext, _ s: CGSize) {
        // Metres east and south from us to the place, and how many points a metre gets so that both fit.
        let away = me?.direction(to: place.fix), angle = (away?.bearing ?? 0) * .pi / 180, distance = away?.distance ?? 0
        let east: Double = distance * sin(angle), south: Double = -distance * cos(angle)
        let least: Double = 4 * max(20, place.accuracy ?? 0)
        let scale: Double = min(s.width * 0.56 / max(abs(east), least), s.height * 0.46 / max(abs(south), least))
        let middle = CGPoint(x: s.width / 2, y: s.height / 2), half = CGSize(width: east * scale / 2, height: south * scale / 2)
        let there = CGPoint(x: middle.x + half.width, y: middle.y + half.height), here = CGPoint(x: middle.x - half.width, y: middle.y - half.height)
        let step = Self.round(below: s.width * 0.34 / scale), grid = step * scale

        var lines = Path()
        for x in stride(from: there.x.truncatingRemainder(dividingBy: grid), to: s.width, by: grid) { lines.move(to: CGPoint(x: x, y: 0)); lines.addLine(to: CGPoint(x: x, y: s.height)) }
        for y in stride(from: there.y.truncatingRemainder(dividingBy: grid), to: s.height, by: grid) { lines.move(to: CGPoint(x: 0, y: y)); lines.addLine(to: CGPoint(x: s.width, y: y)) }
        c.stroke(lines, with: .color(.secondary.opacity(0.18)), lineWidth: 1)

        if let a = place.accuracy, a * scale > 8 { disc(c, there, a * scale, .accentColor.opacity(0.18)) }
        if let me {
            if me.accuracy * scale > 8 { disc(c, here, me.accuracy * scale, .blue.opacity(0.15)) }
            c.stroke(Path { $0.move(to: here); $0.addLine(to: there) }, with: .color(.secondary), style: .init(lineWidth: 1.5, dash: [4, 4]))
            disc(c, here, 8, .white)
            disc(c, here, 6, .blue)
            if hypot(2 * half.width, 2 * half.height) > 70 { label(c, metres(distance), middle) }
            label(c, "You", CGPoint(x: here.x, y: here.y + (here.y >= there.y ? 17 : -17)))
        }
        disc(c, there, 14, .white)
        c.draw(Text(Image(systemName: "mappin.circle.fill")).font(.system(size: 28)).foregroundStyle(Color.accentColor), at: there)

        let y = s.height - 12
        c.stroke(Path { $0.addLines([CGPoint(x: 12, y: y - 5), CGPoint(x: 12, y: y), CGPoint(x: 12 + grid, y: y), CGPoint(x: 12 + grid, y: y - 5)]) }, with: .color(.primary), lineWidth: 1.5)
        c.draw(Text(metres(step).replacingOccurrences(of: ".0 km", with: " km")).font(.system(size: 11)), at: CGPoint(x: 12 + grid / 2, y: y - 10))
        c.draw(Text("N").font(.system(size: 12, weight: .bold)), at: CGPoint(x: s.width - 16, y: 26))
        c.draw(Text(Image(systemName: "arrow.up")).font(.system(size: 12, weight: .bold)), at: CGPoint(x: s.width - 16, y: 12))
    }
    private func disc(_ c: GraphicsContext, _ p: CGPoint, _ r: Double, _ color: Color) {
        c.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)), with: .color(color))
    }
    private func label(_ c: GraphicsContext, _ s: String, _ p: CGPoint) {
        let t = c.resolve(Text(s).font(.system(size: 12, weight: .semibold))), size = t.measure(in: CGSize(width: 200, height: 40))
        c.fill(Path(roundedRect: CGRect(x: p.x - size.width / 2 - 4, y: p.y - size.height / 2 - 1, width: size.width + 8, height: size.height + 2), cornerRadius: 5), with: .color(Color(.tertiarySystemBackground)))
        c.draw(t, at: p)
    }
    /// 1, 2 or 5 times a power of ten.
    static func round(below m: Double) -> Double {
        let p = pow(10, floor(log10(m)))
        return (m >= 5 * p ? 5 : m >= 2 * p ? 2 : 1) * p
    }
}

/// The place on the whole screen.
struct PlaceView: View {
    let place: Place
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var drawing = !Net.shared.online
    @State private var find = false
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Group {
                if drawing { PlaceDrawing(place: place, me: model.finder.fix) } else {
                    Map(initialPosition: .region(region)) {
                        Marker(place.title, systemImage: "mappin", coordinate: place.coordinate).tint(Color.accentColor)
                        if let a = place.accuracy, a > 0 { MapCircle(center: place.coordinate, radius: a).foregroundStyle(Color.accentColor.opacity(0.18)).stroke(Color.accentColor, lineWidth: 1) }
                        UserAnnotation()
                    }
                    .mapControls { MapScaleView(); MapCompass(); MapUserLocationButton() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) { details }
            .navigationTitle(place.title).navigationBarTitleDisplayMode(.inline).toolbarBackground(.visible, for: .navigationBar)
            .toolbar { Button("Done") { dismiss() } }
            .onAppear { model.finder.locate(true) }
            .onDisappear { model.finder.locate(false) }
            .sheet(isPresented: $find) { FindView(place: place) }
        }
    }
    /// The place and ourselves, unless that is more than a day's walk.
    private var region: MKCoordinateRegion {
        guard let me = model.finder.fix, let d = model.finder.direction(to: place.fix)?.distance, d < 30_000, abs(me.longitude - place.longitude) < 180 else {
            return .init(center: place.coordinate, latitudinalMeters: 800, longitudinalMeters: 800)
        }
        let span = max(800, 1.5 * d)
        return .init(center: .init(latitude: (me.latitude + place.latitude) / 2, longitude: (me.longitude + place.longitude) / 2), latitudinalMeters: span, longitudinalMeters: span)
    }
    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if let w = model.finder.words(to: place) { Text(w).font(.headline) }
                Text(place.coordinates + (place.accuracy.map { ", accurate to about \(metres($0))" } ?? "")).font(.subheadline).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Picker("Show as", selection: $drawing) { Text("Map").tag(false); Text("Drawing").tag(true) }.pickerStyle(.segmented)
            Button { find = true } label: { Label("Show on compass", systemImage: "safari").frame(maxWidth: .infinity) }.buttonStyle(.prominent)
            ViewThatFits(in: .horizontal) { HStack { others }; VStack { others } }
        }
        .controlSize(.large).padding(16).frame(maxWidth: 560).frame(maxWidth: .infinity).background(.bar)
    }
    @ViewBuilder private var others: some View {
        Button {
            let item = MKMapItem(placemark: MKPlacemark(coordinate: place.coordinate))
            item.name = place.title
            item.openInMaps()
        } label: { Text("Open in Maps").lineLimit(1).fixedSize().frame(maxWidth: .infinity) }.buttonStyle(.bordered)
        Button { UIPasteboard.general.string = place.coordinates; copied = true } label: { Text(copied ? "Copied" : "Copy coordinates").lineLimit(1).fixedSize().frame(maxWidth: .infinity) }.buttonStyle(.bordered)
    }
}

/// Choose what to share: our own position, or another place under the pin.
struct PlaceChooser: View {
    let isPublic: Bool
    let send: (Place) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var camera = MapCameraPosition.userLocation(fallback: .automatic)
    @State private var region: MKCoordinateRegion?
    @State private var label = ""
    private var me: Position.Fix? { model.finder.fix }
    /// Somewhere on a whole continent is not a place.
    private var chosen: Place? { region.flatMap { $0.span.latitudeDelta < 0.5 ? Place(latitude: $0.center.latitude, longitude: $0.center.longitude, label: label) : nil } }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) { // not as insets: the spot under the pin must stay the same when the keyboard comes
                if isPublic {
                    Label("Everyone in the mesh will see this place.", systemImage: "person.3.fill").font(.subheadline.weight(.semibold))
                        .padding(12).frame(maxWidth: .infinity)
                }
                map
                controls
            }
            .background(Color(.systemBackground))
            .navigationTitle("Location").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onAppear { model.finder.locate(true) }
            .onDisappear { model.finder.locate(false) }
        }
    }
    private var map: some View {
        Map(position: $camera) {
            UserAnnotation()
            if let me { MapCircle(center: .init(latitude: me.latitude, longitude: me.longitude), radius: me.accuracy).foregroundStyle(.blue.opacity(0.12)) }
        }
        .mapControls { MapScaleView(); MapCompass(); MapUserLocationButton() }
        .onMapCameraChange(frequency: .continuous) { region = $0.region }
        .overlay { // the tip marks the spot
            VStack(spacing: 0) {
                Image(systemName: "mappin.circle.fill").font(.system(size: 36)).foregroundStyle(.white, Color.accentColor)
                Rectangle().fill(Color.accentColor).frame(width: 3, height: 14)
            }
            .offset(y: -25).shadow(radius: 2).allowsHitTesting(false).accessibilityHidden(true)
        }
        .clipped()
    }
    private var controls: some View {
        VStack(spacing: 10) {
            if !Net.shared.online { Text("No internet, so the map may be empty. Places, distance and direction work without it.").font(.footnote).foregroundStyle(.secondary) }
            TextField("Label, such as Meeting point", text: $label).submitLabel(.done)
                .padding(.horizontal, 14).padding(.vertical, 10).background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 12))
            Button { chosen.map(finish) } label: {
                VStack(spacing: 2) {
                    Text("Send this place").fontWeight(.semibold)
                    Text(chosen.map { model.finder.words(to: $0) ?? $0.coordinates } ?? "Zoom in to choose a place").font(.footnote)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.prominent).disabled(chosen == nil)
            Button { me.map { finish(Place(latitude: $0.latitude, longitude: $0.longitude, accuracy: $0.accuracy, label: label)) } } label: {
                VStack(spacing: 2) {
                    Text("Send my location").fontWeight(.semibold)
                    Text(me.map { "Accurate to about \(metres($0.accuracy))" } ?? (model.finder.denied ? "Allow location for Mesh in Settings" : "Waiting for your position")).font(.footnote)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered).disabled(me == nil)
        }
        .padding(16).frame(maxWidth: 560).fixedSize(horizontal: false, vertical: true)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1) // larger letters would leave no room for the map
    }
    private func finish(_ p: Place) { send(p); dismiss() }
}
