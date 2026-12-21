import AppIntents
import BluetoothMessaging
import Foundation

// What Siri, the Shortcuts app and the Action button can do. A call for help is left out on purpose: it needs a finger
// on the button for three seconds, so that nobody starts one by mistake.

enum SiriProblem: Error, CustomLocalizedStringResourceConvertible {
    case notReady, notSent
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady: "Open Mesh once and enter your name first."
        case .notSent: "Mesh could not send that. Messages to everyone nearby have to be short."
        }
    }
}

@MainActor private func ready() throws -> AppModel {
    let m = AppModel.shared
    m.open()
    guard m.mesh != nil, !m.name.isEmpty else { throw SiriProblem.notReady }
    return m
}
/// Looks again every 200 ms, because the mesh needs a moment after Siri has started the app.
@MainActor private func wait(_ seconds: Double, until done: () -> Bool) async {
    let end = Date().addingTimeInterval(seconds)
    while !done() && Date() < end { try? await Task.sleep(for: .milliseconds(200)) }
}

struct PersonEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Person"
    static let defaultQuery = PersonQuery()
    let id: String
    let name: String
    let note: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(note)") }
    var isPublic: Bool { id == Conversation.publicID }
    static var everyone: PersonEntity { .init(id: Conversation.publicID, name: "Everyone nearby", note: "Readable by everyone in the mesh") }
}
struct PersonQuery: EntityStringQuery {
    /// People we have a chat with come before strangers, because anybody can give themselves any name.
    @MainActor static func people(_ m: AppModel) -> [PersonEntity] {
        let known = m.conversations.filter { !$0.isPublic }.map {
            PersonEntity(id: $0.id, name: $0.name, note: ($0.verified ? "Verified, " : "") + reach($0.peer.flatMap { m.peers[$0] }).lowercased())
        }
        let ids = Set(known.map(\.id))
        let new = m.peers.values.filter { !ids.contains($0.id.hex) }.sorted { ($0.hops, $0.name) < ($1.hops, $1.name) }
            .map { PersonEntity(id: $0.id.hex, name: $0.name, note: "No chat yet, \(reach($0).lowercased())") }
        return known + new
    }
    @MainActor func entities(for ids: [String]) async throws -> [PersonEntity] { ([.everyone] + Self.people(.shared)).filter { ids.contains($0.id) } }
    @MainActor func entities(matching s: String) async throws -> [PersonEntity] { Self.matching(s, Self.people(.shared)) }
    @MainActor func suggestedEntities() async throws -> [PersonEntity] { [.everyone] + Self.people(.shared) }

    static func matching(_ s: String, _ people: [PersonEntity]) -> [PersonEntity] {
        let found = ([.everyone] + people).filter { $0.name.localizedStandardContains(s) }
        let exact = found.filter { $0.name.compare(s, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        return exact.isEmpty ? found : exact
    }
}

struct SendMessageIntent: AppIntent {
    static let title: LocalizedStringResource = "Send a message"
    static let description = IntentDescription("Sends a message over Bluetooth to one person or to everyone nearby.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "To", requestValueDialog: "Who is it for?") var person: PersonEntity
    @Parameter(title: "Message", requestValueDialog: "What do you want to say?") var text: String
    static var parameterSummary: some ParameterSummary { Summary("Send \(\.$text) to \(\.$person)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = try ready()
        let stranger = !person.isPublic && m.conversation(person.id) == nil
        let question: IntentDialog = person.isPublic ? "Everyone in the mesh can read this: “\(text)”. Send it?"
            : stranger ? "You have no chat with \(person.name) yet, and nobody has checked that name. Send “\(text)”?" : "Send “\(text)” to \(person.name)?"
        try await requestConfirmation(result: .result(dialog: question), confirmationActionName: .send)
        guard m.send(text: text, to: person.id), let sent = m.conversation(person.id)?.messages.last?.id else {
            m.alert = nil // Siri says it
            throw SiriProblem.notSent
        }
        let state = { m.conversation(person.id)?.messages.first { $0.id == sent }?.state }
        await wait(8) { [.delivered, .passed, .failed].contains(state()) }
        switch state() {
        case .delivered: return .result(dialog: "\(person.name) has it.")
        case .passed:
            let count = m.conversation(person.id)?.messages.first { $0.id == sent }?.phones ?? 0
            if count == 1 { return .result(dialog: "Passed to 1 phone.") }
            return .result(dialog: "Passed to \(count) phones.")
        case .failed: throw SiriProblem.notSent
        default: return .result(dialog: "It has not arrived yet. Mesh sends it when \(person.isPublic ? "somebody" : person.name) is in range and Mesh is running.")
        }
    }
}

struct NearbyIntent: AppIntent {
    static let title: LocalizedStringResource = "Who is nearby"
    static let description = IntentDescription("Says who can be reached over Bluetooth at the moment, also through others.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = try ready()
        await wait(8) { !m.peers.isEmpty }
        return .result(dialog: "\(Self.words(m.peers.values.map { ($0.name, $0.hops) }))")
    }
    static func words(_ people: [(name: String, hops: Int)]) -> String {
        let near = people.filter { $0.hops == 0 }.map(\.name).sorted(), far = people.filter { $0.hops > 0 }.map(\.name).sorted()
        func list(_ n: [String]) -> String { (n.count > 5 ? Array(n.prefix(4)) + ["\(n.count - 4) more"] : n).formatted(.list(type: .and).locale(Locale(identifier: "en_US"))) }
        if people.isEmpty { return "Mesh does not see anybody at the moment." }
        if far.isEmpty { return "Nearby: \(list(near))." }
        if near.isEmpty { return "Through others: \(list(far))." }
        return "Nearby: \(list(near)). Through others: \(list(far))."
    }
}

struct TalkIntent: AppIntent {
    static let title: LocalizedStringResource = "Open the walkie-talkie"
    static let description = IntentDescription("Opens the walkie-talkie for one person or for everyone nearby. You still hold the button to talk.")
    static let openAppWhenRun = true
    @Parameter(title: "With") var person: PersonEntity?
    static var parameterSummary: some ParameterSummary { Summary("Open the walkie-talkie with \(\.$person)") }
    @MainActor func perform() async throws -> some IntentResult {
        try ready().openTalk(person?.id ?? Conversation.publicID)
        return .result()
    }
}

struct SafeIntent: AppIntent {
    static let title: LocalizedStringResource = "Say that I am safe"
    static let description = IntentDescription("Tells the people who have a chat with you that you are safe. Your position is not sent.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let m = try ready()
        try await requestConfirmation(result: .result(dialog: "Tell the people you have a chat with that you are safe?"), confirmationActionName: .send)
        m.emergency.iAmSafe(practice: false, withPlace: false)
        await wait(8) { (m.emergency.safe?.phones ?? 0) > 0 }
        let n = m.emergency.safe?.phones ?? 0
        return .result(dialog: n == 0 ? "Nobody is in range yet. Mesh passes it on when somebody comes." : n == 1 ? "One phone nearby has it and passes it on." : "\(n) phones nearby have it and pass it on.")
    }
}

/// No phrase contains a person. The Shortcuts app of iOS 26.4 makes one tile for those, writes the last person on it and sends to
/// the first, so a private message would have gone to everyone. Siri asks who it is for instead.
struct MeshShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SendMessageIntent(), phrases: ["Send a message with \(.applicationName)", "Send a \(.applicationName) message"],
                    shortTitle: "Send a message", systemImageName: "bubble.left.fill")
        AppShortcut(intent: NearbyIntent(), phrases: ["Who is nearby in \(.applicationName)", "Who is near me in \(.applicationName)"], shortTitle: "Who is nearby", systemImageName: "person.3.fill")
        AppShortcut(intent: TalkIntent(), phrases: ["Open the walkie-talkie in \(.applicationName)", "Open the \(.applicationName) walkie-talkie"],
                    shortTitle: "Walkie-talkie", systemImageName: "person.wave.2.fill")
        AppShortcut(intent: SafeIntent(), phrases: ["Tell \(.applicationName) I am safe", "Say I am safe with \(.applicationName)"], shortTitle: "I am safe", systemImageName: "checkmark.circle.fill")
    }
}
