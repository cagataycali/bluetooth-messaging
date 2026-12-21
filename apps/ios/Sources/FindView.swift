import BluetoothMessaging
import SwiftUI

struct FindView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    @State var selected: PeerID?
    /// A shared place to point at, until a person is chosen.
    var place: Place?
    @State var network = false
    private var finder: Finder { model.finder }
    private var people: [Peer] { model.peers.values.sorted { ($0.name, $0.id.hex) < ($1.name, $1.id.hex) } }
    private var target: Peer? { selected.flatMap { model.peers[$0] } ?? (place == nil ? people.first { finder.theirs[$0.id]?.fix != nil } : nil) }

    var body: some View {
        NavigationStack {
            List {
                Picker("View", selection: $network) { Text("Compass").tag(false); Text("Network").tag(true) }
                    .pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                if network { NetworkView(people: people, selected: selected) { model.open($0); dismiss() } } else { compass }
            }
            .listSectionSpacing(16).contentMargins(.top, 8, for: .scrollContent)
            .navigationTitle("Find people").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onAppear { finder.watch(!network); UIApplication.shared.isIdleTimerDisabled = true }
            .onChange(of: network) { finder.watch(!network) } // the network needs no position
            .onDisappear { finder.watch(false); UIApplication.shared.isIdleTimerDisabled = false }
        }
    }

    @ViewBuilder private var compass: some View {
        Section {
            VStack(spacing: 12) {
                Dial(people: people, target: target?.id, place: place)
                    .frame(maxWidth: 320).frame(maxWidth: .infinity)
                if finder.heading == nil { Text("No compass here: north is up").font(.caption).foregroundStyle(.secondary) }
                headline
            }
            .padding(.vertical, 8)
        }
        if finder.denied {
            VStack(alignment: .leading, spacing: 10) {
                Label("Location is off for Mesh", systemImage: "location.slash").font(.headline)
                Text("Allow location to see directions. You choose whether to share your position.")
                    .font(.subheadline).foregroundStyle(Color.meshDetail)
                Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
                    .buttonStyle(.bordered).controlSize(.large)
            }
            .padding(.vertical, 6)
        }
        if let place {
            Section("Shared place") {
                Button { selected = nil } label: {
                    HStack(spacing: 12) {
                        PlacePin(size: 36)
                        VStack(alignment: .leading) {
                            Text(place.title).fontWeight(target == nil ? .semibold : .regular)
                            Text(finder.words(to: place) ?? place.coordinates).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        Section {
            if people.isEmpty { Text("Nobody is in range yet.").foregroundStyle(.secondary) }
            else { Text("Use a switch to share your live location for one hour.").font(.subheadline).foregroundStyle(Color.meshDetail) }
            ForEach(people) { row($0) }
        } header: {
            Text("People in range")
        } footer: {
            Text("Only the person you choose gets your live location. You can stop sharing at any time.")
        }
    }

    @ViewBuilder private var headline: some View {
        if let t = target { headline(t.name, where_(t), detail(t)) }
        else if let p = place {
            if let d = finder.direction(to: p.fix) {
                headline(p.title, words(d), d.tooClose ? "Too close for GPS. Look around you." : "Accurate to about \(metres(d.uncertainty))")
            } else { headline(p.title, p.coordinates, "Waiting for your own position.") }
        } else if finder.me == nil && !finder.denied {
            Text("Waiting for your position. You can still chat over Bluetooth.")
                .font(.subheadline).foregroundStyle(Color.meshDetail).multilineTextAlignment(.center)
        } else {
            Text("When someone shares their location with you, the compass points to them.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }
    private func headline(_ name: String, _ where_: String, _ detail: String) -> some View {
        VStack(spacing: 2) {
            Text(name).font(.headline)
            Text(where_).font(.title2.bold()).monospacedDigit()
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
    }
    private func words(_ d: Finder.Direction) -> String { d.tooClose ? "Within \(metres(max(d.uncertainty, 5)))" : "\(metres(d.distance)) \(compassPoint(d.bearing))" }
    private func where_(_ p: Peer) -> String {
        finder.direction(to: p.id).map(words) ?? finder.bars(p.id).map { ["", "Far away", "In the area", "Close", "Very close"][$0] } ?? reach(p)
    }
    private func detail(_ p: Peer) -> String {
        guard let t = finder.theirs[p.id], let f = t.fix else { return "\(p.name) isn't sharing a location, so there is no direction." }
        let age = f.age + Date().timeIntervalSince(t.received)
        if finder.me == nil { return "Waiting for your own position." }
        if age > 30 { return "Last position \(Duration.seconds(age).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide, maximumUnitCount: 1))) ago" }
        guard let d = finder.direction(to: p.id) else { return "" }
        return d.tooClose ? "Too close for GPS. Follow the signal bars." : "Accurate to about \(metres(d.uncertainty))"
    }
    private func row(_ p: Peer) -> some View {
        let stacked = type >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Button { selected = p.id } label: {
                HStack(spacing: 12) {
                    Avatar(name: p.name, id: p.id.hex, size: 36)
                    VStack(alignment: .leading) {
                        Text(p.name).fontWeight(target?.id == p.id ? .semibold : .regular)
                        Text(finder.theirs[p.id]?.fix == nil ? reach(p) : where_(p)).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let b = finder.bars(p.id) {
                        Image(systemName: "cellularbars", variableValue: Double(b) / 4).foregroundStyle(Color.accentColor).accessibilityLabel("Signal \(b) of 4")
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            let sharing = Binding(get: { finder.sharing[p.id] != nil }, set: { finder.share(with: p.id, $0) })
            if stacked {
                Toggle(sharing.wrappedValue ? "Sharing location" : "Share location for 1 hour", isOn: sharing)
                    .font(.subheadline).accessibilityLabel("Share my location with \(p.name) for one hour")
            } else {
                VStack(spacing: 4) {
                    Toggle("Share my location with \(p.name) for one hour", isOn: sharing).labelsHidden()
                    Text(sharing.wrappedValue ? "Sharing" : "Share for 1 hr")
                        .font(.caption).foregroundStyle(sharing.wrappedValue ? Color.accentColor : .meshDetail)
                        .accessibilityHidden(true)
                }
            }
        }
    }
}

func metres(_ m: Double) -> String {
    m >= 9950 ? "\(Int((m / 1000).rounded())) km" : m >= 950 ? String(format: "%.1f km", m / 1000) : m >= 100 ? "\(Int((m / 10).rounded()) * 10) m" : "\(Int(m.rounded())) m"
}
func compassPoint(_ b: Double) -> String {
    ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"][Int((b / 45).rounded()) % 8]
}

/// A compass with everybody on it. Up is where the phone points; farther out means farther away.
struct Dial: View {
    let people: [Peer]
    let target: PeerID?
    let place: Place?
    @Environment(AppModel.self) private var model
    private var finder: Finder { model.finder }
    /// Somebody, or the shared place (nil), and where they are drawn if north is up.
    private struct Spot: Identifiable { let peer: Peer?; let direction: Finder.Direction; var id: String { peer?.id.hex ?? "place" } }

    var body: some View {
        let turn = finder.heading ?? 0
        GeometryReader { g in
            let r = min(g.size.width, g.size.height) / 2, c = CGPoint(x: g.size.width / 2, y: g.size.height / 2)
            let spots = self.spots, true_ = spots.map { at($0.direction.bearing, r * ring($0.direction), .zero) }
            let drawn = spread(true_, apart: 32, within: r * 0.92)
            ZStack {
                Canvas { ctx, _ in
                    for f in [0.36, 0.64, 0.92] { ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r * f, y: c.y - r * f, width: 2 * r * f, height: 2 * r * f)), with: .color(.secondary.opacity(f > 0.9 ? 0.5 : 0.2)), lineWidth: 1) }
                    for d in stride(from: 0.0, to: 360, by: 15) {
                        var p = Path()
                        p.move(to: at(d - turn, r * 0.92, c)); p.addLine(to: at(d - turn, r * (d.truncatingRemainder(dividingBy: 90) == 0 ? 0.84 : 0.88), c))
                        ctx.stroke(p, with: .color(.secondary), lineWidth: d == 0 ? 3 : 1)
                    }
                    for (i, s) in ["N", "E", "S", "W"].enumerated() {
                        ctx.draw(Text(s).font(.footnote.bold()).foregroundStyle(i == 0 ? Color.accentColor : .secondary), at: at(Double(i) * 90 - turn, r * 0.76, c))
                    }
                    for i in spots.indices where hypot(drawn[i].x - true_[i].x, drawn[i].y - true_[i].y) > 6 { // moved aside: a line shows the true spot
                        let a = turned(true_[i], turn, c), b = turned(drawn[i], turn, c)
                        ctx.stroke(Path { $0.move(to: a); $0.addLine(to: b) }, with: .color(.secondary), lineWidth: 1.5)
                        ctx.fill(Path(ellipseIn: CGRect(x: a.x - 3, y: a.y - 3, width: 6, height: 6)), with: .color(.primary))
                    }
                }
                if let d = spots.first(where: { $0.peer?.id == target })?.direction, !d.tooClose {
                    Arrow().fill(Color.accentColor).frame(width: r * 0.26, height: r * 0.62)
                        .rotationEffect(.degrees(d.bearing - turn)).position(c)
                } else { Circle().fill(Color.accentColor).frame(width: 16, height: 16).position(c) }
                ForEach(Array(spots.enumerated().reversed()), id: \.element.id) { i, s in
                    let size: CGFloat = s.peer?.id == target ? 36 : 28
                    Group { if let p = s.peer { Avatar(name: p.name, id: p.id.hex, size: size) } else { PlacePin(size: size) } }
                        .overlay(Circle().stroke(Color(.secondarySystemGroupedBackground), lineWidth: 2))
                        .position(turned(drawn[i], turn, c))
                }
            }
            .animation(.easeOut(duration: 0.2), value: turn)
        }
        .aspectRatio(1, contentMode: .fit)
        .dynamicTypeSize(...DynamicTypeSize.xLarge) // there is no room for larger letters
        .accessibilityHidden(true) // the headline says the same in words
    }
    /// Everybody whose direction is known, beginning with the one we look for.
    private var spots: [Spot] {
        let all = people.compactMap { p in finder.direction(to: p.id).map { Spot(peer: p, direction: $0) } } + (place.flatMap { finder.direction(to: $0.fix) }.map { [Spot(peer: nil, direction: $0)] } ?? [])
        return all.filter { $0.peer?.id == target } + all.filter { $0.peer?.id != target }
    }
    private func at(_ deg: Double, _ r: CGFloat, _ c: CGPoint) -> CGPoint {
        CGPoint(x: c.x + r * sin(deg * .pi / 180), y: c.y - r * cos(deg * .pi / 180))
    }
    private func turned(_ p: CGPoint, _ deg: Double, _ c: CGPoint) -> CGPoint {
        let a = -deg * .pi / 180
        return CGPoint(x: c.x + p.x * cos(a) - p.y * sin(a), y: c.y + p.x * sin(a) + p.y * cos(a))
    }
    /// 10 m sits on the inner ring, 100 m on the middle one, 1 km or more on the outer one.
    private func ring(_ d: Finder.Direction) -> Double { min(0.92, max(0.3, 0.36 + 0.28 * log10(max(d.distance, 1) / 10))) }
}

/// Pushes circles that would cover each other apart, no farther than needed. The first one keeps its place.
func spread(_ points: [CGPoint], apart: CGFloat, within: CGFloat) -> [CGPoint] {
    var p = points
    for _ in 0..<200 {
        var moved = false
        for i in p.indices {
            for j in 0..<i {
                var dx = p[i].x - p[j].x, dy = p[i].y - p[j].y
                let d = hypot(dx, dy)
                if d > apart - 0.5 { continue }
                if d < 0.01 { dx = cos(Double(i) * 2.4); dy = sin(Double(i) * 2.4) } else { dx /= d; dy /= d }
                let push = (apart - d) * (j == 0 ? 1 : 0.5)
                p[i].x += dx * push; p[i].y += dy * push
                if j > 0 { p[j].x -= dx * push; p[j].y -= dy * push }
                moved = true
            }
            let d = hypot(p[i].x, p[i].y)
            if i > 0 && d > within { p[i].x *= within / d; p[i].y *= within / d }
        }
        if !moved { break }
    }
    return p
}

/// The mark of a shared place, where people have their avatar.
struct PlacePin: View {
    let size: CGFloat
    var body: some View {
        Image(systemName: "mappin").font(.system(size: size * 0.5, weight: .bold)).foregroundStyle(Color(.systemBackground))
            .frame(width: size, height: size).background(.tint, in: .circle).accessibilityHidden(true)
    }
}

struct Arrow: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY * 0.84)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.closeSubpath()
        return p
    }
}
