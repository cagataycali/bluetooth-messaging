import BluetoothMessaging
import SwiftUI

/// Blocking and reporting. There is no server that could remove somebody, so every phone decides for itself whom it ignores.
enum Safety {
    static let contact = "cagatay.developer@gmail.com"
    static let site = "https://cagataycali.github.io/bluetooth-messaging/docs/"
    static let download = URL(string: site + "download.html")!
    static let privacy = URL(string: site + "privacy.html")!, terms = URL(string: site + "terms.html")!

    /// An email that the person sees and can change before they send it.
    static func report(_ name: String, _ id: String, _ text: String? = nil) -> URL {
        var c = URLComponents()
        c.scheme = "mailto"
        c.path = contact
        let what = text.map { "\nMessage: \($0)" } ?? ""
        c.queryItems = [.init(name: "subject", value: "Report from Mesh"),
                        .init(name: "body", value: "What happened:\n\n\nPerson: \(name)\nCode: \(id)\(what)")]
        return c.url!
    }
}

/// The two entries for the menus at a message and in a chat.
struct SafetyButtons: View {
    let person: PeerID, name: String
    var text: String?
    @Binding var blocking: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    var body: some View {
        Button("Report", systemImage: "exclamationmark.bubble") {
            openURL(Safety.report(name, person.hex, text)) { opened in
                if !opened { model.alert = "No email app is set up. Write to \(Safety.contact) and say what happened." }
            }
        }
        Button("Block \(name)", systemImage: "hand.raised", role: .destructive) { blocking = true }
    }
}

extension View {
    func confirmsBlocking(_ person: PeerID?, _ name: String, _ shown: Binding<Bool>, _ model: AppModel) -> some View {
        confirmationDialog("Block \(name)?", isPresented: shown, titleVisibility: .visible) {
            Button("Block", role: .destructive) { if let person { model.block(person, name: name) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You will no longer see anything from them, not even a call for help. Your chat with them is deleted. They are not told.")
        }
    }
}
