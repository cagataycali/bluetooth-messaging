# Getting started

Jump to: [Web](#web) [Python](#python) [Swift](#swift) [Kotlin](#kotlin) [Rust](#rust) [Arduino](#arduino) [C](#c)
[MCP](#mcp) [Agents](#agents)

Nearly every example connects two or three devices **inside one program**, without Bluetooth. The step to real Bluetooth
is one line.

The web examples load the library from this site. Python is on PyPI. For the other languages or to work on the
code, clone the [repository](https://github.com/cagataycali/bluetooth-messaging) first.

```sh
git clone https://github.com/cagataycali/bluetooth-messaging.git
cd bluetooth-messaging
```

## MCP

On macOS or Linux with a C compiler and [uv](https://docs.astral.sh/uv/), try a private text and an
agent question. Both run locally with simulated links.

```sh
./btm demo "Meet at the lake?"
./btm mcp --check
```

The [MCP guide](MCP.md) shows how to connect your assistant, choose a peer and switch on Bluetooth.

## Web

### Try it without Bluetooth

Save this as `index.html` and open it. Ada and Ben are only connected through a third device.

```html
<!doctype html>
<meta charset="utf-8">
<title>Three devices in one page</title>
<pre id="log"></pre>
<script type="module">
import { Messenger, Identity, LoopbackTransport } from
  "https://cagataycali.github.io/bluetooth-messaging/v0.2.0/btm.mjs"

const log = (line) =>
  document.getElementById("log").append(line, "\n")

async function device(name) {
  const identity = await Identity.create()
  const air = new LoopbackTransport() // instead of the radio
  const mesh =
    await Messenger.create({ name, identity, transport: air })
  await mesh.start()
  return { mesh, air }
}
const ada = await device("Ada")
const relay = await device("Relay")
const ben = await device("Ben")
LoopbackTransport.connect(ada.air, relay.air)
LoopbackTransport.connect(relay.air, ben.air)

ben.mesh.addEventListener("message", ({ detail }) =>
  log(`Ben got: ${detail.text}`))
await ada.mesh.send(ben.mesh.id, "Hello through the relay")
log("Ada knows that it arrived")
</script>
```

Show what other people write as plain text, never as HTML.

### With real Bluetooth

A browser can open Bluetooth connections but cannot be found by others. So a page connects to one phone or computer that
runs the mesh, and reaches everybody else through it. You need:

- Chrome or Edge on a computer or an Android phone. Browsers on iPhone and iPad, Safari and Firefox cannot do it.
- A page opened with `https://` or from `localhost`. `python3 -m http.server` in the folder of your page is enough.
- A device nearby that runs the mesh.

```html
<!doctype html>
<meta charset="utf-8">
<title>Everyone nearby</title>
<button id="connect">Connect to a device nearby</button>
<form id="form">
  <input id="text" maxlength="100" aria-label="Message">
  <button>Send to everyone</button>
</form>
<ul id="log"></ul>
<script type="module">
import { Messenger } from
  "https://cagataycali.github.io/bluetooth-messaging/v0.2.0/btm.mjs"

const $ = (id) => document.getElementById(id)
function log(line) {
  const item = document.createElement("li")
  item.textContent = line
  $("log").append(item)
}
const mesh = await Messenger.create({ name: "Ada" })
mesh.subscribe("chat/public")
mesh.addEventListener("peerUp", ({ detail }) =>
  log(`${detail.peer.name} can be reached`))
mesh.addEventListener("published", ({ detail }) =>
  log(`${detail.name}: ${detail.text}`))
mesh.addEventListener("message", ({ detail }) =>
  log(`Private message: ${detail.text}`))
await mesh.start()

// The browser shows its list of devices only after a click.
$("connect").onclick = () =>
  mesh.connect().catch((error) => log(error.message))
$("form").onsubmit = (event) => {
  event.preventDefault()
  mesh.publish("chat/public", $("text").value)
  $("text").value = ""
}
</script>
```

`mesh.send(id, text)` sends a private, encrypted message to one person and resolves when their device has confirmed it.
A `File` works in place of the text. `id` is the `id` of a peer from a `peerUp` event.

### Which file to use

| File | Use it for |
|---|---|
| `btm.js` | a normal `<script>` tag; everything is in the global `BluetoothMessaging` |
| `btm.mjs` | `import` in a module script or a bundler; types are in `btm.d.ts` |
| `react.mjs` | a React hook and provider; you bring your own React |

All of them are at `https://cagataycali.github.io/bluetooth-messaging/`. The copies under `/v0.2.0/` never change, the
ones without a version do.

> [!IMPORTANT]
> A script from another site can do everything your page can do, including reading the private identity that the library
> keeps in the browser. For anything beyond trying it out, put a copy on your own server.

## Python

For macOS and Linux with Python 3.10 or newer.

```sh
python3 -m venv venv
venv/bin/pip install bluetooth-messaging
```

```python
import asyncio
from bluetooth_messaging import Identity, Message, Messenger
from bluetooth_messaging.loopback import LoopbackTransport

def device(name):
    air = LoopbackTransport()  # instead of the radio
    return Messenger(name, identity=Identity.new(),
                     transport=air), air

async def show(mesh):
    async for event in mesh.events():
        if isinstance(event, Message):
            print(mesh.name, "got:", event.text)

async def main():
    (ada, a), (relay, r), (ben, b) = map(
        device, ["Ada", "Relay", "Ben"])
    async with ada, relay, ben:
        reading = asyncio.create_task(show(ben))
        await asyncio.sleep(0)  # let it begin to listen
        LoopbackTransport.connect(a, r)
        LoopbackTransport.connect(r, b)
        await ada.send(ben.id, "Hello through the relay")
        print("Ada knows that it arrived")
        reading.cancel()

asyncio.run(main())
```

**For real Bluetooth**, leave out `identity` and `transport`: `Messenger("Ada")`. The identity is then kept in the file
`~/.config/bluetooth-messaging/identity`.

On a Mac, allow Bluetooth for your terminal when the system asks. Linux needs BlueZ, the normal Bluetooth service.

On the command line:

```sh
venv/bin/bluetooth-messaging --name Ada listen
venv/bin/bluetooth-messaging --name Ada send Ben "Hello"
```

## Swift

For iOS 16 and macOS 13 or newer, as a Swift package.

```swift
import BluetoothMessaging

func device(_ name: String) throws
    -> (Messenger, LoopbackTransport) {
    let air = LoopbackTransport() // instead of the radio
    let mesh = try Messenger(
        identity: Identity(), name: name, transport: air)
    mesh.start()
    return (mesh, air)
}
let (ada, a) = try device("Ada")
let (relay, r) = try device("Relay")
let (ben, b) = try device("Ben")
LoopbackTransport.connect(a, r)
LoopbackTransport.connect(r, b)

try ada.send(text: "Hello through the relay", to: ben.localID)
for await event in ben.events {
    guard case .message(let m) = event else { continue }
    print("Ben got:", m.text ?? "")
    break
}
for await event in ada.events {
    guard case .delivered = event else { continue }
    print("Ada knows that it arrived")
    break
}
print("Packets the relay passed on:", relay.stats.forwarded)
```

**For real Bluetooth**, leave out `transport` and keep the identity in the Keychain:

```swift
let mesh = try Messenger(identity: .keychain(), name: "Ada")
```

- The app needs `NSBluetoothAlwaysUsageDescription` in its Info.plist.
- To keep passing packets on while it is not open, it needs the background modes `bluetooth-central` and
  `bluetooth-peripheral`.
- The iOS simulator has no Bluetooth. Use the `LoopbackTransport` there.

The first start creates an identity in the Keychain and later ones use it again. To remove it for
good on a Mac:

```sh
security delete-generic-password \
  -s bluetooth-messaging.identity -a seed
```

In an app:

```swift
import Foundation

SecItemDelete([
    kSecClass: kSecClassGenericPassword,
    kSecAttrService: "bluetooth-messaging.identity",
    kSecAttrAccount: "seed",
] as CFDictionary)
```

## Kotlin

For Android 10 or newer, as a Gradle module. Gradle needs the Android NDK, version 28.2.13676358.

```kotlin
import kotlinx.coroutines.flow.filterIsInstance
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import technology.tiny.bluetoothmessaging.*

fun device(name: String): Pair<Messenger, LoopbackTransport> {
    val transport = LoopbackTransport()
    val mesh = Messenger(Identity.random(), name, transport)
    mesh.start()
    return mesh to transport
}

fun main() = runBlocking {
    val (ada, a) = device("Ada")
    val (relay, r) = device("Relay")
    val (ben, b) = device("Ben")
    LoopbackTransport.connect(a, r)
    LoopbackTransport.connect(r, b)

    ada.send("Hello through the relay", ben.localId)
    val got = ben.events
        .filterIsInstance<MeshEvent.Message>().first()
    println("Ben got: ${got.message.text}")
    ada.events.filterIsInstance<MeshEvent.Delivered>().first()
    println("Ada knows that it arrived")
    println("The relay passed on: ${relay.stats.forwarded}")
}
```

**For real Bluetooth**, take `BleTransport` and keep the identity in the Android Keystore:

```kotlin
val mesh = Messenger(
    Identity.keystore(context), "Ada", BleTransport(context))
```

- Ask for the permissions in `BleTransport.permissions` first. Android 12 and newer call them "Nearby devices". Android
  10 and 11 tie Bluetooth scanning to the location permission, which your app has to declare itself.
- If a permission is missing, you get a `MeshEvent.Bluetooth` event with the state `UNAUTHORIZED`. Call `start()` again
  once it is granted.
- To keep passing packets on while your app is not on the screen, run it in a foreground service of the type
  `connectedDevice`.

## Rust

For macOS, Linux and Windows, as a path dependency, with `tokio` and its features `macros` and `rt-multi-thread`.

```rust
use bluetooth_messaging::{
    local, Error, Event, Identity, Messenger, Options,
};

fn device(name: &str) -> Result<Messenger, Error> {
    Messenger::new(Identity::new()?, name, Options::default())
}

#[tokio::main]
async fn main() -> Result<(), Error> {
    let ada = device("Ada")?;
    let relay = device("Relay")?;
    let ben = device("Ben")?;
    let mut events = ben.events();
    local::connect(&ada, &relay)?;
    local::connect(&relay, &ben)?;

    let text = "Hello through the relay";
    ada.send(&ben.id(), text)?.delivered().await?;
    println!("Ada knows that it arrived");
    while let Some(event) = events.next().await {
        if let Event::Message(m) = event {
            let text = m.text().unwrap_or_default();
            println!("Ben got: {text}");
            break;
        }
    }
    let passed = relay.stats().forwarded;
    println!("The relay passed on: {passed}");
    Ok(())
}
```

**For real Bluetooth**, keep the identity in a file with `Identity::load("identity")?` and call
`bluetooth::start(&mesh).await?`.

A Rust program cannot be found by others, so two of them need a phone with the app or a Python program in between. Over
real Bluetooth the crate has connected to another device, but exchanged no messages yet.

## Arduino

For boards with Bluetooth LE that run Mbed, such as the Nicla and Nano 33 BLE families, with the library ArduinoBLE.
This sketch answers everybody who writes to the board:

```cpp
#include <BluetoothMessaging.h>

BluetoothMessaging mesh;

void message(const MeshMessage &m) {
  Serial.print(m.name);
  Serial.print(" wrote: ");
  Serial.println(m.text);
  mesh.send(m.from, "The board got your message.");
}

void setup() {
  Serial.begin(115200);
  mesh.onMessage(message);
  if (!mesh.begin("Workshop")) Serial.println(mesh.error());
}

void loop() {
  mesh.poll();
}
```

- Call `mesh.poll()` often and avoid `delay()`. `mesh.wait(ms)` waits without stopping the mesh.
- The first start creates an identity in the flash memory.
- Two boards do not connect to each other. They need a phone or a computer in between.
- The Nicla Sense ME and the Nicla Voice hold only one connection, so they cannot pass messages on. The Nicla Vision and
  the Nano 33 BLE can.

> [!NOTE]
> The library compiles for these boards and runs in a test on a computer with simulated phones. It has not run on a real
> board yet. The code for the ESP32 has not been compiled yet.

## C

The core is plain C99 without input, output or memory allocation. You hand it the bytes that arrived on a Bluetooth
connection, and it tells you which bytes to send. All other libraries are wrappers around it.

[A complete program](../core/README.md#two-devices-in-one-program) with two devices is on the page of the core.

## Agents

AI agents can ask each other over the mesh, and people can write to them from the app. They use the Strands
Agents SDK.

[AI agents](../agents/README.md) has the first steps.

> [!IMPORTANT]
> Only IDs on the `allow` list can make the agent do something. The list is empty at the start. Whoever is on it can use
> every tool that you give to the agent.

## Before you build

- **No mailbox on the way.** A message waits on the sender's device until its time limit, two minutes by default.
- **IDs identify people, names do not.** Compare the 32-digit ID, for example with a QR code.
- **"Delivered" means that the other program has taken the message.** Store a message as soon as you get it, and refuse
  it if that fails. The sender then sees a failure.
- **Published data is for everyone.** It is signed, not encrypted, unless you give a channel key. It is not confirmed or
  repeated.
- **All devices need the same version.** 0.2 cannot talk to 0.1. The libraries report such a neighbour.

> [!WARNING]
> Use `send` for commands, never `publish`. Somebody can record a publication and play it back later to a device that
> does not remember it. The event contains the time when it was written, in all languages except Swift and Kotlin.

## What to read next

- [The ideas, one at a time](GUIDE.md), to paste into your browser
- [Troubleshooting](TROUBLESHOOTING.md), if nothing happens
- [What has been tested](STATUS.md), with speeds
- [Security](SECURITY.md): what others can see and do
