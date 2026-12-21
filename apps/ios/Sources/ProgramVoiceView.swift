import BluetoothMessaging
import SwiftUI

struct ProgramVoiceView: View {
    let info: ProgramInfo
    @Binding var photo: Data?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var camera = false
    @GestureState private var held = false
    @State private var began = Date()

    private var live: Live { model.live }
    private var peer: PeerID { info.id }
    private var mic: ProgramMicrophone { live.programMicrophone }
    private var speaking: Bool { live.talkers[peer.hex]?.aloud == true }
    private var call: ProgramExchange? { model.programs.exchanges[peer] }
    private var enabled: Bool {
        phase == .active && !camera && live.showing(info) && live.canTalk && !speaking && call?.active != true
    }
    private var status: String {
        if live.talking { return live.onAir ? "Listening" : "Starting microphone…" }
        if speaking { return "Speaking" }
        if call?.sendingPhoto == true { return "Sending photo…" }
        if call?.active == true { return call?.stage == .streaming ? "Answering…" : "Waiting for a reply…" }
        if model.peers[peer] == nil { return "Out of reach" }
        switch mic.state {
        case .needsAccess: return "Set up your microphone"
        case .asking: return "Waiting for permission…"
        case .denied: return "Microphone access is off"
        case .unavailable: return "Microphone unavailable"
        case .ready:
            switch live.programLink {
            case .connecting: return "Connecting…"
            case .unavailable: return "Couldn’t connect"
            case .ready: return "Ready to talk"
            }
        }
    }

    private var hint: String {
        switch mic.state {
        case .needsAccess, .asking:
            return "Allow microphone access, then hold to talk. Giving permission won’t start recording."
        case .denied:
            return "Turn on Microphone for Mesh in Settings. Return here and hold to talk."
        case .unavailable:
            return "Check your headset or end any other call, then try again."
        case .ready:
            if live.programLink == .unavailable { return "Move closer to the program or a relay, then try again." }
            return photo != nil
                ? "Hold to send this photo with your voice to OpenAI. Bluetooth encryption ends at the program."
                : "Voice goes to OpenAI. Bluetooth encryption ends at the program."
        }
    }

    var body: some View {
        NavigationStack {
            if info.openAIVoice && model.programs.allows(info) {
                GeometryReader { area in
                    // Keep both the transcript and microphone usable on short, wide screens.
                    if area.size.height < 440 && area.size.width >= 540 {
                        HStack(spacing: 0) {
                            conversation(compact: true)
                            Divider()
                            controls(compact: true).frame(width: min(360, area.size.width * 0.51))
                        }
                    } else {
                        let compact = type.isAccessibilitySize || area.size.height < 565
                        VStack(spacing: 0) {
                            conversation(compact: compact)
                            controls(compact: compact)
                        }
                    }
                }
                .accessibilityHidden(camera)
                .navigationTitle("Voice").navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbar { Button("Done") { dismiss() }.disabled(live.talking) }
                .interactiveDismissDisabled(live.talking)
                .onAppear { activate() }
                .onDisappear { live.close(program: info) }
                .onChange(of: phase) { _, phase in
                    if phase == .active { activate() } else { live.close(program: info) }
                }
                .onChange(of: call?.id) {
                    if let call, call.voice, call.photo == photo { photo = nil }
                }
                .onChange(of: call?.stage) { _, stage in if stage == .failed { stop() } }
                .alert("Voice", isPresented: Binding(get: { live.problem != nil }, set: { if !$0 { live.problem = nil } })) {
                    Button("OK") {}
                } message: { Text(live.problem ?? "") }
                .fullScreenCover(isPresented: $camera, onDismiss: activate) { ProgramCamera(photo: $photo) }
            } else {
                ContentUnavailableView("Voice unavailable", systemImage: "mic.slash")
                    .toolbar { Button("Done") { dismiss() } }
            }
        }
    }

    @ViewBuilder private func conversation(compact: Bool) -> some View {
        if let call, call.voice {
            ProgramFeed(call: call) { _ in ProgramTurn(turn: call, name: info.name) }
        } else {
            GeometryReader { area in
                ScrollView {
                    VStack(spacing: compact ? 8 : 14) {
                        ProgramMark(size: compact ? 48 : 70)
                        Text(info.name).font(compact ? .headline : .title.bold())
                        Text("Hold to speak for up to 30 seconds. Release to hear the reply.")
                            .foregroundStyle(Color.meshDetail)
                    }.multilineTextAlignment(.center).padding(compact ? 12 : 24)
                        .frame(maxWidth: 410, minHeight: area.size.height).frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func controls(compact: Bool) -> some View {
        VStack(spacing: compact ? 8 : 14) {
            // Give the waveform one VoiceOver stop with its status and remaining time.
            VStack(spacing: compact ? 8 : 14) {
                if mic.state == .ready || speaking {
                    VoiceWave(level: live.level, input: live.talking, active: live.onAir || speaking)
                        .frame(height: compact ? 38 : 82)
                } else {
                    Image(systemName: mic.state == .needsAccess ? "mic" : "mic.slash")
                        .font(.title2).foregroundStyle(.tint).frame(width: 42, height: 42)
                        .background(.tint.opacity(0.1), in: .circle).accessibilityHidden(true)
                }
                HStack {
                    Text(status).font(.headline).multilineTextAlignment(.center)
                    if live.talking {
                        TimelineView(.periodic(from: began, by: 1)) { tick in
                            Text("\(max(0, 30 - Int(tick.date.timeIntervalSince(began))))s")
                                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            }.accessibilityElement(children: .combine)
            HStack(spacing: 12) {
                if let photo {
                    ProgramAttachment(photo: photo) { self.photo = nil }.disabled(live.talking)
                } else if info.camera && info.captions && mic.state == .ready {
                    Button { camera = true } label: {
                        Image(systemName: "camera.fill").font(.title2).frame(width: 62, height: 62)
                            .background(.tint.opacity(0.10), in: .circle)
                    }.accessibilityLabel("Camera").accessibilityIdentifier("program-voice-camera")
                        .disabled(!enabled || live.talking)
                }
                switch mic.state {
                case .ready:
                    switch live.programLink {
                    case .ready: hold
                    case .connecting: ProgressView().frame(maxWidth: .infinity, minHeight: 62)
                    case .unavailable:
                        setup("Try again", "arrow.clockwise", id: "program-voice-reconnect") { live.connect(info) }
                    }
                case .asking: ProgressView().frame(maxWidth: .infinity, minHeight: 62)
                case .needsAccess:
                    setup("Enable microphone", "mic.fill", id: "program-enable-microphone") { mic.request() }
                case .denied:
                    setup("Open Settings", "gear", id: "program-microphone-settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                case .unavailable:
                    setup("Try again", "arrow.clockwise", id: "program-microphone-retry") { mic.refresh() }
                }
            }
            Text(hint).font(.footnote).foregroundStyle(Color.meshDetail).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(.horizontal, compact ? 14 : 20).padding(.vertical, compact ? 8 : 20).frame(maxWidth: 520)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge).fixedSize(horizontal: false, vertical: true)
    }

    private func setup(_ title: String, _ icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.headline).multilineTextAlignment(.center)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 62)
                .foregroundStyle(Color(.systemBackground)).background(Color.accentColor, in: .capsule)
        }.buttonStyle(.plain).accessibilityIdentifier(id)
    }

    private func activate() {
        guard phase == .active, !camera else { return }
        live.open(peer.hex, program: info)
    }

    private func start() {
        guard enabled, live.startProgramVoice(info, photo: photo) else { return }
        began = Date()
    }

    private func stop() { if live.showing(info) { live.stopTalking() } }

    private var hold: some View {
        Label(live.talking ? "Release to finish" : "Hold to talk", systemImage: live.talking ? "waveform" : "mic.fill")
            .font(.headline).foregroundStyle(live.talking ? .white : Color(.systemBackground))
            .frame(maxWidth: .infinity, minHeight: 62)
            .background(live.talking ? Color.red : enabled ? Color.accentColor : Color.secondary.opacity(0.45), in: .capsule)
            .contentShape(.capsule)
            .gesture(DragGesture(minimumDistance: 0).updating($held) { _, down, _ in down = true })
            .onChange(of: held) { _, down in if down { start() } else { stop() } }
            .onDisappear { stop() }
            .accessibilityElement().accessibilityAddTraits(.isButton).accessibilityIdentifier("program-microphone")
            .accessibilityLabel(live.talking ? "Stop talking" : "Hold to talk")
            .accessibilityHint("Double tap to start speaking, and again to stop")
            .accessibilityAction { if live.talking { stop() } else { start() } }
            .disabled(!enabled && !live.talking)
    }
}

private struct VoiceWave: View {
    let level: Float
    let input: Bool
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: still || !active)) { tick in
            let phase = active && !still ? tick.date.timeIntervalSinceReferenceDate * 7 : 0
            let color: Color = input ? .red : .accentColor
            Canvas { context, size in
                let step = size.width / 39
                for i in 0..<39 {
                    let x = CGFloat(i) + 0.5
                    let envelope = sin(.pi * x / 39)
                    let wave = abs(sin(x * 0.61 + phase) * cos(x * 0.14 - phase * 0.45))
                    let energy = active ? 0.12 + Double(level) * 0.88 : 0.52
                    let h = min(size.height, 5 + (size.height - 5) * envelope * (0.2 + 0.8 * wave) * energy)
                    let rect = CGRect(x: step * (x - 0.26), y: (size.height - h) / 2, width: step * 0.52, height: h)
                    context.fill(Path(roundedRect: rect, cornerRadius: step), with: .color(color.opacity(0.25 + 0.75 * envelope)))
                }
            }.accessibilityHidden(true)
        }.accessibilityHidden(true)
    }
}
