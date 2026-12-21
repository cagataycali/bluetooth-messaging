import SwiftUI

/// Names go in every Bluetooth announcement. Keep what we show and what we
/// advertise identical, even for multi-byte characters.
func limitedName(_ name: String) -> String {
    var bytes = 0
    var prefix = ""
    for character in name where !character.isNewline {
        bytes += character.utf8.count
        if bytes > 32 { break }
        prefix.append(character)
    }
    return prefix
}

struct SetupView: View {
    @State private var choosingName = false
    @State private var name = ""
    var body: some View {
        NavigationStack {
            WelcomeView { choosingName = true }
                .navigationDestination(isPresented: $choosingName) { ChooseName(name: $name) }
        }
    }
}

private struct SetupAction: View {
    let title: String
    var enabled = true
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.headline).frame(maxWidth: .infinity, minHeight: 38)
        }
        .buttonStyle(.prominent).buttonBorderShape(.capsule).disabled(!enabled)
        .padding(.horizontal, 24).padding(.vertical, 12)
        .frame(maxWidth: 508).frame(maxWidth: .infinity).background(Color(.systemBackground))
    }
}

struct WelcomeView: View {
    /// Nil when opened from the profile inside its own navigation stack.
    let done: (() -> Void)?
    var body: some View {
        GeometryReader { bounds in
            content(compact: bounds.size.height < 680)
        }
    }

    private func content(compact: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: compact ? 12 : 20) {
                HStack(spacing: 8) {
                    MeshMark().frame(width: 30, height: 30)
                    Text("Mesh").font(.title3.bold())
                }
                .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: compact ? 8 : 12) {
                    (Text("Chat over\n") + Text("Bluetooth").foregroundColor(.accentColor))
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .accessibilityLabel("Chat over Bluetooth").accessibilityAddTraits(.isHeader)
                    Text("Open Mesh on two nearby phones. They connect automatically, even without internet or cell service.")
                        .foregroundStyle(Color.meshDetail)
                }
                RelayExample(compact: compact)
                if done != nil {
                    Text("No pairing, account or phone number needed.").font(.footnote)
                        .foregroundStyle(Color.meshDetail).frame(maxWidth: .infinity)
                } else {
                    Divider()
                    detail("bubble.left.and.bubble.right", "Start a private chat", "Tap a name in Chats. You can send photos, files and voice notes. Everyone nearby is a public room.")
                    detail("person.wave.2", "Talk live", "Open the walkie-talkie in a chat. Hold to talk and release to listen.")
                    detail("clock", "When you lose contact", "A private message waits on your phone until there’s a connection again. Delivered means it reached the other device.")
                    detail("laptopcomputer", "Chat with a local service", "A computer can join Mesh too. If a venue runs the offline library, send “list” in its chat to see available files.")
                }
            }
            .frame(maxWidth: 460, alignment: .leading)
            .padding(.horizontal, 24).padding(.vertical, compact ? 12 : 24)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize).clipped()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(done == nil ? .visible : .hidden, for: .navigationBar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let done { SetupAction(title: "Get started", action: done) }
        }
    }
}

private struct RelayExample: View {
    let compact: Bool
    enum Phase { case ready, sending, answered, failed }
    @State private var phase = Phase.ready
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var progress = 0.0

    var body: some View {
        VStack(spacing: compact ? 10 : 16) {
            VStack(spacing: compact ? 8 : 14) {
                HStack {
                    if phase == .answered { Spacer(minLength: 0) }
                    Text(phase == .answered ? "Mia · \(RelayDemo.reply)" : RelayDemo.question)
                        .font(.callout.weight(.medium)).foregroundStyle(Color(.systemBackground))
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Color.accentColor, in: .rect(cornerRadius: 18))
                    if phase != .answered { Spacer(minLength: 0) }
                }
                RelayPhones(progress: progress).aspectRatio(compact ? 2.55 : 2.25, contentMode: .fit)
                    .accessibilityHidden(true)
                Button {
                    phase = .sending
                } label: {
                    Label(phase == .answered ? "Try again" : phase == .sending ? "Sending via Sam…" : "Send demo message",
                          systemImage: phase == .answered ? "arrow.clockwise" : "paperplane.fill")
                        .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 48)
                        .background(Color(.systemBackground), in: .capsule)
                }
                .buttonStyle(.plain).foregroundStyle(.tint).disabled(phase == .sending)
            }
            .padding(.horizontal, 16).padding(.vertical, compact ? 10 : 16)
            .background(LinearGradient(colors: [.accentColor.opacity(0.06), .accentColor.opacity(0.15)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: .rect(cornerRadius: 28))
            Group {
                switch phase {
                case .ready, .sending:
                    Text("At a concert, Mia is too far away to connect. Sam’s phone can pass your message along.")
                case .answered:
                    Text("Delivered through Sam. Phones running Mesh can extend your range without reading your private messages.")
                case .failed:
                    Text("The demo couldn’t finish. You can try again or continue to Mesh.")
                }
            }
            .font(.callout).foregroundStyle(Color.meshDetail).frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: phase) {
            guard phase == .sending else { return }
            progress = 0
            if !still { withAnimation(.easeInOut(duration: 1.2)) { progress = 1 } }
            do {
                async let result: Void = RelayDemo.exchange()
                if !still { try await Task.sleep(for: .seconds(1.2)) }
                try await result
                try Task.checkCancellation()
                phase = .answered
                UIAccessibility.post(notification: .announcement, argument: "Delivered through Sam. Mia replied, \(RelayDemo.reply)")
            } catch {
                if !Task.isCancelled { phase = .failed }
            }
        }
    }
}

/// The line echoes the shape of the Mesh mark. The three phones are an
/// illustration of the example, never a claim about who is actually nearby.
private struct RelayPhones: View, Animatable {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let you = CGPoint(x: w * 0.16, y: h * 0.58)
            let sam = CGPoint(x: w * 0.5, y: h * 0.28)
            let mia = CGPoint(x: w * 0.84, y: h * 0.58)
            let half = progress < 0.5
            let packet = half ? point(you, sam, progress * 2) : point(sam, mia, progress * 2 - 1)
            Path { $0.addLines([you, sam, mia]) }
                .stroke(Color.accentColor.opacity(0.55), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2, 6]))
            phone("You", "paperplane.fill", .accentColor, at: you, size: w * 0.12)
            phone("Sam", "lock.fill", Color(red: 0.69, green: 0.39, blue: 0.08), at: sam, size: w * 0.12)
            phone("Mia", "bubble.left.fill", Color(red: 0.46, green: 0.35, blue: 0.75), at: mia, size: w * 0.12)
            if progress > 0 && progress < 1 {
                Image(systemName: "envelope.fill").font(.caption.bold()).foregroundStyle(Color(.systemBackground))
                    .frame(width: 30, height: 30).background(Color.accentColor, in: .circle)
                    .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2)).position(packet)
            }
        }
    }
    private func point(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }
    private func phone(_ name: String, _ icon: String, _ color: Color, at p: CGPoint, size: CGFloat) -> some View {
        ZStack {
            ForEach([2.55, 1.96], id: \.self) { factor in
                Circle().fill(color.opacity(0.05)).stroke(color.opacity(0.16), lineWidth: 1)
                    .frame(width: size * factor, height: size * factor)
            }
            RoundedRectangle(cornerRadius: size * 0.23).fill(color)
                .frame(width: size, height: size * 1.55)
                .overlay { Image(systemName: icon).foregroundStyle(.white).font(.system(size: size * 0.46)) }
                .overlay(alignment: .bottom) { Capsule().fill(.white).frame(width: size * 0.35, height: 2).padding(.bottom, 4) }
            Text(name).font(.caption.bold()).offset(y: size * 1.13).dynamicTypeSize(...DynamicTypeSize.large)
        }
        .position(p)
    }
}

private struct ChooseName: View {
    @Environment(AppModel.self) private var model
    @Binding var name: String
    @FocusState private var editingName: Bool
    private var clean: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Choose a name").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text("A nickname is fine. Others can see your name, device ID and who you message.")
                        .foregroundStyle(Color.meshDetail)
                }
                TextField("Your name", text: $name)
                    .focused($editingName)
                    .textContentType(.nickname).textInputAutocapitalization(.words).submitLabel(.done)
                    .padding(16).background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
                    .onChange(of: name) { name = limitedName(name) }
                    .onSubmit(start)
                VStack(alignment: .leading, spacing: 20) {
                    detail("antenna.radiowaves.left.and.right", "Allow Bluetooth", "Find people and send messages. Your phone can also relay messages for others.")
                    detail("bubble.left.and.bubble.right", "Pick a chat", "Tap a name for a private chat. Everyone nearby is a public room.")
                    detail("bell", "Notifications are optional", "Get an alert when a message arrives.")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("By starting you accept the terms. No threats, harassment or illegal content. You can block and report people.")
                        .font(.footnote).foregroundStyle(Color.meshDetail)
                    HStack(spacing: 24) {
                        Link(destination: Safety.terms) { Text("Terms").frame(minHeight: 44).contentShape(.rect) }
                        Link(destination: Safety.privacy) { Text("Privacy").frame(minHeight: 44).contentShape(.rect) }
                    }
                    .font(.subheadline.weight(.semibold))
                }
            }
            .frame(maxWidth: 460, alignment: .leading).padding(24).frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize).scrollDismissesKeyboard(.interactively)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SetupAction(title: "Start messaging", enabled: !clean.isEmpty, action: start)
        }
    }
    private func start() {
        guard !clean.isEmpty else { return }
        // End the input session before the first Bluetooth or notification prompt.
        editingName = false
        model.finishSetup(name: clean)
    }
}

private func detail(_ icon: String, _ title: String, _ body: String) -> some View {
    HStack(alignment: .top, spacing: 14) {
        Image(systemName: icon).foregroundStyle(.tint).font(.title3).dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .frame(width: 28, height: 26).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(body).font(.subheadline).foregroundStyle(Color.meshDetail)
        }
    }
}
