import BluetoothMessaging
import SwiftUI

/// The walkie-talkie: live voice to one person or to everyone nearby, with small video and typing for one person.
struct TalkView: View {
    let id: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var opened = Date()
    @FocusState private var writing: Bool
    @GestureState private var held = false
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.verticalSizeClass) private var heightClass

    private var live: Live { model.live }
    private var chat: Conversation {
        return model.conversation(id) ?? Conversation(id: id, name: "")
    }
    private var peer: Peer? { chat.peer.flatMap { model.peers[$0] } }
    private var talker: Live.Talker? { live.talkers[id] }

    var body: some View {
        @Bindable var live = model.live
        NavigationStack {
            // Keep the switches in their own scroll area, clear of the microphone.
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 20) {
                            if !writing { stage }
                            words
                            options
                        }
                        .padding(16).frame(maxWidth: 560).frame(maxWidth: .infinity)
                        .id("top")
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: writing) { if writing { proxy.scrollTo("top", anchor: .top) } }
                }
                controls
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Walkie-talkie").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .interactiveDismissDisabled(live.talking)
            .alert("Walkie-talkie", isPresented: Binding(get: { live.problem != nil }, set: { if !$0 { live.problem = nil } })) {
                Button("OK") {}
            } message: { Text(live.problem ?? "") }
            .onAppear { live.open(id) }
            .onDisappear { live.close() }
            .onChange(of: text) { live.typed(text) }
            .onChange(of: live.liveTyping) { _, on in if on { live.typed(text) } else { text = "" } }
        }
    }

    // MARK: Who is there

    private var stage: some View {
        VStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                if let p = live.picture {
                    Image(decorative: p, scale: 1).resizable().scaledToFill().frame(width: 255, height: 340).clipShape(.rect(cornerRadius: 20)) // 3 by 4, like the pictures
                        .accessibilityElement().accessibilityLabel("Live video of \(chat.name)")
                } else {
                    face.padding(.vertical, 12).frame(maxWidth: live.preview == nil ? nil : .infinity)
                }
                if let p = live.preview { own(p) }
            }
            .frame(maxWidth: .infinity)
            VStack(spacing: 2) {
                Text(talker?.name ?? chat.name).font(.title2.bold()).minimumScaleFactor(0.7).multilineTextAlignment(.center)
                Text(chat.isPublic ? "\(model.peers.count) in range" : reach(peer)).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }
    private var face: some View {
        Avatar(name: talker?.name ?? chat.name, id: talker?.person.hex ?? id, size: 112)
            .background {
                Circle().stroke(Color.accentColor.opacity(talker == nil ? 0 : 0.5), lineWidth: 6)
                    .scaleEffect(1.1 + (still ? 0 : 0.18 * Double(talker == nil ? 0 : live.level)))
                    .animation(.easeOut(duration: 0.12), value: live.level)
            }
    }
    private func own(_ p: CGImage) -> some View {
        Image(decorative: p, scale: 1).resizable().scaledToFill().frame(width: 84, height: 112).clipShape(.rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(.systemBackground), lineWidth: 2))
            .overlay(alignment: .topTrailing) {
                Button("Switch camera", systemImage: "arrow.triangle.2.circlepath.camera.fill") { live.flipCamera() }
                    .labelStyle(.iconOnly).font(.system(size: 13)).foregroundStyle(.white).padding(7).background(.black.opacity(0.5), in: .circle).padding(4)
            }
            .padding(8)
            .accessibilityElement(children: .contain).accessibilityLabel("Your camera")
    }

    // MARK: What is typed

    /// Text that was sent while this screen is open, and what the other person is typing now.
    @ViewBuilder private var words: some View {
        let recent = chat.messages.filter { $0.kind == .text && $0.date > opened }.suffix(3)
        if !chat.isPublic && (!recent.isEmpty || live.typing[id] != nil) {
            VStack(spacing: 6) {
                ForEach(recent) { Bubble(message: $0, conversation: id, showAuthor: false, preview: .constant(nil)) }
                TypingBubble(id: id)
            }
        }
    }

    // MARK: Switches

    private var options: some View {
        @Bindable var live = model.live
        return VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                if !chat.isPublic {
                    option("Camera", "video", "Adds small live video while you talk.", $live.camera)
                    Divider().padding(.leading, type.isAccessibilitySize ? 16 : 52)
                    option("Live typing", "character.cursor.ibeam", "\(chat.name) sees your text while you type it.", $live.liveTyping)
                    Divider().padding(.leading, type.isAccessibilitySize ? 16 : 52)
                }
                option("Keep listening", "ear", chat.isPublic ? "Plays voices aloud even when this screen is closed. Ends when nobody has been in range for 10 minutes."
                       : "Plays \(chat.name)'s voice aloud even when this screen is closed. Ends when \(chat.name) has been out of range for 10 minutes.",
                       Binding(get: { live.listening.contains(id) }, set: { live.keepListening(id, $0) }))
            }
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
            Text(chat.isPublic ? "Everyone in the mesh can listen here. Mesh doesn't record live voice."
                               : "Voice, video and typing are encrypted from your device to \(chat.name)'s. Mesh doesn't record them.")
                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16)
        }
    }
    private func option(_ title: String, _ icon: String, _ what: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            HStack(spacing: 12) {
                if !type.isAccessibilitySize { Image(systemName: icon).foregroundStyle(Color.accentColor).frame(width: 24).accessibilityHidden(true) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(what).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    // MARK: Talking

    private var compact: Bool { writing || type.isAccessibilitySize || heightClass == .compact }

    private var controls: some View {
        let layout = compact ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
        return VStack(spacing: compact ? 4 : 12) {
            if live.liveTyping && !chat.isPublic {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField(type.isAccessibilitySize ? "Type live" : "Type to \(chat.name)", text: $text, axis: .vertical)
                        .accessibilityLabel("Type to \(chat.name)")
                        .lineLimit(1...(type.isAccessibilitySize ? 2 : 3)).focused($writing)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
                    Button { if model.send(text: text, to: id) { text = "" } } label: { Image(systemName: "arrow.up").fontWeight(.bold).frame(width: 24, height: 24) }
                        .buttonStyle(.prominent).buttonBorderShape(.circle).accessibilityLabel("Send")
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            layout {
                Text(caption).font(.headline).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7)
                    .foregroundStyle(live.talking ? AnyShapeStyle(.red) : AnyShapeStyle(.primary)).accessibilityHidden(true)
                button
            }
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 8).frame(maxWidth: .infinity)
        .background(.bar)
    }
    private var caption: String {
        if live.talking { return live.onAir ? "Release to stop" : "One moment" }
        if let t = talker { return "\(t.name) is talking" }
        return live.canTalk ? "Hold to talk" : "\(chat.name) is out of range"
    }
    private var button: some View {
        let size: CGFloat = writing || heightClass == .compact ? 64 : compact ? 92 : 124, on = live.canTalk
        return Image(systemName: talker != nil && !live.talking ? "waveform" : "mic.fill")
            .symbolEffect(.variableColor.iterative, isActive: talker != nil && !live.talking && !still)
            .font(.system(size: size * 0.34, weight: .semibold))
            .foregroundStyle(on ? AnyShapeStyle(.background) : talker != nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .frame(width: size, height: size)
            .background(live.talking ? AnyShapeStyle(.red) : on ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(.systemFill)), in: .circle)
            .background {
                if live.talking {
                    Circle().fill(.red.opacity(0.2)).scaleEffect(1.04 + (still ? 0 : 0.16 * Double(live.level))).animation(.easeOut(duration: 0.12), value: live.level)
                }
            }
            .scaleEffect(live.talking && !still ? 0.96 : 1).animation(.easeOut(duration: 0.12), value: live.talking)
            .contentShape(.circle)
            .gesture(DragGesture(minimumDistance: 0).updating($held) { _, h, _ in h = true }) // resets itself if iOS cancels the touch
            .onChange(of: held) { _, h in if h { live.startTalking() } else { live.stopTalking() } }
            .padding(.vertical, 8)
            .accessibilityElement().accessibilityAddTraits(.isButton).accessibilityIdentifier("talk")
            .accessibilityLabel(caption)
            .accessibilityHint(live.talking ? "Double tap to stop" : on ? "Double tap to start talking, and again to stop" : "")
            .accessibilityAction { if live.talking { live.stopTalking() } else { live.startTalking() } }
            .disabled(!on)
    }
}

/// What the other person is typing right now. It turns into a normal message when they send it.
struct TypingBubble: View {
    let id: String
    @Environment(AppModel.self) private var model
    var body: some View {
        if let t = model.live.typing[id] {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.text).padding(.horizontal, 12).padding(.vertical, 8)
                            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                        Text(t.fresh ? "Typing" : "Not sent yet").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6)
                    }
                    Spacer(minLength: 56)
                }
            }
        }
    }
}
