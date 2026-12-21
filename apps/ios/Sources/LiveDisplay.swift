import ActivityKit
import Foundation
import Observation

/// Keeps the Lock Screen and the Dynamic Island in step with a running call for help and with a walkie-talkie that keeps
/// listening. Everything is said by this phone itself; nothing comes from a server.
@MainActor
final class LiveDisplay {
    private weak var model: AppModel?
    private var shown: [String: Activity<MeshActivity>] = [:]
    private var last: [String: MeshActivity.ContentState] = [:]
    private var due: Task<Void, Never>?

    struct Wanted { let attributes: MeshActivity; let state: MeshActivity.ContentState; let stale: Date }

    init(_ model: AppModel) {
        self.model = model
        // What an earlier run of the app has left behind says nothing true any more.
        for a in Activity<MeshActivity>.activities { Task { await a.end(nil, dismissalPolicy: .immediate) } }
        watch()
    }
    /// Looks again after every change, but at most three times a second: voice changes the talkers with every packet.
    private func watch() {
        withObservationTracking { _ = wanted() } onChange: { [weak self] in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                self?.update()
                self?.watch()
            }
        }
    }
    func wanted() -> [String: Wanted] {
        guard let model else { return [:] }
        var r: [String: Wanted] = [:]
        if let m = model.emergency.mine {
            let n = m.answers.count
            let detail = m.answers.last?.words ?? (m.waiting && m.phones == nil ? "Nobody is in range yet. Mesh keeps trying." : "Mesh repeats it while it is running.")
            r["help"] = Wanted(attributes: MeshActivity(kind: m.practice ? .practice : .help, since: m.started),
                               state: .init(title: "Your call for help is running", detail: detail, phones: m.phones ?? 0, answers: n),
                               stale: max(m.due, Date()).addingTimeInterval(180))
        }
        for chat in model.live.listening {
            let name = chat == Conversation.publicID ? "everyone nearby" : model.conversation(chat)?.name ?? "somebody"
            let who = model.live.talkers[chat]?.name
            r[chat] = Wanted(attributes: MeshActivity(kind: .talk, since: Date(), chat: chat),
                             state: .init(title: who.map { "\($0) is talking" } ?? "Listening to \(name)", detail: "Walkie-talkie", speaking: who != nil),
                             stale: Date().addingTimeInterval(300))
        }
        return r
    }
    /// Also called when the app comes to the front, because only then can something new be shown.
    func update(refresh: Bool = false) {
        let now = wanted()
        for (id, a) in shown where now[id] == nil || now[id]?.attributes.kind != a.attributes.kind {
            shown[id] = nil
            last[id] = nil
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
        for (id, w) in now {
            let content = ActivityContent(state: w.state, staleDate: w.stale)
            if let a = shown[id], a.activityState == .active || a.activityState == .stale {
                if refresh || last[id] != w.state { Task { await a.update(content) } }
            } else if ActivityAuthorizationInfo().areActivitiesEnabled {
                shown[id] = try? Activity.request(attributes: w.attributes, content: content) // fails in the background
            }
            last[id] = w.state
        }
        // Says again that it is true, as long as this app runs. Without that, the display says "Open Mesh to go on".
        due?.cancel()
        due = now.isEmpty ? nil : Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled { self?.update(refresh: true) }
        }
    }
}
