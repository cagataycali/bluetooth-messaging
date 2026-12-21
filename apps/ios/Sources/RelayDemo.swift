import BluetoothMessaging
import Foundation

/// A private conversation that can be tried before granting Bluetooth access.
/// Only two links exist, so even the reply must go through Sam. All three
/// identities are temporary and none of the events enter the real inbox.
enum RelayDemo {
    static let question = "Meet by the stage?"
    static let reply = "See you there!"

    static func exchange() async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await run() }
            group.addTask {
                try await Task.sleep(for: .seconds(8))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    private static func run() async throws {
        let a = LoopbackTransport(), b = LoopbackTransport(), c = LoopbackTransport()
        let you = try Messenger(identity: Identity(), name: "You", transport: a)
        let sam = try Messenger(identity: Identity(), name: "Sam", transport: b)
        let mia = try Messenger(identity: Identity(), name: "Mia", transport: c)
        you.start()
        sam.start()
        mia.start()
        defer { you.stop(); sam.stop(); mia.stop() }
        LoopbackTransport.connect(a, b)
        LoopbackTransport.connect(b, c)

        let transfer = try you.send(text: question, to: mia.localID)
        for await event in mia.events {
            if case .message(let message) = event, message.from == you.localID, message.text == question {
                try mia.send(text: reply, to: you.localID)
                break
            }
        }
        var delivered = false, answered = false
        for await event in you.events {
            switch event {
            case .delivered(mia.localID, transfer): delivered = true
            case .message(let message) where message.from == mia.localID && message.text == reply: answered = true
            default: break
            }
            if delivered && answered && sam.stats.forwarded > 0 { return }
        }
        throw CancellationError()
    }
}
