import SwiftUI

/// A permission prompt can outlive the signed announcement or the open conversation.
/// Only the exact action the person reviewed can continue after confirmation.
struct ProgramRequest: Identifiable {
    enum Action { case ask, note, voice }

    let info: ProgramInfo
    let action: Action
    let draft: String
    let photo: Data?
    var id: UUID { info.sessionID }

    var button: String {
        switch action {
        case .ask: photo == nil ? "Allow and ask" : "Allow and send photo"
        case .note: "Allow and send note"
        case .voice: "Allow and open Voice"
        }
    }
}

struct ProgramPermissionView: View {
    let request: ProgramRequest
    let canShare: Bool
    let allow: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.verticalSizeClass) private var height

    private var info: ProgramInfo { request.info }
    private var scrollButton: Bool { type.isAccessibilitySize || height == .compact }
    private var content: String {
        switch (info.camera, info.openAIVoice) {
        case (true, true): "Your messages and attached photos. In Voice, hold the microphone to send speech."
        case (true, false): "Your messages and any photos you attach. Your camera preview stays on this device."
        case (false, true): "Your messages. In Voice, hold the microphone to send speech."
        case (false, false): "Only the questions and notes you send to this program. Your personal chats stay separate."
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    HStack(spacing: 14) {
                        if let photo = request.photo, let image = UIImage(data: photo) {
                            Image(uiImage: image).resizable().scaledToFill().frame(width: 64, height: 64)
                                .clipShape(.rect(cornerRadius: 16)).accessibilityLabel("One attached photo")
                            Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                        ProgramMark(size: 64)
                    }
                    VStack(spacing: 6) {
                        Text("Share with this program?").font(.title2.bold())
                        Text(info.name).font(.headline).lineLimit(2)
                        ProgramCopy.address(info.id)
                        Text("Check the ID with the operator.").font(.footnote).foregroundStyle(Color.meshDetail)
                    }.multilineTextAlignment(.center)
                    VStack(alignment: .leading, spacing: 20) {
                        row("What the program receives", icon: "paperplane", text: content)
                        row("Where it can go", icon: "network", text:
                            "Bluetooth encryption ends at the program. It can save requests, take actions or use online AI. Tin · OpenAI sends requests to OpenAI.")
                    }
                }.padding(22).frame(maxWidth: 480).frame(maxWidth: .infinity)
                if scrollButton { actions }
            }
            .accessibilityIdentifier("program-permission")
            .safeAreaInset(edge: .bottom) { if !scrollButton { actions } }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("program-cancel")
                }
            }
        }
    }

    private var actions: some View {
        VStack(spacing: 12) {
            Text("For this connection only. Change this anytime in Program details.")
                .font(.footnote).multilineTextAlignment(.center).foregroundStyle(Color.meshDetail)
            Button(action: allow) {
                Text(request.button).font(.headline).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.prominent).controlSize(.large).disabled(!canShare)
            .accessibilityIdentifier("program-allow")
            // On a short display the navigation bar can scroll away with the disclosure.
            if scrollButton {
                Button { dismiss() } label: {
                    Text("Not now").font(.body.weight(.medium)).frame(maxWidth: .infinity, minHeight: 48)
                        .contentShape(.rect)
                }
                .accessibilityIdentifier("program-decline")
            }
        }.padding(.horizontal, 22).padding(.vertical, 12).frame(maxWidth: 480)
            .frame(maxWidth: .infinity).background(.bar)
    }

    private func row(_ title: String, icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(.tint)
                .frame(width: 38, height: 38).background(.tint.opacity(0.10), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(Color.meshDetail)
            }
        }.accessibilityElement(children: .combine)
    }
}
