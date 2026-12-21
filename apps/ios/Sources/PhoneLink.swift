import Foundation
import Observation
import WatchConnectivity

/// The iPhone is the only mesh endpoint. Send a fresh, bounded view only while the Watch is reachable.
@MainActor
final class PhoneLink: NSObject, WCSessionDelegate {
    static let shared = PhoneLink()
    private weak var model: AppModel?
    private var observing = false
    private var last: WatchInbox?

    func start(_ model: AppModel) {
        guard WCSession.isSupported() else { return }
        self.model = model
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    private func update() {
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled,
              session.isReachable, let model else {
            last = nil
            return
        }
        let inbox: WatchInbox
        if observing {
            // The Watch may have gone away and come back without a change to the model.
            guard last == nil else { return }
            inbox = model.watchInbox()
        } else {
            observing = true
            inbox = withObservationTracking { model.watchInbox() } onChange: { [weak self] in
                Task { @MainActor in
                    // One Bluetooth event can change the peers, queue and conversation together.
                    try? await Task.sleep(for: .milliseconds(120))
                    self?.observing = false
                    self?.update()
                }
            }
        }
        guard inbox != last, let data = WatchWire.encode(WatchUpdate(inbox: inbox)) else { return }
        last = inbox
        session.sendMessageData(data, replyHandler: nil) { [weak self] _ in
            Task { @MainActor in self?.last = nil }
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in update() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in update() }
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in update() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        Task { @MainActor in last = nil }
    }

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData data: Data,
                             replyHandler: @escaping (Data) -> Void) {
        Task { @MainActor in
            guard session.activationState == .activated, let model,
                  let request = WatchWire.decode(WatchRequest.self, from: data) else {
                replyHandler(Data())
                return
            }
            let reply = model.answerWatch(request)
            replyHandler(WatchWire.encode(reply) ?? Data())
            last = reply.inbox
            update()
        }
    }
}
