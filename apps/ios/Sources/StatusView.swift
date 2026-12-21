import BluetoothMessaging
import CoreImage.CIFilterBuiltins
import SwiftUI
import UserNotifications
import VisionKit

struct QRCode: View {
    let text: String
    var label = "Verification code"
    private var image: UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        guard let o = f.outputImage?.transformed(by: .init(scaleX: 12, y: 12)), let c = CIContext().createCGImage(o, from: o.extent) else { return nil }
        return UIImage(cgImage: c)
    }
    var body: some View {
        if let image { Image(uiImage: image).interpolation(.none).resizable().scaledToFit().padding(12).background(.white, in: .rect(cornerRadius: 16)).accessibilityLabel(label) }
    }
}

/// The app download, separate from the device verification code.
struct InviteView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Text("Get Mesh on another phone").font(.title2.bold())
                Text("Ask a friend to scan this code with their camera. They’ll need internet for the download.")
                    .foregroundStyle(Color.meshDetail)
                QRCode(text: Safety.download.absoluteString, label: "Mesh download link").frame(maxWidth: 220)
                ShareLink(item: Safety.download) { Label("Share download link", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.bordered).controlSize(.large)
                Divider()
                Text("Both have Mesh?").font(.headline)
                Text("Leave Bluetooth on and open Mesh on both phones. Tap your friend’s name in Chats to send a private message. No pairing or internet needed.")
                    .foregroundStyle(Color.meshDetail)
            }
            .multilineTextAlignment(.center).frame(maxWidth: 420).padding(24).frame(maxWidth: .infinity)
        }
        .navigationTitle("Invite a friend").navigationBarTitleDisplayMode(.inline)
    }
}

struct StatusView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MeshAppearance.key) private var appearance = MeshAppearance.system
    @State private var name = ""
    @State private var notifications = true
    var body: some View {
        @Bindable var model = model
        NavigationStack {
            List {
                if let l = Alive.limit(notifications: notifications) { Label(l, systemImage: "exclamationmark.circle").font(.subheadline) }
                Section {
                    TextField("Your name", text: $name).onSubmit(rename)
                        .onChange(of: name) { name = limitedName(name) }
                } header: { Text("Name").foregroundStyle(Color.meshDetail) } footer: {
                    Text("Others can see your name, device ID and who you message.").foregroundStyle(Color.meshDetail)
                }
                Section {
                    AppearancePicker(selection: $appearance)
                } header: { Text("Appearance").foregroundStyle(Color.meshDetail) }
                Section {
                    NavigationLink { InviteView() } label: { Label("Invite a friend", systemImage: "qrcode") }
                    NavigationLink { WelcomeView(done: nil) } label: {
                        Label("How Bluetooth messaging works", systemImage: "bubble.left.and.bubble.right")
                    }
                }
                if let id = model.id {
                    Section {
                        QRCode(text: "btm:" + id.hex).frame(maxWidth: 220).frame(maxWidth: .infinity)
                        Text(id.grouped).font(.footnote.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity)
                    } header: { Text("Your code").foregroundStyle(Color.meshDetail) } footer: {
                        Text("Others scan this to confirm that they are really talking to you.").foregroundStyle(Color.meshDetail)
                    }
                }
                Section {
                    Toggle("Hide private text in alerts", isOn: $model.privateAlertsHidden)
                    Toggle("Hide chats and programs on Apple Watch", isOn: $model.watchChatsHidden)
                    NavigationLink { MutedWordsView() } label: {
                        LabeledContent {
                            Text(model.mutedWords.isEmpty ? "Off" : String(model.mutedWords.words.count))
                        } label: {
                            Label("Muted words", systemImage: "line.3.horizontal.decrease.circle")
                        }
                    }
                } header: { Text("Message privacy").foregroundStyle(Color.meshDetail) } footer: {
                    Text("The Watch app shows recent private texts and nearby programs while connected. Your iPhone still controls which notifications appear on your Watch.")
                        .foregroundStyle(Color.meshDetail)
                }
                if !model.blocked.isEmpty {
                    Section {
                        ForEach(model.blocked.sorted { $0.value < $1.value }, id: \.key) { id, name in
                            HStack { Text(name); Spacer(); Button("Unblock") { model.unblock(id) }.accessibilityLabel("Unblock \(name)") }
                        }
                    } header: { Text("Blocked people").foregroundStyle(Color.meshDetail) }
                }
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    if let s = model.mesh?.stats {
                        VStack(alignment: .leading, spacing: 14) {
                            LabeledContent("Bluetooth connections", value: "\(s.links)")
                            LabeledContent("People in range", value: "\(model.peers.count)")
                            LabeledContent("Packets received", value: "\(s.received)")
                            LabeledContent("Packets passed on for others", value: "\(s.forwarded)")
                            LabeledContent("Packets rejected", value: "\(s.invalid)")
                        }
                    }
                }
                Section {
                    Link("Contact and reports", destination: URL(string: "mailto:" + Safety.contact)!)
                    Link("Terms", destination: Safety.terms)
                    Link("Privacy", destination: Safety.privacy)
                } header: { Text("Help and rules").foregroundStyle(Color.meshDetail) }
            }
            .navigationTitle("You and the mesh").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { rename(); dismiss() } }
            .onAppear { if name.isEmpty { name = model.name } }
            .task { notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus != .denied }
        }
    }
    private func rename() {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty && n != model.name { model.name = n }
    }
}

struct VerifyView: View {
    let id: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var scanning = false
    @State private var mismatch = false
    private var chat: Conversation { model.conversation(id) ?? .init(id: id, name: "") }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if chat.verified { Label("You verified \(chat.name)", systemImage: "checkmark.seal.fill").font(.headline).foregroundStyle(.tint) }
                    else { Text("Anyone can call themselves \(chat.name). Scan the code on their phone to be sure it's them.").multilineTextAlignment(.center) }
                    if let me = model.id { QRCode(text: "btm:" + me.hex).frame(maxWidth: 220); Text("Your code, for \(chat.name) to scan").font(.footnote).foregroundStyle(.secondary) }
                    if DataScannerViewController.isSupported && !chat.verified {
                        Button { scanning = true } label: { Label("Scan \(chat.name)'s code", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity) }.buttonStyle(.prominent).controlSize(.large)
                    }
                    VStack(spacing: 4) {
                        Text("\(chat.name)'s digits").font(.footnote).foregroundStyle(.secondary)
                        Text(PeerID(id)?.grouped ?? "").font(.footnote.monospaced()).multilineTextAlignment(.center).textSelection(.enabled)
                    }
                }.padding(24)
            }
            .navigationTitle("Verify").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .sheet(isPresented: $scanning) {
                Scanner { s in
                    scanning = false
                    mismatch = !model.verify(scanned: s, expecting: id)
                }.ignoresSafeArea()
            }
            .alert("That code belongs to someone else", isPresented: $mismatch) { Button("OK") {} } message: {
                Text("This chat is not with the person whose code you scanned. Don't share anything private here.")
            }
        }
    }
}

struct Scanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    func makeCoordinator() -> Delegate { Delegate(found) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let v = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        v.delegate = context.coordinator
        return v
    }
    func updateUIViewController(_ v: DataScannerViewController, context: Context) { try? v.startScanning() }
    final class Delegate: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        private var done = false
        init(_ f: @escaping (String) -> Void) { found = f }
        func dataScanner(_ s: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let b) in items { if let t = b.payloadStringValue, !done { done = true; s.stopScanning(); found(t) } }
        }
    }
}
