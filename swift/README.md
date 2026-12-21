# Bluetooth messaging for Swift

Send texts, files and live data between nearby devices, without internet, accounts or servers. Every device passes
packets on for the others, and private messages are encrypted from device to device.

For iOS 16 and macOS 13 or newer. Nobody outside the project has audited it for security yet.

## Try it without Bluetooth

In one process on any Mac. Make a new folder next to this repository with these two files.

`Package.swift`:

```swift
// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Hello",
    platforms: [.macOS(.v13)],
    dependencies: [.package(path: "../bluetooth-messaging")],
    targets: [.executableTarget(name: "Hello", dependencies: [
        .product(name: "BluetoothMessaging", package: "bluetooth-messaging"),
    ])]
)
```

`Sources/Hello/main.swift`:

```swift
import BluetoothMessaging

func device(_ name: String) throws -> (Messenger, LoopbackTransport) {
    let air = LoopbackTransport() // instead of the radio
    let mesh = try Messenger(identity: Identity(), name: name, transport: air)
    mesh.start()
    return (mesh, air)
}
let (ada, a) = try device("Ada"), (relay, r) = try device("Relay"), (ben, b) = try device("Ben")
LoopbackTransport.connect(a, r) // Ada and Ben cannot hear each other,
LoopbackTransport.connect(r, b) // but both hear the device in the middle

try ada.send(text: "Hello through somebody else's device", to: ben.localID)
for await event in ben.events {
    if case .message(let m) = event { print("Ben got:", m.text ?? ""); break }
}
for await event in ada.events {
    if case .delivered = event { print("Ada knows that it arrived"); break }
}
```

`swift run` prints

```
Ben got: Hello through somebody else's device
Ada knows that it arrived
```

## Use it in an app

1. In Xcode: File, Add Package Dependencies, Add Local, and choose the folder `bluetooth-messaging`.
2. Add `NSBluetoothAlwaysUsageDescription` to the Info.plist, with a sentence that says what you need Bluetooth for.
   Without it iOS ends the app at the first use of Bluetooth.
3. If the app should stay reachable while it is not open, switch on the background modes "Uses Bluetooth LE accessories"
   and "Acts as a Bluetooth LE accessory".

A whole app. Start it on two iPhones:

```swift
import BluetoothMessaging
import SwiftUI

@main
struct HelloApp: App {
    @StateObject private var model = Model()
    var body: some Scene {
        WindowGroup {
            List {
                Section("People") {
                    ForEach(model.people) { person in
                        Button("Say hello to \(person.name)") { model.hello(person) }
                    }
                }
                Section("What happened") {
                    ForEach(Array(model.lines.enumerated()), id: \.offset) { Text($0.element) }
                }
            }
            .task { await model.run() }
        }
    }
}

@MainActor
final class Model: ObservableObject {
    @Published private(set) var people: [Peer] = []
    @Published private(set) var lines: [String] = []
    private var mesh: Messenger?

    func run() async {
        guard mesh == nil else { return }
        do {
            let mesh = try Messenger(identity: .keychain(), name: "Ada")
            self.mesh = mesh
            mesh.start()
            for await event in mesh.events {
                people = mesh.peers
                switch event {
                case .message(let m): lines.append("\(name(m.from)): \(m.text ?? m.name)")
                case .delivered(let peer, _): lines.append("\(name(peer)) has it")
                case .failed(let peer, _, _, let why): lines.append("\(name(peer)): \(why)")
                case .bluetooth(.unauthorized): lines.append("Allow Bluetooth for this app in Settings")
                default: break
                }
            }
        } catch { lines.append("\(error)") }
    }
    func hello(_ person: Peer) {
        do { try mesh?.send(text: "Hello", to: person.id) } catch { lines.append("\(error)") }
    }
    private func name(_ id: PeerID) -> String { people.first { $0.id == id }?.name ?? id.short }
}
```

The iOS simulator has no Bluetooth. Use a `LoopbackTransport` and a second messenger that answers there, as
[DemoPeers.swift](../apps/ios/Sources/DemoPeers.swift) does.

## Which way to send

| You want to | Use | What you get |
|---|---|---|
| write to one person, or send a file | `send(text:to:)`, `send(file:to:)`, `send(_:to:)` | encrypted, repeated until it has arrived, `.delivered` or `.failed` |
| tell everyone nearby | `publish(_:topic:)`, up to 320 bytes | signed, readable by everybody, not confirmed |
| reach only people with the same key | `publish(_:topic:channelKey:)` and `join(channelKey:)` | the same, readable only with the 32-byte key |
| send small values all the time, such as a position | `datagram(_:to:)`, up to 440 bytes | encrypted, not repeated: the next one replaces it |
| stream voice, video or typing | `send(_: StreamPacket, to:)` | the same, with numbered packets and a `JitterBuffer` for the receiver |

A message to somebody who is out of range waits, and fails with `.timeout` after two minutes without progress. If it
matters, send it again at the next `.peerUp`.

Publications arrive only for topics that you subscribe to. `*` stands for one level and `**` for any number.

```swift
try mesh.subscribe("room/*/temperature")
try mesh.publish(Data("21.5".utf8), topic: "room/kitchen/temperature")
```

Nobody confirms a publication. `publish` returns how many devices next to you took it at once, and `.passedOn` brings
the new total when one more takes it within the next minute:

```swift
let sent = try mesh.publish(Data("Anybody there?".utf8), topic: "chat/public")
var phones = sent.passedTo                           // "Passed to 2 phones"

// later, where you read mesh.events
case .passedOn(sent.number, let total, _): phones = total
```

With 0 and nobody connected, publish it again at the next `.peerUp`.

## What arrives

Read `mesh.events` in one place only and pass on from there what others need.

| Event | Meaning |
|---|---|
| `.bluetooth` | switched on, off, or not allowed |
| `.peerUp`, `.peerUpdated`, `.peerDown` | somebody is reachable, has another name or distance, is gone |
| `.message` | a complete text, piece of data or file. A received file is in `options.downloads`; move it or delete it. A small one comes as `.data` instead |
| `.offer` | something larger begins to arrive. If `accepted` is false it is above `autoAcceptLimit` and waits for `accept` or `reject` |
| `.receiving`, `.sending` | progress in bytes |
| `.delivered`, `.failed` | how a message that you sent has ended |
| `.published` | something on a topic that you subscribe to |
| `.passedOn` | one more device next to you took something that you published |
| `.datagram`, `.stream`, `.position`, `.signal` | live data, see the documentation of each |
| `.otherVersion` | a device nearby speaks another version of the protocol, and one of the two needs an update. 0.1 and 0.2 cannot talk to each other |

## Identity

`Identity.keychain()` creates the private keys at the first start and finds them again later. If it throws, the device
has not been unlocked since it was started: try again later and do not create a new identity, because others would take
you for somebody else.

Two people can have the same name. Compare the IDs, for example with a QR code.

To start again as somebody new, delete the Keychain item "bluetooth-messaging.identity". `Identity()` is not stored, for
tests.

## In the background

With both background modes iOS wakes the app for a few seconds when a frame arrives, a connection comes or goes, or the
search finds somebody. Between them the app is suspended and sends nothing.

- A message from a connected device arrives while the phone is in a pocket. Show a notification when you receive it.
- People further away lose sight of a phone that nothing has woken for about 105 seconds.
- An iPhone with the app in the background can be found by other iPhones, but not by Android phones or computers. The
  iPhone has to find those, and it does.
- To be started again after iOS has removed the app from memory, pass
  `transport: CoreBluetoothTransport(restoreID: "some.fixed.name")` and create the messenger at launch, not when a view
  appears. iOS does not do this after the user has closed the app by swiping it away.

## When something does not work

| You see | Reason |
|---|---|
| no `.peerUp` in the simulator | it has no Bluetooth, see above |
| `.bluetooth(.unauthorized)` | Bluetooth is not allowed for the app; on a Mac the permission belongs to Terminal or Xcode |
| `MeshError.full` | 32 messages are under way, or the radio cannot keep up: wait for the next `.delivered` or `.failed` |
| `MeshError.noSession` | the first datagram only sets up encryption: send it again after `.secured` |
| `.otherVersion` | update the older of the two devices |

## The code

[Messenger.swift](Sources/BluetoothMessaging/Messenger.swift) wraps the C library in [core](../core), and
[CoreBluetoothTransport.swift](Sources/BluetoothMessaging/CoreBluetoothTransport.swift) moves the frames. For another
radio write your own `LinkTransport`. `swift test` in the folder above this one runs the tests, without Bluetooth.

See also the [Mesh app](../apps/ios), [Security](../docs/SECURITY.md) and [what has been tested](../docs/STATUS.md).
