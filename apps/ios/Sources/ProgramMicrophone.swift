import AVFoundation
import Observation

/// Granting access and starting a recording are separate actions. The permission
/// callback has no reference to a peer, an attachment or a recording.
@MainActor @Observable
final class ProgramMicrophone {
    enum State { case needsAccess, asking, denied, unavailable, ready }
    private(set) var state = State.needsAccess

    #if targetEnvironment(simulator)
    // Simulator exercises use synthesized audio only, including the first-use flow.
    private var fixture = UserDefaults.standard.string(forKey: "programMicrophone")
    private var permission: State {
        switch fixture {
        case "ask", "decline": .needsAccess
        case "denied": .denied
        default: .ready
        }
    }
    #else
    private var permission: State {
        switch AVAudioApplication.shared.recordPermission {
        case .undetermined: .needsAccess
        case .denied: .denied
        case .granted: .ready
        default: .unavailable
        }
    }
    #endif

    func refresh() {
        if state != .asking { state = permission }
    }

    func request() {
        guard state == .needsAccess else { return }
        state = .asking
        #if targetEnvironment(simulator)
        fixture = fixture == "decline" ? "denied" : nil
        state = permission
        #else
        AVAudioApplication.requestRecordPermission { [weak self] granted in
            Task { @MainActor in self?.state = granted ? .ready : .denied }
        }
        #endif
    }

    func unavailable() { state = .unavailable }

    func source() -> VoiceSource? {
        guard state == .ready else { return nil }
        guard permission == .ready else { refresh(); return nil }
        #if targetEnvironment(simulator)
        if fixture == "unavailable" {
            fixture = nil
            return MissingMicrophone()
        }
        return Tone()
        #else
        return Microphone()
        #endif
    }
}

#if targetEnvironment(simulator)
private final class MissingMicrophone: VoiceSource {
    func start(_ receive: @escaping ([Float]) -> Void) -> Bool { false }
    func stop() {}
}
#endif

/// A tap or a failed mic must not send an attachment. Keep the opening 240 ms
/// local until the user has held long enough to speak. Include those first
/// syllables in the turn and keep encoding off the main thread.
final class ProgramRecording: @unchecked Sendable {
    static let minimumSamples = Voice.frame * Voice.framesPerPacket * 4
    let info: ProgramInfo
    let photo: Data?
    private let lock = NSLock()
    private var initial: [Float] = []
    private var output: Transmission?

    init(info: ProgramInfo, photo: Data?) {
        self.info = info
        self.photo = photo
    }

    func add(_ samples: [Float]) -> Bool {
        guard !samples.isEmpty else { return false }
        return lock.withLock {
            if let output { output.add(samples); return true }
            // A busy user interface must never cause an unbounded audio backlog.
            initial.append(contentsOf: samples.prefix(Int(Voice.rate) - initial.count))
            return initial.count >= Self.minimumSamples
        }
    }

    func begin(_ transmission: Transmission) {
        lock.withLock {
            output = transmission
            transmission.add(initial)
            initial = []
        }
    }
}
