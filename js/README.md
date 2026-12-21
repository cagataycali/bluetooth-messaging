# Bluetooth messaging for the web

Messages, files and live voice between a web page and phones and computers nearby, over Bluetooth. No server, no
account, and no internet once the page is open. Devices pass messages on for each other.

One script tag, without dependencies or a build step. For React there is a hook.

Jump to: [Start](#start-in-30-seconds) [Files](#get-the-library) [React](#react) [JavaScript](#plain-javascript)
[Events](#all-events) [Errors](#errors-and-what-to-do) [Identity](#the-identity) [Browsers](#which-browsers-can-do-it)

Nobody outside the project has audited it yet.
[What has been tested](https://cagataycali.github.io/bluetooth-messaging/docs/status.html) shows how far it is.

## Start in 30 seconds

Save this as `index.html` and open it. A double-click is enough, in any current browser.

```html
<!doctype html>
<meta charset="utf-8">
<title>Hello, nearby</title>
<pre></pre>
<script src="https://cagataycali.github.io/bluetooth-messaging/v0.2.0/btm.js"></script>
<script type="module">
  const { Messenger, SimulatedTransport } = BluetoothMessaging;
  const page = document.querySelector("pre");
  const log = (text) => page.append(text + "\n");

  const transport = new SimulatedTransport();
  const name = "You";
  const mesh = await Messenger.create({ name, transport });
  mesh.addEventListener("message", (e) => {
    const { from, text } = e.detail;
    log(`${mesh.peer(from).name}: ${text}`);
  });
  mesh.addEventListener("peerUp", async (e) => {
    const { id, name, sensor } = e.detail.peer;
    log(`${name} is in range`);
    if (sensor) return; // it only measures, it does not answer
    await mesh.send(id, `Hello ${name}!`);
    log(`${name} has got your message`);
  });
  await mesh.start();
</script>
```

After a few seconds the page shows this, perhaps in another order:

```text
Ada is in range
Ben is in range
Ada has got your message
Kitchen sensor is in range
Ben has got your message
Ada: This is Ada. You wrote: Hello Ada!
Ben: This is Ben. You wrote: Hello Ben!
Ada: geo:41.00824,28.97836;label=Meeting%20point
```

Ada, Ben and the sensor are simulated with the real library, so you can write your whole page without Bluetooth. Your
message to Ben travels through Ada. The last line is a [place](#places-and-positions).

### The same with real Bluetooth

Leave out the `transport`, and give the person a button:

```js
const mesh = await Messenger.start({ name: "Ada" });
button.onclick = async () => {
  try {
    await mesh.connect();
  } catch (e) {
    log(e.message);
  }
};
```

Pick a device from the browser's list, and the page reaches everybody that this device reaches.

> [!IMPORTANT]
> Real Bluetooth needs three things:
> - **Chrome or Edge**, on a computer or an Android phone. [Other browsers](#which-browsers-can-do-it) cannot do it.
> - A page from `https://` or `http://localhost`, and **a click**. Browsers refuse `connect()` without one.
> - **A device nearby that runs the mesh**: a phone with the Mesh app open, or a computer with the
>   [Python library](https://cagataycali.github.io/bluetooth-messaging/docs/python.html). Two web pages cannot connect to each other directly.

Two finished pages to copy from: [plain JavaScript](https://cagataycali.github.io/bluetooth-messaging/examples/plain/)
and [React](https://cagataycali.github.io/bluetooth-messaging/examples/react/).

## Get the library

| File | What it is | Size, gzip |
|---|---|---|
| `btm.js` | for a script tag; everything is in the global `BluetoothMessaging` | 67 KB |
| `btm.mjs` | the same as a module, with types in `btm.d.ts` | 67 KB |
| `react.mjs` | `MeshProvider` and `useMesh()`, with types in `react.d.ts`; needs `btm.mjs` next to it | 2 KB |
| `btm.wasm` | the C core alone; the files above already contain it | 48 KB |
| `bluetooth-messaging.tgz` | all of them as one package | |

They are at `https://cagataycali.github.io/bluetooth-messaging/v0.2.0/` and never change there. The same address without
`v0.2.0/` always has the newest ones.

As a module:

```js
import { Messenger } from "https://cagataycali.github.io/bluetooth-messaging/v0.2.0/btm.mjs";
```

In a project with a build step:

```sh
npm install \
  https://cagataycali.github.io/bluetooth-messaging/v0.2.0/bluetooth-messaging.tgz
```

Then import from `"bluetooth-messaging"` and `"bluetooth-messaging/react"`.

> [!IMPORTANT]
> A script from another site can do everything that your own code can do, and that includes reading the
> [identity](#the-identity). For more than a first try, copy the files to your own server. They load nothing else.

## React

```jsx
import {
  MeshProvider, useMesh,
} from "bluetooth-messaging/react";

export default function App() {
  return <MeshProvider name="Ada"><Chat /></MeshProvider>;
}

function Chat() {
  const {
    status, error, peers, messages, connect, send,
  } = useMesh();
  return (
    <>
      <button onClick={connect}>Connect to a device</button>
      <p>{error?.message ?? status}</p>
      {peers.map((p) => (
        <button key={p.id} onClick={() => send(p.id, "Hello")}>
          Say hello to {p.name}
        </button>
      ))}
      {messages.map((m) => (
        <p key={m.id}>{m.text} <small>{m.state}</small></p>
      ))}
    </>
  );
}
```

React comes from your app, version 18 or newer. Tested with 19.3.1, also under `StrictMode`.

### The provider

`MeshProvider` runs one messenger for everything inside it, and stops it when it disappears.

| Prop | Meaning | Default |
|---|---|---|
| `name` | Shown to other people. It can change at any time. | required |
| `transport` | How to reach others. Another object starts a new messenger. | real Bluetooth |
| `topics` | The [topics](#topics-write-to-everyone) whose publications appear in `messages`. | `["chat/public"]` |
| `options` | Anything else from [`MessengerOptions`](#options), read once at the start. | |

> [!IMPORTANT]
> Create the transport outside of your components, or keep it in state. `transport={new SimulatedTransport()}` makes a
> new one each time React renders, and the messenger starts again each time.

```jsx
import { SimulatedTransport } from "bluetooth-messaging";
import {
  MeshProvider, useMesh,
} from "bluetooth-messaging/react";

const simulated = new SimulatedTransport();

export default function App() {
  return (
    <MeshProvider name="Ada" transport={simulated}>
      <People />
    </MeshProvider>
  );
}

function People() {
  return useMesh().peers.map((p) => <p key={p.id}>{p.name}</p>);
}
```

### What useMesh() returns

| Field | What it is |
|---|---|
| `status` | `"starting"`, `"ready"` (no device connected yet), `"connected"`, `"off"` (Bluetooth is switched off), `"unsupported"` (this browser cannot do it) or `"error"` |
| `error` | The last `Error`, or `null`. `connect()` clears it. |
| `peers` | Everyone in reach, also through other devices: see [`Peer`](#people) |
| `messages` | Everything received and sent since the start, oldest first |
| `connect()` | Opens the browser's list of devices. Call it directly from a click. |
| `send(id, content, options)` | Sends a text, a `File` or bytes to one person. Resolves to `true` when it was delivered, otherwise to `false`. |
| `publish(topic, content, options)` | Writes to everyone |
| `otherVersion` | `{ version, newer }` if a device nearby has another version of the protocol, otherwise `null`. If `newer` is true, your page is the old one. |
| `mesh` | The `Messenger` itself, for everything else. `null` while it starts. |

No function of the hook throws. Problems are in `error`.

### The fields of a message

| Field | What it is |
|---|---|
| `id` | Use it as the `key` |
| `from`, `to` | IDs. `to` is `null` if it went to everyone. |
| `mine` | `true` if you sent it |
| `text` | The text, or `null` |
| `blob`, `name` | A file and its name. For a message to everyone, `name` is the name of the sender. |
| `data` | Bytes that are neither text nor a file, or `null` |
| `topic`, `urgent` | For messages to everyone |
| `time` | When it appeared here, in milliseconds since 1970 |
| `state` | `"received"` from others. Yours: `"sending"`, then `"delivered"` or `"failed"`, and `"sent"` if it went to everyone. |
| `progress` | While you send to one person: from 0 to 1 |
| `passedTo` | For what you wrote to everyone: how many devices next to you have got it. [It can grow](#topics-write-to-everyone). |

### Everything else in React

`mesh` gives you [every event](#all-events). This asks before a large file arrives:

```jsx
import { useEffect, useState } from "react";
import {
  MeshProvider, useMesh,
} from "bluetooth-messaging/react";

const options = { autoAcceptLimit: 1_000_000 }; // ask above 1 MB

export default function App() {
  return (
    <MeshProvider name="Ada" options={options}>
      <LargeFiles />
    </MeshProvider>
  );
}

function LargeFiles() {
  const { mesh } = useMesh();
  const [offer, setOffer] = useState(null);

  useEffect(() => {
    const ask = (e) => e.detail.accepted || setOffer(e.detail);
    mesh?.addEventListener("offer", ask);
    return () => mesh?.removeEventListener("offer", ask);
  }, [mesh]);

  if (!offer) return null;
  const accept = () => { mesh.accept(offer); setOffer(null); };
  const reject = () => { mesh.reject(offer); setOffer(null); };
  return (
    <p>
      {mesh.peer(offer.from)?.name} wants to send {offer.name}
      {" "}({Math.round(offer.size / 1e6)} MB).
      <button onClick={accept}>Accept</button>
      <button onClick={reject}>No, thank you</button>
    </p>
  );
}
```

## Plain JavaScript

From here on, `mesh` is a started messenger, `peer` is one of `mesh.peers`, and `log` shows a text on the page.

If no event may be missed, create the messenger first, add your listeners, and start it then:

```js
const transport = new SimulatedTransport();
const mesh = await Messenger.create({ name: "Ada", transport });
mesh.addEventListener("peerUp", (e) => log(e.detail.peer.name));
await mesh.start();
```

Or one loop for everything. It begins with the people who are already there, and ends with `mesh.close()`:

```js
for await (const event of mesh.events()) {
  if (event.type === "message") log(event.text);
  if (event.type === "peerDown") break;
}
```

### People

```js
for (const { id, name, hops } of mesh.peers) {
  log(`${name}, ${hops} devices in between, ID ${id}`);
}
mesh.rename("Ada at the door");

// One person, or undefined if out of reach
mesh.peer(peer.id);

// The IDs of the people next to this person: enough for a map
mesh.neighbors(peer.id);
```

A peer has these fields: `id`, `name`, `hops`, `secure` (an encrypted session exists), `relay` (passes messages on),
`media` (takes large files) and `sensor`.

> [!IMPORTANT]
> Anybody can use any name. Compare the `id`, 32 digits. Show names and texts with `textContent`, never as HTML, because
> strangers write them.

### Text and files

```js
await mesh.send(peer.id, "Hello");
await mesh.send(peer.id, fileInput.files[0]); // or any Blob
await mesh.send(peer.id, new Uint8Array([1, 2, 3]));
```

`send` resolves when the other device has the complete message, and throws otherwise. The content is encrypted from end
to end. If the person is out of reach, `send` waits two minutes, or as long as you say with `{ timeout: 600_000 }`.

To show progress or to cancel, use `post`:

```js
const [file] = fileInput.files;
const { transfer, delivered } = mesh.post(peer.id, file);

mesh.addEventListener("sending", ({ detail }) => {
  if (detail.transfer !== transfer) return;
  log(`${Math.round((detail.bytes / file.size) * 100)}%`);
});
cancelButton.onclick = () => mesh.cancel(peer.id, transfer);

await delivered; // like send: throws if it did not arrive
```

> [!NOTE]
> A photo of 218 KB took 14 seconds from a Mac to an iPhone. The speed from a browser has not been measured yet. Make
> pictures smaller before you send them.

### Receive files

```js
mesh.addEventListener("message", ({ detail }) => {
  const { text, blob, name } = detail;
  if (text !== null) return log(text);
  if (!blob) return; // a few bytes: they are in detail.data
  const link = document.createElement("a");
  link.href = URL.createObjectURL(blob);
  link.download = link.textContent = name || "File";
  document.body.append(link);
});
```

- Up to 64 MB arrive without a question. Larger files wait: an `offer` event comes with `accepted: false`, and you answer
  with `mesh.accept(offer)` or `mesh.reject(offer)`. Set the limit with `autoAcceptLimit`.
- Files above 4 MB are written to the browser's private storage, not to memory. They stay there for a day. Copy what you
  want to keep.
- The type of a file is what the sender says. The library keeps it only for pictures, sound and video. Everything else
  becomes `application/octet-stream`, because an HTML file opened from a `blob:` address would run as part of your page.

> [!IMPORTANT]
> "Delivered" means that your page has the message, not that it is saved. After a reload, texts and small files are gone
> unless your page has stored them.

### Topics: write to everyone

```js
mesh.addEventListener("published", ({ detail }) => {
  log(`${detail.name}: ${detail.text}`);
});
mesh.subscribe("chat/public"); // the public room of the apps
mesh.publish("chat/public", "Hello everyone");
```

- A topic has levels: `sensors/kitchen/temperature`. In `subscribe`, `*` stands for one level and `**` for any number:
  `sensors/*/temperature`, `sensors/**`.
- One publication holds up to 320 bytes. **Everybody can read it.**
- `mesh.publish(topic, text, { urgent: true })` is for calls for help. Devices pass it on before everything else.
- The topics of the apps are in [their description](https://cagataycali.github.io/bluetooth-messaging/docs/app.html#conventions-on-the-wire).

With a key, only those who know it can read what you publish:

```js
// Give these bytes to the others, for example as a QR code.
const key = crypto.getRandomValues(new Uint8Array(32));
mesh.join(key);
mesh.subscribe("team/*");
mesh.publish("team/plan", "We meet at nine", { key });
```

Nobody confirms a publication, but you see how many devices next to you have got it:

```js
const sent = mesh.publish("chat/public", "Hi!");
const show = (n) => log(n ? `Passed on: ${n}` : "Nobody there");
show(sent.passedTo);
mesh.addEventListener("passedOn", ({ detail }) => {
  if (detail.publication !== sent.publication) return;
  show(detail.passedTo);
});
```

The number can grow in the first minute, when a device has just connected. If nobody is connected, it stays 0, and the
text does not go out later by itself.

> [!IMPORTANT]
> Since version 0.2.0 `publish()` returns an object, `{ publication, passedTo }`. In version 0.1.0 it returned nothing,
> and in Python it returns a number. So compare `mesh.publish(…).passedTo` with 0, never the result itself.

### Live voice

Voice travels in small packets that are not repeated. The library numbers them, puts them in order and evens out their
arrival. The sound comes from the browser's own Opus encoder.

This sends the microphone to one person:

```js
const OPUS = {
  codec: "opus", sampleRate: 16000, numberOfChannels: 1,
};

// Call it when the button goes down, and the function that it
// returns when the button goes up.
async function talk(mesh, to) {
  const media = navigator.mediaDevices;
  const microphone = await media.getUserMedia({ audio: true });

  // An AudioContext converts the sound to 16 kHz.
  const audio = new AudioContext({ sampleRate: 16000 });
  const output = audio.createMediaStreamDestination();
  output.channelCount = 1;
  audio.createMediaStreamSource(microphone).connect(output);
  const [track] = output.stream.getAudioTracks();
  const processor = new MediaStreamTrackProcessor({ track });

  // Any number for the stream, a new one each time
  const [stream] = crypto.getRandomValues(new Uint32Array(1));
  let seq = 0, frames = [];
  const send = (end = false) => {
    const data = new Uint8Array(frames.flat());
    const packet = encodeStreamPacket({
      codec: "opus", stream, seq, data, start: seq === 0, end,
    });
    try {
      mesh.datagram(to, packet);
    } catch {} // The radio is busy: voice does not wait.
  };

  const encoder = new AudioEncoder({
    error: console.error,
    output(chunk) {
      const frame = new Uint8Array(chunk.byteLength);
      chunk.copyTo(frame);
      frames.push([frame.length, ...frame]);
      if (frames.length < 3) return;
      send(); // three frames of 20 ms, each after its length
      seq++;
      frames = [];
    },
  });
  const opus = { frameDuration: 20_000 };
  encoder.configure({ ...OPUS, bitrate: 16000, opus });
  const end = processor.readable.pipeTo(new WritableStream({
    write(piece) {
      encoder.encode(piece);
      piece.close();
    },
  }));

  return async () => {
    track.stop();
    await end;
    await encoder.flush();
    encoder.close();
    // The last packet goes three times, in case one gets lost.
    for (let i = 0; i < 3; i++) send(true);
    for (const t of microphone.getTracks()) t.stop();
    await audio.close();
  };
}
```

And this plays what arrives:

```js
const OPUS = {
  codec: "opus", sampleRate: 16000, numberOfChannels: 1,
};

// Silent until the first click: call speaker.resume() there.
const speaker = new AudioContext();

// Number of a stream -> its buffer, or null when it is over
const playing = new Map();

mesh.addEventListener("stream", ({ detail: { packet } }) => {
  const { codec, stream } = packet;
  if (codec !== "opus") return;
  if (!playing.has(stream)) playing.set(stream, play(stream));
  playing.get(stream)?.push(packet);
});

function play(stream) {
  const buffer = new JitterBuffer(3); // starts after 3 packets
  let next = 0, quiet = 0;

  const decoder = new AudioDecoder({
    error: console.error,
    output(sound) {
      const { numberOfFrames: length, sampleRate } = sound;
      const piece = speaker.createBuffer(1, length, sampleRate);
      const planar = { planeIndex: 0, format: "f32-planar" };
      sound.copyTo(piece.getChannelData(0), planar);
      sound.close();
      const source = speaker.createBufferSource();
      source.buffer = piece;
      source.connect(speaker.destination);
      next = Math.max(next, speaker.currentTime + 0.03);
      source.start(next);
      next += piece.duration;
    },
  });
  decoder.configure(OPUS);

  const clock = setInterval(() => {
    const packet = buffer.pop(); // or "wait", "lost", "done"
    const bytes = packet.data ?? [];
    quiet = packet.data ? 0 : quiet + 1;
    for (let i = 0; i < bytes.length; i += 1 + bytes[i]) {
      const data = bytes.subarray(i + 1, i + 1 + bytes[i]);
      const chunk = { type: "key", timestamp: 0, data };
      decoder.decode(new EncodedAudioChunk(chunk));
    }
    // Over with the last packet, or after two silent seconds
    if (packet !== "done" && quiet < 33) return;
    clearInterval(clock);
    decoder.flush().then(() => decoder.close());
    buffer.free();
    playing.set(stream, null);
  }, 60);
  return buffer;
}
```

The [format of the packets](https://cagataycali.github.io/bluetooth-messaging/docs/app.html#live-streams) is the one of the Mesh apps. Browser to browser this code was
tested; with an app it has not been tried yet. Never play a stranger's voice without asking the person first.

### Places and positions

A place is a text message that contains only a `geo:` address. The apps show it as a map:

```js
const pier = { latitude: 41.00824, longitude: 28.97836 };
const text = formatPlace({ ...pier, label: "Pier" });
// "geo:41.00824,28.97836;label=Pier"
await mesh.send(peer.id, text);

// An object with latitude, longitude, accuracy and label
const place = parsePlace(text);
// null, because this is an ordinary text
parsePlace("See you there");
```

To find each other, send your position every few seconds. It is encrypted, and like voice it is not repeated:

```js
// For example from navigator.geolocation
const here = { latitude: 41.0082, longitude: 28.9784 };

mesh.addEventListener("position", ({ detail: { position } }) => {
  if (!position.fix) return;
  // In metres, and in degrees clockwise from north
  const { distance, bearing } = direction(here, position.fix);
  log(`${distance.toFixed()} m, at ${bearing.toFixed()}°`);
});

setInterval(() => {
  try {
    mesh.sendPosition(peer.id, { fix: here });
  } catch {} // not connected, or still setting up encryption
}, 3000);
```

### Options

For `Messenger.create` and `Messenger.start`:

| Option | Meaning | Default |
|---|---|---|
| `name` | Shown to others, up to 32 bytes | required |
| `transport` | How to reach others | `new WebBluetoothTransport()` |
| `identity` | Who you are, see [The identity](#the-identity) | `await Identity.load()` |
| `autoAcceptLimit` | Larger files wait for `accept`, in bytes | 64 MB |
| `transferTimeout` | Give up a message after this time without progress, in milliseconds | 120,000 |
| `relay` | Pass messages on for others | `true` |
| `media` | Tell others that large files are welcome | `true` |
| `wide` | Repeat unanswered messages over all neighbours at once. This finds a way around broken devices sooner, but shows all neighbours who writes to whom, though not what. | `false` |
| `sensor` | This device mostly publishes | `false` |
| `announceInterval` | How often to say "I am here", in milliseconds | 30,000 |

`mesh.stop()` disconnects, and `mesh.start()` starts again. `mesh.close()` is the end: it erases the keys from memory.

## All events

Listen with `mesh.addEventListener(type, (e) => e.detail)`, or take them from `mesh.events()`.

| Event | Fields | When |
|---|---|---|
| `bluetooth` | `state` | Bluetooth is `"on"`, `"off"` or `"unsupported"` |
| `peerUp` | `peer` | Somebody can be reached, directly or through others |
| `peerUpdated` | `peer` | The name, the distance or the neighbours changed |
| `peerDown` | `id` | Somebody can no longer be reached |
| `secured` | `id` | An encrypted session with this person exists |
| `message` | `from`, `kind`, `text`, `data`, `blob`, `name`, `mime`, `size`, `transfer` | A private message has arrived completely |
| `offer` | `from`, `kind`, `name`, `mime`, `size`, `transfer`, `accepted` | A file begins to arrive. If `accepted` is false, it waits for your answer. |
| `receiving` | `from`, `transfer`, `bytes`, `size` | A part of a file has arrived |
| `sending` | `to`, `transfer`, `bytes`, `size` | The other side has confirmed a part |
| `delivered` | `to`, `transfer` | The other side has everything |
| `failed` | `peer`, `transfer`, `outgoing`, `reason` | A message did not arrive. `outgoing` is true if it was yours. |
| `published` | `from`, `name`, `topic`, `text`, `data`, `encrypted`, `key`, `urgent`, `time` | Somebody wrote to a topic that you subscribed to |
| `passedOn` | `publication`, `passedTo`, `to` | One more device next to you has got your publication |
| `datagram` | `from`, `data` | A small packet without repetition, sent with `mesh.datagram` |
| `stream` | `from`, `packet` | A packet of live voice, video or typing |
| `position` | `from`, `position` | Somebody shares their position with you |
| `signal` | `from`, `rssi` | The signal strength of a neighbour. Browsers do not tell it, so it only comes from transports of your own. |
| `otherVersion` | `version`, `newer` | A device nearby has another version of the protocol |

> [!NOTE]
> Version 0.2 cannot talk to version 0.1. When `otherVersion` comes, ask the person to reload the page if `newer` is
> true, and to update the other device if not.

## Errors and what to do

**`connect()`** throws an `Error` whose `message` you can show. If the person closes the list, it returns `null`.

| It says | What to do |
|---|---|
| This browser can't use Bluetooth … | Offer `SimulatedTransport`, or ask for another browser. `WebBluetoothTransport.support()` tells you before the click. |
| Bluetooth is off … | Show it. The person can switch it on and click again. |
| could not connect to … | The library has tried three times. The device is probably too far away, or the app on it is not open. |
| Must be handling a user gesture … | From the browser: call `connect()` directly in the click handler |

A lost connection is opened again for as long as the page is open.

**`send()`** throws `TransferFailed`, and its `reason` says why:

| Reason | What happened |
|---|---|
| `timeout` | No progress for two minutes. The person has probably left. Offer to send it again. |
| `rejected` | The other person did not want it |
| `cancelled` | `cancel` was called, on either side, or the messenger was closed |
| `peerRestarted` | The other device started anew in the middle. Send it again. |
| `unreadable` | The file could not be read here |

**Any function** can throw `MeshError`. Its `code` says why:

| Code | What to do |
|---|---|
| -1 | An argument is wrong |
| -2 | Too much is waiting, or for `datagram`, nobody is connected. Try again in a moment. |
| -3 | Too long: a publication has at most 320 bytes, a datagram 440, a stream packet 312 |
| -4 | Not found, for example a transfer that is already over |
| -5 | Only from `datagram` and `sendPosition`: encryption is being set up. Try again in a second. |

**`start()`** can throw two more:

| It says | What to do |
|---|---|
| This identity is already in use, probably in another tab. | Ask the person to go to the other tab. One identity runs once at a time. |
| there is no IndexedDB here … | In Node, for example. Pass an `identity`, see below. |

## The identity

The keys and the ID are computed from 32 random bytes. Whoever has these bytes can act as this person.

At the first visit the library makes an identity and keeps it in the browser's IndexedDB.

> [!IMPORTANT]
> It is stored **without encryption**. Other websites cannot read it. But these can:
> - every script on your own origin, also one that came in through a bug or a dependency. On `name.github.io` all
>   projects of that account share one origin.
> - browser extensions that may read your page
> - whoever can open the browser's files on the disk

It is gone when the person deletes the data of the site, and at the end of a private window. Then the next visit gets a
new ID, and others have to compare IDs again.

You can also keep it yourself:

```js
const { seed, id } = await Identity.create(); // saved nowhere
// Keep the 32 bytes of seed where you think they are safe.

// At the next visit: the same seed gives the same id.
const identity = await Identity.fromSeed(seed);
const mesh = await Messenger.start({
  name: "Ada",
  identity,
  transport: new SimulatedTransport(),
});
```

The cryptography has not been security-audited.
[Security](https://cagataycali.github.io/bluetooth-messaging/docs/security.html) describes what it protects and what
not.

## Which browsers can do it

| | Bluetooth | Without Bluetooth |
|---|---|---|
| Chrome and Edge on macOS, Windows, ChromeOS, Android | yes | yes |
| Chrome on Linux | after switching on `chrome://flags/#enable-experimental-web-platform-features` | yes |
| Safari, Firefox | no | yes |
| Every browser on iPhone and iPad | no | yes |
| Node 20 or newer | no | yes |

Without Bluetooth the messenger still starts, its state is `"unsupported"`, and `connect()` explains the reason. Ask
before you show the button:

```js
const { supported, message } = WebBluetoothTransport.support();
button.disabled = !supported;
log(message); // why not, and what the person can do; or ""
```

Rules of the browser:

- A page cannot be found by others. It connects only to devices that the person picks.
- Two pages therefore meet through a phone or a computer between them.
- The list shows the first 8 digits of a device's ID, or the name that its system gives it.
- When the page is closed, the connection ends.

## Without Bluetooth

`SimulatedTransport` has three simulated devices that answer. For tests, `LoopbackTransport` connects messengers inside
one page, or in Node, and can be as slow and as bad as you like:

```js
async function device(name) {
  const transport = new LoopbackTransport();
  const identity = await Identity.create();
  return Messenger.start({ name, transport, identity });
}
const ada = await device("Ada");
const cleo = await device("Cleo");
const ben = await device("Ben");

// Milliseconds, bytes per second, and 3 of 100 packets get lost
const radio = { latency: 30, rate: 15_000, loss: 0.03 };
LoopbackTransport.connect(ada.transport, cleo.transport, radio);
LoopbackTransport.connect(cleo.transport, ben.transport, radio);

ben.addEventListener("message", (e) => log(e.detail.text));
await ada.send(ben.id, "Hello through Cleo's device");
```

`connect` returns an object with `disconnect()`. For a transport of your own, see the types `Transport` and
`TransportHost` in `btm.d.ts`.

## Content Security Policy

WebAssembly needs `script-src 'wasm-unsafe-eval'`. To load the core as a file of its own, call this before anything
else:

```js
await load("btm.wasm");
```

## Work on the library

With the source code:

```sh
# The examples, on this computer
node test/serve.mjs
# Make dist/ from core/ and src/
uvx --from ziglang python build.py
npm test
```

With `BTM_PYTHON=/path/to/venv/bin/python`, `npm test` also talks to the Python library.

`examples/react-vite` is a small project with a build step.

## Licence

[MIT](LICENSE). The core contains [Monocypher](https://monocypher.org), which is in the public domain (CC0) or under
BSD, as you like.
