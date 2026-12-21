import SwiftUI

struct Composer: View {
    let chatID: UUID
    @Binding var text: String
    @Environment(WristLink.self) private var link
    @Environment(\.dismiss) private var dismiss
    @State private var consent: WatchSend?

    private func submit(_ draft: WatchSend) {
        if link.handoff.allows(draft) { link.send(draft) }
        else { consent = draft }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 7) {
                if let pending = link.handoff.pending, pending.chat == chatID {
                    Text(pending.text).font(.body).fixedSize(horizontal: false, vertical: true)
                    if link.handoff.sending {
                        ProgressView("Sending to iPhone").font(.footnote)
                    } else {
                        Text("No confirmation yet. Try again to finish this reply.").font(.footnote)
                            .foregroundStyle(Color.detail)
                        if link.inbox?.chat(chatID) != nil {
                            WristAction(title: "Try again", symbol: "arrow.clockwise") { link.send(pending) }
                        } else {
                            PhoneStatus()
                        }
                        Button("Close reply") { link.discard(); text = ""; dismiss() }
                    }
                } else if let draft = consent, let chat = link.inbox?.chat(chatID),
                          let program = chat.program, program.address == draft.programAddress {
                    ContactLabel(chat: chat, fullName: true)
                    Text(program.address).font(.caption2.monospaced()).foregroundStyle(Color.detail)
                    Text("Share your messages with this program for this connection?").font(.headline)
                    Text("It can save them or use online AI. Tin · OpenAI sends them to OpenAI.")
                        .font(.footnote).foregroundStyle(Color.detail)
                    WristAction(title: draft.note == true ? "Allow and send" : "Allow and ask", symbol: "checkmark") {
                        consent = nil
                        guard draft.chat == chatID, draft.text == text.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
                        link.send(draft, allowProgram: true)
                    }.accessibilityIdentifier("watch-program-allow")
                    Button("Cancel") { consent = nil }.accessibilityIdentifier("watch-program-cancel")
                } else if let chat = link.inbox?.chat(chatID) {
                    if text.isEmpty || chat.verified || !WristLayout.compact {
                        HStack(spacing: 4) {
                            Text("To").foregroundStyle(Color.detail)
                            ContactLabel(chat: chat, fullName: true)
                        }
                    }
                    let reply = WatchSend(chat: chatID, text: text, note: chat.program == nil ? nil : false,
                                          programAddress: chat.program?.address)
                    TextField("Message", text: $text)
                        .accessibilityLabel("Private message to \(chat.name)")
                    if reply.text.utf8.count > WatchInbox.replyBytes {
                        Text("Shorten your reply.").foregroundStyle(.orange).font(.footnote)
                    }
                    if let failure = link.handoff.failure {
                        Text(problem(failure)).font(.footnote).foregroundStyle(.orange)
                    }
                    if text.isEmpty {
                        ForEach(chat.program == nil ? ["On my way", "I’m here", "See you soon"] : ["Status?", "What can you do?"], id: \.self) { suggestion in
                            Button(suggestion) { text = suggestion }
                                .font(.body.weight(.medium)).tint(Color.sea).controlSize(.small)
                        }
                    } else {
                        WristAction(title: chat.program != nil ? "Ask" : "Send to \(chat.name)", symbol: "arrow.up.circle.fill") { submit(reply) }
                            .disabled(!reply.isValid).accessibilityIdentifier("watch-send")
                        if let program = chat.program {
                            Button("Send note") { submit(WatchSend(chat: chatID, text: text, note: true, programAddress: program.address)) }
                                .disabled(!reply.isValid)
                        }
                        Button("Clear") { text = "" }.buttonStyle(.plain).font(.footnote).frame(minHeight: 36)
                    }
                } else if link.inbox == nil {
                    PhoneStatus()
                    if link.state == .away || link.state == .delayed {
                        TextField("Draft", text: $text)
                        Text("Draft on this Watch. Reconnect to send.").font(.footnote).foregroundStyle(Color.detail)
                    }
                } else {
                    WatchHint(title: "Reply unavailable", detail: "Check Mesh on your iPhone.")
                }
            }.padding(.horizontal, 3)
        }
        .id(consent?.id)
        .background(Color.black.ignoresSafeArea())
        .interactiveDismissDisabled(link.handoff.sending)
    }

    private func problem(_ result: WatchUpdate.Result) -> String {
        switch result {
        case .storageError: "iPhone couldn’t save this reply. Check free space."
        case .invalid: "Use a short text reply."
        default: "Open this chat on your iPhone."
        }
    }
}
