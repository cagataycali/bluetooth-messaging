# Bluetooth messaging

[![Bluetooth Messaging. A message takes three relays across an illustrated mountain valley to reach Maya.](site/preview.jpg)](https://cagataycali.github.io/bluetooth-messaging/)

Messages, photos and live voice between phones, computers and small boards that are near each other. No internet, no
mobile network, no account, no server. A chain of connected devices can pass a message to someone beyond
your own Bluetooth range. Private messages are encrypted from device to device.

**Mesh is on the App Store.** [Download Mesh: Offline Messenger](https://apps.apple.com/app/mesh-offline-messenger/id6847821756)
for iPhone, iPad and Apple Watch, or [get it for Android](docs/DOWNLOAD.md#android). Everything it is built on is in
this repository.

**[Website](https://cagataycali.github.io/bluetooth-messaging/)** ·
**[Your first chat](docs/FIRST_CHAT.md)** ·
**[How it works](docs/CONCEPTS.md)** ·
**[Getting started](docs/GETTING_STARTED.md)** ·
**[MCP server](docs/MCP.md)** ·
**[What has been tested](docs/STATUS.md)** ·
**[Protocol](docs/PROTOCOL.md)** ·
**[Security](docs/SECURITY.md)**

Version 0.2.0 ([what is new](CHANGELOG.md)), [MIT licence](LICENSE). Try it with a friend at a concert,
on a walk or in a workshop. The same approach can help people stay in touch during a network outage.

## See it work in one minute

From a [checkout](docs/GETTING_STARTED.md) on macOS or Linux with [uv](https://docs.astral.sh/uv/) and a C compiler,
send a private text through a relay. All three devices run locally without Bluetooth.

```sh
./btm demo "Meet at the lake?"
```

```text
Ada → Relay → Workshop
Workshop echoed: Meet at the lake?
Delivery confirmed through one relay. All three devices ran locally without Bluetooth.
```

### Connect an assistant

```sh
./btm mcp --check
./btm mcp --print-config json
```

The first command tests a real MCP client and server against the simulated mesh. The second prints the client
configuration. Use `--print-config toml` for Codex. The [MCP guide](docs/MCP.md) covers setup with pip,
all six tools and how to approve a real device. Run `./btm doctor --json` to check your installation.

### Explore the library

For an interactive browser demo with Node 20 or newer, run the following without Bluetooth.

```sh
node js/test/serve.mjs
```

Open the first address that it prints and press **Try without Bluetooth**. Ada, Ben and a kitchen sensor appear,
simulated with the real library. Ben can only be reached through Ada. Write to him.

Or try the same relay with Python 3.10 or newer and a C compiler on macOS or Linux.

```sh
python3 -m venv venv
venv/bin/pip install ./python
venv/bin/python examples/python/hello.py
```

```text
Ben got: Hello Ben, this came through Cleo's device.
Ada knows that it arrived.
Cleo's device passed on 5 packets and could not read the message.
```

## A few lines are enough

Save this as a page and open it in Chrome or Edge, over `https` or from `localhost`. Connect to one phone or computer
nearby that runs the mesh, and through it you reach everybody else:

```html
<!doctype html>
<button id="connect">Connect to a device nearby</button>
<ul id="log"></ul>

<script src="https://cagataycali.github.io/bluetooth-messaging/btm.js"></script>
<script>
const show = (line) => {
  const item = document.createElement("li")
  item.textContent = line
  document.getElementById("log").append(item)
}
BluetoothMessaging.Messenger.start({ name: "Ada" }).then((mesh) => {
  mesh.subscribe("chat/public")
  mesh.addEventListener("published", ({ detail }) =>
    show(`${detail.name}: ${detail.text}`))
  mesh.addEventListener("peerUp", ({ detail }) =>
    mesh.post(detail.peer.id, `Hello ${detail.peer.name}`))

  document.getElementById("connect").onclick = () =>
    mesh.connect().catch((error) => show(error.message))
})
</script>
```

In Python:

```python
import asyncio
from bluetooth_messaging import Message, Messenger, PeerUp

async def main():
    async with Messenger("Ada") as mesh:
        async for event in mesh.events():
            if isinstance(event, PeerUp):
                mesh.post(event.peer.id, f"Hello {event.peer.name}")
            if isinstance(event, Message):
                print("Received:", event.text or event.path)

asyncio.run(main())
```

## Choose your language

| | Made for | Bluetooth |
|---|---|---|
| **[Web and React](js/README.md)** | Chrome and Edge, on computers and on Android | connects to others |
| **[Python](python/README.md)** | macOS, Linux | connects, and can be found |
| **[Swift](swift/README.md)** | iOS 16, macOS 13 and newer | connects, and can be found |
| **[Kotlin](android/README.md)** | Android 10 and newer | connects, and can be found |
| **[Rust](rust/README.md)** | macOS, Linux, Windows | connects to others |
| **[Arduino](arduino/README.md)** | Nicla boards, Nano 33 BLE | can be found |
| **[C](core/README.md)** | everything with a C compiler | you connect it yourself |
| **[MCP server](docs/MCP.md)** | Local assistants on macOS and Linux | simulated by default, real devices by ID |
| **[AI agents](agents/README.md)** | Python, TypeScript, Rust, with [Strands Agents](https://strandsagents.com) | like their language |

At least one of two neighbours has to be one that can be found. Python comes
from PyPI: `pip install bluetooth-messaging`. The files for web pages come from the website, everything else from this
repository.

## What you get

- **Messages and files** to one person, encrypted, repeated if they get lost, and confirmed.
- **Topics**: up to 320 bytes to everybody who has subscribed, for example `sensors/*/temperature`.
- **A map of the network**: who can be reached, and through whom.
- **Live packets** for voice, video and typing.
- **Places** and shared positions for a compass.
- **Calls for help** that overtake everything else on their way.

[The ideas, one at a time](docs/GUIDE.md) has a few lines to paste into a browser for each.

## The app

Mesh runs on iPhone, iPad and Android, with a paired Apple Watch companion. Open
[Programs](docs/PROGRAMS.md) to ask a nearby Tin agent or another compatible
program a question and see its private answer arrive over Bluetooth.
The optional [Tin · OpenAI program](docs/PROGRAMS.md#talk-to-openai-through-tin)
supports streaming text and push-to-talk. The host computer sends those
requests to OpenAI. The people in the pictures are invented.

| On an iPhone | On Android | On an iPhone |
|---|---|---|
| ![Who is there: you in the middle, and twelve people around you](site/app/network.webp) | ![A chat with a photo and a meeting point on a map](site/app/chat.webp) | ![A compass that points to Ben, 450 metres north-east](site/app/compass.webp) |

- **iPhone and iPad:** [download on the App Store](https://apps.apple.com/app/mesh-offline-messenger/id6847821756),
  free, for iOS 17 and newer.
- **Android:** [download the app](https://cagataycali.github.io/bluetooth-messaging/docs/download.html#android), for
  Android 10 and newer.

[Mesh on Apple Watch](docs/APPLE_WATCH.md) lets you reply to a private chat through a paired iPhone.
It comes with the iPhone app and requires watchOS 10 or later.

**Build it for iPhone** on a Mac with Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen):
`cd apps/ios && xcodegen generate && open Mesh.xcodeproj`. Choose your own team under Signing & Capabilities, connect the
iPhone and press Run.

The **MeshWatch** target uses the iPhone for Bluetooth messaging.
See the [paired simulator test](docs/APP.md#try-it-with-two-simulators).

**Build it for Android** with the Android SDK, the NDK 28.2.13676358 and Java 17 or newer. Connect the phone with USB
debugging switched on: `cd apps/android && ./gradlew installDebug`.

[How the app behaves](docs/APP.md) describes both.

## In an emergency

Install the app before: it cannot be downloaded afterwards. There has to be a chain of devices at the same moment. A
laptop, a small Linux computer or a Nano 33 BLE on a wall can close a gap. Practise with the app's practice mode, and see
the examples for a [notice board](examples/README.md#notice-board), a [check-in list](examples/README.md#check-in) and a
[help button](arduino/examples/HelpButton/HelpButton.ino).

## Where the project stands

The iPhone and Android apps have exchanged texts, a photo, a place and live voice. In direct range, most short texts
were confirmed after 0.05 to 0.2 seconds. **The largest test with real radios used three devices**, including a
relay, on version 0.1.0. Version 0.2.0 has been tested directly between two devices. Larger groups have been tested
in simulation. Nobody outside the project has audited the design or the code.

[What has been tested](docs/STATUS.md) · [What others can see](docs/SECURITY.md) ·
[Troubleshooting](docs/TROUBLESHOOTING.md)

## Related projects

| Project | Choose it if |
|---|---|
| [bitchat](https://github.com/permissionlesstech/bitchat) | you want a finished chat app for iPhone, Mac and Android today |
| [Briar](https://briarproject.org) | you want a messenger for Android that was [audited in 2017](https://briarproject.org/news/2017-beta-released-security-audit/), also over Wi-Fi and Tor. [In maintenance mode since 2026](https://briarproject.org/news/2026-maintenance-mode/) |
| [Berty](https://berty.tech) | online and offline should be one thing |
| [Bridgefy](https://bridgefy.me) | you want a commercial kit with a supplier. Researchers broke its encryption in [2021](https://eprint.iacr.org/2021/214) and [2022](https://www.usenix.org/conference/usenixsecurity22/presentation/albrecht) |
| [Bluetooth Mesh](https://www.bluetooth.com/learn-about-bluetooth/feature-enhancements/mesh/) | you control lights and sensors in a building |
| [Meshtastic](https://meshtastic.org) | you need kilometres, and everybody can carry a small LoRa radio |

We have not found another small protocol core for phones, computers, microcontrollers and web pages in one Bluetooth mesh.
Boards and web pages still have to show it on a real radio.

## What is where

| Folder | Content |
|---|---|
| [core](core) | the protocol in C99, without input, output or memory allocation, and its simulations |
| [js](js), [python](python), [swift](swift), [android](android), [rust](rust), [arduino](arduino) | the libraries around it |
| [agents](agents), [examples](examples) | agents, and small programs to build on |
| [apps](apps) | the iPhone and the Android app |
| [docs](docs), [site](site) | the documents, and the website made from them |

## Contributing

Tried Mesh on two phones or through a relay? [Report a device test](CONTRIBUTING.md#report-a-device-test).
Failed deliveries are useful too. The [contributor guide](CONTRIBUTING.md) covers local tests, generated files and
pull requests. Please [report security problems privately](docs/SECURITY.md#reporting-a-problem).

## Licence

[MIT](LICENSE). [Monocypher](core/src/monocypher/LICENCE.md) is included under BSD-2-Clause or CC0.
The website uses [Atkinson Hyperlegible Next](site/fonts/OFL.txt) under the SIL Open Font License.
