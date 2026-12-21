import AVFoundation
import BluetoothMessaging
import Observation
import UIKit

/// One turn of talking: sends voice, and video if the camera is on, until `finish`.
final class Transmission: @unchecked Sendable {
    private let queue = DispatchQueue(label: "live-send", qos: .userInteractive)
    private let send: (StreamPacket) throws -> Void
    private var voice = VoiceSender()
    private let video: VideoSender?, encoder: VideoEncoder?
    private var waiting: [StreamPacket] = [], done = false, encoding = false
    private let started = Date()
    /// What the encoder aims at now.
    var bitRate: Int { queue.sync { video?.bitRate ?? 0 } }

    /// `video` needs a destination that can carry it: one person, never the public room.
    init(video withVideo: Bool, send: @escaping (StreamPacket) throws -> Void) {
        self.send = send
        video = withVideo ? VideoSender(send: send) : nil
        encoder = withVideo ? VideoEncoder(bitRate: 60_000) : nil
    }
    func add(_ samples: [Float]) {
        queue.async {
            if self.done { return }
            for p in self.voice.add(samples) { self.post(p) }
        }
    }
    func add(_ picture: CVPixelBuffer) {
        queue.async {
            // Leaving out a picture before it is encoded costs nothing; leaving out an encoded one costs a key frame.
            guard !self.done, !self.encoding, let video = self.video, !video.busy, let encoder = self.encoder else { return }
            encoder.bitRate = video.bitRate
            self.encoding = encoder.encode(picture, at: CMTime(seconds: Date().timeIntervalSince(self.started), preferredTimescale: 1000), key: video.needsKey) { frame, key in
                self.queue.async {
                    self.encoding = false
                    guard !self.done, let frame else { return }
                    video.add(frame, key: key)
                    self.pump()
                }
            }
        }
    }
    private func pump() {
        guard !done, video?.busy == true else { return }
        queue.asyncAfter(deadline: .now() + .milliseconds(20)) {
            if self.done { return }
            self.video?.pump()
            self.pump()
        }
    }
    func keyRequested(for stream: UInt16) { queue.async { if self.video?.stream == stream { self.video?.keyRequested() } } }

    func finish() {
        queue.async {
            if self.done { return }
            self.done = true
            let last = [self.voice.finish(), self.video?.finish()].compactMap { $0 }
            // Spread out, so that one moment of bad reception does not take all three.
            for i in 0..<3 { self.queue.asyncAfter(deadline: .now() + .milliseconds(40 * i)) { last.forEach(self.post) } }
        }
    }
    /// Voice from before encryption is set up is kept for a second.
    private func post(_ p: StreamPacket) {
        waiting = (waiting + [p]).suffix(20)
        while let p = waiting.first {
            do { try send(p) } catch let e as MeshError where e == .noSession { return } catch {}
            waiting.removeFirst()
        }
    }
}

/// Live voice, video and typing in every chat: who is talking, what may be played aloud, and our own turn.
@MainActor @Observable
final class Live {
    nonisolated static let topic = "live/public"
    struct Talker: Equatable { let person: PeerID; let name: String; let stream: UInt16; var last = Date(); var aloud = false; let began = Date() }
    struct Typing { let stream: UInt16; var sequence: UInt16; var text: String; var last = Date()
        /// After two seconds without a change the person is thinking, or gone.
        var fresh: Bool { Date().timeIntervalSince(last) < 2 }
    }

    /// The chat whose walkie-talkie is on the screen.
    private(set) var screen: String?
    private var programTarget: ProgramInfo?
    var programScreen: Bool { programTarget != nil }
    let programMicrophone = ProgramMicrophone()
    let reader = ProgramSpeech()
    var canReadAnswer: Bool {
        visible && !talking && !programScreen && !Recorder.busy && !talkers.values.contains(where: \.aloud)
    }
    enum ProgramLink { case connecting, ready, unavailable }
    private(set) var programLink = ProgramLink.connecting
    @ObservationIgnored private var connecting: Task<Void, Never>?
    /// Who has the floor in each chat. Others who talk at the same time are not heard.
    private(set) var talkers: [String: Talker] = [:]
    private(set) var typing: [String: Typing] = [:]
    /// The button is held down.
    private(set) var talking = false
    /// The microphone delivers, so what is said now is sent.
    private(set) var onAir = false
    private(set) var level: Float = 0
    private(set) var picture: CGImage?
    private(set) var preview: CGImage?
    private(set) var listening: Set<String> = []
    var problem: String?
    var camera = false { didSet { if camera != oldValue { setCamera() } } }
    var liveTyping = false { didSet { if !liveTyping { endTyping() } } }

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private let audio = AudioPipe()
    @ObservationIgnored private var over: [PeerID: [UInt16]] = [:] // streams that ended, whose last packets may still come
    @ObservationIgnored private var transmission: Transmission?
    @ObservationIgnored private var recording: ProgramRecording?
    @ObservationIgnored private var programTurn: ProgramVoice?
    @ObservationIgnored private var frames: FrameSource?
    @ObservationIgnored private var video: (stream: UInt16, assembler: FrameAssembler, decoder: VideoDecoder, asked: Date, last: Date)?
    @ObservationIgnored private var shown = (count: 0, since: Date()) // pictures of this video
    @ObservationIgnored private var turn = (kind: "voice", began: Date()) // ours
    @ObservationIgnored private var awaySince: [String: Date] = [:]
    @ObservationIgnored private var housekeeping: Timer?
    @ObservationIgnored private var typed: (stream: UInt16, sequence: UInt16, sent: Date)?
    @ObservationIgnored private var typingTask: Task<Void, Never>?
    static let patience: TimeInterval = 600 // "Keep listening" ends when the person has been away this long

    init() {
        audio.onEnd = { [weak self] s in Task { @MainActor in self?.played(s) } }
        audio.onLevel = { [weak self] l in Task { @MainActor in if self?.talking == false { self?.level = l } } }
        audio.onInterruption = { [weak self] in Task { @MainActor in self?.interrupted() } }
    }
    private var mesh: Messenger? { model?.mesh }

    // MARK: The screen

    func showing(_ info: ProgramInfo) -> Bool {
        screen == info.id.hex && programTarget == info
    }
    func open(_ chat: String, program: ProgramInfo? = nil) {
        if let program {
            guard program.id.hex == chat, program.openAIVoice, model?.programs.allows(program) == true else { return }
            guard !showing(program) else { return }
            programMicrophone.refresh()
        }
        reader.stop()
        if screen != nil && (screen != chat || programTarget != program) { close() }
        screen = chat
        programTarget = program
        if visible && (!programScreen || programMicrophone.state == .ready) { audio.open() }
        if let program { connect(program) }
        else if let p = PeerID(chat), model?.secured.contains(p) == false { try? mesh?.datagram(Data(), to: p) }
        watch()
    }

    /// A short first turn can end before the link is encrypted. Check with an
    /// empty packet before offering the mic, without queuing any speech or photo.
    func connect(_ info: ProgramInfo) {
        guard showing(info), model?.programs.allows(info) == true, let mesh else { return }
        connecting?.cancel()
        programLink = .connecting
        guard visible else { return }
        connecting = Task { [weak self] in
            for _ in 0..<32 {
                guard !Task.isCancelled, self?.showing(info) == true, self?.visible == true else { return }
                if (try? mesh.datagram(Data(), to: info.id)) != nil {
                    self?.programLink = .ready
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            if !Task.isCancelled { self?.programLink = .unavailable }
        }
    }

    func close(program: ProgramInfo? = nil) {
        if let program, !showing(program) { return }
        connecting?.cancel()
        connecting = nil
        stopTalking()
        camera = false
        liveTyping = false
        endVideo()
        screen = nil
        programTarget = nil
        audio.close()
        silence()
    }
    /// False while the app is in the background.
    @ObservationIgnored var visible = true {
        didSet {
            if !visible { reader.stop() }
            guard visible != oldValue, screen != nil else { return }
            if visible {
                if let programTarget {
                    guard model?.programs.allows(programTarget) == true else { close(); return }
                    programMicrophone.refresh()
                    connect(programTarget)
                }
                if !programScreen || programMicrophone.state == .ready { audio.open() }
                setCamera()
            } else {
                connecting?.cancel()
                stopTalking()
                frames?.stop()
                audio.close()
                silence()
            }
        }
    }
    private func interrupted() { reader.stop(); stopTalking(); silence() }
    /// The sound has stopped. The next packet starts it again, if it still may.
    private func silence() {
        for k in talkers.keys { talkers[k]?.aloud = false }
        level = 0
    }

    func keepListening(_ chat: String, _ on: Bool) {
        if on { listening.insert(chat); inRange() } else { listening.remove(chat) }
        watch()
    }
    private func listens(_ chat: String) -> Bool {
        listening.contains(chat) && awaySince[chat].map { Date().timeIntervalSince($0) < Self.patience } ?? true
    }
    /// Somebody came or went.
    func inRange() {
        for c in listening {
            let here = PeerID(c).map { model?.peers[$0] != nil } ?? (model?.peers.isEmpty == false)
            if !listens(c) { listening.remove(c); awaySince[c] = nil }
            else if here { awaySince[c] = nil }
            else if awaySince[c] == nil { awaySince[c] = Date() }
        }
        if let p = screen.flatMap(PeerID.init), model?.peers[p] == nil { stopTalking() }
    }
    /// Only a chat on the screen, or one that the user chose, may make this phone speak.
    private func mayPlay(_ chat: String) -> Bool { (screen == chat && visible) || listens(chat) }

    // MARK: Receiving

    func received(_ p: StreamPacket, from person: PeerID, name: String, in chat: String) {
        switch p.codec {
        case .opus: voice(p, person, name, chat)
        case .h264 where chat != Conversation.publicID && screen == chat && visible: picture(p, person)
        case .text where chat != Conversation.publicID: typing(p, chat)
        case .control where p.data.first == 1: transmission?.keyRequested(for: p.stream)
        default: break
        }
    }
    private func voice(_ p: StreamPacket, _ person: PeerID, _ name: String, _ chat: String) {
        if over[person]?.contains(p.stream) == true { return }
        if let t = talkers[chat], t.person != person || t.stream != p.stream {
            if t.person != person { return } // the first one has the floor
            over[person] = ((over[person] ?? []) + [t.stream]).suffix(4)
            talkers[chat] = Talker(person: person, name: name, stream: p.stream, aloud: t.aloud) // a new turn of the same person
            if t.aloud { audio.play(VoiceReceiver(stream: p.stream)) }
            record("call in voice ended \(since(t.began))")
            record("call in voice talking 0")
        }
        if talkers[chat] == nil {
            talkers[chat] = Talker(person: person, name: name, stream: p.stream)
            record("call in voice talking 0")
            if !mayPlay(chat) { model?.missed(name, person, in: chat) }
            watch()
        }
        talkers[chat]?.last = Date()
        let free = !talking && !Recorder.busy && !talkers.contains { $0.key != chat && $0.value.aloud }
        if talkers[chat]?.aloud == false && free && mayPlay(chat) {
            reader.stop()
            Player.shared.stop()
            talkers[chat]?.aloud = true
            audio.play(VoiceReceiver(stream: p.stream))
        }
        if talkers[chat]?.aloud == true { audio.push(p) } else if p.flags.contains(.end) { finish(chat) }
    }
    private func played(_ stream: UInt16) {
        if let c = talkers.first(where: { $0.value.stream == stream && $0.value.aloud })?.key { finish(c) }
    }
    private func finish(_ chat: String) {
        guard let t = talkers.removeValue(forKey: chat) else { return }
        record("call in voice ended \(since(t.began))")
        over[t.person] = ((over[t.person] ?? []) + [t.stream]).suffix(4)
        if t.aloud { audio.stopPlaying() }
        if !talking { level = 0 }
    }

    private func since(_ d: Date) -> Int { Int(Date().timeIntervalSince(d) * 1000) }

    private func picture(_ p: StreamPacket, _ person: PeerID) {
        if over[person]?.contains(p.stream) == true { return }
        if video?.stream != p.stream { endVideo(); video = (p.stream, FrameAssembler(), VideoDecoder(), .distantPast, Date()) }
        video?.last = Date()
        if p.flags.contains(.end) {
            over[person] = ((over[person] ?? []) + [p.stream]).suffix(4)
            endVideo()
            return
        }
        if let frame = video?.assembler.add(p), video?.decoder.decode(frame, done: { [weak self] b in
            guard let image = CGImage.from(b) else { return }
            Task { @MainActor in if self?.video?.stream == p.stream { self?.show(image) } }
        }) == false { video?.assembler.reject() }
        if let v = video, v.assembler.needsKey, Date().timeIntervalSince(v.asked) > 1 {
            video?.asked = Date()
            try? mesh?.send(StreamPacket(codec: .control, stream: p.stream, sequence: 0, data: Data([1])), to: person)
        }
        watch()
    }
    private func show(_ image: CGImage) {
        if shown.count == 0 { shown.since = Date(); record("call in video talking 0") }
        shown.count += 1
        picture = image
    }
    private func endVideo() {
        if shown.count > 0 { record("call in video ended \(since(shown.since)), \(shown.count) pictures") }
        shown.count = 0
        video = nil
        picture = nil
    }
    func clearIncomingTyping() { typing.removeAll() }
    private func typing(_ p: StreamPacket, _ chat: String) {
        // Fragments and rolling tails cannot be reliably checked for a phrase.
        // With a word list, wait for the complete message and filter it once.
        guard model?.mutedWords.isEmpty != false else { return }
        if let t = typing[chat], t.stream == p.stream, Int16(bitPattern: p.sequence &- t.sequence) <= 0 { return }
        if over[PeerID(chat)!]?.contains(p.stream) == true { return }
        if p.flags.contains(.end) {
            over[PeerID(chat)!] = ((over[PeerID(chat)!] ?? []) + [p.stream]).suffix(4)
            typing[chat] = nil
        } else {
            typing[chat] = Typing(stream: p.stream, sequence: p.sequence, text: String(decoding: p.data, as: UTF8.self))
            watch()
        }
    }
    /// The finished message has arrived.
    func messageArrived(in chat: String) { typing[chat] = nil }

    /// Streams also end without a last packet, when somebody walks away.
    private func watch() {
        if housekeeping != nil { return }
        housekeeping = .scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in Task { @MainActor [weak self] in self?.tidy() } }
    }
    private func tidy() {
        let now = Date()
        for (c, t) in talkers where now.timeIntervalSince(t.last) > (t.aloud ? 4 : 2) { finish(c) } // sound that plays ends by itself before that
        for (c, t) in typing where now.timeIntervalSince(t.last) > 30 { typing[c] = nil }
        if let v = video, now.timeIntervalSince(v.last) > 2 { endVideo() }
        inRange()
        if talkers.isEmpty && typing.isEmpty && video == nil && listening.isEmpty { housekeeping?.invalidate(); housekeeping = nil }
    }

    // MARK: Talking

    var canTalk: Bool {
        guard let s = screen, talkers[s] == nil || talking else { return false }
        return PeerID(s).map { model?.peers[$0] != nil } ?? true
    }
    @discardableResult func startTalking() -> Bool {
        guard !talking, canTalk, visible, let chat = screen, let mesh, !programScreen else { return false }
        #if !targetEnvironment(simulator)
        switch AVAudioApplication.shared.recordPermission {
        case .undetermined: AVAudioApplication.requestRecordPermission { _ in }; return false
        case .denied: problem = "Allow the microphone for Mesh in Settings to talk."; return false
        default: break
        }
        #endif
        let send: (StreamPacket) throws -> Void
        if let p = PeerID(chat) {
            send = { try mesh.send($0, to: p) }
        } else {
            send = { try mesh.publish($0, topic: Self.topic) }
        }
        talking = true
        reader.stop()
        Player.shared.stop()
        let t = Transmission(video: camera && PeerID(chat) != nil, send: send)
        transmission = t
        turn = (camera && PeerID(chat) != nil ? "video" : "voice", Date())
        record("call out \(turn.kind) talking 0")
        #if targetEnvironment(simulator)
        let source: VoiceSource = Tone()
        #else
        let source: VoiceSource = Microphone()
        #endif
        audio.record(source) { [weak self] samples in
            t.add(samples)
            let l = Voice.level(samples)
            Task { @MainActor in self?.hears(l, t) }
        }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if talking, transmission === t, !onAir { record("call out \(turn.kind) failed \(since(turn.began))"); stopTalking(); problem = "The microphone isn't available right now." }
        }
        return true
    }

    @discardableResult func startProgramVoice(_ info: ProgramInfo, photo: Data?) -> Bool {
        guard !talking, canTalk, visible, showing(info), programLink == .ready, let model, model.active, !Recorder.busy,
              model.programs.allows(info), model.programs.exchanges[info.id]?.active != true,
              photo == nil || (info.camera && info.captions), let source = programMicrophone.source() else { return false }
        let input = ProgramRecording(info: info, photo: photo)
        recording = input
        talking = true
        turn = ("voice", Date())
        reader.stop()
        Player.shared.stop()
        audio.record(source, failed: { [weak self, weak input] in
            Task { @MainActor in if let input { self?.microphoneFailed(input) } }
        }) { [weak self, weak input] samples in
            guard let input, input.add(samples) else { return }
            let level = Voice.level(samples)
            Task { @MainActor in self?.sendVoice(input, level: level) }
        }
        Task { [weak self, weak input] in
            try? await Task.sleep(for: .milliseconds(1500))
            if let input, self?.onAir == false { self?.microphoneFailed(input) }
            try? await Task.sleep(for: .milliseconds(28500))
            if let input, self?.recording === input { self?.stopTalking() }
        }
        return true
    }

    private func microphoneFailed(_ input: ProgramRecording) {
        guard recording === input else { return }
        stopTalking()
        programMicrophone.unavailable()
    }

    private func sendVoice(_ input: ProgramRecording, level: Float) {
        guard recording === input else { return }
        let info = input.info
        guard visible, showing(info), let model, model.active, model.programs.allows(info), let mesh else {
            stopTalking()
            return
        }
        if transmission == nil {
            guard let ticket = model.programs.beginVoice(to: info.id, model: model, photo: input.photo) else {
                stopTalking()
                return
            }
            programTurn = ticket
            let output = Transmission(video: false) { packet in
                try mesh.datagram(ProgramInfo.voiceDatagram(packet, id: ticket.id, photo: ticket.photo), to: ticket.peer)
            }
            transmission = output
            input.begin(output)
        }
        if let transmission { hears(level, transmission) }
    }

    private func hears(_ l: Float, _ t: Transmission) {
        guard talking, transmission === t else { return }
        if !onAir { onAir = true; UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        level = l
    }
    func stopTalking() {
        guard talking else { return }
        record("call out \(turn.kind) ended \(since(turn.began))")
        recording = nil
        audio.stopRecording()
        transmission?.finish()
        transmission = nil
        if let programTurn {
            model?.programs.released(programTurn, hasAudio: onAir)
            self.programTurn = nil
        }
        talking = false
        onAir = false
        level = 0
    }

    private func setCamera() {
        frames?.stop()
        frames = nil
        preview = nil
        guard camera else { return }
        #if targetEnvironment(simulator)
        let source: FrameSource = TestPicture()
        #else
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined: AVCaptureDevice.requestAccess(for: .video) { ok in Task { @MainActor [weak self] in if ok { self?.setCamera() } else { self?.camera = false } } }; return
        case .authorized: break
        default: problem = "Allow the camera for Mesh in Settings to send video."; camera = false; return
        }
        let source: FrameSource = Camera()
        #endif
        frames = source
        source.start { [weak self] b in
            let image = CGImage.from(b)
            Task { @MainActor in
                guard let self, self.frames === source else { return }
                self.preview = image
                self.transmission?.add(b)
            }
        }
    }
    func flipCamera() { frames?.flip() }

    // MARK: Typing

    /// Call with the whole text whenever it changes.
    func typed(_ text: String) {
        guard liveTyping, let p = screen.flatMap(PeerID.init) else { return }
        if text.isEmpty { endTyping(); return }
        typingTask?.cancel()
        let wait = max(0, 0.2 - Date().timeIntervalSince(typed?.sent ?? .distantPast))
        typingTask = Task {
            try? await Task.sleep(for: .seconds(wait))
            if Task.isCancelled { return }
            sendTyped(text, to: p)
            // Once more after a pause, in case the last change got lost.
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { sendTyped(text, to: p) }
        }
    }
    private func sendTyped(_ text: String, to p: PeerID) {
        // After two seconds the other side takes the stream for finished.
        if typed.map({ Date().timeIntervalSince($0.sent) > 1.8 }) ?? true { typed = (.random(in: 0...UInt16.max), 0, Date()) }
        guard let t = typed else { return }
        try? mesh?.send(StreamPacket(codec: .text, flags: t.sequence == 0 ? .start : [], stream: t.stream, sequence: t.sequence, data: Self.tail(text)), to: p)
        typed = (t.stream, t.sequence &+ 1, Date())
    }
    private func endTyping() {
        typingTask?.cancel()
        guard let t = typed, let p = screen.flatMap(PeerID.init) else { return }
        typed = nil
        for _ in 0..<3 { try? mesh?.send(StreamPacket(codec: .text, flags: .end, stream: t.stream, sequence: t.sequence), to: p) }
    }
    /// The end of the text, as much as fits in a packet, cut between characters.
    nonisolated static func tail(_ text: String) -> Data {
        var n = 0
        let kept = text.reversed().prefix { n += $0.utf8.count; return n <= StreamPacket.maxData }
        return Data(String(kept.reversed()).utf8)
    }
}
