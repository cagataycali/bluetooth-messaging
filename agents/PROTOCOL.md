# Agents that talk over Bluetooth

The Python, TypeScript and Rust versions follow this page, so that they work together.

## One tool: `bluetooth_messaging`

| `action` | Parameters | Result |
|---|---|---|
| `peers` | | name, ID, hops, whether it is an agent, for everybody in reach |
| `ask` | `to`, `text`, `timeout_s` (default 120) | the answer of that agent, or why there is none |
| `tell` | `to`, `text` | whether it was delivered; the other agent starts working, nobody waits |
| `publish` | `topic`, `text` (at most 320 bytes) | to how many neighbours it went, or that nobody is in range; everybody in the mesh can read it |

`to` is a full ID, or a name if exactly one reachable peer has it. Names are chosen freely by their owners, so the tool
always reports the ID as well. Small models write `to` loosely, so "Workshop agent" and "Workshop (ID)" find Workshop too; a full ID in the text
always wins over a name. For a person, who has no agent, `ask` and `tell` both send a chat message.

## Messages

Between agents: kind `BTM_DATA`, MIME `application/x-btm-agent+json`, UTF-8 JSON, at most 16 KB:

    {"v": 1, "type": "ask", "id": "9f2c41d07be3a856", "path": ["<id of the asking agent>"], "text": "..."}

- `type`: `ask`, `answer`, `tell`, or `error`. `answer` and `error` carry the `id` of the question.
- `id`: 16 random hex digits. A second message with the same sender and `id` is ignored.
- `path`: the IDs of all agents on the way that led to this message, oldest first; the last is the sender. An agent that
  asks or tells somebody while it works on a message appends itself to the path of that message.
- Error texts: `loop`, `busy`, `too long`, `failed`. Never internal details. They may also follow a `tell`; the sender ignores
  an error that nobody waits for. `answer` and `error` count only from the peer that was asked.
- A question or an answer over 16 KB gives the error `too long`, if the `id` can be read.
- Ignored without an answer: broken JSON, `v` other than 1, an unknown `type`, an `id` that is not 16 hex digits, an empty `path`,
  or a `path` whose last ID is not the sender.

An agent shows that it is one by answering the kind and MIME above; in addition it publishes
`{"v": 1, "name": "...", "does": "..."}` on the topic `agents/<id>` when it starts, when a new peer appears, and every 5 minutes. After a
new peer it waits until 10 seconds have passed since the last one, and is then sent, not dropped. It must fit 320 bytes, so
`does` is shortened if needed. The publication is signed, so the ID in the topic must be the ID of the publisher.
A peer that has just appeared looks like a person until its announcement arrives. So before `peers`, `ask` and `tell` the tool waits until
the peer has announced itself as an agent or has been in reach for 12 seconds. A valid `ask` or `tell` from a peer marks it as an agent too,
so that asking back does not have to wait.

Only the text that is meant as the answer is sent, never the model's reasoning or tool calls.

Plain text chat messages from an allowed person trigger the agent too, and it answers with plain text.
Plain text from a peer that is known to be an agent triggers nothing, otherwise two agents could chat without end.

## Rules that every version must keep

1. Only senders on the allow list trigger the agent. The list is empty at the start, and everybody else is ignored without
   an answer; the log shows their name and ID, so that the owner can add them. When `ask` runs out of time, the tool says that the other
   side may not have us on its list. Allowing everybody must be written out as `*`.
2. If our own ID is in `path`, or it holds more than 4 IDs: answer `loop`. The tool may refuse such an `ask` or `tell` itself, before anything is
   sent, and tell the model to answer instead.
3. An agent that is itself waiting for the answer to an `ask` gives `busy` to every new `ask`, after the check for `loop`. So no ring of
   agents can wait for each other, even if they ask at the same moment. `tell` and chat messages still queue.
   One message at a time per agent, at most 8 waiting, at most 10 per sender and minute; beyond that `busy`.
4. The text reaches the model as a message from a named peer with its ID, marked as coming from outside, never as a system
   prompt. Who sent it stands in a sentence of its own: a small model that read both in one sentence took the sender's name for the answer. `answer` goes back to the waiting tool call as data and triggers nothing.
5. The example agents have this one tool only. Whoever adds tools that change something, such as a shell, gives them to
   everybody on the allow list: the README says so where tools are added.
6. Each sender has its own conversation, so that one does not see what another wrote.

## Optional streaming answers

A client that can display a growing answer sets `"stream":true` on its `ask`. Existing
agents can ignore it and send a single `answer`. A streaming agent can first send
private `progress` messages with the same MIME, request ID and sender rules as the answer.

```json
{"v":1,"type":"progress","id":"9f2c41d07be3a856","path":["0123456789abcdef0123456789abcdef"],"seq":1,"text":"The drill is"}
```

Each update contains the **full answer so far** and an increasing sequence number
from 1 to 2147483647. This lets a client recover from missing updates. Discard
updates whose sequence number is no higher than the last one shown. The original
deadline still applies. An `answer` replaces the preview with the complete response.
An `error`, timeout or cancellation ends the request and discards the preview.
Ignore every later packet for a closed request. A receipt does not close a question.
Send only text intended for the reader. Keep tool inputs, hidden reasoning and
credentials out of progress messages. Never publish answer text on a public topic.

### Live text packets

For a preview with each visible model fragment, Mesh also includes `"live":"text-v1"`
on the ask. Use an encrypted unicast `btm_datagram` with `BTM_CODEC_TEXT`. Set
`stream` to the low 16 bits of the question ID. Start `seq` at zero with the start
flag, then increase it for each packet. The payload is UTF-8 with a 22-byte header.

```text
9f2c41d07be3a856:0000:The door
9f2c41d07be3a856:0000:The door is
9f2c41d07be3a856:0004:door is open
```

The first field is the full 16-digit lowercase ID. The next four hex digits are the
byte offset into the answer. The remaining bytes are the latest text, including as
much of the preceding text as fits. Keep the payload within 312 bytes and start on
a UTF-8 boundary. Use the authenticated source, full ID and stream number together.
Ignore duplicate or older packets, mismatched overlaps and windows that start
after a gap. Append only new bytes. A full progress snapshot can repair a larger
gap. Never let a late snapshot shorten a newer preview.

Drop a preview when the outgoing queue fills. Keep space for a complete private
`answer` or `error` transfer. Only that terminal transfer finishes a question.
The receiver may never see any preview. It should still be able to show a complete
answer. Older clients and agents need no changes for final answers.

Plain private chat has no agent envelope. A compatible agent may use ordinary live
typing (UTF-8 text, no header) followed by a private text message. Keep the same
allow list and ignore other known agents to prevent automatic reply loops.

## Optional program voice

The Tin cloud program adds `"voice":"openai-opus-v1"` to its signed announcement.
Only this value enables the **Voice** button. This is a claim by the program,
so the operator and full device ID still matter.

A press in that screen sends private, encrypted datagrams to the selected program.
Each starts with the five bytes `42 54 4d 56 01` (ASCII `BTMV` and version 1)
followed by an ordinary [Opus stream packet](../docs/PROTOCOL.md#stream-packet-8-to-320-bytes).
The marker distinguishes a request for cloud processing from a personal call.
Never add it to normal voice, video, public broadcasts or live typing.

The program checks the authenticated sender against its allow list. It opens
one session per turn and closes it after the reply or timeout. The answer
uses normal private Opus packets with a fresh stream number, which lets
the phone play it with the existing jitter buffer. Each end packet is sent
three times. Voice has no delivery receipt or automatic replay.

## Optional program photos and voice captions

A program can add "camera" and "captions" to the signed announcement. The
entire announcement still fits 320 bytes. The Tin example advertises all
three capabilities when voice is enabled.

    {"v":1,"name":"Tin","does":"Sends requests to OpenAI","voice":"openai-opus-v1","camera":"jpeg-v1","captions":"text-v1"}

### One still per request

Only a program advertising `"camera":"jpeg-v1"` accepts a photo. A phone
can include a `jpeg` field in an ordinary private `ask`. Send standard base64
of a JPEG of at most 10,240 bytes. The complete JSON request, including the
encoded photo, must fit 16,384 bytes. The path contains only the authenticated
phone ID. The program rejects URLs, file names, photos on notes and unsupported
photo requests. The short error code is `photo`. Do not resend a rejected
question without the photo automatically.

### Voice with a request ID

When a voice program also advertises `"captions":"text-v1"`, the phone
chooses a fresh 16-character lowercase hexadecimal request ID before speaking.
Each private input and output datagram has this layout.

| Bytes | Value |
|---|---|
| 0–4 | `42 54 4d 56 02` (BTMV, version 2) |
| 5 | 0 for speech alone, 1 for speech with a photo |
| 6–21 | Request ID in ASCII |
| 22 onward | Ordinary Opus stream packet, including its stream number and sequence |

Use one stream number per direction. The program echoes the 22-byte prefix on
each audio reply. The phone matches the sender, request ID and photo flag to
the open voice turn before playback. Personal calls use their own transport.
Older phones can keep sending version 1 to the same program and receive
ordinary private Opus replies.

If byte 5 is 1, send the JPEG independently as a reliable private agent
transfer with the same ID, type `voice-image`, an empty `text`, the phone’s ID
in `path` and the same `jpeg` format as above. Either transfer may arrive first.
The Tin example holds up to eight unmatched photos for up to 30 seconds.
It requires both the tagged speech and the corresponding photo from the same
allowed phone before it opens a model session. It sends the photo to the
model before the first audio samples. A photo on its own cannot open a session.

Stream only assistant captions using the existing `text-v1` format with
the same request ID. Finish with a reliable `answer` containing the full
caption, or a short `error`. The caption can be empty for an audio-only
answer. A photo receipt confirms only that the device got the photo. The
final caption can repair missed text previews. Audio remains best effort.
