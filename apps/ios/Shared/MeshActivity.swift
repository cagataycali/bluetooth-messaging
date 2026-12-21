import ActivityKit
import Foundation

/// What the Lock Screen and the Dynamic Island show: our own call for help, or a walkie-talkie that keeps listening.
struct MeshActivity: ActivityAttributes {
    enum Kind: String, Codable, Hashable { case help, practice, talk }
    struct ContentState: Codable, Hashable {
        var title = "", detail = ""
        /// Phones that took the call, or nil for the walkie-talkie.
        var phones: Int?
        var answers = 0
        /// Somebody is talking at this moment.
        var speaking = false
    }
    let kind: Kind, since: Date
    /// The chat of the walkie-talkie, empty for a call.
    var chat = ""

    var link: URL { URL(string: kind == .talk ? "mesh-app://talk/\(chat)" : "mesh-app://emergency")! }
}

extension MeshActivity {
    /// Keep the icon, VoiceOver and visible copy in agreement, even after the phone stops updating.
    struct Presentation {
        let kind: Kind
        let state: ContentState
        let stale: Bool
        var title: String {
            if stale { return "Status unavailable" }
            return kind == .practice ? "Practice call active" : state.title
        }
        var detail: String { stale ? "Check Mesh on iPhone." : state.detail }
        var symbol: String {
            if stale { return "clock.badge.questionmark" }
            switch kind {
            case .practice: return "flag.fill"
            case .help: return "sos"
            case .talk: return "person.wave.2.fill"
            }
        }
        var compactLabel: String { stale && kind == .practice ? "Practice. " + title : title }
        var phones: Int? { stale ? nil : state.phones }
        var smallTitle: String {
            switch kind {
            case .practice: return "Practice"
            case .help: return "Call for help"
            case .talk: return "Walkie-talkie"
            }
        }
        var smallDetail: String {
            if stale { return "Status unavailable. Check iPhone." }
            if kind == .talk { return title }
            guard let count = phones, count > 0 else { return "Waiting for a phone" }
            return count == 1 ? "Passed to 1 phone" : "Passed to \(count) phones"
        }
    }
}
