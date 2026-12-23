# Changes

## Unreleased

- **Mesh is on the App Store** for iPhone, iPad and Apple Watch: [Mesh: Offline Messenger](https://apps.apple.com/app/mesh-offline-messenger/id6847821756).
  The download page, the Watch guide and the website link to it in place of the TestFlight beta.
- The repository now holds the libraries, apps, examples and documents only. The research drafts, simulations and
  lab experiments are no longer part of it.
- The iOS and Android apps save small attachments before confirming delivery. Swift and Kotlin now
  return a file for every file or media message, including those that fit in a single packet.
  Set `MessengerOptions.storeDataAsFiles` to store small binary data messages on disk as well.
- Both apps keep the original chat file if it cannot be read, give waiting conversations turns as
  transfer slots open, and match replies to the active call for help.
- Node and Kotlin copy queued bytes so the caller can reuse the buffer.
- Swift and Kotlin loopback connections release both ends when a device stops or a hub is full.

## Python 0.2.1, 23 December 2026

Only the Python library has this version. It works with 0.2.0 on all other devices.

- **On Linux** it no longer sets off a crash of the Bluetooth service `bluetoothd` before version 5.84.
  [More about it](docs/TROUBLESHOOTING.md#bluetooth-on-linux-stops-for-a-moment).
- The optional [MCP server](docs/MCP.md) connects assistants to private chats and agents. Install it with
  `pip install 'bluetooth-messaging[mcp]'` and run `bluetooth-messaging mcp --check` to try it on a simulated mesh.
  The new `demo` and `doctor` commands also work without a radio.
- `stop()` cancels outstanding transfers and closes their files.
- Sending a typed memory view now includes every byte.
- Loopback connections release both ends when a device stops or a hub is full.

## 0.2.0, 15 December 2026

**Update all your devices together.** Version 0.2.0 and version 0.1.0 cannot read each other's messages. Devices notice
it and say so instead of staying silent. Your identity stays the same.

### New

- **Better delivery in crowds.** Version 0.1.0 lost most messages when hundreds of devices were close together. Now each
  public message follows a tree, and neighbours ask for what they missed.
- **Longer ways.** A message can travel over up to 30 connections. The usual limit was 7.
- **Calls for help.** Urgent publications overtake everything else on their way.
- **Late arrivals get public messages too.** You learn how many neighbours have a publication, and when another one gets
  it.
- **Another way around a bad device.** If a message is not confirmed, the next attempt looks for a different route.
- **Libraries for Python and Kotlin**, and Strands agents in Python and TypeScript. Together with the one in Rust, they
  can ask each other over Bluetooth.
- **An Android app** with the same screens as the iPhone app. Both have a walkie-talkie, places on a map, a compass, a
  map of the network and a screen for emergencies.
- **A new website and documents**, with pages for people who have never worked with Bluetooth.

### Safer

- A neighbour has to prove who it is before messages take the way through it.
- Recorded packets are refused, within the limits that the [protocol](docs/PROTOCOL.md) names.
- "Delivered" is only sent after the receiving program has taken the message, and a file after it is stored.
- There are limits to how much a device passes on for one other device.

### Repaired

- On a Mac, the Python library retries after a missed Bluetooth ready signal. The original
  [transfer through an iPhone](docs/STATUS.md#the-stall) still needs a repeat test with this version.
- A phone in a pocket reconnects after it has lost a neighbour.
- `wait_for_peer` in Python 3.10 ends when its time is up.

### What you have to change in your programs

- **JavaScript:** `publish()` returns an object, `{ publication, passedTo }`. It returned nothing in 0.1.0.
- **C:** there are new events, among them `BTM_EV_PASSED` and `BTM_EV_LINK_VERSION`. Ignore those you do not know.
- **Web pages** that load `btm.js` without a version in the address get 0.2.0 now. Version 0.1.0 is no longer served.

[Section 17 of the protocol](docs/PROTOCOL.md#17-changes-since-version-1) lists what is different on the air.

## 0.1.0, 15 December 2026

The first version: the C core, libraries for Swift, JavaScript, Rust and Arduino, an agent in Rust, and an iPhone app.
