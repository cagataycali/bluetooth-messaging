import AVFoundation
import BluetoothMessaging

/// Where live voice comes from: the microphone, or a tone in the simulator and in tests.
protocol VoiceSource: AnyObject {
    /// Delivers 16 kHz mono samples until `stop`. False if there is no sound to be had.
    func start(_ receive: @escaping ([Float]) -> Void) -> Bool
    func stop()
}

final class Microphone: VoiceSource {
    private var engine: AVAudioEngine?

    func start(_ receive: @escaping ([Float]) -> Void) -> Bool {
        let e = AVAudioEngine() // a new one each time, because the route may have changed since
        let f = e.inputNode.outputFormat(forBus: 0)
        guard f.sampleRate > 0, f.channelCount > 0 else { return false }
        let convert = Resampler()
        e.inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { b, _ in receive(convert(b)) }
        guard (try? e.start()) != nil else { e.inputNode.removeTap(onBus: 0); return false }
        engine = e
        return true
    }
    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }
}

/// Converts whatever the hardware delivers to 16 kHz mono.
final class Resampler {
    private var converter: AVAudioConverter?
    func callAsFunction(_ b: AVAudioPCMBuffer) -> [Float] {
        if converter?.inputFormat != b.format { converter = AVAudioConverter(from: b.format, to: Voice.pcm) }
        let room = AVAudioFrameCount(Double(b.frameLength) * Voice.rate / b.format.sampleRate) + 64
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: Voice.pcm, frameCapacity: room), converter.feed(b, into: out) else { return [] }
        return Voice.samples(out)
    }
}

/// Speech-like test sound: a low hum that swells four times a second.
final class Tone: VoiceSource {
    private var timer: DispatchSourceTimer?
    private var n = 0
    static func samples(from n: Int, count: Int) -> [Float] {
        (n..<n + count).map { i in
            let t = Double(i) / Voice.rate
            return Float((0.3 * sin(2 * .pi * 180 * t) + 0.15 * sin(2 * .pi * 900 * t)) * (0.55 - 0.45 * cos(2 * .pi * 4 * t)))
        }
    }
    func start(_ receive: @escaping ([Float]) -> Void) -> Bool {
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        t.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            receive(Self.samples(from: self.n, count: Voice.frame))
            self.n += Voice.frame
        }
        t.resume()
        timer = t
        return true
    }
    func stop() { timer?.cancel(); timer = nil }
}

/// Everything that touches the audio hardware. It works on its own queue, so that a busy screen cannot interrupt speech.
final class AudioPipe: @unchecked Sendable {
    private enum Use { case none, screen, background }
    private let queue = DispatchQueue(label: "live-audio", qos: .userInteractive)
    private let session = AVAudioSession.sharedInstance()
    private var use = Use.none, wanted = Use.none
    private var engine: AVAudioEngine?
    private(set) var node: AVAudioPlayerNode?
    private var receiver: VoiceReceiver?, following: VoiceReceiver?
    private var scheduled = 0, round = 0
    private var source: VoiceSource?
    private var observers: [NSObjectProtocol] = []
    private let silent = UserDefaults.standard.bool(forKey: "silent") // for automated tests

    /// iOS gave the audio to somebody else, e.g. a call, or the headphones were pulled out.
    var onInterruption: @Sendable () -> Void = {}
    /// A stream has been played to its end.
    var onEnd: @Sendable (UInt16) -> Void = { _ in }
    /// How loud the sound is that plays now.
    var onLevel: @Sendable (Float) -> Void = { _ in }

    init() {
        func on(_ n: Notification.Name, _ f: @escaping (AudioPipe, Notification) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: nil) { [weak self] note in
                self?.queue.async { if let self { f(self, note) } }
            })
        }
        on(AVAudioSession.interruptionNotification) { me, n in
            let ended = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.ended.rawValue
            if ended { if me.wanted == .screen { me.activate(.screen) } } else { me.giveUp() }
        }
        on(AVAudioSession.mediaServicesWereResetNotification) { me, _ in
            me.giveUp()
            if me.wanted == .screen { me.activate(.screen) }
        }
        on(AVAudioSession.routeChangeNotification) { me, n in
            let why = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            // Without its headphones a phone in a pocket must not go on talking aloud.
            if why == .oldDeviceUnavailable { if me.wanted == .screen { me.onInterruption() } else { me.giveUp() } }
        }
        // A new route can have another sample rate; the engine has stopped itself and needs to be set up again.
        on(.AVAudioEngineConfigurationChange) { me, n in
            if let e = n.object as? AVAudioEngine, e === me.engine { me.startOutput() }
        }
    }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// The walkie-talkie screen is visible: be ready to play at once.
    func open() { queue.async { self.wanted = .screen; self.activate(.screen) } }
    func close() { queue.async { self.wanted = .none; self.giveUp(tell: false) } }

    /// Play a stream, after the one that is playing.
    func play(_ r: VoiceReceiver) {
        queue.async {
            if self.use == .none { self.activate(self.wanted == .screen ? .screen : .background) }
            if self.receiver == nil { self.receiver = r } else { self.following = r }
            self.fill()
        }
    }
    func push(_ p: StreamPacket) { queue.async { [self.receiver, self.following].first { $0?.stream == p.stream }??.push(p) } }
    func stopPlaying() {
        queue.async {
            self.receiver = nil
            self.following = nil
            self.round += 1
            self.scheduled = 0
            self.node?.stop()
            self.node?.play()
            self.rest()
        }
    }

    func record(_ s: VoiceSource, failed: @escaping () -> Void = {}, _ receive: @escaping ([Float]) -> Void) {
        queue.async {
            self.receiver = nil
            self.following = nil
            if self.use != .screen { self.activate(.screen) }
            guard self.use == .screen, s.start(receive) else { failed(); return }
            self.source = s
        }
    }
    func stopRecording() { queue.async { self.source?.stop(); self.source = nil } }

    // MARK: On the queue

    private func activate(_ u: Use) {
        do {
            #if targetEnvironment(simulator)
            try session.setCategory(.playback, options: [.mixWithOthers]) // never opens the computer's microphone
            #else
            // In the background iOS only lets sound start that mixes with what plays already.
            if u == .screen { try session.setCategory(.playAndRecord, options: [.defaultToSpeaker, .allowBluetoothHFP, .duckOthers]) }
            else { try session.setCategory(.playback, options: [.duckOthers]) }
            try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            #endif
            try session.setActive(true)
            use = u
            startOutput()
        } catch { use = .none }
    }
    /// Without a visible screen the hardware is only held while somebody talks.
    private func rest() {
        queue.asyncAfter(deadline: .now() + 0.5) { if self.use == .background && self.receiver == nil { self.giveUp(tell: false) } }
    }

    private func giveUp(tell: Bool = true) {
        source?.stop()
        source = nil
        receiver = nil
        following = nil
        round += 1
        node?.stop()
        engine?.stop()
        engine = nil
        node = nil
        if use != .none { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
        use = .none
        if tell { onInterruption() }
    }
    private func startOutput() {
        round += 1
        scheduled = 0
        node?.stop()
        engine?.stop()
        engine = nil
        node = nil
        guard use != .none else { return }
        let e = AVAudioEngine(), n = AVAudioPlayerNode()
        e.attach(n)
        e.connect(n, to: e.mainMixerNode, format: Voice.pcm)
        if silent { e.mainMixerNode.outputVolume = 0 }
        guard (try? e.start()) != nil else { return }
        n.play()
        engine = e
        node = n
        fill()
    }
    /// Keep 40 to 100 ms ready for the hardware.
    private func fill() {
        while node != nil, let r = receiver, scheduled < 2 {
            switch r.next() {
            case .samples(let s):
                onLevel(Voice.level(s))
                for i in stride(from: 0, to: s.count, by: Voice.frame) { schedule(Array(s[i..<min(i + Voice.frame, s.count)])) }
            case .wait: schedule([Float](repeating: 0, count: Voice.frame))
            case .done:
                receiver = following
                following = nil
                if receiver == nil { onLevel(0); rest() }
                onEnd(r.stream)
            }
        }
    }
    private func schedule(_ s: [Float]) {
        scheduled += 1
        node?.scheduleBuffer(Voice.buffer(s), completionCallbackType: .dataConsumed) { [weak self, round] _ in
            self?.queue.async {
                guard let self, self.round == round else { return }
                self.scheduled -= 1
                self.fill()
            }
        }
    }
}
