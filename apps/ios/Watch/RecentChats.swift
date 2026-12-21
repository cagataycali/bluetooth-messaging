import SwiftUI

extension Color {
    // watchOS resolves the universal catalog's light variant on some devices.
    static let sea = Color(red: 0.30, green: 0.76, blue: 0.76)
    static let detail = Color(red: 0.69, green: 0.74, blue: 0.75)
}

struct WristPrivacy: ViewModifier {
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.scenePhase) private var scene

    func body(content: Content) -> some View {
        let hidden = dimmed || scene != .active
        content.privacySensitive()
            .opacity(hidden ? 0 : 1)
            .accessibilityHidden(hidden)
            .overlay {
                if hidden { Label("Mesh", systemImage: "lock.fill").foregroundStyle(.tint) }
            }
    }
}

struct RecentChats: View {
    @Environment(WristLink.self) private var link

    var body: some View {
        @Bindable var link = link
        NavigationStack(path: $link.path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let inbox = link.inbox {
                        content(inbox)
                    } else {
                        PhoneStatus()
                    }
                }.padding(.horizontal, 5).frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 4) {
                    MeshMark(color: .sea).frame(width: 17, height: 17)
                    Text("Mesh").font(.footnote.bold()).lineLimit(1)
                }.foregroundStyle(Color.sea).dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .padding(.leading, 15).padding(.top, markInset)
                    .ignoresSafeArea(edges: .top).allowsHitTesting(false)
            }
            .navigationDestination(for: UUID.self) { id in WristChat(id: id) }
        }
        .modifier(WristPrivacy())
    }

    private var markInset: CGFloat {
        if #available(watchOS 26, *) { return 16 }
        return 7
    }

    @ViewBuilder private func content(_ inbox: WatchInbox) -> some View {
        switch inbox.phone {
        case .setup:
            WatchHint(title: "Start on iPhone", detail: "Choose your name in Mesh on iPhone. Keep it nearby to message over Bluetooth without internet.")
        case .hidden:
            WatchHint(title: "Chats hidden", detail: "Open your Mesh profile on iPhone to show chats and programs here.")
        case .unavailable:
            WatchHint(title: "Check iPhone", detail: "Unlock your iPhone and open Mesh.")
        default:
            BluetoothStatus(inbox: inbox)
            if let programs = inbox.programs, !programs.isEmpty {
                Text("Programs").font(.headline).foregroundStyle(Color.sea)
                ForEach(programs) { chat in
                    NavigationLink(value: chat.id) {
                        VStack(alignment: .leading, spacing: 3) {
                            Label(chat.name, systemImage: "terminal")
                            Text(String(chat.program?.address.prefix(8) ?? "")).font(.caption2.monospaced())
                            if let status = chat.program?.status, !status.isEmpty { Text(status).font(.caption2) }
                        }
                    }
                }
                if !inbox.chats.isEmpty { Text("Private chats").font(.headline).foregroundStyle(Color.sea) }
            }
            if inbox.chats.isEmpty && !inbox.hasDuplicateNames {
                WatchHint(title: "Private chats", detail: "Send a private text on iPhone first. Once delivered, you can reply here without internet.")
            } else {
                ForEach(inbox.chats) { chat in
                    NavigationLink(value: chat.id) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 4) {
                                ContactLabel(chat: chat)
                                Spacer(minLength: 0)
                                if let last = chat.lines.last {
                                    Text(last.date, style: .time).font(.caption2).foregroundStyle(Color.detail)
                                }
                            }
                            if let draft = link.handoff.drafts[chat.id], link.handoff.pending?.chat != chat.id {
                                Text("Draft: \(draft)").foregroundStyle(.tint).font(.footnote).lineLimit(2)
                            } else if let last = chat.lines.last {
                                let prefix = last.state == .received ? "" : "You: "
                                Text(prefix + last.text).foregroundStyle(Color.detail).font(.footnote).lineLimit(2)
                                if [.failed, .waiting, .sending].contains(last.state) {
                                    Receipt(state: last.state)
                                }
                            }
                        }
                        .padding(.horizontal, 11).padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(white: 0.135), in: RoundedRectangle(cornerRadius: 18))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("watch-chat")
                }
                Text("Bluetooth via your iPhone")
                    .font(.caption2).foregroundStyle(Color.detail).padding(.horizontal, 6)
            }
            if inbox.hasDuplicateNames {
                WatchHint(title: "Shared names", detail: "Open chats with the same name on iPhone to choose the right person.")
            }
        }
        Button("Refresh", systemImage: "arrow.clockwise") { link.refresh() }.font(.footnote)
    }
}

struct WatchHint: View {
    let title: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(detail).font(.footnote).foregroundStyle(Color.detail).fixedSize(horizontal: false, vertical: true)
        }.padding(.horizontal, 6)
    }
}

struct PhoneStatus: View {
    @Environment(WristLink.self) private var link
    var body: some View {
        if link.state == .connecting {
            ProgressView("Checking iPhone").font(.footnote).frame(maxWidth: .infinity)
        } else {
            if link.state == .delayed {
                WatchHint(title: "Waiting for iPhone", detail: "Open Mesh on your iPhone to help it connect.")
            } else if link.state == .incompatible {
                WatchHint(title: "Check Mesh", detail: "Update Mesh on both devices, then open it on iPhone.")
            } else {
                WatchHint(title: "iPhone unavailable", detail: "Keep your paired iPhone nearby. It sends messages over Bluetooth.")
            }
            Button("Try again", systemImage: "arrow.clockwise") { link.appear() }
        }
    }
}

struct ContactLabel: View {
    let chat: WatchInbox.Chat
    var fullName = false
    var body: some View {
        HStack(spacing: 4) {
            Text(chat.name).font(.headline.bold()).lineLimit(fullName ? nil : 1)
                .fixedSize(horizontal: false, vertical: true)
            if chat.verified {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.tint).font(.footnote)
                    .accessibilityLabel("Verified")
            }
        }.accessibilityElement(children: .combine)
    }
}

private struct BluetoothStatus: View {
    let inbox: WatchInbox
    private var title: String {
        switch inbox.phone {
        case .ready: return inbox.nearby == 0 ? "No one in range" : "\(inbox.nearby) reachable"
        case .starting: return "Starting Bluetooth"
        case .bluetoothOff: return "Bluetooth off on iPhone"
        case .permission: return "Allow Bluetooth on iPhone"
        default: return "Check Bluetooth on iPhone"
        }
    }
    var body: some View {
        Label(title, systemImage: inbox.phone == .ready ? "antenna.radiowaves.left.and.right" : "exclamationmark.circle")
            .font(.footnote.weight(.medium)).foregroundStyle(inbox.phone == .ready ? Color.detail : .orange)
            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 5)
    }
}
