import SwiftUI
import WatchKit

enum WristLayout {
    static var compact: Bool { WKInterfaceDevice.current().screenBounds.width < 180 }
}

struct WristChat: View {
    let id: UUID
    @Environment(WristLink.self) private var link
    @State private var composing = false
    private var draft: String {
        get { link.handoff.drafts[id] ?? "" }
        nonmutating set { link.edit(newValue, in: id) }
    }
    private let compact = WristLayout.compact

    private enum PendingUpdate: Equatable {
        case receipt(UUID)
        case answer(WatchInbox.Program)

        var delays: [Int] {
            switch self {
            case .receipt: [1, 3, 8]
            // Allow for the phone's two-minute program timeout.
            case .answer: [2, 4, 8, 15, 20, 25, 25, 25]
            }
        }
    }

    private var pendingUpdate: PendingUpdate? {
        guard let chat = link.inbox?.chat(id) else { return nil }
        if let program = chat.program, program.busy { return .answer(program) }
        guard let last = chat.lines.last, last.state == .sending else { return nil }
        return .receipt(last.id)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: compact ? 4 : 7) {
                if let chat = link.inbox?.chat(id) {
                    header(chat)
                    if let item = chat.program {
                        if !item.detail.isEmpty { Text(item.detail).font(.footnote) }
                        if !item.question.isEmpty { Text(item.question).foregroundStyle(Color.detail) }
                        if !item.status.isEmpty { Text(item.status).font(.caption.bold()).foregroundStyle(Color.sea) }
                        if !item.response.isEmpty { ProgramMarkdown(source: item.response).equatable() }
                        Text("Check the ID. Programs can go online or take actions.").font(.caption2)
                        Text(item.address).font(.caption2.monospaced()).foregroundStyle(Color.detail)
                    }
                    if let last = chat.lines.last {
                        Bubble(line: last).accessibilityIdentifier("watch-latest")
                        if last.state == .received && !compact {
                            Label(route(chat), systemImage: "antenna.radiowaves.left.and.right")
                                .font(.footnote).foregroundStyle(Color.detail).frame(maxWidth: .infinity)
                        } else if last.state == .waiting {
                            Text(waiting(chat)).font(.caption2).foregroundStyle(Color.detail)
                                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 6)
                        }
                    }
                    let resume = link.handoff.pending?.chat == id
                    let busyElsewhere = link.handoff.pending != nil && !resume
                    if chat.program?.busy == true && !resume {
                        ProgressView()
                    } else if busyElsewhere {
                        WatchHint(title: "Reply pending", detail: "Check the reply in your other chat before sending another.")
                    } else {
                        WristAction(title: resume ? "Check reply" : draft.isEmpty ? (chat.program == nil ? "Reply" : "Message") : "Edit draft",
                                    symbol: "arrowshape.turn.up.left.fill") {
                            if !resume { link.discard() }
                            composing = true
                        }.accessibilityIdentifier("watch-reply")
                    }
                    if chat.lines.count > 1 {
                        Divider().padding(.top, 7)
                        ForEach(chat.lines.dropLast().reversed()) { line in
                            Text(line.date, style: .time).font(.caption2).foregroundStyle(Color.detail)
                                .frame(maxWidth: .infinity)
                            Bubble(line: line)
                        }
                    }
                    Button("Refresh", systemImage: "arrow.clockwise") { link.refresh() }.font(.footnote)
                } else if link.inbox == nil {
                    PhoneStatus()
                    if !draft.isEmpty, link.state != .connecting, link.handoff.pending == nil {
                        Button("Edit draft") { composing = true }
                    }
                } else {
                    WatchHint(title: "Chat unavailable", detail: "Check this conversation in Mesh on your iPhone.")
                }
            }
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $composing) {
            Composer(chatID: id, text: Binding(get: { draft }, set: { draft = $0 })).modifier(WristPrivacy())
        }
        .task(id: pendingUpdate) {
            // Live pushes can stop after a partial answer. Each new preview
            // restarts the delay. Read the inbox on a stall, never resend.
            guard let pending = pendingUpdate else { return }
            for delay in pending.delays {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard pendingUpdate == pending else { return }
                link.refresh()
            }
        }
        .onChange(of: link.handoff.completed) {
            if link.handoff.completed?.chat == id { composing = false }
        }
    }

    private func header(_ chat: WatchInbox.Chat) -> some View {
        HStack(spacing: 4) {
            let lock = Label("Private", systemImage: "lock.fill").font(.caption2).foregroundStyle(Color.detail)
            if compact && chat.lines.last?.state == .received {
                let who = HStack(spacing: 4) { lock.labelStyle(.iconOnly); ContactLabel(chat: chat) }
                let reach = Text(route(chat)).font(.caption2).foregroundStyle(Color.detail)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) { who; Spacer(minLength: 0); reach }
                    VStack(alignment: .leading, spacing: 2) { who; reach }
                }
            } else {
                ContactLabel(chat: chat)
                Spacer(minLength: 2)
                lock
            }
        }.padding(.horizontal, 5)
    }

    private func waiting(_ chat: WatchInbox.Chat) -> String {
        if link.inbox?.phone == .bluetoothOff { return "Turn on Bluetooth on iPhone." }
        if link.inbox?.phone == .permission { return "Allow Bluetooth on iPhone." }
        if compact && chat.hops == nil { return "Will retry in range." }
        if chat.hops == nil { return "Mesh will retry when it can reach \(chat.name)." }
        return "Waiting for a free connection."
    }

    private func route(_ chat: WatchInbox.Chat) -> String {
        switch (link.inbox?.phone, chat.hops) {
        case (.bluetoothOff, _): "Bluetooth off on iPhone"
        case (.permission, _): "Allow Bluetooth on iPhone"
        case (.unsupported, _): "Check Bluetooth on iPhone"
        case (.starting, _): "Starting Bluetooth"
        case (_, nil): "Out of range"
        case (_, 0): "Direct Bluetooth"
        case (_, 1): "Via 1 phone"
        case (_, let count?): "Via \(count) phones"
        }
    }
}

private struct Bubble: View {
    let line: WatchInbox.Line
    var body: some View {
        let mine = line.state != .received
        VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
            Text(line.text).font(.body).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(mine ? Color.black : .white)
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(mine ? Color.sea : Color(white: 0.145), in: RoundedRectangle(cornerRadius: 16))
                .accessibilityLabel(mine ? "You: \(line.text)" : line.text)
            if mine { Receipt(state: line.state).padding(.horizontal, 4) }
        }.frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        .accessibilityElement(children: .combine)
    }
}

struct Receipt: View {
    let state: WatchInbox.Delivery
    var body: some View {
        Group {
            switch state {
            case .received: EmptyView()
            case .delivered: Label("Delivered", systemImage: "checkmark.circle.fill").foregroundStyle(.tint)
            case .waiting: Label("Saved on iPhone", systemImage: "clock")
            case .sending: Label("Sending", systemImage: "arrow.up.circle").foregroundStyle(Color.detail)
            case .failed: Label("Not delivered · Check iPhone", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            }
        }.font(.caption.weight(.medium)).fixedSize(horizontal: false, vertical: true)
    }
}

struct WristAction: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.body.weight(.semibold)).multilineTextAlignment(.center).lineLimit(3)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color.sea, in: Capsule()).foregroundStyle(Color.black)
        }.buttonStyle(.plain).opacity(enabled ? 1 : 0.55)
    }
}
