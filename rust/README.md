# Bluetooth messaging for Rust

Send texts, files and live data to devices nearby, without internet, accounts or servers. Every device passes packets on
for the others, and private messages are encrypted from device to device.

The other ends can be phones with the app, web pages, Python programs or small boards.

## Add to a Rust project

For the crates.io release, run these commands in your project directory.

```sh
cargo add bluetooth-messaging@0.2.0
cargo add tokio --features full
```

To use the current source, replace the first command with
`cargo add bluetooth-messaging --git https://github.com/cagataycali/bluetooth-messaging`.

You need [Rust](https://rustup.rs) and a C compiler. On macOS, run `xcode-select --install`.
On Debian and Ubuntu, install the compiler and the system libraries for Bluetooth.

```sh
sudo apt install build-essential pkg-config libdbus-1-dev
```

For simulations and tests without Bluetooth, use `cargo add bluetooth-messaging@0.2.0 --no-default-features`.
This skips the Bluetooth dependencies, including D-Bus on Linux.

## Try it without Bluetooth

Paste this into `src/main.rs` and run `cargo run`. The program creates three devices. Ada can reach Ben only
through Cleo, who forwards the encrypted message and the delivery receipt.

```rust
use bluetooth_messaging::{
    Error, Event, Identity, Messenger, Options, local,
};

#[tokio::main]
async fn main() -> Result<(), Error> {
    let ada = device("Ada")?;
    let cleo = device("Cleo")?;
    let ben = device("Ben")?;
    let mut events = ben.events();

    // Ada and Ben are far from each other, Cleo is near both.
    local::connect(&ada, &cleo)?;
    local::connect(&cleo, &ben)?;

    let text = "Hello Ben, this came through Cleo.";
    ada.send(&ben.id(), text)?.delivered().await?;
    println!("Ada knows that it arrived.");

    while let Some(event) = events.next().await {
        if let Event::Message(m) = event {
            println!(
                "Ben got: {}",
                m.text().unwrap_or_default()
            );
            break;
        }
    }
    let passed = cleo.stats().forwarded;
    println!("Cleo passed on {passed} packets, all encrypted.");
    Ok(())
}

fn device(name: &str) -> Result<Messenger, Error> {
    Messenger::new(Identity::new()?, name, Options::default())
}
```

You can also run the same example from a [checkout of the repository](https://cagataycali.github.io/bluetooth-messaging/docs/getting-started.html).

```sh
cd bluetooth-messaging/rust
cargo run --no-default-features --example hello
```

```text
Ada knows that it arrived.
Ben got: Hello Ben, this came through Cleo.
Cleo passed on 5 packets, all encrypted.
```

Only the radio is simulated. The shorter pieces of code on this page come from the example
[`tour`](https://github.com/cagataycali/bluetooth-messaging/blob/main/rust/examples/tour.rs).

## Use it in your own program

- Clone a `Messenger` freely and use it from any task. When the last clone is dropped, it stops.
- Only methods with `.await` wait.
- `events()` gives every reader all events, beginning with the people already in reach. Keep reading: events wait in
  memory until you do.

## With real Bluetooth

This program answers `pong` to everybody who writes `ping`:

```rust
use bluetooth_messaging::{
    Error, Event, Identity, Messenger, Options, bluetooth,
};

#[tokio::main]
async fn main() -> Result<(), Error> {
    // A file in this folder, made at the first start.
    let identity = Identity::load("identity")?;
    let mesh = Messenger::new(
        identity,
        "Workshop",
        Options::default(),
    )?;
    let mut events = mesh.events();
    bluetooth::start(&mesh).await?;
    println!("My ID is {}", mesh.id());

    while let Some(event) = events.next().await {
        match event {
            Event::Bluetooth(state) => {
                println!("Bluetooth: {state:?}")
            }
            Event::PeerUp(peer) => {
                println!("{:?} is in reach", peer.name)
            }
            Event::Message(m) => {
                println!("{} wrote {:?}", m.from, m.text());
                // Two that answer everything would never stop.
                if m.text().as_deref() == Some("ping") {
                    mesh.send(&m.from, "pong")?;
                }
            }
            _ => {}
        }
    }
    Ok(())
}
```

1. Open the app on a phone nearby, or run a Python program with the mesh on another computer.
2. Start the program with `cargo run --example ping`. On a Mac, allow Bluetooth for your terminal when the system asks.
3. "Workshop" appears in the app. Write `ping` to it.

> [!IMPORTANT]
> **A Rust program finds others, but others cannot find it.** [btleplug](https://crates.io/crates/btleplug), the crate
> that drives the radio, can open connections and not accept them. Two Rust programs need a phone with the app or a
> Python program in reach of both.

Over real Bluetooth this crate has found and recognised other devices, but exchanged no messages yet.
[What has been tested](https://cagataycali.github.io/bluetooth-messaging/docs/status.html) has the details.

The example [`node`](https://github.com/cagataycali/bluetooth-messaging/blob/main/rust/examples/node.rs)
is a small tool for the terminal. It keeps its identity in the current folder:

```sh
# Show people and messages, and pass packets on for others
cargo run --example node -- listen
# Wait for Ben, send, and wait for the confirmation
cargo run --example node -- send Ben "Hello"
cargo run --example node -- file Ben photo.jpg
# The room "Everyone nearby" of the apps
cargo run --example node -- publish chat/public "Hello all"
```

## Which way to send

| You want to | Use |
|---|---|
| write to one person, or send a file | `send`: encrypted, repeated until it has arrived, and confirmed |
| tell everybody nearby | `publish`, up to 320 bytes: signed, readable by everybody, not confirmed |
| call for help | `publish_urgent`, up to 240 bytes: the same, and it overtakes everything else on its way |
| reach only people with the same key | `publish_to_channel` and `join_channel`: readable only with a key of 32 bytes |
| share where you are, again and again | `send_position`: encrypted, not repeated, because the next one replaces it |
| send other small values all the time | `datagram`, up to 440 bytes: the same |

### To one person

```rust
mesh.send(to, "A text")?.delivered().await?;

let data =
    Content::data([1, 2, 3], "application/x-my-format");
mesh.send(to, data)?.delivered().await?;

// A file is read piece by piece, so it may be large.
let mut file = Content::file("README.md")?;
file.mime = "text/markdown".into();
// Give up after ten minutes without progress.
file.timeout = Some(Duration::from_secs(600));
mesh.send(to, file)?.delivered().await?;
```

`to` is the ID of a peer, and not a name. You get it from an event, from `mesh.peers()`, or with
`mesh.wait_for_peer("Ben").await?.id`.

`delivered()` waits until the other device has the whole message. The message goes out without it too. To stop it, call
`cancel`:

```rust
let large = mesh.send(to, vec![0; 2_000_000])?;
println!("Number {} is on its way", large.id);
mesh.cancel(to, large.id, true)?;
```

A message to somebody who is out of reach waits on your device, and fails after two minutes without progress if you set
no other time.

### To everybody

```rust
ben.subscribe("workshop/**")?;
let news = ada.publish("workshop/door", "open")?;
println!("{} neighbour(s) pass it on", news.passed_to);
```

You receive only topics that you have subscribed to. `*` stands for one level of a topic, and `**` for any number.

Nobody confirms a publication. `passed_to` counts the devices next to you that have it. When one that has only just
connected gets it too, the event `PassedOn` brings the new count with the `number` of the publication. With 0 and nobody
connected it is lost: publish it again at the next `PeerUp`.

```rust
ada.publish_urgent("workshop/help", "Ben is hurt", None)?;

// For you: 32 random bytes that only your group knows.
let key = [7; 32];
ben.join_channel(&key)?;
ada.publish_to_channel(&key, "workshop/plan", "At nine")?;
```

Three urgent publications can go out at once, and then one every 20 seconds. Further ones travel like ordinary ones.

> [!WARNING]
> Never publish a command, such as "open the door". Somebody can record a publication and play it back later. Use `send`
> for commands.

## What arrives

From `mesh.events()`. Handle what you need and leave the rest to `_ => {}`.

| Event | When |
|---|---|
| `Bluetooth(state)` | The radio is `On`, `Off` or `Unavailable`. The last one means that it is still starting, that there is none, or that the program has no permission: the system does not say which |
| `PeerUp(peer)` | Somebody is in reach, directly or through others. `peer.hops` is the number of devices in between |
| `PeerUpdated(peer)` | Their name, distance or neighbours have changed |
| `PeerDown(id)` | They are out of reach. For somebody behind other devices it takes about two minutes to notice |
| `Secured(id)` | The encryption with this peer is ready. It happens by itself with the first message |
| `Message(message)` | A complete text, piece of data or file has arrived |
| `Offer(offer)` | Something larger is about to arrive. If `offer.accepted` is false, it waits for your `accept` or `reject` |
| `Receiving { .. }` | Progress of something that arrives, in bytes |
| `Sending { .. }` | Progress of something that you send |
| `Delivered { .. }` | The other device has your message. `delivered()` tells you the same |
| `Failed { .. }` | A message in either direction has ended early, and `reason` says why |
| `Published { .. }` | Something on a topic that you have subscribed to. `channel` is the key that opened it, and `sent` the time on the sender's clock |
| `PassedOn { .. }` | One more device next to you has a publication of yours that had to wait for it. `neighbors` is the new count |
| `Position { .. }` | Where a peer is, and how well it hears you |
| `Datagram { .. }` | A small packet from `datagram` |
| `OtherVersion { .. }` | A device next to you speaks another version of the protocol, and one of the two needs an update. Version 1 is release 0.1 and version 2 is release 0.2, and they cannot talk to each other |

### Files and large messages

Text and data of up to 4 MB arrive in memory, and so does a very small file. Everything else is written into the folder
`options.downloads` under a random name, for you to move or delete:

```rust
Event::Message(m) => match (m.text(), &m.payload) {
    (Some(text), _) => println!("Text: {text:?}"),
    (_, Payload::Data(d)) => {
        println!("{} bytes", d.len())
    }
    (_, Payload::File(path)) => {
        println!("{path:?}")
    }
},
Event::Offer(offer) if !offer.accepted => {
    if offer.size < 100_000_000 {
        mesh.accept(&offer)?
    } else {
        mesh.reject(&offer)?
    }
}
```

Up to 64 MB is accepted without asking. To change that:

```rust
let options = Options {
    auto_accept: 1_000_000, // bytes; larger ones are an Offer
    downloads: std::env::temp_dir().join("from-ada"),
    ..Options::default()
};
```

> [!WARNING]
> Never use `message.name` as a path, and never run what arrives.
> Print it with `{:?}`, so that it cannot control your terminal.

### Messages without an answer

If a device on the way does not pass your message on, the messenger tries other ways. With `wide: false`, the default,
it repeats the message on the usual way and over one other neighbour, the next one each time. With `wide: true` in the
`Options` it asks all neighbours at once. That finds a way around broken or hostile devices sooner, but shows all of
them who writes to whom.

## Identity

Every device has a private key and an ID made from it, 32 digits such as `00112233445566778899aabbccddeeff`. Nobody can
use your ID without your key. Anybody can call themselves Ada, so compare IDs.

`Identity::load("identity")` reads the private key from a file, which it creates at the first start. Only your user can
read it.

- **Keep the file.** Without it you are somebody new.
- **Keep it secret**, and out of your Git repository. Whoever has it can pretend to be you.
- **One file for each program that runs at the same time.**
- A damaged file gives an error and is never replaced.

`Identity::new()` is not stored, for tests.

## When something does not work

| You get | Why, and what to do |
|---|---|
| no `PeerUp` | Nobody in range can be found, or Bluetooth is not allowed for your terminal. Open the app on a phone next to you. On a Mac, look under System Settings, Privacy & Security, Bluetooth |
| `Event::OtherVersion` | The other device has another release. Update the older one |
| `Error::NotDelivered(reason)` | The message has not arrived, see the next table. Send it again later |
| `Error::Full` | Too much is waiting already, for example 32 messages at once. Wait for the next `Delivered`, or a second |
| `Error::TooBig` | More than 320 bytes to publish, or 440 in a datagram. `send` has no such limit |
| `Error::NoSession` | The first datagram only starts the encryption. Send it again after `Secured` |
| `Error::NotFound` | The peer or the transfer is not there any more. Wait for the next `PeerUp` |
| `Error::Invalid` | An argument is not allowed, such as a message to yourself or a text with a zero byte |
| `Error::Bluetooth(text)` | There is no Bluetooth adapter, or the system refuses. The text comes from the system |
| `Error::Io(error)` | A file or folder cannot be read or written. Check the identity file and `options.downloads` |
| `Error::Stopped` | Somebody has called `stop()` |

A message that has not arrived comes with one of these reasons:

| Reason | Meaning |
|---|---|
| `Timeout` | No progress for two minutes, or for the time that you set. Usually the other device is out of reach |
| `Rejected` | The other side did not want it, or has no room on its disk |
| `Cancelled` | One of the two sides stopped it, for example because its disk became full |
| `PeerRestarted` | The other program has started again and knows nothing of the message |
| `Unreadable` | Your file can no longer be read. In a `Failed` event for something that arrives: it could not be written |
| `Busy`, `Unknown` | The other side has too much to do, or gives a reason that this version does not know |

```rust
let question = mesh.send(to, "Are you there?")?;
match question.delivered().await {
    Ok(()) => return Ok(()),
    Err(Error::NotDelivered(Reason::Timeout)) => {
        println!("Not in reach. Once more")
    }
    Err(Error::NotDelivered(why)) => {
        println!("Failed: {why}")
    }
    Err(other) => return Err(other),
}
```

## Tests

Without Bluetooth, in the folder `rust`:

```sh
cargo test --no-default-features
```

One of them talks to the Python library, and does nothing unless you name a Python that has it. From the folder above `rust`:

```sh
python3 -m venv venv
venv/bin/pip install ./python
cd rust
export BTM_PYTHON=../venv/bin/python
cargo test --no-default-features --test python
```

See [what has run on real radios](https://cagataycali.github.io/bluetooth-messaging/docs/status.html).

## How it is built

`build.rs` compiles the [C core](https://cagataycali.github.io/bluetooth-messaging/docs/c.html) bundled
with the crate. All `unsafe` code is in [src/core.rs](https://github.com/cagataycali/bluetooth-messaging/blob/main/rust/src/core.rs),
and the top of that file explains why it is sound.

- **Another radio or cable:** call `mesh.link_up(..)` for each connection, and move frames between the `Link` and your
  hardware. [src/local.rs](https://github.com/cagataycali/bluetooth-messaging/blob/main/rust/src/local.rs)
  does that in a few lines. `local::over_stream` joins two programs by a pipe or a socket.

For AI agents, see [Agents in Rust](https://cagataycali.github.io/bluetooth-messaging/docs/agents-rust.html).

[MIT licence](https://github.com/cagataycali/bluetooth-messaging/blob/main/rust/LICENSE)
