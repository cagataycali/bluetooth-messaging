import BluetoothMessaging
import Foundation
import Observation
import os
import SwiftUI
import UserNotifications

struct ChatMessage: Identifiable, Codable, Hashable {
    /// `passed`: a public message that went to the phones in our own range. Nobody confirms those.
    enum State: String, Codable { case waiting, sending, delivered, passed, failed, receiving, received }
    var id = UUID()
    var replyToNotice: UUID? // one response per delivered notification, including after a relaunch
    var mine: Bool
    var author: PeerID?
    var authorName = ""
    var date = Date()
    var kind: MessageKind
    var text = ""
    var file: String?      // inside Files.directory
    var fileName = ""
    var mime = ""
    var size: UInt64 = 0
    var state: State
    var phones: Int?       // how many phones a public message was passed to
    var safe: SafeNotice?  // not a message: the person said "I am safe"
    var live: Bool?        // somebody talked on the walkie-talkie while it was closed here; nothing was kept
    var filtered: Bool?    // only sender and time remain, including in saved history
    var url: URL? { file.map { Files.directory.appendingPathComponent($0) } }
    /// The message is nothing but a shared place.
    var place: Place? { kind == .text ? Place(text) : nil }
    var summary: String {
        if filtered == true { return "Message hidden" }
        if live == true { return "Talked on the walkie-talkie" }
        if let safe { return safe.words }
        switch kind {
        case .text: return place?.summary ?? text
        case .image: return "Photo"
        case .video: return "Video"
        case .audio: return "Voice message"
        default: return fileName.isEmpty ? "File" : fileName
        }
    }
    /// entry <out or in> <type> <bytes> <state> <milliseconds since it was created here> <reach>
    func line(reach: String, now: Date = Date()) -> String {
        let type: String
        switch kind {
        case .text: type = place == nil ? "text" : "place"
        case .image: type = "photo"
        case .video: type = "video"
        case .audio: type = "voice"
        default: type = "file"
        }
        return "entry \(mine ? "out" : "in") \(type) \(kind == .text ? UInt64(text.utf8.count) : size) \(state) \(Int(now.timeIntervalSince(date) * 1000)) \(reach)"
    }
}

/// A line for laying the logs of two phones next to each other, the Android app writes the same ones: numbers only,
/// nothing about people or contents. In debug builds, and with the compilation condition LINK_LOG.
func record(_ line: @autoclosure () -> String) {
    #if DEBUG || LINK_LOG
    let l = line()
    Logger(subsystem: "bluetooth-messaging", category: "entries").notice("\(l, privacy: .public)")
    #endif
}

extension SafeNotice {
    /// "Is safe, 14:02"
    var words: String { (practice ? "Practice: is safe" : "Is safe") + (time.map { ", " + $0.formatted(date: Calendar.current.isDateInToday($0) ? .omitted : .abbreviated, time: .shortened) } ?? "") }
}

struct Conversation: Identifiable, Codable, Hashable {
    static let publicID = "public"
    static let publicByteLimit = 320
    let id: String
    var name: String
    var verified = false
    var unread = 0
    var messages: [ChatMessage] = []
    var peer: PeerID? { PeerID(id) }
    var isPublic: Bool { id == Self.publicID }
}

/// All conversations share the same transfer slots. Give each waiting peer one turn at a time.
final class WaitingPeers {
    enum Step { case empty, advanced, full }
    private var order: [String] = []
    func remove(_ id: String) { order.removeAll { $0 == id } }
    func drain(adding id: String? = nil, _ sendOne: (String) -> Step) {
        if let id, !order.contains(id) { order.append(id) }
        while let peer = order.first {
            switch sendOne(peer) {
            case .full: return
            case .empty: order.removeFirst()
            case .advanced: order.append(order.removeFirst())
            }
        }
    }
}

enum Files {
    static let root = URL.applicationSupportDirectory
    static let directory: URL = {
        let u = root.appendingPathComponent("Attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static let database = root.appendingPathComponent("conversations.json")
    static func new(_ ext: String) -> URL { directory.appendingPathComponent(UUID().uuidString + "." + ext) }
}

/// Opens the chat a notification is about, and lets the few that are sent while the app is open appear.
final class Notifications: NSObject, UNUserNotificationCenterDelegate {
    @MainActor var open: (String) -> Void = { _ in }
    @MainActor var answer: (PrivateReply) -> Void = { _ in }
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler complete: @escaping (UNNotificationPresentationOptions) -> Void) {
        Task { @MainActor in complete([.banner, .sound]) }
    }

    // UIKit can update its background snapshot directly inside the completion
    // handler. The async delegate bridge can call that handler off the main thread.
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                withCompletionHandler complete: @escaping () -> Void) {
        Task { @MainActor in
            defer { complete() }
            let request = r.notification.request, content = request.content
            let thread = content.threadIdentifier
            if r.actionIdentifier == UNNotificationDefaultActionIdentifier {
                open(thread)
            } else if let reply = PrivateReply.decode(action: r.actionIdentifier, category: content.categoryIdentifier,
                                                     request: request.identifier, thread: thread,
                                                     text: (r as? UNTextInputNotificationResponse)?.userText) {
                answer(reply)
            }
        }
    }
}

/// The same destination survives folding and resizing. A program and a private
/// conversation may share a peer ID but must never share drafts or read receipts.
enum InboxSelection: Hashable {
    case chat(String)
    case program(PeerID)
}

@MainActor @Observable
final class AppModel {
    /// The one of the running app. Siri needs it too.
    static let shared = AppModel()
    nonisolated static let publicTopic = "chat/public"
    static let benchmark = "application/x-benchmark" // speed tests from the command-line tool: receive and discard
    /// Unsent text survives switching chats, but never goes on disk or over the mesh.
    var drafts: [String: String] = [:]
    private(set) var conversations: [Conversation] = []
    private(set) var peers: [PeerID: Peer] = [:]
    private(set) var secured: Set<PeerID> = []
    private(set) var progress: [UUID: Double] = [:]
    private(set) var bluetooth: BluetoothState = .starting
    /// Somebody next to us cannot talk to us, and whether it is us who need the update.
    private(set) var otherVersion: (newer: Bool, seen: Date)?
    private(set) var startupError: String?
    var selection: InboxSelection?
    var visibleChat: String? {
        if case .chat(let id) = selection { return id }
        return nil
    }
    var alert: String?
    var active = true
    var watchChatsHidden = UserDefaults.standard.bool(forKey: "hideWatchChats") {
        didSet { UserDefaults.standard.set(watchChatsHidden, forKey: "hideWatchChats") }
    }
    var privateAlertsHidden = UserDefaults.standard.bool(forKey: "hidePrivateAlerts") {
        didSet { UserDefaults.standard.set(privateAlertsHidden, forKey: "hidePrivateAlerts") }
    }
    var mutedWords = MutedWords() {
        didSet {
            guard mutedWords != oldValue else { return }
            UserDefaults.standard.set(mutedWords.words, forKey: MutedWords.key)
            if !mutedWords.isEmpty { live.clearIncomingTyping() }
        }
    }
    var name: String {
        didSet {
            UserDefaults.standard.set(name, forKey: "name")
            mesh?.rename(name.isEmpty ? "iPhone" : name)
        }
    }
    private(set) var mesh: Messenger?
    let programs = Programs()
    let finder = Finder()
    let live = Live()
    let emergency = Emergency()
    var route: EmergencyRoute?
    /// The chat whose walkie-talkie should open.
    var talkRoute: String?
    private var display: LiveDisplay?
    func openTalk(_ id: String) {
        guard id == Conversation.publicID || PeerID(id) != nil else { return }
        _ = index(id)
        route = nil
        talkRoute = id
        selection = .chat(id)
    }
    /// From the Lock Screen and the Dynamic Island. Only opens a screen.
    func open(link u: URL) {
        guard u.scheme == "mesh-app" else { return }
        if u.host() == "emergency" { route = .home } else if u.host() == "talk", conversation(u.lastPathComponent) != nil { openTalk(u.lastPathComponent) }
    }
    func showLive() { if display == nil { display = LiveDisplay(self) }; display?.update() }
    private let notifications = Notifications()
    private var lastCall: [String: Date] = [:]
    private struct Transfer: Hashable { let peer: PeerID; let id: UInt32; let outgoing: Bool }
    private var transfers: [Transfer: UUID] = [:]
    private let waitingPeers = WaitingPeers()
    private(set) var published: [(number: UInt32, passed: (Int) -> Void)] = []
    /// Public messages that the library keeps for whoever shows up. Sent again now, they would arrive twice.
    private var held: Set<UUID> = []
    private var again: Task<Void, Never>?
    private var saving: Task<Void, Never>?
    private let identity: () throws -> Identity
    private let database: URL?
    #if targetEnvironment(simulator)
    private var demo: Demo?
    #endif

    var id: PeerID? { mesh?.localID }

    /// People whose messages, calls and positions this phone ignores: code and the name they had.
    private(set) var blocked = UserDefaults.standard.dictionary(forKey: "blocked") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(blocked, forKey: "blocked") }
    }
    func block(_ p: PeerID, name: String) {
        programs.forget(p, mesh: mesh)
        blocked[p.hex] = name
        if selection == .program(p) { selection = nil }
        finder.drop(p)
        emergency.drop(p)
        peers[p] = nil
        delete(p.hex)
        if let i = conversations.firstIndex(where: { $0.id == Conversation.publicID }) {
            conversations[i].messages.filter { $0.author == p && !$0.mine }.compactMap(\.url).forEach { try? FileManager.default.removeItem(at: $0) }
            conversations[i].messages.removeAll { $0.author == p && !$0.mine }
            save()
        }
        live.inRange()
    }
    func unblock(_ id: String) {
        blocked[id] = nil
        if let p = mesh?.peers.first(where: { $0.id.hex == id }) { peers[p.id] = p }
    }
    /// True if the event comes from a blocked person and must not be shown.
    private func ignores(_ e: MeshEvent) -> Bool {
        guard !blocked.isEmpty else { return false }
        switch e {
        case .peerUp(let p), .peerUpdated(let p): return blocked[p.id.hex] != nil
        case .offer(let o):
            guard blocked[o.from.hex] != nil else { return false }
            if o.accepted { try? mesh?.cancel(transfer: o.transfer, with: o.from, outgoing: false) } else { try? mesh?.reject(o) }
            return true
        case .message(let m):
            guard blocked[m.from.hex] != nil else { return false }
            if case .file(let u) = m.payload { try? FileManager.default.removeItem(at: u) }
            return true
        case .published(let p, _, _, _, _), .stream(let p, _), .datagram(let p, _), .position(let p, _), .signal(let p, _): return blocked[p.hex] != nil
        default: return false
        }
    }

    init(database: URL = Files.database, identity: @escaping () throws -> Identity = { try .keychain() }) {
        self.identity = identity
        #if targetEnvironment(simulator)
        // Gallery sessions run entirely in memory, even across repeated UI tests.
        self.database = UserDefaults.standard.string(forKey: "gallery") == nil ? database : nil
        #else
        self.database = database
        #endif
        name = UserDefaults.standard.string(forKey: "name") ?? ""
        notifications.open = { [weak self] id in self?.openNotification(id) }
        notifications.answer = { [weak self] reply in
            guard let self else { return }
            switch replyPrivately(reply) {
            case .unavailable:
                notify("Reply not sent", "Open Mesh on your iPhone to check the conversation.", "", evenWhenActive: true)
            case .waiting:
                notify("Reply saved on iPhone", "Mesh will retry when it can.", reply.thread,
                       evenWhenActive: true, id: "reply-" + reply.source.uuidString, loud: false)
            case .accepted, .duplicate: break
            }
        }
        let center = UNUserNotificationCenter.current()
        center.delegate = notifications
        center.setNotificationCategories([PrivateReply.category])
        NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.open() }
        }
        open()
    }
    /// iOS can start us before the phone was unlocked for the first time after a restart. Then neither the identity nor
    /// the chats can be read, so this is tried again as soon as they can.
    func open() {
        guard mesh == nil else { return }
        do {
            let me = try identity()
            // Read after first unlock, before any incoming messages can arrive.
            mutedWords = MutedWords(UserDefaults.standard.stringArray(forKey: MutedWords.key) ?? [])
            do { try load() }
            catch {
                startupError = "Mesh couldn’t read your chat history. The original file has been kept. Try opening Mesh again after unlocking your phone or updating the app."
                return
            }
            if name.isEmpty, let n = UserDefaults.standard.string(forKey: "name"), !n.isEmpty { name = n }
            var o = MessengerOptions()
            o.downloads = Files.directory
            o.storeDataAsFiles = true
            o.autoAcceptLimit = 100 * 1024 * 1024
            #if targetEnvironment(simulator)
            let t = LoopbackTransport()
            let m = try Messenger(identity: me, name: displayName, options: o, transport: t)
            #else
            let m = try Messenger(identity: me, name: displayName, options: o,
                                  transport: CoreBluetoothTransport(restoreID: "technology.tiny.bluetoothmessaging"))
            #endif
            mesh = m
            finder.mesh = m
            live.model = self
            emergency.model = self
            emergency.load()
            try m.subscribe("agents/*")
            try m.subscribe(Self.publicTopic)
            for t in [Live.topic, HelpCall.topic, HelpAnswer.topic, SafeNotice.topic] { try m.subscribe(t) }
            if !name.isEmpty { start() }
            Task { for await e in m.events { handle(e) } }
            #if targetEnvironment(simulator)
            if !UserDefaults.standard.bool(forKey: "alone") {
                demo = UserDefaults.standard.bool(forKey: "story") ? DemoStory(joining: t, of: m.localID, finder: finder) : DemoPeers(joining: t, of: m.localID, finder: finder)
            }
            #endif
            startupError = nil
        } catch {
            startupError = (error as NSError).code == Int(errSecInteractionNotAllowed) ? "Unlock this phone once. Mesh then starts by itself."
                : "Could not open this device's identity: \(error.localizedDescription)"
        }
    }

    private var displayName: String { name.isEmpty ? "iPhone" : name }

    func finishSetup(name: String) {
        self.name = name
        start()
    }
    private func start() {
        mesh?.start()
        #if targetEnvironment(simulator)
        Task { try? await Task.sleep(for: .milliseconds(100)); demo?.start() }
        #endif
    }

    // MARK: Conversations

    func conversation(_ id: String) -> Conversation? { conversations.first { $0.id == id } }
    private func index(_ id: String, name: String? = nil) -> Int {
        if let i = conversations.firstIndex(where: { $0.id == id }) { return i }
        conversations.append(Conversation(id: id, name: name ?? PeerID(id).flatMap { peers[$0]?.name } ?? "Unknown"))
        return conversations.count - 1
    }
    func open(_ peer: Peer) {
        _ = index(peer.id.hex, name: peer.name)
        selection = .chat(peer.id.hex)
    }
    func markRead(_ id: String) {
        guard let i = conversations.firstIndex(where: { $0.id == id }), conversations[i].unread > 0 else { return }
        conversations[i].unread = 0
        save()
    }
    func delete(_ id: String) {
        if visibleChat == id { selection = nil }
        drafts[id] = nil
        guard let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        for m in conversations[i].messages { if let u = m.url { try? FileManager.default.removeItem(at: u) } }
        let notices = conversations[i].messages.flatMap { message -> [String] in
            if let source = message.replyToNotice { return ["reply-" + source.uuidString] }
            return message.canReply(in: id) ? [message.id.uuidString] : []
        }
        if !notices.isEmpty {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: notices)
            center.removeDeliveredNotifications(withIdentifiers: notices)
        }
        conversations.remove(at: i)
        saveNow()
    }
    func verify(scanned: String, expecting id: String) -> Bool {
        guard scanned == "btm:" + id, let i = conversations.firstIndex(where: { $0.id == id }) else { return false }
        conversations[i].verified = true
        save()
        return true
    }
    private func edit(_ message: UUID, in conversation: String, _ change: (inout ChatMessage) -> Void) {
        guard let c = conversations.firstIndex(where: { $0.id == conversation }),
              let m = conversations[c].messages.lastIndex(where: { $0.id == message }) else { return }
        let before = conversations[c].messages[m].state
        change(&conversations[c].messages[m])
        if conversations[c].messages[m].state != before { record(conversations[c].messages[m], in: conversation) }
        save()
    }
    private func record(_ m: ChatMessage, in conversation: String) {
        if m.live == true || m.safe != nil { return } // notes, nobody sent them as a message
        let hops = PeerID(conversation).flatMap { peers[$0]?.hops }
        Mesh.record(m.line(reach: conversation == Conversation.publicID ? "everyone" : hops.map { $0 == 0 ? "direct" : "via \($0)" } ?? "unknown"))
    }

    func openNotification(_ thread: String) {
        if thread == "sos" { route = .home }
        else if thread.hasPrefix("sos:"), let id = PeerID(String(thread.dropFirst(4))), blocked[id.hex] == nil { route = .call(id) }
        else if blocked[thread] == nil, conversation(thread) != nil { route = nil; selection = .chat(thread) }
        else { route = nil; selection = nil } // No chat for a reminder, deleted thread or blocked sender.
    }

    enum ReplyResult { case accepted, waiting, duplicate, unavailable }

    /// Background work may stop immediately. Persist the queued message before giving it to the mesh.
    @discardableResult
    func replyPrivately(_ reply: PrivateReply) -> ReplyResult {
        let id = reply.thread, text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard mesh != nil, !name.isEmpty, !text.isEmpty, PeerID(id) != nil, blocked[id] == nil,
              let i = conversations.firstIndex(where: { $0.id == id }),
              conversations[i].permitsReply(to: reply.source)
        else { return .unavailable }
        if conversations[i].messages.contains(where: { $0.replyToNotice == reply.source }) { return .duplicate }
        let message = ChatMessage(replyToNotice: reply.source, mine: true, kind: .text, text: text, state: .waiting)
        switch enqueuePrivate(message, in: id) {
        case .waiting: return .waiting
        case .sending, .delivered: return .accepted
        default: return .unavailable
        }
    }

    /// The Watch and actionable notifications must both survive immediate iOS suspension.
    /// Only the phone owns a durable send queue. A failed write never reaches the transport.
    func enqueuePrivate(_ message: ChatMessage, in id: String) -> ChatMessage.State? {
        guard mesh != nil, !name.isEmpty, message.mine, message.state == .waiting, message.isPrivateText,
              PeerID(id) != nil, blocked[id] == nil,
              let i = conversations.firstIndex(where: { $0.id == id }) else { return nil }
        conversations[i].messages.append(message)
        do { try persist() }
        catch { conversations[i].messages.removeLast(); return nil }
        record(message, in: id)
        transmitWaiting(id)
        return conversations[i].messages.last?.state
    }

    // MARK: Sending

    /// False if it is not sent, so that the text can stay where it was written.
    @discardableResult
    func send(text: String, to conversation: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return false }
        if conversation == Conversation.publicID && t.utf8.count > Conversation.publicByteLimit {
            alert = "Public messages can be up to \(Conversation.publicByteLimit) bytes. Shorten this message to send it."
            return false
        }
        append(ChatMessage(mine: true, kind: .text, text: t, state: .waiting), to: conversation)
        transmitWaiting(conversation)
        return true
    }
    /// `url` must be inside Files.directory.
    func send(file url: URL, kind: MessageKind, mime: String, name: String, to conversation: String) {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? 0
        append(ChatMessage(mine: true, kind: kind, file: url.lastPathComponent, fileName: name, mime: mime, size: size,
                           state: .waiting), to: conversation)
        transmitWaiting(conversation)
    }
    func retry(_ m: ChatMessage, in conversation: String) {
        held.remove(m.id)
        edit(m.id, in: conversation) { $0.state = .waiting }
        transmitWaiting(conversation)
    }
    func cancel(_ m: ChatMessage, in conversation: String) {
        let transfer = transfers.first(where: { $0.value == m.id })?.key
        if let t = transfer {
            try? mesh?.cancel(transfer: t.id, with: t.peer, outgoing: t.outgoing)
            transfers[t] = nil
        }
        progress[m.id] = nil
        edit(m.id, in: conversation) { $0.state = .failed }
        if transfer?.outgoing == true { waitingPeers.drain(sendOne) }
    }
    private func append(_ m: ChatMessage, to id: String, name: String? = nil) {
        let i = index(id, name: name)
        conversations[i].messages.append(m)
        record(m, in: id)
        if !m.mine && m.filtered != true && !(active && visibleChat == id) { conversations[i].unread += 1 }
        save()
    }
    /// Hand over everything queued for a peer that is in range now.
    private func transmitWaiting(_ id: String) {
        if id == Conversation.publicID { return publishWaiting() }
        waitingPeers.drain(adding: id, sendOne)
    }
    private func sendOne(_ id: String) -> WaitingPeers.Step {
        guard let peer = PeerID(id), peers[peer] != nil, let mesh,
              let c = conversations.firstIndex(where: { $0.id == id }),
              let i = conversations[c].messages.firstIndex(where: { $0.state == .waiting }) else { return .empty }
        let m = conversations[c].messages[i]
        do {
            let x: UInt32
            if let u = m.url { x = try mesh.send(file: u, kind: m.kind, mime: m.mime, name: m.fileName, to: peer) }
            else { x = try mesh.send(text: m.text, to: peer) }
            transfers[Transfer(peer: peer, id: x, outgoing: true)] = m.id
            conversations[c].messages[i].state = .sending
        } catch let e as MeshError where e.code == -2 {
            return .full
        } catch {
            conversations[c].messages[i].state = .failed
        }
        record(conversations[c].messages[i], in: id)
        save()
        return .advanced
    }

    /// A public message goes to the phones next to us and is not confirmed. With nobody there it waits.
    private func publishWaiting() {
        for m in conversation(Conversation.publicID)?.messages ?? [] where m.state == .waiting && !held.contains(m.id) {
            let sent = publish(Data(m.text.utf8), topic: Self.publicTopic) { [weak self] phones in
                self?.edit(m.id, in: Conversation.publicID) { $0.state = .passed; $0.phones = max($0.phones ?? 0, phones) }
            }
            guard sent else { return publishAgain(after: 2) } // all connections are busy
            held.insert(m.id)
        }
    }
    /// Something for everybody. `passed` gets the number of phones next to us that have it, now and whenever another one
    /// takes it within a minute. False if it could not go out.
    @discardableResult
    func publish(_ data: Data, topic: String, urgent: Bool = false, passed: @escaping (Int) -> Void) -> Bool {
        guard let p = try? mesh?.publish(data, topic: topic, urgent: urgent) else { return false }
        published.append((p.number, passed))
        if published.count > 8 { published.removeFirst() } // the library keeps fewer
        if p.passedTo > 0 { passed(p.passedTo) }
        return true
    }
    /// The library hands what it has kept to whoever shows up. What still waits a moment later, it did not have.
    private func publishAgain(after seconds: Double) {
        if again != nil { return }
        again = Task {
            try? await Task.sleep(for: .seconds(seconds))
            again = nil
            held = []
            publishWaiting()
            emergency.met()
        }
    }

    // MARK: Events

    func handle(_ e: MeshEvent) {
        if !active { Alive.plan() }
        emergency.tick()
        if ignores(e) { return }
        switch e {
        case .bluetooth(let s): bluetooth = s
        case .otherVersion(let newer): otherVersion = (newer, Date())
        case .peerUp(let p), .peerUpdated(let p):
            peers[p.id] = p
            programs.connected(p.id)
            if let i = conversations.firstIndex(where: { $0.id == p.id.hex }), conversations[i].name != p.name {
                conversations[i].name = p.name
                save()
            }
            transmitWaiting(p.id.hex)
            if p.hops == 0 { publishAgain(after: 1) }
            live.inRange()
        case .peerDown(let id):
            programs.disconnected(id, mesh: mesh)
            peers[id] = nil
            live.inRange()
        case .secured(let id): secured.insert(id)
        case .position(let id, let p): finder.received(p, from: id)
        case .signal(let id, let rssi): finder.heard(id, rssi: rssi)
        case .passedOn(let number, let phones, _): published.first { $0.number == number }?.passed(phones)
        case .offer(let o) where o.kind != .text:
            guard o.accepted else { try? mesh?.reject(o); return }
            if o.kind == .data && o.mime == ProgramExchange.mime {
                if o.size > ProgramExchange.limit { try? mesh?.cancel(transfer: o.transfer, with: o.from, outgoing: false) }
                return
            }
            if o.mime == Self.benchmark { return }
            let m = ChatMessage(mine: false, author: o.from, kind: o.kind, fileName: o.name, mime: o.mime, size: o.size, state: .receiving)
            transfers[Transfer(peer: o.from, id: o.transfer, outgoing: false)] = m.id
            append(m, to: o.from.hex)
        case .receiving(let p, let x, let b, let s): setProgress(p, x, false, b, s)
        case .sending(let p, let x, let b, let s):
            programs.sent(p, transfer: x, bytes: b, size: s)
            setProgress(p, x, true, b, s)
        case .message(let m): received(m)
        case .delivered(let p, let x):
            programs.receipt(p, transfer: x, success: true)
            finish(p, x, true) { $0.state = .delivered }
            waitingPeers.drain(sendOne)
        case .failed(let p, let x, let outgoing, let why):
            if outgoing { programs.receipt(p, transfer: x, success: false) }
            // A timeout means the peer went away: keep the message and send it when they return.
            finish(p, x, outgoing) { $0.state = outgoing && why == .timeout ? .waiting : .failed }
            if outgoing {
                if why == .timeout { waitingPeers.remove(p.hex) }
                waitingPeers.drain(sendOne)
            }
        case .stream(let id, let p) where ProgramExchange.isProgramFrame(p): programs.received(p, from: id)
        case .datagram(let id, let data):
            guard live.programScreen, live.visible, live.screen == id.hex, let info = programs.available[id],
                  let packet = programs.exchanges[id]?.speech(data) else { return }
            live.received(packet, from: id, name: info.name, in: id.hex)
        case .stream(let id, _) where live.programScreen && live.screen == id.hex && programs.available[id]?.captions == true:
            break // A regular call cannot be mistaken for a correlated voice answer.
        case .stream(let id, let p): live.received(p, from: id, name: peers[id]?.name ?? conversation(id.hex)?.name ?? "Someone", in: id.hex)
        case .published(let from, _, let topic, let data, _) where topic.hasPrefix("agents/"):
            if from != mesh?.localID { programs.announce(from, topic: topic, data: data, reachable: peers[from] != nil) }
        case .published(let from, let n, Live.topic, let data, _):
            if let p = StreamPacket(data), p.codec == .opus { live.received(p, from: from, name: n, in: Conversation.publicID) }
        case .published(let from, let n, let topic, let data, _) where topic != Self.publicTopic: emergency.received(topic, data, from: from, name: author(from, n))
        case .published(let from, let name, _, let data, _):
            let n = author(from, name)
            let t = String(decoding: data, as: UTF8.self)
            guard let m = receiveText(t, from: from, publicName: n) else { return }
            notify(n, "Public: " + m.summary, Conversation.publicID)
        default: break
        }
    }
    /// A publication can arrive from somebody who has not announced a name to us yet.
    private func author(_ p: PeerID, _ name: String) -> String { name.isEmpty ? conversation(p.hex)?.name ?? "Somebody" : name }
    private func setProgress(_ p: PeerID, _ x: UInt32, _ out: Bool, _ b: UInt64, _ s: UInt64) {
        guard let id = transfers[Transfer(peer: p, id: x, outgoing: out)], s > 0 else { return }
        progress[id] = Double(b) / Double(s)
    }
    private func finish(_ p: PeerID, _ x: UInt32, _ out: Bool, _ change: (inout ChatMessage) -> Void) {
        guard let id = transfers.removeValue(forKey: Transfer(peer: p, id: x, outgoing: out)) else { return }
        progress[id] = nil
        edit(id, in: p.hex, change)
        // A background receipt can be our last event before suspension. Do not
        // restore an already-delivered reply as waiting on the next launch.
        if out && !active { saveNow() }
        if out, let sent = conversation(p.hex)?.messages.last(where: { $0.id == id }), let source = sent.replyToNotice {
            let noticeID = "reply-" + source.uuidString
            switch sent.state {
            case .delivered: forgetNotification(noticeID)
            case .failed: notify("Reply not delivered", "Try again from the chat in Mesh.", p.hex, evenWhenActive: true, id: noticeID)
            case .waiting: notify("Reply saved on iPhone", "Mesh will retry when it can.", p.hex, evenWhenActive: true, id: noticeID, loud: false)
            default: break
            }
        }
    }
    /// Keep the sender available for Report and Block. Filter before making any
    /// chat entry, notification, Watch preview, or private reply target.
    private func receiveText(_ text: String?, from peer: PeerID, publicName: String? = nil) -> ChatMessage? {
        let hidden = text.map(mutedWords.matches) ?? true
        let msg = ChatMessage(mine: false, author: peer, authorName: publicName ?? "", kind: .text,
                              text: hidden ? "" : text ?? "", state: .received, filtered: hidden ? true : nil)
        append(msg, to: publicName == nil ? peer.hex : Conversation.publicID)
        return hidden ? nil : msg
    }
    private func received(_ m: ReceivedMessage) {
        if m.kind == .data && m.mime == ProgramExchange.mime { programs.received(m); return }
        if m.mime == Self.benchmark {
            if case .file(let u) = m.payload { try? FileManager.default.removeItem(at: u) }
            return
        }
        let c = m.from.hex
        var summary = ""
        var source: UUID?
        if let t = m.text {
            live.messageArrived(in: c)
            guard let msg = receiveText(t, from: m.from) else { return }
            if !active, conversation(c)?.permitsReply(to: msg.id) == true {
                // A forwarded action can arrive after suspension. Bind it to a message already saved.
                do { try persist(); source = msg.id } catch { source = nil }
            }
            summary = msg.summary
        } else {
            guard case .file(let url) = m.payload else { return }
            // Only texts larger than the transport's 4 MiB memory limit arrive
            // as files. Never open an unscanned body or keep it as an attachment.
            if m.kind == .text && !mutedWords.isEmpty {
                try? FileManager.default.removeItem(at: url)
                live.messageArrived(in: c)
                _ = receiveText(nil, from: m.from)
                return
            }
            let file = url.lastPathComponent
            let key = Transfer(peer: m.from, id: m.transfer, outgoing: false)
            if transfers[key] != nil {
                finish(m.from, m.transfer, false) { $0.file = file; $0.state = .received; summary = $0.summary }
            } else {
                let msg = ChatMessage(mine: false, author: m.from, kind: m.kind, file: file, fileName: m.name, mime: m.mime, size: m.size, state: .received)
                append(msg, to: c)
                summary = msg.summary
            }
        }
        notify(conversation(c)?.name ?? "Mesh", privateAlertsHidden ? "Private message" : summary,
               c, privateText: source)
    }
    /// Somebody we have a chat with said that they are safe.
    func safe(_ s: SafeNotice, from p: PeerID, name: String) {
        let m = ChatMessage(mine: false, author: p, kind: .text, state: .received, safe: s)
        append(m, to: p.hex)
        notify((s.practice ? "Practice: " : "") + "\(name) is safe", s.text, p.hex)
    }
    /// Somebody talks live, and this phone stays silent. A chat gets one line for the turns of five minutes.
    func missed(_ name: String, _ person: PeerID, in id: String) {
        let i = index(id, name: name)
        if let m = conversations[i].messages.last, m.live == true, m.author == person, Date().timeIntervalSince(m.date) < 300 {
            edit(m.id, in: id) { $0.date = Date() }
        } else {
            append(ChatMessage(mine: false, author: person, authorName: id == Conversation.publicID ? name : "", kind: .audio, state: .received, live: true), to: id)
        }
        if let l = lastCall[id], Date().timeIntervalSince(l) < 60 { return }
        lastCall[id] = Date()
        if active && visibleChat == id { return } // the chat itself shows it
        notify("\(name) is talking", id == Conversation.publicID ? "To everyone nearby. Open the walkie-talkie to listen." : "Open the walkie-talkie to listen.", id, evenWhenActive: true)
    }
    /// A later notification with the same `id` replaces the earlier one. `urgent` passes a Focus, if the user allows it.
    func notify(_ title: String, _ body: String, _ conversation: String, id: String, loud: Bool, urgent: Bool = false) {
        notify(title, body, conversation, evenWhenActive: loud, id: id, loud: loud, urgent: urgent)
    }
    func forgetNotification(_ id: String) { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id]) }
    private func notify(_ title: String, _ body: String, _ conversation: String, evenWhenActive: Bool = false, id: String = UUID().uuidString, loud: Bool = true, urgent: Bool = false, privateText: UUID? = nil) {
        guard !active || evenWhenActive else { return }
        let n = UNMutableNotificationContent()
        n.title = title
        n.body = body
        if loud { n.sound = .default }
        n.interruptionLevel = urgent && loud ? .timeSensitive : loud ? .active : .passive
        n.threadIdentifier = conversation
        if privateText != nil { n.categoryIdentifier = PrivateReply.categoryID }
        UNUserNotificationCenter.current().add(.init(identifier: privateText?.uuidString ?? id, content: n, trigger: nil))
    }

    // MARK: Storage

    private func load() throws {
        guard let database else {
            conversations = [.init(id: Conversation.publicID, name: "Everyone nearby")]
            #if targetEnvironment(simulator)
            if UserDefaults.standard.string(forKey: "gallery") == "history" {
                for i in 1...24 {
                    conversations.append(.init(id: String(format: "%032x", i), name: "Contact \(i)", verified: true))
                }
            }
            #endif
            return
        }
        do {
            let d = try Data(contentsOf: database)
            conversations = try JSONDecoder().decode([Conversation].self, from: d)
        } catch CocoaError.fileReadNoSuchFile {
            conversations = []
        }
        for c in conversations.indices { // whatever was in flight when the app quit
            for m in conversations[c].messages.indices {
                if conversations[c].messages[m].state == .sending { conversations[c].messages[m].state = .waiting }
                if conversations[c].messages[m].state == .receiving { conversations[c].messages[m].state = .failed }
            }
        }
        if conversation(Conversation.publicID) == nil { conversations.insert(.init(id: Conversation.publicID, name: "Everyone nearby"), at: 0) }
    }
    private func save() {
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { saveNow() }
        }
    }
    func saveNow() {
        guard mesh != nil else { return }
        saving?.cancel()
        try? persist()
    }
    private func persist() throws {
        guard let database else { return }
        let d = try JSONEncoder().encode(conversations)
        try FileManager.default.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        try d.write(to: database, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
