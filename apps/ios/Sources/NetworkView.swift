import BluetoothMessaging
import SwiftUI

/// The web of devices as far as this one knows it.
struct Web: Equatable {
    struct Link: Hashable {
        let a, b: PeerID
        init(_ x: PeerID, _ y: PeerID) { (a, b) = x.hex < y.hex ? (x, y) : (y, x) }
    }
    var me: PeerID
    var hops: [PeerID: Int] = [:]
    var links: Set<Link> = []

    init(_ mesh: Messenger, visible: Set<PeerID>? = nil) {
        me = mesh.localID
        for p in mesh.peers where visible?.contains(p.id) != false { hops[p.id] = p.hops }
        for p in [me] + hops.keys { for n in mesh.neighbors(of: p) where n != p && (n == me || hops[n] != nil) { links.insert(Link(p, n)) } }
        // The hop count of a peer is the way its last announcement took. The shortest way over the known links changes less.
        var near: [PeerID: [PeerID]] = [:], seen: Set<PeerID> = [me], ring = [me], n = 0
        for l in links { near[l.a, default: []].append(l.b); near[l.b, default: []].append(l.a) }
        while !ring.isEmpty {
            ring = Set(ring.flatMap { near[$0] ?? [] }).subtracting(seen).sorted { $0.hex < $1.hex }
            for p in ring { hops[p] = n; seen.insert(p) }
            n += 1
        }
    }
    init(me: PeerID, hops: [PeerID: Int], links: Set<Link>) { self.me = me; self.hops = hops; self.links = links }
}

/// Where everybody is drawn: we are in the centre, and every device sits on the ring of its distance, behind the
/// device that reaches it. Points relative to the centre.
struct WebLayout: Equatable {
    var place: [PeerID: CGPoint] = [:]
    var parent: [PeerID: PeerID] = [:]
    var rings: [CGFloat] = []
    var size: CGFloat = 46

    init() {}
    /// `before` keeps people behind the same device as long as that is still true, so that the picture stays calm.
    init(_ web: Web, radius: CGFloat, names: Bool = false, before: WebLayout = .init()) {
        let people = web.hops.keys.sorted { (web.hops[$0]!, $0.hex) < (web.hops[$1]!, $1.hex) }
        if people.isEmpty { return }
        var near: [PeerID: [PeerID]] = [:], children: [PeerID: [PeerID]] = [:], parent: [PeerID: PeerID] = [:]
        for l in web.links { near[l.a, default: []].append(l.b); near[l.b, default: []].append(l.a) }
        for p in people where web.hops[p]! > 0 {
            let options = (near[p] ?? []).filter { web.hops[$0] == web.hops[p]! - 1 }
            let least = options.min { (children[$0]?.count ?? 0, $0.hex) < (children[$1]?.count ?? 0, $1.hex) }
            parent[p] = before.parent[p].flatMap { options.contains($0) ? $0 : nil } ?? least
            if let q = parent[p] { children[q, default: []].append(p) }
        }
        let roots = people.filter { parent[$0] == nil } // direct neighbours, and those whose way here is unknown
        let levels = Set(web.hops.values).sorted()
        let level = web.hops.mapValues { levels.firstIndex(of: $0)! }
        let count = levels.map { l in CGFloat(web.hops.values.filter { $0 == l }.count) }

        // Take the largest size with which everybody fits next to each other. A crowded ring gets two rows, like the
        // seats of a theatre: its people take turns in front and behind, and so need little more than half the width.
        var size: CGFloat = 46, rings: [CGFloat] = [], rows: [CGFloat] = [], share: [PeerID: CGFloat] = [:]
        func need(_ p: PeerID) -> CGFloat {
            let l = level[p]!, own = (size + 5) / rings[l] * (rows[l] > 0 ? 0.55 : 1)
            share[p] = max(own, (children[p] ?? []).reduce(0) { $0 + need($1) })
            return share[p]!
        }
        var total: CGFloat = 0
        while true {
            rings = []
            rows = []
            var edge: CGFloat = 20 - size / 2 // the circle in the centre is ours
            for n in count {
                let wide = n * (size + 5) / (2 * .pi), inner = edge + size + (names ? 24 : 8)
                let one = max(inner, wide), two = max(inner, wide * 0.55)
                rows.append(two + size * 0.95 < one ? size * 0.95 : 0)
                rings.append(rows.last! > 0 ? two : one)
                edge = rings.last! + rows.last!
            }
            let room = radius - size / 2, grow = min(1.9, (room - rows.last!) / rings.last!)
            let fits = edge <= room
            if fits { rings = rings.map { $0 * grow } }
            // In a ring with two rows and an odd number, the last and the first would sit in the same row.
            let seam = zip(rings, zip(rows, count)).map { $1.0 > 0 && Int($1.1) % 2 == 1 ? (size + 5) / $0 * 0.55 : 0 }.max()!
            total = roots.reduce(seam) { $0 + need($1) }
            if size <= 12 || (fits && total <= 2 * .pi) { break }
            size -= 1
        }
        let stretch = 2 * .pi / total

        var angle: [PeerID: CGFloat] = [:]
        func put(_ list: [PeerID], from start: CGFloat, over width: CGFloat) {
            let sum = list.reduce(0) { $0 + share[$1]! }
            var a = start
            for p in list {
                let w = width * share[p]! / sum
                angle[p] = a + w / 2
                put(children[p] ?? [], from: a, over: w)
                a += w
            }
        }
        put(roots, from: -.pi / 2 - share[roots[0]]! * stretch / 2, over: roots.reduce(0) { $0 + share[$1]! } * stretch)
        var place: [PeerID: CGPoint] = [:]
        for l in levels.indices {
            for (i, p) in people.filter({ level[$0] == l }).sorted(by: { angle[$0]! < angle[$1]! }).enumerated() {
                let r = rings[l] + (i % 2 == 1 ? rows[l] : 0)
                place[p] = CGPoint(x: r * cos(angle[p]!), y: r * sin(angle[p]!))
            }
        }
        (self.place, self.parent, self.rings, self.size) = (place, parent, rings, size)
    }
    /// One known path, including both ends. A ring alone doesn't prove a connection.
    func path(to p: PeerID, in web: Web) -> [PeerID] {
        guard let hops = web.hops[p] else { return [] }
        var path = [p], current = p
        for _ in 0..<hops {
            guard let next = parent[current] else { return [] }
            path.append(next)
            current = next
        }
        guard web.links.contains(Web.Link(web.me, current)) else { return [] }
        return [web.me] + path.reversed()
    }
}

struct NetworkView: View {
    let people: [Peer]
    @State var selected: PeerID? = nil
    let openChat: (Peer) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var type
    @State private var web: Web?
    @State private var layout = WebLayout()
    @State private var width: CGFloat = 0
    private var near: Int { people.filter { hops($0) == 0 }.count }
    private var names: Bool { people.count <= 14 }
    private func hops(_ p: Peer) -> Int { web?.hops[p.id] ?? p.hops }

    var body: some View {
        Section {
            VStack(spacing: 12) {
                // On a short sheet the bottom of the drawing can be off screen.
                // Put the route and its action where the summary normally is.
                let chosen = people.first { $0.id == selected }
                if let chosen { card(chosen) } else { headline }
                drawing
                if chosen == nil && !people.isEmpty {
                    Text("Lines show Bluetooth connections. Tap a person to see more.")
                        .font(.subheadline).foregroundStyle(Color.meshDetail).multilineTextAlignment(.center).padding(.horizontal, 16)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 12)
            // The wide inbox opens this view before discovery. Restart the
            // refresh with the current peers instead of retaining the first list.
            .task(id: people.map(\.id)) {
                while !Task.isCancelled { update(); try? await Task.sleep(for: .seconds(2)) }
            }
        }
        .listRowInsets(EdgeInsets())
        if people.isEmpty {
            NavigationLink("Invite a friend") { InviteView() }
        } else {
            Section("People in range") { // also what VoiceOver reads instead of the drawing
                ForEach(people.sorted { (hops($0), $0.name, $0.id.hex) < (hops($1), $1.name, $1.id.hex) }) { p in
                    Button { openChat(p) } label: {
                        HStack(spacing: 12) {
                            Avatar(name: p.name, id: p.id.hex, size: 36)
                            VStack(alignment: .leading) { Text(p.name); Text(distance(p)).font(.subheadline).foregroundStyle(.secondary) }
                            Spacer()
                            Image(systemName: "bubble.left").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityHint("Opens the chat")
                }
            }
        }
    }

    private var headline: some View {
        VStack(spacing: 4) {
            Text(people.isEmpty ? "Nobody is in range yet" : "\(people.count) \(people.count == 1 ? "person" : "people"), \(near) in your own range").font(.title3.bold())
            Text(people.isEmpty ? "Open Mesh on another phone nearby to make your first Bluetooth connection." :
                 near < people.count ? "Other phones extend your Bluetooth range." : "You’re connected directly over Bluetooth.")
                .font(.subheadline).foregroundStyle(Color.meshDetail)
        }
        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.center).padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }
    private func distance(_ p: Peer) -> String {
        guard let web else { return reach(p) }
        let relays = layout.path(to: p.id, in: web).dropFirst().dropLast()
        let names = relays.compactMap { model.peers[$0]?.name }
        guard !names.isEmpty, names.count == relays.count else { return reach(hops(p)) }
        return "Via " + names.joined(separator: " → ")
    }

    private var drawing: some View {
        let c = CGPoint(x: width / 2, y: width / 2)
        let path = selected.flatMap { p in web.map { layout.path(to: p, in: $0) } } ?? []
        let highlighted = Set(zip(path, path.dropFirst()).map { Web.Link($0, $1) })
        return ZStack {
            ForEach(Array(layout.rings.enumerated()), id: \.offset) { _, r in
                Circle().stroke(Color.secondary.opacity(0.14), lineWidth: 1).frame(width: 2 * r, height: 2 * r).position(c)
            }
            ForEach(Array(web?.links ?? []), id: \.self) { l in
                if let a = spot(l.a), let b = spot(l.b) { (highlighted.contains(l) ? LinkStyle.way : line(l)).path(a, b).transition(.opacity) }
            }
            ForEach(people) { p in
                if let q = spot(p.id) {
                    Avatar(name: p.name, id: p.id.hex, size: layout.size)
                        .overlay(Circle().stroke(selected == p.id ? Color.accentColor : Color(.secondarySystemGroupedBackground), lineWidth: selected == p.id ? 3 : 1.5))
                        .overlay(alignment: .bottom) {
                            if names {
                                Text(p.name).font(.caption2).lineLimit(1).padding(.horizontal, 3).background(Color(.secondarySystemGroupedBackground).opacity(0.85), in: .capsule)
                                    .frame(width: 70).offset(y: 16)
                            }
                        }
                        .position(q).transition(.opacity)
                }
            }
            Text("You").font(.system(size: 13, weight: .bold)).foregroundStyle(Color(.systemBackground)).frame(width: 40, height: 40).background(.tint, in: .circle).position(c)
        }
        .frame(height: width)
        .frame(maxWidth: 460)
        .background { GeometryReader { g in Color.clear.onAppear { width = min(g.size.width, 460); update() }.onChange(of: g.size.width) { _, w in width = min(w, 460); update() } } }
        .contentShape(.rect)
        .onTapGesture { touch in // the nearest one, because small circles are hard to hit
            let hit = people.compactMap { p in spot(p.id).map { (p.id, hypot($0.x - touch.x, $0.y - touch.y)) } }.min { $0.1 < $1.1 }
            let person = hit.flatMap { $0.1 < max(28, layout.size) ? $0.0 : nil }
            withAnimation(still ? nil : .snappy) { selected = person == selected ? nil : person }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement().accessibilityIdentifier("network").accessibilityLabel("Drawing of the network. The list below has everybody in it.")
        .accessibilityValue("\(layout.place.count) devices")
        .frame(maxWidth: .infinity)
    }
    private func spot(_ p: PeerID) -> CGPoint? {
        if p == web?.me { return CGPoint(x: width / 2, y: width / 2) }
        return layout.place[p].map { CGPoint(x: width / 2 + $0.x, y: width / 2 + $0.y) }
    }
    private func line(_ l: Web.Link) -> LinkStyle {
        guard let me = web?.me else { return .cross }
        if l.a == me || l.b == me { return .own }
        return layout.parent[l.a] == l.b || layout.parent[l.b] == l.a ? .tree : .cross
    }
    private enum LinkStyle {
        case way, own, tree, cross
        func path(_ a: CGPoint, _ b: CGPoint) -> some View {
            Line(a: a, b: b).stroke(self == .way || self == .own ? Color.accentColor : .secondary, lineWidth: self == .way ? 4 : self == .own ? 2 : 1.2)
                .opacity(self == .way ? 1 : self == .own ? 0.7 : self == .tree ? 0.5 : 0.18)
        }
    }

    private func card(_ p: Peer) -> some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            HStack(spacing: 10) {
                if !type.isAccessibilitySize {
                    Avatar(name: p.name, id: p.id.hex, size: 36).accessibilityHidden(true)
                }
                VStack(alignment: .leading) {
                    Text(p.name).font(.headline)
                    Text(distance(p)).font(.subheadline).foregroundStyle(.secondary)
                }
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Open chat") { openChat(p) }.buttonStyle(.prominent).layoutPriority(1)
        }
        .padding(12).background(Color(.tertiarySystemGroupedBackground), in: .rect(cornerRadius: 14)).padding(.horizontal, 12)
    }

    private func update() {
        guard let mesh = model.mesh, width > 0 else { return }
        let w = Web(mesh, visible: Set(people.map(\.id))), l = WebLayout(w, radius: width / 2 - (names ? 20 : 8), names: names, before: layout)
        if w == web && l == layout { return }
        withAnimation(web == nil || still ? nil : .smooth(duration: 0.9)) { web = w; layout = l }
        if let s = selected, w.hops[s] == nil { selected = nil }
    }
}

private struct Line: Shape {
    var a, b: CGPoint
    var animatableData: AnimatablePair<CGPoint.AnimatableData, CGPoint.AnimatableData> {
        get { .init(a.animatableData, b.animatableData) }
        set { a.animatableData = newValue.first; b.animatableData = newValue.second }
    }
    func path(in _: CGRect) -> Path { Path { $0.move(to: a); $0.addLine(to: b) } }
}
