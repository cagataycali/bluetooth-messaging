import BluetoothMessaging
import os
import SwiftUI
import UserNotifications

@main
struct MeshApp: App {
    @State private var model = AppModel.shared
    @AppStorage(MeshAppearance.key) private var appearance = MeshAppearance.system
    @Environment(\.scenePhase) private var phase
    private var readyForNotifications: Bool {
        #if targetEnvironment(simulator)
        if UserDefaults.standard.string(forKey: "gallery") != nil { return false }
        #endif
        return phase == .active && !model.name.isEmpty && model.bluetooth == .on
    }
    init() {
        Alive.register()
        PhoneLink.shared.start(AppModel.shared)
        let i = Bundle.main.infoDictionary ?? [:]
        Logger(subsystem: "bluetooth-messaging", category: "links") // to see which build a phone runs
            .notice("Mesh \(i["CFBundleShortVersionString"] as? String ?? "?", privacy: .public), build \(i["CFBundleVersion"] as? String ?? "?", privacy: .public) started")
    }
    var body: some Scene {
        WindowGroup {
            Group {
                if let e = model.startupError {
                    ContentUnavailableView("Mesh can't start", systemImage: "lock.trianglebadge.exclamationmark", description: Text(e))
                } else if model.name.isEmpty { SetupView() } else { ChatListView() }
            }
            .environment(model)
            .background(AppearanceWindow(appearance: appearance))
            // Finish the Bluetooth decision before asking for optional alerts.
            .task(id: readyForNotifications) {
                guard readyForNotifications else { return }
                let center = UNUserNotificationCenter.current()
                guard await center.notificationSettings().authorizationStatus == .notDetermined,
                      !Task.isCancelled else { return }
                _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            }
            .onOpenURL { model.open(link: $0) }
            .alert("Not sent", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
                Button("OK") {}
            } message: { Text(model.alert ?? "") }
        }
        .onChange(of: phase) { _, p in
            record("app \(p)") // active, inactive or background
            model.active = p == .active
            model.live.visible = p != .background
            if p == .active {
                model.open()
                Alive.cancel()
                model.visibleChat.map(model.markRead)
                model.showLive()
            } else {
                model.saveNow()
                if model.mesh != nil && !model.name.isEmpty { Alive.plan() }
                if p == .background { Alive.askToBeWoken() }
            }
        }
    }
}

/// The main button as the system draws it, but with text that can be read on the light accent colour of dark mode.
struct Prominent: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        Button(role: c.role, action: c.trigger) { c.label.foregroundStyle(enabled ? AnyShapeStyle(Color(.systemBackground)) : AnyShapeStyle(.secondary)) }.buttonStyle(.borderedProminent)
    }
}
extension PrimitiveButtonStyle where Self == Prominent { static var prominent: Prominent { .init() } }

extension Color {
    static let meshDetail = Color(light: Color(red: 0.32, green: 0.38, blue: 0.39), dark: Color(red: 0.69, green: 0.74, blue: 0.75))
}

struct Avatar: View {
    let name: String, id: String
    var size: CGFloat = 48
    private var hue: Double { Double(Int(id.prefix(4), radix: 16) ?? 0) / 65536 }
    var body: some View {
        ZStack {
            if id == Conversation.publicID {
                Circle().fill(Color.accentColor)
                Image(systemName: "person.3.fill").font(.system(size: size * 0.32)).foregroundStyle(Color(.systemBackground))
            } else {
                Circle().fill(Color(hue: hue, saturation: 0.5, brightness: 0.49))
                Text(name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased())
                    .font(.system(size: size * 0.38, weight: .semibold)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

func reach(_ p: Peer?) -> String {
    p.map { reach($0.hops) } ?? "Out of range"
}
func reach(_ hops: Int) -> String { hops == 0 ? "Nearby" : hops == 1 ? "Via 1 device" : "Via \(hops) devices" }

struct ChatListView: View {
    private enum Panel: String, Identifiable {
        case profile, compass, network, guide, invite
        var id: Self { self }
    }
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.verticalSizeClass) private var height
    @State private var panel: Panel?
    // A portrait iPad can otherwise open just the map with the inbox hidden.
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var compactColumn = NavigationSplitViewColumn.sidebar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var focusedProgram: PeerID?
    @State private var searching = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var profileButton: some View {
        Button("You and the mesh", systemImage: "person.crop.circle") { panel = .profile }
    }

    private func matches(_ name: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || name.localizedCaseInsensitiveContains(term)
    }
    private func listed(_ chat: Conversation) -> Bool {
        chat.isPublic || chat.verified || !chat.messages.isEmpty || model.drafts[chat.id] != nil
    }
    private var chats: [Conversation] {
        model.conversations.filter { listed($0) && matches($0.name) }
            .sorted { ($0.messages.last?.date ?? .distantPast) > ($1.messages.last?.date ?? .distantPast) }
    }
    private var newPeers: [Peer] {
        let known = Set(model.conversations.filter(listed).map(\.id))
        return model.peers.values.filter { model.programs.available[$0.id] == nil && !known.contains($0.id.hex) && matches($0.name) }
            .sorted { ($0.hops, $0.name, $0.id.hex) < ($1.hops, $1.name, $1.id.hex) }
    }
    var body: some View {
        @Bindable var model = model
        let visible = chats
        let programs = model.programs.available.values.filter { matches($0.name) || matches($0.detail) }
            .sorted { ($0.name, $0.id.hex) < ($1.name, $1.id.hex) }
        NavigationSplitView(columnVisibility: $columns, preferredCompactColumn: $compactColumn) {
            ScrollViewReader { proxy in
                List(selection: $model.selection) {
                    emergency
                    if let w = warning { warningRow(w) }
                    if !searching && !bluetoothUnavailable {
                        VStack(spacing: 0) {
                            reachSummary
                            if visible.count >= 3 || type.isAccessibilitySize, let first = programs.first {
                                programJump(count: programs.count) {
                                    withAnimation(reduceMotion ? nil : .default) {
                                        proxy.scrollTo(first.id, anchor: .top)
                                    } completion: {
                                        focusedProgram = first.id
                                    }
                                }
                            }
                        }
                        .background(Color.accentColor.opacity(0.10), in: .rect(cornerRadius: 24))
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 12, trailing: 16))
                        .listRowSeparator(.hidden)
                    }
                    conversations(visible, programs: programs)
                    if !searching && model.peers.isEmpty { invite }
                }
                .listStyle(.plain).scrollDismissesKeyboard(.interactively)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if searching { searchBar.padding(.horizontal, 16).padding(.vertical, 8).background(.bar) }
            }
            .navigationTitle(searching || height == .compact ? "" : "Chats")
            .navigationBarTitleDisplayMode(searching ? .inline : .large)
            .navigationSplitViewColumnWidth(min: 325, ideal: 360, max: 440)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Emergency") { model.route = .home }
                        .tint(Color(light: .help, dark: Color(red: 1, green: 0.55, blue: 0.51)))
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    // A split sidebar can have room for just one button before the overflow menu.
                    if width == .regular && !searching { profileButton }
                    Button(searching ? "Close search" : "Search", systemImage: searching ? "xmark" : "magnifyingglass") {
                        searching.toggle()
                        if !searching { query = "" }
                    }
                    Button("Find people", systemImage: "safari") { panel = .compass }
                    if width != .regular || searching { profileButton }
                }
            }
        } detail: {
            NavigationStack {
                switch model.selection {
                case .chat(let id): ChatView(id: id)
                case .program(let peer): ProgramView(peer: peer)
                case nil: network
                }
            }
            // Reset the detail stack, including the recorder and media pickers,
            // on a change of recipient. Resizing leaves the selection intact.
            .id(model.selection)
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: model.selection, initial: true) { _, selection in
            compactColumn = selection == nil ? .sidebar : .detail
        }
        .sheet(item: $panel) { sheet in
            switch sheet {
            case .profile: StatusView()
            case .compass: FindView()
            case .network: FindView(network: true)
            case .invite, .guide:
                NavigationStack {
                    Group { if sheet == .invite { InviteView() } else { WelcomeView(done: nil) } }
                        .toolbar { Button("Done") { panel = nil } }
                }
            }
        }
        .sheet(item: $model.route) { r in if case .call(let p) = r { CallView(person: p) } else { EmergencyView() } }
    }

    /// Show the live topology in the extra space without opening a private
    /// conversation, requesting location or marking any message as read.
    private var network: some View {
        List {
            NetworkView(people: model.peers.values.sorted { ($0.name, $0.id.hex) < ($1.name, $1.id.hex) }) {
                model.open($0)
            }
        }
        .listSectionSpacing(14)
        .contentMargins(.top, 8, for: .scrollContent)
        .navigationTitle("Bluetooth mesh")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(type.isAccessibilitySize ? "Search" : "Search chats and people", text: $query)
                .focused($searchFocused).accessibilityLabel("Search chats and people")
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 14).frame(minHeight: 48).background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 14))
        .onAppear { searchFocused = true }
    }

    @ViewBuilder private func conversations(_ visible: [Conversation], programs: [ProgramInfo]) -> some View {
        let others = newPeers
        ForEach(visible) { c in
            NavigationLink(value: InboxSelection.chat(c.id)) { row(c) }.accessibilityIdentifier("chat-row").deleteDisabled(c.isPublic)
        }
        .onDelete { $0.map { visible[$0] }.filter { !$0.isPublic }.forEach { model.delete($0.id) } }
        if !programs.isEmpty {
            Section {
                ForEach(programs) { info in
                    ProgramRow(info: info).accessibilityFocused($focusedProgram, equals: info.id)
                }
            } header: {
                Text("Programs").font(.headline).foregroundStyle(Color.meshDetail).textCase(nil)
            }
        }
        if !others.isEmpty {
            Section {
                ForEach(others) { p in
                    Button { model.open(p) } label: {
                        HStack(spacing: 14) {
                            Avatar(name: p.name, id: p.id.hex, size: 46)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(p.name).font(.body.weight(.medium)).foregroundStyle(.primary)
                                Text(reach(p)).font(.subheadline).foregroundStyle(Color.meshDetail)
                            }
                            Spacer()
                            Image(systemName: "bubble.left").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                        }
                        .padding(.vertical, 3).contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("chat-row").accessibilityHint("Start a private chat")
                }
            } header: {
                Text("Start a chat").font(.headline).foregroundStyle(Color.meshDetail).textCase(nil)
            }
        } else if visible.isEmpty && programs.isEmpty && searching {
            ContentUnavailableView.search(text: query).listRowSeparator(.hidden)
        }
    }

    private var invite: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Start a private chat").font(.headline)
            Text("Open Mesh on a friend’s phone nearby. When their name appears here, tap it to say hello.")
                .font(.subheadline).foregroundStyle(Color.meshDetail)
            Button { panel = .invite } label: { Label("Invite a friend", systemImage: "qrcode") }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
            Button("Try the Bluetooth demo") { panel = .guide }.buttonStyle(.borderless).frame(minHeight: 44)
        }
        .padding(.vertical, 14).listRowSeparator(.hidden)
    }

    // Long histories can push all program announcements below the first screen.
    // Jump to the list without opening a program or granting it permission.
    private func programJump(count: Int, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Divider().padding(.horizontal, 16)
            Button(action: action) {
                HStack(spacing: 10) {
                    ProgramMark(size: 24)
                    Text(count == 1 ? "1 program" : "\(count) programs")
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.down")
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
                .padding(.horizontal, 16).frame(minHeight: 48).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityIdentifier("show-programs")
            .accessibilityHint("Jump to programs in the list")
        }
    }

    private var reachSummary: some View {
        let total = model.peers.count
        let direct = model.peers.values.filter { $0.hops == 0 }.count
        let detail = total == 0 ? "Keep Mesh open on both phones."
            : direct == total ? (direct == 1 ? "Direct connection" : "All nearby")
            : "\(direct) nearby · \(total - direct) through others"
        return Button { panel = .network } label: {
            HStack(spacing: 14) {
                if !type.isAccessibilitySize {
                    ReachGlyph(nearby: direct, beyond: total - direct).frame(width: 60, height: 60)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Bluetooth mesh").font(.caption.weight(.semibold)).foregroundStyle(.tint)
                    Text(total > 0 ? "\(total) reachable" : model.bluetooth == .starting ? "Starting Bluetooth" : "Looking for people")
                        .font(.title3.bold())
                    ViewThatFits(in: .horizontal) {
                        Text(detail).fixedSize()
                        if total > direct {
                            Text("\(direct) direct · \(total - direct) relayed")
                        } else { Text(detail) }
                    }.font(.subheadline).foregroundStyle(Color.meshDetail)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.subheadline.bold()).foregroundStyle(.tint)
            }
            .padding(16).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityHint("See the Bluetooth network")
    }

    @ViewBuilder private var emergency: some View {
        if let m = model.emergency.mine {
            Button { model.route = .home } label: {
                HStack(spacing: 12) {
                    Image(systemName: "sos").font(.title.bold())
                    VStack(alignment: .leading) {
                        if m.practice { Text("PRACTICE").font(.caption.bold()) }
                        Text("Your call for help is running").font(.headline)
                    }
                    Spacer()
                }
                .foregroundStyle(.white).frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain).listRowBackground(m.practice ? Color.practice : .help)
        }
        ForEach(model.emergency.calls) { c in
            Button { model.route = .call(c.person) } label: { CallRow(call: c) }.buttonStyle(.plain)
                .listRowBackground(c.over ? nil : c.practice ? Color.practice : Color.help)
        }
    }

    private var bluetoothUnavailable: Bool {
        [.off, .unauthorized, .unsupported].contains(model.bluetooth)
    }
    private func warningRow(_ w: (String, String)) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text(w.0).font(.headline)
                Text(w.1).font(.subheadline).foregroundStyle(Color.meshDetail)
                if model.bluetooth == .unauthorized {
                    Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
                        .buttonStyle(.bordered).controlSize(.large)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(16).background(Color.orange.opacity(0.10), in: .rect(cornerRadius: 20)).listRowSeparator(.hidden)
    }
    private var warning: (String, String)? {
        switch model.bluetooth {
        case .off: return ("Bluetooth is off", "Turn it on in Control Center to find people.")
        case .unauthorized: return ("Bluetooth isn't allowed", "Mesh needs it to find people. Allow it in Settings.")
        case .unsupported: return ("No Bluetooth", "This device doesn't support Bluetooth LE.")
        default: break
        }
        guard let o = model.otherVersion, o.seen > Date().addingTimeInterval(-600) else { return nil }
        return o.newer ? ("Mesh needs an update", "Somebody nearby has a newer version. You cannot reach each other until you update.")
                       : ("Somebody nearby has an old version", "You cannot reach each other until they update Mesh.")
    }
    private func row(_ c: Conversation) -> some View {
        HStack(spacing: 14) {
            Avatar(name: c.name, id: c.id)
                .overlay(alignment: .bottomTrailing) {
                    if let p = c.peer, model.peers[p] != nil {
                        Circle().fill(.green).frame(width: 14, height: 14)
                            .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2)).accessibilityLabel("In range")
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        title(c).fixedSize()
                        if c.isPublic { publicLabel.fixedSize() }
                        Spacer(minLength: 0)
                        time(c).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        title(c).lineLimit(3)
                        HStack { if c.isPublic { publicLabel }; time(c) }
                    }
                }
                HStack {
                    if let draft = model.drafts[c.id] {
                        (Text("Draft  ").foregroundColor(.accentColor).bold() + Text(draft))
                            .font(.subheadline).foregroundStyle(Color.meshDetail).lineLimit(2)
                    } else {
                        if let last = c.messages.last, last.mine, [.waiting, .failed].contains(last.state) {
                            Image(systemName: last.state == .waiting ? "clock" : "exclamationmark.circle")
                                .foregroundStyle(last.state == .waiting ? Color.meshDetail : .red)
                                .accessibilityLabel(last.state == .waiting ? "Waiting" : "Not delivered")
                        }
                        let empty = c.isPublic ? "Say hello to everyone on the mesh" : reach(c.peer.flatMap { model.peers[$0] })
                        Text(c.messages.last.map { ($0.mine ? "You: " : $0.authorName.isEmpty ? "" : $0.authorName + ": ") + $0.summary } ?? empty)
                            .font(.subheadline).foregroundStyle(c.unread > 0 ? Color.primary : .meshDetail).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    if c.unread > 0 {
                        Text("\(c.unread)").font(.caption.bold()).foregroundStyle(Color(.systemBackground))
                            .padding(.horizontal, 7).padding(.vertical, 3).background(.tint, in: .capsule)
                            .accessibilityLabel("\(c.unread) unread")
                    }
                }
            }
        }
        .padding(.vertical, 5)
    }
    private func title(_ c: Conversation) -> some View {
        HStack(spacing: 4) {
            Text(c.name).font(.headline)
            if c.verified { Image(systemName: "checkmark.seal.fill").font(.footnote).foregroundStyle(.tint).accessibilityLabel("Verified") }
        }
    }
    private var publicLabel: some View {
        Text("Public").font(.caption.bold()).foregroundStyle(.tint)
            .padding(.horizontal, 7).padding(.vertical, 2).background(Color.accentColor.opacity(0.12), in: .capsule)
    }
    @ViewBuilder private func time(_ c: Conversation) -> some View {
        if let d = c.messages.last?.date {
            Text(d, format: Calendar.current.isDateInToday(d) ? .dateTime.hour().minute() : .dateTime.day().month())
                .font(.footnote.weight(c.unread > 0 ? .semibold : .regular))
                .foregroundStyle(c.unread > 0 ? Color.accentColor : .meshDetail)
        }
    }
}

/// A compact indication of reach. Each ring fills as more peers appear.
/// The full network view shows the individual links.
private struct ReachGlyph: View {
    let nearby: Int, beyond: Int
    var body: some View {
        Canvas { c, s in
            let center = CGPoint(x: s.width / 2, y: s.height / 2)
            func circle(_ point: CGPoint, _ r: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2))
            }
            for (radius, count) in [(16.0, min(nearby, 6)), (27.0, min(beyond, 10))] {
                c.stroke(circle(center, radius), with: .color(.accentColor.opacity(0.25)), lineWidth: 1)
                for i in 0..<count {
                    let a = 2 * Double.pi * Double(i) / Double(count) - Double.pi / 2 + (radius == 16 ? 0 : 0.4)
                    let p = CGPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius)
                    if radius == 16 {
                        var path = Path()
                        path.addLines([center, p])
                        c.stroke(path, with: .color(.accentColor.opacity(0.65)), lineWidth: 1.5)
                    }
                    c.fill(circle(p, radius == 16 ? 4 : 3), with: .color(.accentColor))
                }
            }
            c.fill(circle(center, 7), with: .color(.accentColor))
            c.fill(circle(center, 2.5), with: .color(.init(uiColor: .systemBackground)))
        }
        .accessibilityHidden(true)
    }
}
