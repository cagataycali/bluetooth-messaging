import Foundation
import Observation
import UserNotifications
import WatchConnectivity

@MainActor @Observable
final class WristLink: NSObject, WCSessionDelegate, UNUserNotificationCenterDelegate {
    enum State { case connecting, delayed, connected, away, incompatible }
    private(set) var state = State.connecting
    private(set) var inbox: WatchInbox?
    private(set) var handoff = WatchHandoff()
    var path: [UUID] = []

    @ObservationIgnored private var requestedLine: UUID?
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var latest = Date.distantPast
    @ObservationIgnored private var pull: UUID?
    @ObservationIgnored private var attempt: UUID?
    @ObservationIgnored private var pullTimeout: Task<Void, Never>?
    @ObservationIgnored private var sendTimeout: Task<Void, Never>?
    @ObservationIgnored private var recovery: Task<Void, Never>?

    func appear() {
        foreground = true
        guard WCSession.isSupported() else { state = .incompatible; return }
        let session = WCSession.default
        if session.delegate !== self { session.delegate = self }
        if session.activationState == .activated { refresh(); return }
        state = .connecting
        session.activate()
        // On a fresh install, session activation itself can stall before a request is even sent.
        pullTimeout?.cancel()
        pullTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, self.foreground, self.state == .connecting, self.pull == nil else { return }
            if session.activationState == .activated { self.refresh(); return }
            session.activate()
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            if self.state == .connecting && self.pull == nil { self.refresh() }
        }
    }

    func background() {
        foreground = false
        recovery?.cancel()
        recovery = nil
        pull = nil
        pullTimeout?.cancel()
        inbox = nil
        state = .connecting
    }

    private func lostConnection() {
        guard foreground else { return }
        pull = nil
        pullTimeout?.cancel()
        state = .away
        inbox = nil
        if let draft = handoff.pending { handoff.uncertain(draft.id) }
        checkCompanion()
    }

    /// Registration can complete after the first reachability callback. Retry
    /// only an inbox read while the app is open, never a reply or a program request.
    private func checkCompanion() {
        guard foreground, recovery == nil else { return }
        recovery = Task { [weak self] in
            for delay in [3, 8, 16] {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self, self.foreground else { return }
                guard self.state == .away else { continue }
                let session = WCSession.default
                if session.activationState != .activated { session.activate() }
                else if session.isReachable { self.refresh() }
            }
            // Keep the completed task until an update or a new foreground
            // session. A succession of timeouts must not restart the loop.
        }
    }

    private func apply(_ update: WatchUpdate) {
        guard foreground, update.issued >= latest else { return }
        recovery?.cancel()
        recovery = nil
        latest = update.issued
        pull = nil
        pullTimeout?.cancel()
        inbox = update.inbox
        handoff.reconcile(update.inbox)
        if handoff.pending == nil {
            attempt = nil
            sendTimeout?.cancel()
        }
        state = .connected
        if let source = requestedLine {
            requestedLine = nil
            path = update.inbox.chatForNotice(source).map { [$0] } ?? []
        } else if let id = path.last, update.inbox.phone != .unavailable, update.inbox.chat(id) == nil {
            path = []
        }
    }

    func refresh() {
        guard foreground, pull == nil || state == .delayed || state == .away else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable,
              let packet = WatchWire.encode(WatchRequest.refresh) else { lostConnection(); return }
        let request = UUID()
        pull = request
        if inbox == nil { state = .connecting }
        pullTimeout?.cancel()
        pullTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard let self, self.pull == request else { return }
            // Installing the companion or waking the phone can take longer than the
            // spinner should stay up. Still accept this reply until the user retries.
            self.inbox = nil
            self.state = .delayed
            // The simulator and a powered-off companion can both report a reachable
            // session without responding. Offer recovery while still accepting a late reply.
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            if self.pull == request {
                self.state = .away
                self.checkCompanion()
            }
        }
        session.sendMessageData(packet) { [weak self] data in
            Task { @MainActor in
                guard let self, self.pull == request else { return }
                guard let reply = WatchWire.decode(WatchUpdate.self, from: data) else {
                    self.pull = nil
                    self.pullTimeout?.cancel()
                    self.inbox = nil
                    self.state = .incompatible
                    return
                }
                // A solicited response to our current pull also re-establishes the
                // time baseline when the iPhone clock has changed.
                self.latest = reply.issued
                self.apply(reply)
            }
        } errorHandler: { [weak self] _ in
            Task { @MainActor in if self?.pull == request { self?.lostConnection() } }
        }
    }

    func send(_ draft: WatchSend, allowProgram: Bool = false) {
        let session = WCSession.default
        guard foreground, session.activationState == .activated, session.isReachable else {
            lostConnection()
            return
        }
        guard let chat = inbox?.chat(draft.chat), chat.program?.address == draft.programAddress,
              let packet = WatchWire.encode(WatchRequest.send(draft)),
              handoff.begin(draft, allowProgram: allowProgram) else { return }
        let token = UUID()
        attempt = token
        sendTimeout?.cancel()
        sendTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            if self?.attempt == token { self?.handoff.uncertain(draft.id); self?.refresh() }
        }
        session.sendMessageData(packet) { [weak self] data in
            Task { @MainActor in
                guard let self, self.attempt == token else { return }
                #if targetEnvironment(simulator)
                if draft.programAddress != nil, UserDefaults.standard.bool(forKey: "dropWatchProgramReceipt") { return }
                #endif
                self.sendTimeout?.cancel()
                guard let reply = WatchWire.decode(WatchUpdate.self, from: data), let result = reply.result else {
                    self.handoff.uncertain(draft.id)
                    return
                }
                self.handoff.finish(draft.id, result: result)
                self.apply(reply)
            }
        } errorHandler: { [weak self] _ in
            Task { @MainActor in
                guard let self, self.attempt == token else { return }
                self.sendTimeout?.cancel()
                self.handoff.uncertain(draft.id)
                if self.handoff.pending != nil { self.refresh() }
            }
        }
    }

    func edit(_ text: String, in chat: UUID) {
        guard path.last == chat, inbox == nil || inbox?.chat(chat) != nil else { return }
        handoff.edit(text, in: chat)
    }

    func discard() {
        guard !handoff.sending else { return }
        attempt = nil
        sendTimeout?.cancel()
        handoff.resetAttempt()
    }

    // A tap can foreground the Watch app. The background text action belongs to
    // the iPhone that issued the alert, and must never trigger another send here.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler complete: @escaping () -> Void) {
        Task { @MainActor in
            defer { complete() }
            let request = response.notification.request
            guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
                  request.content.categoryIdentifier == WatchInbox.privateCategory,
                  let id = UUID(uuidString: request.identifier) else { return }
            requestedLine = id
            refresh()
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in refresh() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in
            if session.isReachable { refresh() } else { lostConnection() }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData data: Data) {
        guard let update = WatchWire.decode(WatchUpdate.self, from: data) else { return }
        #if targetEnvironment(simulator)
        // Test a missed live update while replies to explicit inbox reads still arrive.
        if UserDefaults.standard.bool(forKey: "dropWatchProgramUpdates"),
           update.inbox.programs?.contains(where: { $0.program?.question.isEmpty == false }) == true { return }
        #endif
        Task { @MainActor in
            guard session.isReachable else { return }
            apply(update)
        }
    }
}
