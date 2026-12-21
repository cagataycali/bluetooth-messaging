# The ideas, one at a time

Each idea comes with a few lines of JavaScript to paste into your browser. You need no second device and no Bluetooth.

Jump to: [Identity](#identity) [Peers](#peers) [Messages](#messages) [Delivered](#what-delivered-means)
[Topics](#topics) [Relaying](#relaying) [Encryption](#encryption) [Streams](#streams) [Places](#places) [Why a
library](#what-the-library-does-for-you)

## Before you start

1. Open the [example page](https://cagataycali.github.io/bluetooth-messaging/examples/plain/) and press **Try without
   Bluetooth**. Ada, Ben and a kitchen sensor appear, simulated with the real library. Ben can only be reached through
   Ada.
2. Open the browser's console: F12, or Option-Command-J in Chrome on a Mac.
3. Paste the samples one after the other. `mesh` is your own device.

## Identity

A device makes 32 random bytes once and keeps them secret. Its **ID** is a fingerprint of the keys made from them: 32
digits (0 to 9 and a to f) that nobody else can use.

```js
console.log(mesh.name, mesh.id)
```

Anybody can call themselves Ada. Compare the IDs, for example with the QR code in the apps.

## Peers

Peers are all the people and devices that can be reached right now, also through others. `hops` is the number of devices
in between.

```js
const ben = mesh.peers.find((p) => p.name === "Ben")
console.log(ben.id, "hops:", ben.hops)
```

The events `peerUp`, `peerUpdated` and `peerDown` tell you when they come and go.

## Messages

A message goes to one person, as a text or a file, and is always encrypted.

```js
mesh.addEventListener("message", ({ detail }) => {
  const { name } = mesh.peer(detail.from)
  console.log(name, "wrote:", detail.text)
})

await mesh.send(ben.id, "Where are you?")
```

```js
const list = new File(["Water\nBatteries\nRadio"], "list.txt")
await mesh.send(ben.id, list)
```

If the person is out of range, `send` waits, two minutes or as long as you say.

### What delivered means

`send` finishes when the other device has handed the complete message to its application, and the application has not
refused it. If it refuses, for example because the disk is full, the sender sees a failure.

> [!IMPORTANT]
> "Delivered" does not mean that somebody has read it. If `send` fails because the time is up, the message may still have
> arrived.

## Topics

A publication goes to everybody who has subscribed to its **topic**. It holds up to 320 bytes. In a subscription, `*`
stands for one level and `**` for any number.

```js
mesh.addEventListener("published", ({ detail }) =>
  console.log(detail.topic, detail.name, detail.text))
mesh.subscribe("sensors/*/temperature")
```

The public room of the apps is the topic `chat/public`. Publications are signed, but nobody confirms them. You only learn
how many devices next to you have taken yours:

```js
const { passedTo } = mesh.publish("chat/public", "Hello all")
console.log("Devices that have taken it:", passedTo)
```

A call for help can be marked as urgent. Other devices then pass it on before everything else: three at once from each
person, and then one every 20 seconds.

```js
mesh.publish("chat/public", "Somebody is hurt at the bridge",
  { urgent: true })
```

## Relaying

Every device passes packets on for others, unless you switch it off. A packet can travel over up to 30 connections.

```js
const near = mesh.neighbors().map((id) => mesh.peer(id).name)
console.log("Connected to me:", near.join(", "))
console.log("Passed on for others:", mesh.stats.forwarded)
```

`mesh.neighbors(ben.id)` gives the neighbours of somebody else. 

## Encryption

Messages to one person are encrypted from device to device. Publications can be read by everybody, unless you use a
**channel key** that you have shared with your group.

```js
const key = crypto.getRandomValues(new Uint8Array(32))
mesh.join(key) // read what is published with this key
mesh.publish("team/north", "Meet at six", { key })
```

[Security](SECURITY.md) says what others can still see.

## Streams

Live voice, video and typing are small encrypted packets that are not repeated, because they would come too late. This
sends one packet of live text:

```js
const { encodeStreamPacket } = BluetoothMessaging
const packet = encodeStreamPacket({
  codec: "text", stream: 7, seq: 0, start: true, data: "I am",
})
mesh.datagram(ben.id, packet)
```

A datagram is sent at once or not at all. If it fails right after the first contact, encryption is still being set up:
try again a moment later.

## Places

A place is an ordinary message with coordinates.

```js
const { formatPlace } = BluetoothMessaging
const meeting = { latitude: 41.00824, longitude: 28.97836 }
await mesh.send(ben.id,
  formatPlace({ ...meeting, label: "Meeting point" }))
```

You can also share your own position with one person again and again, so that their compass points to you:

```js
mesh.sendPosition(ben.id, { fix: { ...meeting, accuracy: 8 } })
```

## What the library does for you

This is what an iPhone needs to send a few bytes to one device in range, with Apple's own interface:

```swift
import CoreBluetooth

let service = CBUUID(
    string: "6C6F7665-0000-4000-8000-000000000001")
let inbox = CBUUID(
    string: "6C6F7665-0000-4000-8000-000000000002")

final class Sender: NSObject, CBCentralManagerDelegate,
                    CBPeripheralDelegate {
    private lazy var central =
        CBCentralManager(delegate: self, queue: nil)
    private var phone: CBPeripheral?
    private var waiting = Data()

    func send(_ text: String) {
        waiting = Data(text.utf8)
        _ = central // makes it, and that starts everything
    }
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        guard c.state == .poweredOn else { return }
        c.scanForPeripherals(withServices: [service])
    }
    func centralManager(_ c: CBCentralManager,
                        didDiscover p: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi: NSNumber) {
        phone = p // if nobody keeps it, nothing ever happens
        p.delegate = self
        c.stopScan()
        c.connect(p)
    }
    func centralManager(_ c: CBCentralManager,
                        didConnect p: CBPeripheral) {
        p.discoverServices([service])
    }
    func peripheral(_ p: CBPeripheral,
                    didDiscoverServices error: Error?) {
        for s in p.services ?? [] {
            p.discoverCharacteristics([inbox], for: s)
        }
    }
    func peripheral(_ p: CBPeripheral,
                    didDiscoverCharacteristicsFor s: CBService,
                    error: Error?) {
        guard let c = s.characteristics?.first else { return }
        let size = p.maximumWriteValueLength(
            for: .withoutResponse)
        while !waiting.isEmpty, p.canSendWriteWithoutResponse {
            p.writeValue(waiting.prefix(size), for: c,
                         type: .withoutResponse)
            waiting = Data(waiting.dropFirst(size))
        }
    }
    func peripheralIsReady(
        toSendWriteWithoutResponse p: CBPeripheral) {
        // go on where we stopped
    }
}
```

The other phone needs a similar class that offers the service and advertises it. And neither class can yet

- send an answer, or tell where one message ends and the next begins (one write holds 20 to 512 bytes, depending on the
  two devices),
- go on where it stopped when the radio is busy or the connection breaks,
- encrypt anything, or prove who the sender is,
- reach anybody who is out of range,
- talk to Android, Linux or a web page.

With this library:

```swift
let mesh = try Messenger(identity: .keychain(), name: "Ada")
mesh.start()
try mesh.send(text: "Hello", to: ben)
```

## What to read next

- [Getting started](GETTING_STARTED.md): your first program, in seven languages.
- [Web and React](../js/README.md): every function and event that this page has used.
- [Examples](../examples/README.md): small programs to copy from.
