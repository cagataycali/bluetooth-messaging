import BluetoothMessaging
import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    let id: String
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var type
    private var draft: String {
        get { model.drafts[id] ?? "" }
        nonmutating set { model.drafts[id] = newValue.isEmpty ? nil : newValue }
    }
    @State private var picked: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showVerify = false
    @State private var blocking = false
    @State private var showFind = false
    @State private var showNetwork = false
    @State private var showTalk = false
    @State private var showPlaces = false
    @State private var atEnd = true
    @State private var following = true
    @State private var browsing = false
    @State private var hidden: Int?   // how many of the oldest messages are not shown yet
    @State private var preparing = 0
    @State private var preview: URL?
    @State private var recorder = Recorder()
    @State private var requestingMic = false

    private var chat: Conversation { model.conversation(id) ?? Conversation(id: id, name: "") }
    private var peer: Peer? { chat.peer.flatMap { model.peers[$0] } }

    var body: some View {
        screen
            .sheet(isPresented: $showVerify) { VerifyView(id: id) }
            .confirmsBlocking(PeerID(id), chat.name, $blocking, model)
            .sheet(isPresented: $showFind) { FindView(selected: chat.peer) }
            .sheet(isPresented: $showNetwork) { FindView(selected: chat.peer, network: true) }
            .sheet(isPresented: $showTalk) { TalkView(id: id) }
            .sheet(isPresented: $showPlaces) { PlaceChooser(isPublic: chat.isPublic) { model.send(text: $0.uri, to: id) } }
            .photosPicker(isPresented: $showPhotos, selection: $picked, maxSelectionCount: 10, matching: .any(of: [.images, .videos]))
            .onChange(of: picked) { _, items in attach(items) }
            .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { (r: Result<[URL], Error>) in
                for u in (try? r.get()) ?? [] { attach(file: u) }
            }
            .quickLookPreview($preview)
            .onAppear { model.markRead(id); talkIfAsked() }
            .onChange(of: model.talkRoute) { talkIfAsked() }
            .onChange(of: chat.messages.count) { if model.active { model.markRead(id) } }
            .task(id: requestingMic) {
                guard requestingMic else { return }
                let started = await recorder.start()
                guard !Task.isCancelled else { return }
                requestingMic = false
                if !started { model.alert = "Couldn’t record. Check microphone access for Mesh in Settings." }
            }
            .onDisappear {
                // The sidebar lets us switch chats without pressing Back.
                requestingMic = false
                if recorder.started != nil { _ = recorder.finish(keep: false) }
            }
    }

    /// Siri or the Lock Screen asked for the walkie-talkie of this chat.
    private func talkIfAsked() {
        guard model.talkRoute == id else { return }
        model.talkRoute = nil
        showTalk = true
    }
    private var screen: some View {
        transcript
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if let peer = chat.peer, let info = model.programs.available[peer] {
                        ProgramShortcut(info: info, chatName: chat.name).disabled(recorder.started != nil)
                    }
                    composer
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    if let peer, peer.hops > 0 {
                        Button { showNetwork = true } label: {
                            header.foregroundStyle(.primary).frame(minWidth: 76).contentShape(.rect)
                        }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("chat-route")
                            .accessibilityHint("Show the route on the network map")
                            .disabled(recorder.started != nil)
                    } else { header }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Walkie-talkie", systemImage: "person.wave.2") { showTalk = true }.disabled(recorder.started != nil)
                    if !chat.isPublic {
                        Menu("More", systemImage: "ellipsis.circle") {
                            Button("Find", systemImage: "safari") { showFind = true }
                            Button("Verify", systemImage: chat.verified ? "checkmark.shield.fill" : "shield") { showVerify = true }
                            if let p = PeerID(id) { SafetyButtons(person: p, name: chat.name, blocking: $blocking) }
                        }
                    }
                }
            }
    }
    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(chat.name).font(.headline).lineLimit(1)
                if chat.verified { Image(systemName: "checkmark.seal.fill").font(.caption).foregroundStyle(.tint) }
            }
            HStack(spacing: 3) {
                Text(chat.isPublic ? "Public · \(model.peers.count) in range" : reach(peer))
                    .font(.caption).foregroundStyle(Color.meshDetail).lineLimit(1)
                if let peer, peer.hops > 0 {
                    Image(systemName: "chevron.right").font(.caption2.bold())
                        .foregroundStyle(.tint).accessibilityHidden(true)
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityElement(children: .combine)
    }

    private var transcript: some View {
        GeometryReader { size in
            ScrollViewReader { proxy in
                thread(height: size.size.height)
                    .onChange(of: chat.messages.last?.id, initial: true) {
                        if chat.messages.last?.mine == true { following = true }
                        if following { Task { proxy.scrollTo("end", anchor: .bottom) } }
                    }
                    .task(id: size.size) {
                        // Folding and window resizes can reflow the bubbles after the
                        // scroll view has already positioned its bottom anchor.
                        guard following else { return }
                        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                        if following && !browsing { proxy.scrollTo("end", anchor: .bottom) }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !following && !atEnd {
                            Button {
                                following = true
                                proxy.scrollTo("end", anchor: .bottom)
                            } label: {
                                Image(systemName: "arrow.down").fontWeight(.bold)
                                    .frame(width: 44, height: 44).background(.regularMaterial, in: .circle)
                            }
                            .accessibilityLabel("Latest message").padding(8)
                        }
                    }
            }
        }
    }

    @ViewBuilder private func thread(height: CGFloat) -> some View {
        if #available(iOS 18, *) {
            messages(height: height)
                .onScrollPhaseChange { _, phase in
                    // A layout change can hide the end of the thread too. Only
                    // pause following when the reader actually scrolls away.
                    switch phase {
                    case .interacting, .decelerating: browsing = true
                    case .idle:
                        if browsing { following = atEnd }
                        browsing = false
                    default: break
                    }
                }
                .onChange(of: atEnd) { if browsing || atEnd { following = atEnd } }
        } else {
            messages(height: height).onChange(of: atEnd) { following = atEnd }
        }
    }
    private func messages(height: CGFloat) -> some View {
        let first = min(hidden ?? max(0, chat.messages.count - 50), chat.messages.count)
        return ScrollView {
            // Not a lazy stack: together with the anchor at the bottom and rows that change when they appear, its layout
            // went round in circles for ever.
            VStack(spacing: 4) {
                if first == 0 {
                    intro
                } else {
                    Button("Earlier messages") { hidden = max(0, first - 50) }.buttonStyle(.bordered).padding(.vertical, 12)
                }
                ForEach(chat.messages.dropFirst(first)) { m in row(m) }
                if let t = model.live.talkers[id] { talking(t) }
                TypingBubble(id: id)
                Color.clear.frame(height: 1).id("end").onVisible { atEnd = $0 }
            }
            .padding(.horizontal, 12).padding(.bottom, 8)
            .frame(minHeight: height, alignment: chat.messages.isEmpty ? .center : .top)
        }
        .onAppear { if hidden == nil { hidden = first } } // from now on new messages must not push others out at the top
    }
    @ViewBuilder private func row(_ m: ChatMessage) -> some View {
        let all = chat.messages
        let i = all.firstIndex { $0.id == m.id } ?? 0
        let before: ChatMessage? = i > 0 ? all[i - 1] : nil
        let gap = before.map { m.date.timeIntervalSince($0.date) } ?? .infinity
        if gap > 1800 {
            Text(m.date, format: .dateTime.weekday().hour().minute()).font(.caption).foregroundStyle(Color.meshDetail)
                .padding(.top, 12).padding(.bottom, 4)
        }
        if m.live == true {
            Label("\(m.authorName.isEmpty ? chat.name : m.authorName) talked on the walkie-talkie", systemImage: "person.wave.2")
                .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 6)
        } else if let s = m.safe { SafeRow(name: chat.name, notice: s) } else { Bubble(message: m, conversation: id, showAuthor: chat.isPublic && !m.mine && before?.author != m.author, preview: $preview) }
    }

    private func talking(_ t: Live.Talker) -> some View {
        HStack {
            Label("\(t.name) is talking", systemImage: "waveform").symbolEffect(.variableColor.iterative)
            Spacer()
            Button("Listen") { showTalk = true }.buttonStyle(.bordered)
        }
        .font(.subheadline.weight(.semibold)).padding(.leading, 12).padding(.vertical, 8)
    }

    private var intro: some View {
        let empty = chat.messages.isEmpty
        return VStack(spacing: 12) {
            if let peer, peer.hops > 0 {
                Button { showNetwork = true } label: {
                    RelayTrail(peer: peer)
                }
                .buttonStyle(.plain).disabled(recorder.started != nil)
            } else if empty {
                Avatar(name: chat.name, id: chat.id, size: 68)
                Text(chat.name).font(.title2.bold())
            }
            Label(chat.isPublic ? "Public chat" : "End-to-end encrypted", systemImage: chat.isPublic ? "person.3.fill" : "lock.fill")
                .font(.footnote.weight(.semibold)).foregroundStyle(.tint)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Color.accentColor.opacity(0.09), in: .rect(cornerRadius: 16))
            if empty || chat.isPublic {
                Text(chat.isPublic ? "Everyone connected to this mesh can read and share what you send."
                                   : "Phones in between can see who’s chatting. They can’t read your messages.")
                    .font(.subheadline).foregroundStyle(Color.meshDetail)
            }
            if empty && (chat.isPublic ? model.peers.isEmpty : peer == nil) {
                Text(chat.isPublic ? "Your message will wait here until someone connects." : "Your message will wait here until you can reach \(chat.name).")
                    .font(.subheadline).foregroundStyle(Color.meshDetail)
            }
            if empty && !chat.isPublic && !chat.verified {
                Button("Verify device") { showVerify = true }.controlSize(.large).buttonStyle(.bordered)
            }
        }
        .multilineTextAlignment(.center).frame(maxWidth: 360)
        .padding(.horizontal, 18).padding(.vertical, empty ? 28 : 12)
    }

    private var composer: some View {
        let clean = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = chat.isPublic ? clean.utf8.count : 0
        let limit = Conversation.publicByteLimit
        return VStack(alignment: .trailing, spacing: 4) {
            if bytes >= limit * 4 / 5 {
                Text(bytes > limit ? "Shorten message · \(bytes)/\(limit) bytes" : "\(bytes)/\(limit) bytes")
                    .font(.footnote.monospacedDigit()).foregroundStyle(bytes > limit ? Color.red : .meshDetail)
                    .padding(.horizontal, 12)
            }
            controls(empty: clean.isEmpty, tooLong: bytes > limit)
        }
        .padding(.horizontal, 8).padding(.vertical, 8)
        .background(.bar)
    }

    private func controls(empty: Bool, tooLong: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            if let s = recorder.started {
                Button("Discard", systemImage: "trash") { _ = recorder.finish(keep: false) }.labelStyle(.iconOnly).frame(width: 44, height: 44)
                Label { Text(s, style: .timer).monospacedDigit() } icon: { Image(systemName: "waveform").foregroundStyle(.red) }.frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                round("arrow.up", "Send voice message") {
                    if let u = recorder.finish(keep: true) { model.send(file: u, kind: .audio, mime: "audio/mp4", name: "voice.m4a", to: id) }
                }
            } else {
                Menu {
                    if !chat.isPublic {
                        Button("Photos and videos", systemImage: "photo") { showPhotos = true }
                        Button("File", systemImage: "doc") { showFiles = true }
                    }
                    Button("Location", systemImage: "mappin.and.ellipse") { showPlaces = true }
                } label: {
                    Group { if preparing > 0 { ProgressView() } else { Image(systemName: "plus") } }
                        .font(.title3).frame(width: 44, height: 44).contentShape(.rect)
                }
                .accessibilityLabel(preparing > 0 ? "Preparing attachment" : "Attach")
                let prompt = chat.isPublic ? "Message everyone" : "Message"
                let hint = chat.isPublic && type.isAccessibilitySize ? "To all" : prompt
                TextField(hint, text: Binding(get: { draft }, set: { draft = $0 }), axis: .vertical)
                    .accessibilityLabel(prompt)
                    .lineLimit(1...(type.isAccessibilitySize ? 3 : 6))
                    .padding(.horizontal, 14).padding(.vertical, 10).frame(minHeight: 44)
                    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 22))
                if empty && !chat.isPublic {
                    Button("Record voice message", systemImage: "mic") { requestingMic = true }
                        .disabled(requestingMic).labelStyle(.iconOnly).font(.title3).frame(width: 44, height: 44).contentShape(.rect)
                } else {
                    round("arrow.up", "Send") { if model.send(text: draft, to: id) { draft = "" } }
                        .disabled(empty || tooLong)
                }
            }
        }
    }
    private func round(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).fontWeight(.bold).frame(width: 28, height: 28) }
            .buttonStyle(.prominent).buttonBorderShape(.circle).accessibilityLabel(label)
    }

    private func attach(_ items: [PhotosPickerItem]) {
        if items.isEmpty { return }
        picked = []
        for i in items { Task { await attach(i) } }
    }
    private func attach(_ item: PhotosPickerItem) async {
        preparing += 1
        defer { preparing -= 1 }
        if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
            guard let v = try? await item.loadTransferable(type: PickedVideo.self) else { model.alert = "That video couldn't be opened."; return }
            defer { try? FileManager.default.removeItem(at: v.url) }
            guard let u = await Media.video(v.url) else { model.alert = "That video couldn't be converted."; return }
            model.send(file: u, kind: .video, mime: "video/mp4", name: "video.mp4", to: id)
        } else {
            guard let d = try? await item.loadTransferable(type: Data.self), let u = await Task.detached(operation: { Media.image(d) }).value else {
                model.alert = "That photo couldn't be opened."
                return
            }
            model.send(file: u, kind: .image, mime: "image/jpeg", name: "photo.jpg", to: id)
        }
    }
    private func attach(file u: URL) {
        let scoped = u.startAccessingSecurityScopedResource()
        defer { if scoped { u.stopAccessingSecurityScopedResource() } }
        let copy = Files.new(u.pathExtension.isEmpty ? "bin" : u.pathExtension)
        do { try FileManager.default.copyItem(at: u, to: copy) } catch { model.alert = error.localizedDescription; return }
        model.send(file: copy, kind: .file, mime: UTType(filenameExtension: u.pathExtension)?.preferredMIMEType ?? "application/octet-stream",
                   name: u.lastPathComponent, to: id)
    }
}

/// A peer's announcement tells us the number of relays. The map can show
/// a known path, but a given message may have travelled a different way.
private struct RelayTrail: View {
    let peer: Peer
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var type

    private var via: String { peer.hops == 1 ? "1 relay" : "\(peer.hops) relays" }
    var body: some View {
        VStack(spacing: 8) {
            if !type.isAccessibilitySize {
                HStack(spacing: 4) {
                    Avatar(name: model.name, id: model.id?.hex ?? "", size: 38)
                    link
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.title3.weight(.medium)).foregroundStyle(.tint)
                        .frame(width: 42, height: 42).background(.tint.opacity(0.11), in: .circle)
                    link
                    Avatar(name: peer.name, id: peer.id.hex, size: 38)
                }
                .frame(maxWidth: 226)
            }
            HStack(spacing: 5) {
                Text("Bluetooth · \(via)").font(.subheadline.weight(.medium))
                Image(systemName: "chevron.right").font(.caption2.bold())
            }.foregroundStyle(.tint)
        }
        .frame(minHeight: 44).contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(peer.name) over Bluetooth, \(via)")
        .accessibilityHint("Show the route on the network map")
    }

    private var link: some View {
        HStack(spacing: 0) {
            ForEach(0..<5) { _ in
                Circle().fill(Color.accentColor.opacity(0.65))
                    .frame(width: 3, height: 3).frame(maxWidth: .infinity)
            }
        }
    }
}

/// "Ada is safe", across the whole chat.
struct SafeRow: View {
    let name: String, notice: SafeNotice
    @State private var open = false
    private var place: Place? { notice.place.map { Place(latitude: $0.latitude, longitude: $0.longitude, accuracy: $0.accuracy, label: name) } }
    var body: some View {
        VStack(spacing: 4) {
            Label((notice.practice ? "Practice: " : "") + "\(name) is safe" + (notice.time.map { ", " + $0.formatted(date: Calendar.current.isDateInToday($0) ? .omitted : .abbreviated, time: .shortened) } ?? ""),
                  systemImage: "checkmark.circle.fill").font(.headline)
            if !notice.text.isEmpty { Text(notice.text).font(.subheadline) }
            if place != nil { Button("Show the place") { open = true }.font(.subheadline.bold()).underline() }
        }
        .foregroundStyle(.white).padding(12).frame(maxWidth: .infinity).background(notice.practice ? Color.practice : .safe, in: .rect(cornerRadius: 18)).padding(.vertical, 6)
        .fullScreenCover(isPresented: $open) { if let place { PlaceView(place: place) } }
    }
}

struct Bubble: View {
    @State private var blocking = false
    let message: ChatMessage, conversation: String, showAuthor: Bool
    @Binding var preview: URL?
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack {
            if message.mine { Spacer(minLength: 56) }
            VStack(alignment: message.mine ? .trailing : .leading, spacing: 2) {
                if showAuthor { Text(message.authorName).font(.caption.bold()).foregroundStyle(.secondary).padding(.leading, 12).padding(.top, 6) }
                content
                    .contextMenu {
                        if message.kind == .text && message.filtered != true { Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text } }
                        else if let u = message.url, message.state != .receiving { ShareLink(item: u) }
                        if message.state == .failed && message.mine { Button("Try again", systemImage: "arrow.clockwise") { model.retry(message, in: conversation) } }
                        if [.sending, .receiving, .waiting].contains(message.state) { Button("Stop", systemImage: "xmark", role: .destructive) { model.cancel(message, in: conversation) } }
                        if !message.mine, let p = message.author { SafetyButtons(person: p, name: author, text: message.kind == .text && message.filtered != true ? message.text : nil, blocking: $blocking) }
                    }
                status
            }
            .confirmsBlocking(message.author, author, $blocking, model)
            .accessibilityElement(children: .contain).accessibilityLabel(author) // the side of the screen says it only to the eye
            if !message.mine { Spacer(minLength: 56) }
        }
    }
    private var author: String { message.mine ? "You" : message.authorName.isEmpty ? model.conversation(conversation)?.name ?? "" : message.authorName }
    @ViewBuilder private var content: some View {
        switch message.kind {
        case .text:
            if message.filtered == true {
                Label(message.summary, systemImage: "eye.slash")
                    .font(.subheadline).foregroundStyle(Color.meshDetail)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
                    .accessibilityHint("Touch and hold to report or block the sender.")
            } else if let p = message.place { PlaceBubble(place: p) }
            else { Text(message.text).textSelection(.enabled).modifier(Fill(mine: message.mine)) }
        case .image, .video:
            MediaThumb(message: message).onTapGesture { if message.state != .receiving { preview = message.url } }
        case .audio:
            Button { message.url.map(Player.shared.toggle) } label: {
                Label("Voice message", systemImage: Player.shared.playing == message.url && message.url != nil ? "stop.fill" : "play.fill")
            }.modifier(Fill(mine: message.mine)).disabled(message.url == nil)
        default:
            Button { preview = message.url } label: {
                HStack { Image(systemName: "doc.fill"); VStack(alignment: .leading) { Text(message.fileName).lineLimit(2); Text(Int64(message.size), format: .byteCount(style: .file)).font(.caption).opacity(0.8) } }
            }.modifier(Fill(mine: message.mine)).disabled(message.url == nil)
        }
    }
    @ViewBuilder private var status: some View {
        let p = model.progress[message.id]
        Group {
            switch message.state {
            case .waiting:
                Label(conversation == Conversation.publicID ? "Waiting for someone to connect" : "Sends when back in range", systemImage: "clock")
            case .sending: if let p { progress("Sending", p) } else { Text("Sending") }
            case .receiving: progress("Receiving", p ?? 0)
            case .delivered: if message.mine && conversation != Conversation.publicID && isLast { Text("Delivered") }
            case .passed: if isLast, let n = message.phones { Text("Passed to \(n) \(n == 1 ? "phone" : "phones")") }
            case .failed:
                if message.mine {
                    Button { model.retry(message, in: conversation) } label: {
                        Label("Not delivered · Try again", systemImage: "arrow.clockwise").frame(minHeight: 44)
                    }
                    .font(.subheadline.bold()).foregroundStyle(.tint)
                } else { Label("Interrupted", systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            case .received: EmptyView()
            }
        }
        .font(.caption).foregroundStyle(Color.meshDetail).padding(.horizontal, 6)
    }
    private var isLast: Bool { model.conversation(conversation)?.messages.last(where: \.mine)?.id == message.id }
    private func progress(_ verb: String, _ p: Double) -> some View {
        HStack(spacing: 6) {
            ProgressView(value: p).frame(width: 80)
            Text("\(verb) \(p, format: .percent.precision(.fractionLength(0))) of \(Int64(message.size), format: .byteCount(style: .file))").monospacedDigit()
        }
    }
    struct Fill: ViewModifier {
        let mine: Bool
        func body(content: Content) -> some View {
            content.foregroundStyle(mine ? AnyShapeStyle(.background) : AnyShapeStyle(.primary)).padding(.horizontal, 12).padding(.vertical, 8)
                .background(mine ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(.secondarySystemBackground)), in: .rect(cornerRadius: 18))
        }
    }
}

struct MediaThumb: View {
    let message: ChatMessage
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else { Rectangle().fill(Color(.secondarySystemBackground)).overlay { Image(systemName: message.kind == .video ? "video" : "photo").font(.title).foregroundStyle(.secondary) }.frame(width: 220, height: 160) }
            if message.kind == .video && image != nil { Image(systemName: "play.circle.fill").font(.system(size: 44)).foregroundStyle(.white).shadow(radius: 4) }
        }
        .frame(maxWidth: 260, maxHeight: 340).fixedSize(horizontal: false, vertical: true).clipShape(.rect(cornerRadius: 16))
        .accessibilityElement().accessibilityLabel(message.summary).accessibilityAddTraits(.isButton)
        .task(id: message.file) {
            guard let u = message.url else { return }
            if message.kind == .video { image = await Media.poster(u) }
            else { image = await Task.detached { CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { Media.thumbnail($0, 800) }.map { UIImage(cgImage: $0) } }.value }
        }
    }
}
