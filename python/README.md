# Bluetooth messaging for Python

Send texts, files and live data between computers, phones and boards that are near each other, without internet,
accounts or servers. For Macs and Linux computers such as a Raspberry Pi or a Jetson.

Jump to: [Install](#install) [First program](#your-first-program) [Command line](#the-command-line) [Sending](#sending)
[Events](#events) [Files](#files) [Topics](#topics-write-to-everyone) [Live](#live-packets) [Identity](#identity)
[Permissions](#permissions) [Options](#options) [Errors](#errors) [Tests](#tests)

Nobody outside the project has audited it yet. [What has been tested](https://cagataycali.github.io/bluetooth-messaging/docs/status.html)
shows how far it is.

## Install

You need Python 3.10 or newer:

```sh
python3 -m venv venv
venv/bin/pip install bluetooth-messaging
```

This works on Macs, and on Linux with x86-64 or ARM64. From the folder of the repository, with a C compiler:
`venv/bin/pip install ./python`.

## Your first program

Three devices in one process, without Bluetooth. Save it as `hello.py`:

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

`venv/bin/python hello.py` prints

```text
Ben got: Hello through the relay
Ada knows that it arrived
```

**With real Bluetooth**, leave out `identity` and `transport`. This program answers everybody who writes to it:

```python
import asyncio
from bluetooth_messaging import Message, Messenger

async def main():
    async with Messenger("Echo") as mesh:
        async for event in mesh.events():
            if isinstance(event, Message) and event.text:
                answer = f"You said {event.text}"
                mesh.post(event.sender, answer)

asyncio.run(main())
```

## The command line

From a source checkout you can run `./btm demo` without Bluetooth.
Install the optional MCP server with `venv/bin/pip install './python[mcp]'` from the repository root.
See the [MCP guide](https://cagataycali.github.io/bluetooth-messaging/docs/mcp.html) for client configuration.

The commands below use your regular CLI identity.

```sh
venv/bin/bluetooth-messaging id
venv/bin/bluetooth-messaging --name Ada listen
venv/bin/bluetooth-messaging send Ben "Hello"
venv/bin/bluetooth-messaging send Ben --file photo.jpg
venv/bin/bluetooth-messaging publish chat/public "Hello all"
```

| Command | What it does |
|---|---|
| `demo` | runs a local relay and checks the echo, with optional `--json` output |
| `doctor` | checks the Python environment and local delivery, with optional `--json` output |
| `mcp` | starts a local MCP server. Use `mcp --check` to verify it without a radio |
| `id` | prints the ID of this computer |
| `listen` | shows people, messages and publications, and passes packets on for others |
| `send` | waits for the person, sends, and waits for the confirmation |
| `publish` | writes to everyone; `chat/public` is the public room of the apps |
| `bench` | measures the speed to somebody |

Put `-v` before the command to see every connection. `--help` shows the rest.

## Sending

In the samples from here on, `mesh` is a messenger that was started, and `ben` is one of `mesh.peers.values()`.

```python
ben = await mesh.wait_for_peer("Ben", timeout=30)
await mesh.send(ben.id, "Hello")
await mesh.send(ben.id, Path("photo.jpg"))
await mesh.send(ben.id, b"\x01\x02\x03", timeout=600)
```

A `str` is sent as a text, a `Path` as a file, and `bytes` as data. If the person is out of range, it waits two minutes,
or as long as you say with `timeout`.

`send` returns when the message is **delivered**: the other device has received all of it, stored it and confirmed it.
Otherwise it raises `TransferFailed`.

`post` does the same without waiting. It returns a number and a future:

```python
number, delivered = mesh.post(ben.id, Path("photo.jpg"))
mesh.cancel(ben.id, number)
```

## Events

`mesh.events()` begins with the people who are already there. You can read it in several places at the same time.

| Event | Meaning |
|---|---|
| `PeerUp`, `PeerUpdated`, `PeerDown` | somebody can be reached, has changed, is gone |
| `Message` | a complete text, piece of data or file |
| `Offer` | a larger message begins to arrive |
| `Progress` | `done` of `size` bytes, in both directions |
| `Delivered`, `Failed` | how a message has ended |
| `Published` | something on a topic that you have subscribed to |
| `PassedOn` | one more device next to you has taken your publication |
| `Datagram` | a live packet |
| `Secured` | the encryption with somebody is set up |
| `BluetoothState` | `on`, `off`, `unauthorized` or `unsupported` |
| `OtherVersion` | a device nearby needs an update, or this one does |

> [!IMPORTANT]
> Anybody can call themselves Ben: compare the `id`. Never use
> `event.name` of a file as a path.

## Files

A `Message` has either `data`, for texts and small data, or `path`. Received files are in the folder `downloads`, under
a new name. Move or delete them there.

Up to 64 MB arrive without a question. For larger ones an `Offer` comes with `accepted=False`, and the sender waits for
your answer:

```python
async for event in mesh.events():
    if isinstance(event, Offer) and not event.accepted:
        mesh.reject(event)  # or mesh.accept(event)
    if isinstance(event, Message) and event.path:
        print(event.name, "is in", event.path)
```

## Topics: write to everyone

```python
mesh.subscribe("sensors/*/temperature")
taken = mesh.publish("sensors/kitchen/temperature", "21.5")
print("Devices next to me that have it:", taken)
```

A publication holds up to 320 bytes. `*` stands for one level of a topic, `**` for any number. **Everybody can read
it**, and nobody confirms it. The apps use `chat/public` as their public room.

With `urgent=True`, for calls for help, others pass it on before everything else. With a key, only your group can read
it:

```python
key = os.urandom(32)  # give it to the others
mesh.add_channel(key)
mesh.subscribe("team/*")
mesh.publish("team/north", "Meet at six", key=key)
```

## Live packets

`datagram` sends up to 440 bytes to one person, encrypted, at once and without repeating. Use it for values that soon
get old, such as a position or the joystick of a robot:

```python
try:
    mesh.datagram(ben.id, b"speed=0.4")
except CoreError:
    pass  # no encryption yet, or the radio is busy
```

## Identity

The secret keys are created at the first start, in the file `~/.config/bluetooth-messaging/identity`, which only you can
read. Whoever copies it can pretend to be you. If you delete it, you are somebody new for all others.

Two programs on one computer need two identities: `Messenger("Robot", identity=Identity.load("robot.key"))`.
`Identity.new()` is not stored, for tests.

## Permissions

| System | What you need |
|---|---|
| macOS | allow Bluetooth for your terminal: System Settings, Privacy & Security, Bluetooth |
| Linux | BlueZ, the usual Bluetooth service, and on many systems membership in the group `bluetooth` |

> [!WARNING]
> On our Linux test machine the system's Bluetooth service crashed six times after a phone had disconnected. Read
> [Troubleshooting](https://cagataycali.github.io/bluetooth-messaging/docs/troubleshooting.html#bluetooth-on-linux-stops-for-a-moment) before you use a machine whose
> Bluetooth you depend on.

## Options

All of them are arguments of `Messenger(name, ...)`:

| Option | Meaning | Default |
|---|---|---|
| `identity` | who you are | the file above |
| `downloads` | folder for received files | in the system's temporary folder |
| `auto_accept` | bytes that may arrive without a question | 64 MB |
| `timeout` | seconds that a message waits for an answer | 120 |
| `relay` | pass packets on for others | `True` |
| `sensor` | tell others that this is a device, not a person | `False` |
| `wide` | repeat unanswered messages over all neighbours at once | `False` |
| `transport` | another way than Bluetooth | Bluetooth |

`wide=True` finds a way around broken or hostile devices sooner, but shows more of them who writes to whom.
[Security](https://cagataycali.github.io/bluetooth-messaging/docs/security.html) explains it.

## Errors

| You see | Reason |
|---|---|
| `TransferFailed: timeout` | no answer in time. The message may have arrived all the same |
| `TransferFailed: rejected` | the other side did not want it |
| `TransferFailed: unreadable` | one side could not read or store it, for example because its disk is full |
| `CoreError: encryption is being set up` | only for `datagram`: try again a moment later |
| `CoreError: too much is waiting already` | the radio cannot keep up, or 32 messages are under way |
| `CoreError: too big` | more than 320 bytes to everyone, or 440 in a live packet |
| `BlueZError: no Bluetooth adapter found` | see [Troubleshooting](https://cagataycali.github.io/bluetooth-messaging/docs/troubleshooting.html#on-linux) |

## Tests

```sh
venv/bin/pip install pytest
venv/bin/python -m pytest python/tests
```

They need no Bluetooth. [What has been tested](https://cagataycali.github.io/bluetooth-messaging/docs/status.html) says
what has run on real radios. [Examples](https://cagataycali.github.io/bluetooth-messaging/docs/examples.html) has six
small programs to build on.
