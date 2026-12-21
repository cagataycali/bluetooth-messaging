// The agent protocol is carried by ordinary, private data transfers. Keep the last eight
// exchanges per reachable program in memory. A public announcement is never a chat message.
import BluetoothMessaging
import Foundation
import Observation

struct ProgramInfo: Identifiable, Equatable {
    let id: PeerID
    let name: String
    let detail: String
    // The same announcement repeats over different routes. Changing the program name,
    // description or capabilities invalidates consent and any old Watch send buttons.
    private(set) var sessionID = UUID()
    let openAIVoice: Bool
    let camera: Bool
    let captions: Bool

    // Only a deliberate press inside the program can produce this private datagram.
    static func voiceHeader(id: String?, photo: Bool) -> Data {
        guard let id else { return Data([66, 84, 77, 86, 1]) }
        return Data([66, 84, 77, 86, 2, photo ? 1 : 0]) + Data(id.utf8)
    }

    static func voiceDatagram(_ packet: StreamPacket, id: String? = nil, photo: Bool = false) throws -> Data {
        voiceHeader(id: id, photo: photo) + (try packet.encoded())
    }

    init?(from: PeerID, topic: String, data: Data, replacing previous: ProgramInfo? = nil) {
        struct Announcement: Decodable { let v: Int; let name, does: String; let voice, camera, captions: String? }
        guard topic == "agents/" + from.hex, data.count <= 320,
              let a = try? JSONDecoder().decode(Announcement.self, from: data),
              a.v == 1, !a.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        id = from
        name = a.name
        detail = a.does
        openAIVoice = a.voice == "openai-opus-v1"
        camera = a.camera == "jpeg-v1"
        captions = openAIVoice && a.captions == "text-v1"
        if let previous {
            sessionID = previous.sessionID
            if self != previous { sessionID = UUID() }
        }
    }
}

struct ProgramVoice {
    let peer: PeerID
    let id: String? // Older voice programs return ordinary Opus, without captions.
    let photo: Bool
}

struct ProgramExchange: Equatable {
    enum Stage: String {
        case recording = "Listening…", sending = "Sending…", waiting = "Waiting for an answer…", streaming = "Answering…"
        case answered = "Answer", delivered = "Note delivered to device", failed = "Couldn’t complete request"
    }
    static let mime = "application/x-btm-agent+json"
    static let limit = 16384
    static let photoLimit = 10240
    let id: String
    let question: String
    let tell: Bool
    let transfer: UInt32?
    let deadline: ContinuousClock.Instant
    var stage = Stage.sending
    var response = ""
    var failure: String?
    var sequence = 0
    var lastPacket = -1
    var watchRequest: UUID?
    var photo: Data?
    var voice = false
    private(set) var photoPercent = 0
    var active: Bool { [.recording, .sending, .waiting, .streaming].contains(stage) }
    var sendingPhoto: Bool {
        photo != nil && transfer != nil && photoPercent < 100 && (stage == .sending || stage == .recording || stage == .waiting)
    }
    var status: String {
        if sendingPhoto { return "Sending photo…" }
        if stage == .failed && !response.isEmpty { return "Incomplete answer" }
        return stage.rawValue
    }

    // Progress counts acknowledged bytes. Keep the last percent for the delivery receipt.
    mutating func sent(transfer: UInt32, bytes: UInt64, size: UInt64) {
        guard self.transfer == transfer, sendingPhoto, size > 0, size <= Self.limit, bytes <= size else { return }
        photoPercent = max(photoPercent, min(99, Int(bytes * 100 / size)))
    }

    func speech(_ data: Data) -> StreamPacket? {
        guard voice, active else { return nil }
        let header = ProgramInfo.voiceHeader(id: id, photo: photo != nil)
        guard data.starts(with: header), let packet = StreamPacket(Data(data.dropFirst(header.count))),
              packet.codec == .opus else { return nil }
        return packet
    }

    static func packet(id: String, from: PeerID, text: String, tell: Bool, photo: Data? = nil, voice: Bool = false) -> Data? {
        struct Request: Encodable {
            let v = 1
            let type, id: String
            let path: [String]
            let text: String
            let stream: Bool
            let live: String?
            let jpeg: String?
        }
        if let photo, tell || !(1...photoLimit).contains(photo.count) { return nil }
        if voice && (photo == nil || !text.isEmpty) { return nil }
        let packet = Request(type: voice ? "voice-image" : tell ? "tell" : "ask", id: id, path: [from.hex],
                             text: text, stream: !tell && !voice, live: tell || voice ? nil : "text-v1",
                             jpeg: photo?.base64EncodedString())
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let bytes = try? encoder.encode(packet), bytes.count <= limit else { return nil }
        return bytes
    }

    // Preserve the last readable preview if the final transfer never makes it through.
    private mutating func fail(_ message: String) { stage = .failed; failure = message }

    mutating func expire(now: ContinuousClock.Instant = .now) {
        if active && now >= deadline { fail("Timed out. The program may have received your message.") }
    }

    mutating func receipt(_ success: Bool) {
        expire()
        if success && sendingPhoto { photoPercent = 100 }
        if voice {
            if !success && sendingPhoto { fail("The photo didn’t reach the program. Try again.") }
            return
        }
        guard stage == .sending else { return }
        if success { stage = tell ? .delivered : .waiting }
        else { fail("Delivery could not be confirmed.") }
    }

    mutating func released(hasAudio: Bool) {
        guard stage == .recording else { return }
        if hasAudio { stage = .waiting }
        else { fail("Hold the microphone a little longer to speak.") }
    }

    // Reserve only the text-v1 header. Regular live typing, including an empty
    // end packet, stays with the chat. A late agent packet never appears there.
    static func isProgramFrame(_ packet: StreamPacket) -> Bool {
        let bytes = packet.data
        guard packet.codec == .text, bytes.count >= 22, bytes.dropFirst(16).first == 58,
              bytes.dropFirst(21).first == 58 else { return false }
        return (bytes.prefix(16) + bytes.dropFirst(17).prefix(4)).allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    // BTM text-v1 is a sliding UTF-8 window. Ignore gaps until a later full snapshot
    // or the reliable answer arrives. Never splice two conflicting partial answers.
    mutating func receive(_ packet: StreamPacket) {
        expire()
        let data = packet.data
        guard active, !tell, packet.codec == .text, Int(packet.sequence) > lastPacket,
              packet.stream == UInt16(id.suffix(4), radix: 16), (23...312).contains(data.count),
              data.starts(with: (id + ":").utf8), data.dropFirst(21).first == 58,
              let offset = Int(String(decoding: data.dropFirst(17).prefix(4), as: UTF8.self), radix: 16),
              offset >= 0, offset <= response.utf8.count else { return }
        let tail = data.dropFirst(22)
        let overlap = response.utf8.count - offset
        guard overlap < tail.count, offset + tail.count <= Self.limit,
              tail.starts(with: response.utf8.dropFirst(offset)),
              let delta = String(data: tail.dropFirst(overlap), encoding: .utf8) else { return }
        lastPacket = Int(packet.sequence)
        stage = .streaming
        response += delta
    }

    mutating func receive(_ bytes: Data, from: PeerID) {
        struct Reply: Decodable {
            let v: Int
            let type, id, text: String
            let path: [String]
            let seq: Int?
        }
        expire()
        guard active, !tell, bytes.count <= Self.limit,
              let msg = try? JSONDecoder().decode(Reply.self, from: bytes),
              msg.v == 1, msg.id == id, (1...4).contains(msg.path.count), msg.path.last == from.hex,
              msg.path.allSatisfy({ $0.utf8.count == 32 && PeerID($0)?.hex == $0 }) else { return }
        switch msg.type {
        case "progress":
            guard let seq = msg.seq, seq > sequence, seq <= Int32.max, msg.text.utf8.count >= response.utf8.count else { return }
            sequence = seq
            stage = .streaming
            response = msg.text
        case "answer":
            stage = .answered
            response = msg.text
        case "error":
            switch msg.text {
            case "busy": fail("The program is busy.")
            case "loop": fail("The program stopped a loop.")
            case "too long": fail("The message was too long.")
            case "photo": fail("The program couldn’t use this photo. Try taking another one.")
            default: fail("The program could not answer.")
            }
        default: break
        }
    }
}

@MainActor @Observable
final class Programs {
    private(set) var available: [PeerID: ProgramInfo] = [:]
    private(set) var exchanges: [PeerID: ProgramExchange] = [:]
    private(set) var history: [PeerID: [ProgramExchange]] = [:]
    private var permissions: [PeerID: UUID] = [:]

    // Keep permission on this phone for this visit only. Watch requests have their
    // own confirmation and never grant permission to the phone's mic or camera.
    func allows(_ info: ProgramInfo) -> Bool {
        permissions[info.id] == info.sessionID && available[info.id] == info
    }

    func allow(_ info: ProgramInfo) -> Bool {
        guard available[info.id] == info else { return false }
        permissions[info.id] = info.sessionID
        return true
    }

    func revoke(_ peer: PeerID) { permissions[peer] = nil }

    // A signed publication and the route to its sender can take different paths.
    // Never list a program until both have arrived. Bound untrusted announcements.
    @ObservationIgnored private var pending: [(info: ProgramInfo, until: ContinuousClock.Instant)] = []

    func announce(_ peer: PeerID, topic: String, data: Data, reachable: Bool, now: ContinuousClock.Instant = .now) {
        guard let info = ProgramInfo(from: peer, topic: topic, data: data, replacing: available[peer]) else { return }
        pending.removeAll { $0.info.id == peer || $0.until <= now }
        if reachable {
            if info != available[peer] { available[peer] = info }
        } else {
            if pending.count >= 64 { pending.removeFirst() }
            pending.append((info, now + .seconds(120)))
        }
    }

    func connected(_ peer: PeerID, now: ContinuousClock.Instant = .now) {
        guard let index = pending.firstIndex(where: { $0.info.id == peer }) else { return }
        let item = pending.remove(at: index)
        if now < item.until { available[peer] = item.info }
    }

    func disconnected(_ peer: PeerID, mesh: Messenger?) {
        // A relay can disappear while another path is being found. Keep the
        // pending correlation until the original deadline, even after a receipt.
        guard let current = exchanges[peer], current.active else { forget(peer, mesh: mesh); return }
        Task { [weak self] in
            try? await Task.sleep(until: current.deadline, clock: .continuous)
            guard let self, exchanges[peer]?.id == current.id, mesh?.peers.contains(where: { $0.id == peer }) != true else { return }
            forget(peer, mesh: mesh)
        }
    }

    func forget(_ peer: PeerID, mesh: Messenger?) {
        pending.removeAll { $0.info.id == peer }
        revoke(peer)
        guard available.removeValue(forKey: peer) != nil else { return }
        history[peer] = nil
        if let call = exchanges.removeValue(forKey: peer), call.active, let transfer = call.transfer {
            try? mesh?.cancel(transfer: transfer, with: peer, outgoing: true)
        }
    }

    func watchResult(_ id: UUID, peer: PeerID, text: String, tell: Bool) -> WatchUpdate.Result? {
        let recent = (history[peer] ?? []) + [exchanges[peer]].compactMap { $0 }
        guard let prior = recent.first(where: { $0.watchRequest == id }) else { return nil }
        return prior.question == text && prior.tell == tell ? .saved : .invalid
    }

    private func begin(_ call: ProgramExchange, for peer: PeerID) {
        if let last = exchanges[peer] { history[peer] = Array(((history[peer] ?? []) + [last]).suffix(7)) }
        exchanges[peer] = call
        let id = call.id, deadline = call.deadline
        Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard let self, exchanges[peer]?.id == id else { return }
            update(peer) { $0.expire() }
        }
    }

    func send(_ message: String, to peer: PeerID, tell: Bool, model: AppModel, watchRequest: WatchSend? = nil, photo: Data? = nil) -> Bool {
        var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if photo != nil && text.isEmpty { text = "What do you see?" }
        guard let mesh = model.mesh, !text.isEmpty, let info = available[peer], model.peers[peer] != nil,
              photo == nil || (info.camera && !tell && watchRequest == nil),
              model.blocked[peer.hex] == nil, exchanges[peer]?.active != true else { return false }
        if let watchRequest {
            guard watchRequest.isValid, watchRequest.chat == info.sessionID, watchRequest.programAddress == peer.hex,
                  watchRequest.text == text, watchRequest.note == tell else { return false }
        } else if !allows(info) { return false }
        let id = String(format: "%016llx", UInt64.random(in: 0...UInt64.max))
        guard let data = ProgramExchange.packet(id: id, from: mesh.localID, text: text, tell: tell, photo: photo) else {
            model.alert = "Shorten the message to fit the request in 16 KiB."
            return false
        }
        do {
            let transfer = try mesh.send(data, mime: ProgramExchange.mime, to: peer, timeout: 30)
            let deadline = ContinuousClock.now.advanced(by: .seconds(tell ? 30 : 120))
            begin(ProgramExchange(id: id, question: text, tell: tell, transfer: transfer, deadline: deadline,
                                  watchRequest: watchRequest?.id, photo: photo), for: peer)
            return true
        } catch {
            model.alert = "Couldn’t send. Check the connection to the program."
            return false
        }
    }

    func beginVoice(to peer: PeerID, model: AppModel, photo: Data?) -> ProgramVoice? {
        guard let mesh = model.mesh, let info = available[peer], info.openAIVoice, allows(info), model.peers[peer] != nil,
              model.blocked[peer.hex] == nil, exchanges[peer]?.active != true,
              photo == nil || (info.camera && info.captions) else { return nil }
        guard info.captions else { return ProgramVoice(peer: peer, id: nil, photo: false) }
        let id = String(format: "%016llx", UInt64.random(in: 0...UInt64.max))
        var transfer: UInt32?
        if let photo {
            guard let data = ProgramExchange.packet(id: id, from: mesh.localID, text: "", tell: false, photo: photo, voice: true),
                  let number = try? mesh.send(data, mime: ProgramExchange.mime, to: peer, timeout: 30) else {
                model.live.problem = "Couldn’t send the photo. Check the connection and try again."
                return nil
            }
            transfer = number
        }
        begin(ProgramExchange(id: id, question: "Voice message", tell: false, transfer: transfer,
                              deadline: .now + .seconds(90), stage: .recording, photo: photo, voice: true), for: peer)
        return ProgramVoice(peer: peer, id: id, photo: photo != nil)
    }

    func released(_ voice: ProgramVoice, hasAudio: Bool) {
        guard let id = voice.id, exchanges[voice.peer]?.id == id else { return }
        update(voice.peer) { $0.released(hasAudio: hasAudio) }
    }

    private func update(_ peer: PeerID, _ work: (inout ProgramExchange) -> Void) {
        guard var call = exchanges[peer], call.active else { return }
        work(&call)
        guard call != exchanges[peer] else { return }
        exchanges[peer] = call
    }

    func sent(_ peer: PeerID, transfer: UInt32, bytes: UInt64, size: UInt64) {
        update(peer) { $0.sent(transfer: transfer, bytes: bytes, size: size) }
    }

    func receipt(_ peer: PeerID, transfer: UInt32, success: Bool) {
        guard exchanges[peer]?.transfer == transfer else { return }
        update(peer) { $0.receipt(success) }
    }

    func received(_ packet: StreamPacket, from peer: PeerID) {
        update(peer) { $0.receive(packet) }
    }

    func received(_ message: ReceivedMessage) {
        defer { if case .file(let url) = message.payload { try? FileManager.default.removeItem(at: url) } }
        guard message.size <= ProgramExchange.limit, exchanges[message.from]?.active == true else { return }
        let data: Data
        switch message.payload {
        case .data(let bytes): data = bytes
        case .file(let url):
            guard let bytes = try? Data(contentsOf: url) else { return }
            data = bytes
        }
        update(message.from) { $0.receive(data, from: message.from) }
    }
}
