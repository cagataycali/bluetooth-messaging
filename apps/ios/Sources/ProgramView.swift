import AVFAudio
import BluetoothMessaging
import SwiftUI

/// A terminal prompt and a sound wave distinguish programs from personal avatars.
struct ProgramMark: View {
    let size: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.31, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.08, green: 0.51, blue: 0.54), Color(red: 0.02, green: 0.26, blue: 0.30)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                HStack(spacing: size * 0.052) {
                    Image(systemName: "chevron.right").font(.system(size: size * 0.29, weight: .bold)).foregroundStyle(.white)
                    ForEach([0.21, 0.43, 0.30, 0.14], id: \.self) { h in
                        Capsule().fill(Color(red: 0.60, green: 1, blue: 0.90)).frame(width: size * 0.052, height: size * h)
                    }
                }
            }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct ProgramRow: View {
    let info: ProgramInfo
    @Environment(AppModel.self) private var model
    var body: some View {
        NavigationLink(value: InboxSelection.program(info.id)) {
            HStack(spacing: 13) {
                ProgramMark(size: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text(info.name).font(.headline).lineLimit(1)
                    if let call = model.programs.exchanges[info.id], call.active {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text(call.status)
                        }.font(.subheadline.weight(.medium)).foregroundStyle(.tint)
                    } else if !info.detail.isEmpty {
                        Text(info.detail).font(.subheadline).lineLimit(2)
                    }
                    Text("\(reach(model.peers[info.id])) · \(info.id.short)")
                        .font(.caption).foregroundStyle(Color.meshDetail)
                    if info.openAIVoice || info.camera {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 14) { capabilities }.fixedSize()
                            VStack(alignment: .leading, spacing: 4) { capabilities }
                        }
                        .font(.caption.weight(.semibold)).foregroundStyle(.tint)
                    }
                }
            }.padding(.vertical, 4)
        }
        .accessibilityIdentifier("program-row")
        .accessibilityHint("Ask a program or send a note")
    }

    @ViewBuilder private var capabilities: some View {
        if info.openAIVoice { Label("Voice", systemImage: "waveform").labelStyle(.titleAndIcon) }
        if info.camera { Label("Photos", systemImage: "camera").labelStyle(.titleAndIcon) }
    }
}

/// The device can be opened as a person before its signed program announcement arrives.
/// Offer a separate destination without moving the reader or copying a personal draft.
struct ProgramShortcut: View {
    let info: ProgramInfo
    let chatName: String

    var body: some View {
        NavigationLink { ProgramView(peer: info.id) } label: {
            HStack(spacing: 10) {
                ProgramMark(size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open program").font(.subheadline.bold())
                    if info.name != chatName { Text(info.name).lineLimit(1).font(.caption).foregroundStyle(Color.meshDetail) }
                }
                Spacer(minLength: 0)
                if info.camera { Image(systemName: "camera") }
                if info.openAIVoice { Image(systemName: "waveform") }
                Image(systemName: "chevron.right").font(.footnote.bold())
            }.padding(.vertical, 8).padding(.horizontal, 12)
                .background(.tint.opacity(0.09), in: .rect(cornerRadius: 17))
        }.accessibilityLabel("Open program").accessibilityHint(info.name)
            .padding(.horizontal, 12).padding(.top, 6).background(.background)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

extension ProgramCopy {
    static func address(_ id: PeerID) -> ProgramCopy {
        // Use the same groups as device verification. Only the display has spaces.
        let groups = id.grouped.split(separator: " ")
        let rows = [groups.prefix(4), groups.suffix(4)].map { $0.joined(separator: " ") }
        return ProgramCopy(text: "btm:" + id.hex, label: "Copy program ID", displayValue: rows.joined(separator: "\n"))
    }
}

struct ProgramView: View {
    let peer: PeerID
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.verticalSizeClass) private var heightClass
    @State private var draft = ""
    @State private var photo: Data?
    @State private var details = false
    @State private var blocking = false
    @State private var request: ProgramRequest?
    @State private var camera = false
    @State private var voiceChoices: ProgramSpeech.Choice?
    @FocusState private var composing: Bool
    private var call: ProgramExchange? { model.programs.exchanges[peer] }
    private var reader: ProgramSpeech { model.live.reader }
    private var busy: Bool { call?.active == true || model.peers[peer] == nil }

    private func answer(_ id: String) -> ProgramExchange? {
        if call?.id == id { return call }
        return model.programs.history[peer]?.first { $0.id == id }
    }

    private func selectVoice(_ id: String) {
        guard let turn = answer(id) else { return }
        composing = false
        voiceChoices = reader.choices(for: turn)
    }

    private func readingBar(_ reading: ProgramSpeech.Playback) -> some View {
        HStack(spacing: 10) {
            Button { reader.stop() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "stop.circle.fill").font(.title2)
                    Text("Stop reading").font(.subheadline.bold())
                }.frame(minHeight: 44)
            }
            .accessibilityIdentifier("program-reader-stop").layoutPriority(1)
            Spacer(minLength: 0)
            Button { selectVoice(reading.id) } label: {
                HStack(spacing: 5) {
                    Text(reading.voice).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption.bold())
                }
                .font(.subheadline).foregroundStyle(Color.meshDetail)
                .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Choose voice").accessibilityValue(reading.voice)
            .accessibilityIdentifier("program-reader-voice")
        }
        .padding(.horizontal, 14).frame(maxWidth: 650)
        .background(.tint.opacity(0.09), in: .rect(cornerRadius: 16))
        .padding(.horizontal, 14)
    }

    private func start(_ action: ProgramRequest.Action, with info: ProgramInfo) {
        guard info.id == peer, model.programs.available[peer] == info else { return }
        reader.stop()
        if action == .voice || !model.programs.allows(info) {
            composing = false
            request = ProgramRequest(info: info, action: action, draft: draft, photo: photo)
        } else {
            send(tell: action == .note)
        }
    }

    private func send(tell: Bool) {
        guard model.programs.send(draft, to: peer, tell: tell, model: model, photo: photo) else { return }
        draft = ""
        photo = nil
        composing = false
    }

    @ViewBuilder private func present(_ item: ProgramRequest) -> some View {
        if item.action == .voice && item.info.id == peer && model.programs.allows(item.info) {
            ProgramVoiceView(info: item.info, photo: $photo)
        } else {
            ProgramPermissionView(request: item, canShare: !busy && model.programs.available[peer] == item.info) {
                // A discovery update can arrive while the user is reading the sheet.
                guard item.info.id == peer, item.draft == draft, item.photo == photo, !busy,
                      model.programs.allow(item.info) else { request = nil; return }
                if item.action != .voice {
                    request = nil
                    send(tell: item.action == .note)
                }
            }
        }
    }

    var body: some View {
        Group {
            if let info = model.programs.available[peer] {
                VStack(spacing: 0) {
                    ProgramFeed(call: call) { size in
                        if let call {
                            ForEach((model.programs.history[peer] ?? []) + [call], id: \.id) { turn in
                                ProgramTurn(turn: turn, name: info.name,
                                            shortScreen: size.height < 510 && size.width >= 320 && !type.isAccessibilitySize,
                                            live: model.live, selectVoice: selectVoice)
                            }
                        } else {
                            welcome(info)
                        }
                    }
                    if let reading = reader.playback { readingBar(reading) }
                    composer(info)
                }
                .accessibilityHidden(request != nil || camera || details || voiceChoices != nil)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 1) {
                            Text(call == nil ? "Program" : info.name).font(.headline).lineLimit(1)
                            Text(reach(model.peers[peer])).font(.caption).foregroundStyle(Color.meshDetail)
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Program details", systemImage: "info.circle") { details = true }
                    }
                }
                .sheet(isPresented: $details) { about(info) }
                .sheet(item: $request) { present($0) }
                .sheet(item: $voiceChoices) { choice in
                    ProgramReaderVoices(options: choice.options, canRead: model.live.canReadAnswer) { voice in
                        voiceChoices = nil
                        guard phase == .active, model.live.canReadAnswer,
                              model.programs.available[peer] == info, let turn = answer(choice.id) else { return }
                        choice.options.save(voice)
                        reader.toggle(turn)
                    }
                }
                .fullScreenCover(isPresented: $camera) { ProgramCamera(photo: $photo) }
                .onChange(of: info.camera) { _, on in if !on { camera = false; photo = nil } }
            } else {
                ContentUnavailableView("Program out of reach", systemImage: "antenna.radiowaves.left.and.right.slash",
                                       description: Text("Bring the program or a relay closer, then reopen it in Chats."))
            }
        }.navigationBarTitleDisplayMode(.inline)
            .onDisappear { reader.stop() }
            .onChange(of: phase) { if phase != .active { reader.stop() } }
            .onChange(of: call?.id) { reader.stop(); voiceChoices = nil }
            .onChange(of: camera || details || request != nil) { reader.stop() }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in reader.stop() }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)) { _ in reader.stop() }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
                if note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                    reader.stop()
                }
            }
            .alert("Read aloud", isPresented: Binding(get: { reader.problem != nil }, set: { if !$0 { reader.problem = nil } })) {
                Button("OK") {}
            } message: { Text(reader.problem ?? "") }
            .onChange(of: model.programs.available[peer]?.sessionID) {
                reader.stop()
                voiceChoices = nil
                request = nil
                details = false
                blocking = false
                camera = false
            }
    }

    private func welcome(_ info: ProgramInfo) -> some View {
        let compact = type.isAccessibilitySize || heightClass == .compact
        return VStack(spacing: compact ? 8 : 14) {
            if compact {
                HStack(spacing: 12) {
                    ProgramMark(size: 48)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(info.name).font(.headline)
                        if !info.detail.isEmpty { Text(info.detail).font(.footnote).foregroundStyle(Color.meshDetail) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ProgramMark(size: 78)
                    .shadow(color: .accentColor.opacity(0.18), radius: 18, y: 8)
                    .padding(.bottom, 6)
                Text(info.name).font(.title.bold()).multilineTextAlignment(.center)
                if !info.detail.isEmpty {
                    Text(info.detail).foregroundStyle(Color.meshDetail).multilineTextAlignment(.center)
                }
            }
            Button { details = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "person.text.rectangle")
                    Text("Check program ID").fontWeight(.medium)
                    Image(systemName: "chevron.right").font(.caption2.bold())
                }.font(.subheadline).padding(.vertical, 8).padding(.horizontal, 14).background(.tint.opacity(0.09), in: .capsule)
            }
            if draft.isEmpty && photo == nil {
                suggestions(info).padding(.top, compact ? 4 : 18)
            }
            Text("Check the ID before sending. Programs can go online or take actions.")
                .font(.footnote).multilineTextAlignment(.center).foregroundStyle(Color.meshDetail)
        }.frame(maxWidth: 450).frame(maxWidth: .infinity).padding(.top, compact ? 0 : 22)
    }

    private func suggestions(_ info: ProgramInfo) -> some View {
        VStack(spacing: 0) {
            suggestion("What can you help me with?", icon: "text.bubble") {
                draft = "What can you help me with?"
                composing = true
            }
            if info.camera {
                Divider().padding(.leading, 42)
                suggestion("Ask about a photo", icon: "camera") { camera = true }
            }
            if info.openAIVoice {
                Divider().padding(.leading, 42)
                suggestion("Start a voice chat", icon: "waveform") { start(.voice, with: info) }
            }
        }.padding(.horizontal, 16).background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 22))
            .disabled(busy)
    }

    private func suggestion(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title3).foregroundStyle(.tint).frame(width: 28)
                Text(title).font(.body.weight(.medium)).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
            }.padding(.vertical, 16).contentShape(.rect)
        }.buttonStyle(.plain)
    }

    private func composer(_ info: ProgramInfo) -> some View {
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let canAsk = !busy && (!empty || photo != nil)
        // On a short phone the keyboard and navigation bar can leave less than
        // 100 points. Keep the draft, attachment and actions in the same row.
        let compact = heightClass == .compact
        let layout = compact ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        return VStack(spacing: 8) {
            layout {
                if let photo {
                    ProgramAttachment(photo: photo, compact: compact) { self.photo = nil }
                        .padding(compact ? 0 : 5).padding(.trailing, compact ? 20 : 0)
                }
                TextField(photo == nil ? "Message" : "What do you see?", text: $draft, axis: compact ? .horizontal : .vertical)
                    .lineLimit(1...(compact ? 1 : 4)).focused($composing)
                    .padding(.horizontal, 7).padding(.top, compact ? 0 : 5)
                    .onSubmit { if compact { composing = false } }
                HStack(spacing: 7) {
                    if info.camera && (!compact || photo == nil) {
                        Button { composing = false; camera = true } label: {
                            Image(systemName: "camera").font(.title3).frame(width: 44, height: 44).contentShape(.rect)
                        }.accessibilityLabel("Camera").disabled(busy)
                    }
                    if photo == nil {
                        Button { start(.note, with: info) } label: {
                            ViewThatFits(in: .horizontal) {
                                Text("Send note").fixedSize()
                                Text("Note").fixedSize()
                                Image(systemName: "paperplane")
                            }.frame(minHeight: 44)
                        }.font(.subheadline.weight(.medium)).disabled(busy || empty)
                            .accessibilityLabel("Send note").accessibilityHint("Send without asking for a reply")
                    }
                    if !compact { Spacer(minLength: 0) }
                    if info.openAIVoice {
                        Button { start(.voice, with: info) } label: {
                            Label(call?.active == true && call?.voice == true ? "Listen" : "Voice", systemImage: "waveform")
                                .font(.subheadline.bold()).fixedSize()
                                .padding(.horizontal, 12).frame(minHeight: 44)
                                .background(.tint.opacity(0.13), in: .capsule)
                        }.accessibilityLabel("Talk via OpenAI")
                            .disabled((busy && call?.voice != true) || (photo != nil && !info.captions))
                    }
                    Button { start(.ask, with: info) } label: {
                        HStack(spacing: 4) {
                            Text("Ask")
                            Image(systemName: "arrow.up")
                        }.font(.subheadline.bold()).fixedSize().padding(.horizontal, 12)
                            .frame(minHeight: 44).foregroundStyle(canAsk ? Color(.systemBackground) : Color.secondary)
                            .background(canAsk ? Color.accentColor : Color.secondary.opacity(0.13), in: .capsule)
                    }.accessibilityLabel("Ask").disabled(!canAsk)
                }.dynamicTypeSize(...DynamicTypeSize.xLarge).layoutPriority(1)
            }
            .padding(compact ? 7 : 11).background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 25))
            .overlay { RoundedRectangle(cornerRadius: 25).strokeBorder(.secondary.opacity(0.15)) }
            if !compact || !composing {
                if info.openAIVoice && type.isAccessibilitySize && composing {
                    Text("Sends to OpenAI.").font(.caption).foregroundStyle(Color.meshDetail)
                } else if info.openAIVoice {
                    Text(info.camera ? "Sends questions, notes, photos and voice to OpenAI." : "Sends questions, notes and voice to OpenAI.")
                        .font(.caption).foregroundStyle(Color.meshDetail).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Ask for a reply or send a one-way note.").font(.caption).foregroundStyle(Color.meshDetail)
                }
            }
        }.padding(.horizontal, 14).padding(.vertical, compact ? 4 : 8).frame(maxWidth: 680)
    }

    private func about(_ info: ProgramInfo) -> some View {
        NavigationStack {
            List {
                Section {
                    HStack { ProgramMark(size: 40); Text(info.name).font(.headline) }
                    if !info.detail.isEmpty { Text(info.detail) }
                    Label(reach(model.peers[peer]), systemImage: "antenna.radiowaves.left.and.right")
                }
                Section {
                    ProgramCopy.address(peer).buttonStyle(.borderless)
                } header: { Text("Program ID").foregroundStyle(Color.meshDetail) } footer: {
                    Text("Compare the full ID with the operator. A name and description can be copied. This program can use online services or take actions.")
                        .foregroundStyle(Color.meshDetail)
                }
                Section {
                    if model.programs.allows(info) {
                        Button("Ask before sharing again", systemImage: "hand.raised") { model.programs.revoke(peer) }
                    } else {
                        Label("Ask before sharing", systemImage: "hand.raised")
                    }
                } header: { Text("Sharing on this device").foregroundStyle(Color.meshDetail) } footer: {
                    Text("Permission lasts for this connection. Apple Watch asks separately.")
                        .foregroundStyle(Color.meshDetail)
                }
                Section { SafetyButtons(person: peer, name: info.name, blocking: $blocking) }
            }
            .navigationTitle("Program details").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { details = false } }
            .confirmationDialog("Block this program?", isPresented: $blocking, titleVisibility: .visible) {
                Button("Block device", role: .destructive) { details = false; model.block(peer, name: info.name); dismiss() }
            } message: {
                Text("This removes the program and your chat with this device. You won’t receive messages or calls for help from it.")
            }
        }
    }
}

struct ProgramTurn: View {
    let turn: ProgramExchange
    let name: String
    var shortScreen = false
    // The live voice sheet plays its own audio. Read aloud belongs only in the transcript.
    var live: Live?
    var selectVoice: ((String) -> Void)?
    var body: some View {
        // In a short window a full-height portrait above a one-line question
        // can push the photo out of view as soon as the answer arrives.
        let inline = shortScreen && turn.photo != nil && turn.question.count <= 48
        let layout = inline ? AnyLayout(HStackLayout(alignment: .center, spacing: 8)) : AnyLayout(VStackLayout(alignment: .trailing, spacing: 5))
        VStack(alignment: .leading, spacing: 17) {
            layout {
                if let photo = turn.photo { ProgramAttachment(photo: photo, sentHeight: inline ? 96 : 144) }
                HStack(spacing: 7) {
                    if turn.voice { Image(systemName: "waveform") }
                    Text(turn.question).textSelection(.enabled)
                }.padding(.horizontal, 16).padding(.vertical, 12)
                    .background(.tint.opacity(0.12), in: UnevenRoundedRectangle(topLeadingRadius: 21, bottomLeadingRadius: 21,
                                                                              bottomTrailingRadius: 6, topTrailingRadius: 21))
            }.padding(.leading, 32).frame(maxWidth: .infinity, alignment: .trailing)
            HStack(spacing: 9) {
                if turn.tell {
                    Image(systemName: turn.stage == .failed ? "exclamationmark.circle" : "paperplane")
                } else {
                    ProgramMark(size: 28)
                    Text(name).font(.subheadline.bold()).lineLimit(1)
                }
                if turn.active { ProgressView().controlSize(.mini) }
                Text(turn.status).font(.caption.weight(.medium))
                    .foregroundStyle(turn.stage == .failed ? Color.red : .meshDetail)
                Spacer(minLength: 0)
                if turn.stage == .answered && !turn.response.isEmpty {
                    HStack(spacing: 0) {
                        if let live {
                            let playing = live.reader.playback?.id == turn.id
                            Button {
                                if playing || live.canReadAnswer { live.reader.toggle(turn) }
                            } label: {
                                Image(systemName: playing ? "stop.circle.fill" : "speaker.wave.2")
                                    .font(.body).frame(width: 44, height: 44).contentShape(.rect)
                            }
                            .disabled(!playing && !live.canReadAnswer)
                            .contextMenu {
                                Button("Choose voice", systemImage: "waveform") { selectVoice?(turn.id) }
                            }
                            .accessibilityLabel(playing ? "Stop reading" : "Read answer aloud")
                            .accessibilityHint(playing ? "" : "Use a voice installed on this device")
                            .accessibilityAction(named: "Choose voice") { selectVoice?(turn.id) }
                            .accessibilityIdentifier("program-read-aloud")
                        }
                        ProgramCopy(text: turn.response, label: "Copy answer").foregroundStyle(Color.meshDetail)
                    }.layoutPriority(1)
                }
            }.dynamicTypeSize(...DynamicTypeSize.xxLarge)
            if turn.sendingPhoto {
                ProgressView(value: Double(turn.photoPercent), total: 100)
                    .accessibilityLabel("Sending photo")
            }
            if let failure = turn.failure {
                Label(failure, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(.secondary)
            }
            if !turn.response.isEmpty {
                ProgramMarkdown(source: turn.response).equatable()
            } else if turn.voice && turn.stage == .answered {
                Label("Voice reply ended without captions.", systemImage: "waveform").foregroundStyle(.secondary)
            }
        }
    }
}

/// Keep up with a growing answer until the reader scrolls back. New questions resume following.
private struct ProgramBottom: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
struct ProgramFeed<Content: View>: View {
    let call: ProgramExchange?
    @ViewBuilder let content: (CGSize) -> Content
    @State private var follow = true
    @State private var distance: CGFloat = 0
    @Namespace private var viewport

    var body: some View {
        GeometryReader { area in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 30) {
                        content(area.size)
                        Color.clear.frame(height: 1).id("latest")
                            .background(GeometryReader { end in
                                Color.clear.preference(key: ProgramBottom.self, value: end.frame(in: .named(viewport)).maxY)
                            })
                    }.padding(.horizontal, 20).padding(.top, 15).frame(maxWidth: 680).frame(maxWidth: .infinity)
                }.clipped().coordinateSpace(name: viewport)
                .scrollDismissesKeyboard(.interactively)
                .simultaneousGesture(DragGesture().onChanged { gesture in
                    if gesture.translation.height > 6 { follow = false }
                }.onEnded { _ in if distance < 45 { follow = true } })
                .onPreferenceChange(ProgramBottom.self) { y in
                    distance = y - area.size.height
                    if distance < 12 { follow = true }
                    if call != nil && follow && distance > 0 { proxy.scrollTo("latest", anchor: .bottom) }
                }
                .onChange(of: call?.id, initial: true) { _, id in
                    if id != nil { follow = true; proxy.scrollTo("latest", anchor: .bottom) }
                }
                .overlay(alignment: .bottom) {
                    if !follow && distance > 45 && call != nil {
                        Button {
                            follow = true
                            withAnimation { proxy.scrollTo("latest", anchor: .bottom) }
                        } label: {
                            Image(systemName: "arrow.down").fontWeight(.bold).frame(width: 42, height: 42).background(.regularMaterial, in: .circle)
                        }.accessibilityLabel("Latest answer").padding(6)
                    }
                }
            }
        }
    }
}
