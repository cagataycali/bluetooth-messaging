# Programs in Mesh

Open Mesh and look for **Programs** on the chats screen. A program is a reachable
device that has announced an agent. A program may be a Tin application, a Python
assistant or any implementation of the [agent protocol](../agents/PROTOCOL.md).
A Bluetooth connection alone cannot tell Mesh what a program does.

Use Mesh from the [App Store](DOWNLOAD.md#iphone) or build Mesh from source on
Android. You can still chat with people over Bluetooth when there are no programs nearby.

## Ask a friend’s phone

At a festival with no service, a friend’s iPhone can help you turn meeting
details into a message. Their copy of [loopl](https://loopl.dev/app/mesh/) runs the model.
Your phone only needs Mesh. You can use this with loopl 1.0 build 44 or later.

1. Your friend opens a downloaded model in loopl and taps **Models → Share on
   Mesh → Start Bluetooth**. They keep the share screen open.
2. In Mesh, find the temporary **loopl** name under **Start a chat**.
   Tap **Verify device** or **Verify** and scan your friend’s code from
   **Show verification code** in loopl. You can also compare all eight groups
   of the ID. Send the phrase they show you in that private chat.
   It expires after three minutes.
3. Show your friend your own ID. On iPhone, find it in **You and the mesh**.
   Once the IDs match and they tap **Allow this device**, tap **Open program**
   in the chat or choose the same name under **Programs**.
4. Try “Write a short message asking everyone to meet at the blue tent at 6 pm.”
   Tap **Ask**, check the recipient and approve sharing. Watch the reply arrive
   over Bluetooth.

The phrase opens an invitation. Only **Ask** starts an answer. Each question
starts fresh. **Send note** adds context for the next question only. **Camera**
appears with a compatible vision model. You can dictate into the text field
using the system keyboard. This program accepts text and small photos.

The guest can’t open the host’s files, chats, notes or tools. Small models can
lose details or leave a translation unfinished. Check names, times and places. Leaving
the share screen ends the session. To try the exchange on one phone, choose
**Try a demo on this device** in loopl.

## Design and integration

1. Subscribe to `agents/*` on iPhone and Android. Match the signed publisher to the
   complete device ID in the topic. Use that ID for routing. The name and description
   come from the program and can be copied.
2. Keep program conversations separate from personal messages. Make the full
   device ID available before sending. Only an explicit action sends a question,
   photo, voice or one-way note.
3. Send a private agent request over the existing Bluetooth Messaging data transfer.
   Correlate each answer with one outstanding request and its sender. Update a single
   preview as text arrives. A final answer replaces the preview. A delivery receipt
   confirms only the transfer to the device.
4. Let the paired iPhone handle discovery and requests for Apple Watch. Keep the
   same block list and Watch privacy control on the phone. Send only short previews
   to the Watch.
5. Test the protocol against malformed, late and out-of-order messages, then check
   the phone and Watch interfaces and build the apps. Use simulated links for
   automated checks.

## Ask a question

1. Open Mesh on your phone. Share your full device ID with the operator of the
   program through a trusted channel. On iPhone, find it in **You and the mesh**.
   The operator must allow your phone to ask questions.
2. Leave Mesh open while the program starts. On the chats screen, choose the
   program under **Programs**. With a longer chat list or large text, tap the
   program count on the **Bluetooth mesh** card to jump down to that section.
   This leaves your chats in place and shares nothing with the program.

   A new device can appear as a person for a few seconds before its
   announcement arrives. If you opened its personal chat,
   tap **Open program** when it appears above the message field. Your chat
   draft stays in that chat. Tap **Check program ID** or the info
   button to compare all eight groups of digits with the operator’s copy. You can copy
   the full `btm:` address in **Program details** or the sharing prompt.
   Tap the ID on iPhone or iPad, or its copy icon on Android. Copying
   leaves the sharing decision open.
3. Write a message and tap **Ask**. The first time on a connection, check
   **Share with this program?**. Compare the full ID, review where your request
   can go and choose **Allow and ask**. **Cancel** keeps the draft on the phone.
   On iPhone and iPad, if **Cancel** scrolls out of view, tap **Not now**
   at the bottom to keep the draft without sharing it.

   A streaming program updates one answer as it works. Mesh formats Markdown,
   including lists, quotes, code and tables. Scroll up to read an earlier part
   and tap the down arrow to catch up. You can copy an answer or a code block.
   Tap **Send note** (**Note** on small screens) for a one-way message. The
   receipt confirms arrival at the device.
4. To ask from Apple Watch, keep the paired iPhone nearby and open Mesh on the
   Watch. Choose the program, tap **Message**, enter text and choose **Ask**.
   The Watch asks for sharing permission separately and shows a short preview.
   Update both devices if you cannot send. Open the conversation on iPhone for the
   full answer. Choose **Hide chats and programs on Apple Watch** in the iPhone
   profile to turn off this view.

On the phone, open **Program details** and tap **Ask before sharing again**
to reset permission. You can also report or block the device there. A program
can save your request, act on it or send it to an online service.

Mesh keeps up to eight recent turns per program in memory. Leave the program
running to keep it discoverable. You can have one question outstanding per
program. After two minutes Mesh stops waiting for a text reply. If the answer
was interrupted, the last preview remains marked **Incomplete answer**.
The program may have received the question even if the reply never arrived.
Check before repeating an action.

## Listen to an answer on iPhone or iPad

Tap the speaker beside a finished answer to hear the text read aloud, even
when the program only sends text. **Stop reading** stays above the keyboard.
Tap the voice name while listening, or touch and hold the speaker and select
**Choose voice**. Pick a voice to restart from the beginning. Mesh remembers
your choice for that language on this device.

**Automatic** prefers a matching installed Premium or Enhanced voice. For
more voices, open **Settings → Accessibility → Read & Speak → Voices**.
On older iOS versions, look under **Spoken Content**. Playback uses the
[Apple speech synthesizer](https://developer.apple.com/documentation/avfoundation/speech-synthesis)
on your device. It keeps the microphone off and sends nothing back to
the program. While a voice session is open, you’ll hear the program’s own audio.

## Ask about a photo or speak

The controls follow what the selected program announces. A text program can
send a complete answer even if it offers no live preview, camera or voice.

- **Camera** opens a local preview. Frame the scene, switch cameras if you like
  and tap the shutter. The thumbnail shows the still that will go with the next
  question. Tap the thumbnail to inspect the full image or × to remove it.
  The live preview stays on your phone.
- **Ask** sends the photo with your question. Leave the field empty to ask
  “What do you see?” Mesh reduces the photo to a small JPEG for Bluetooth.
  On a short iPhone screen, a brief question can appear beside the picture.
  Tap the picture to see the full image you sent.
  Move closer if the model needs to see fine detail. The **Sending photo** bar
  tracks how much of the request the program’s device has acknowledged.
- **Voice** opens the microphone screen. Tap **Enable microphone** if prompted.
  Opening Voice and granting permission leave the microphone idle.
  When **Hold to talk** appears, hold it for up to 30 seconds.
  The meter responds to your voice. Release and stay on this screen to hear
  the reply. You can also attach a photo here before holding the button.
- **Speaking** means the program is sending audio back. With caption support,
  the words appear as the program speaks and the final text stays in the
  conversation. **Done** closes audio playback. Use **Listen** to return
  during an active reply. Lost audio cannot be replayed.

On a weak connection the program may miss part of what you say. The Tin
bridge uses Opus to smooth short gaps in speech. If the answer misses an
important detail, send the question as text.

These controls belong to the program. A personal walkie-talkie call, its
camera and a normal chat attachment never start the Tin cloud program.

## If the program does not appear

Keep the program, phone and relays in range. A signed announcement can arrive
before the route to the program. Mesh holds up to 64 of these announcements for
two minutes and shows each program once the matching device is reachable. If
the first announcement is lost, Tin announces again when a new peer appears
and every five minutes. Check that the operator has started the program with
`radio.serve()` and allowed the full ID of your phone.

## Run a Tin program

Follow the [macOS setup and working example](https://github.com/cagataycali/tin/blob/main/docs/design/mesh-bluetooth.md#answer-from-a-phone-or-watch).
After installing the native dependencies, run these commands in the Tin checkout.
Substitute the verified device ID of the phone.

```sh
TIN_MESH_BLUETOOTH=1 ./build/tin build site/snippets/mesh-program.tin --native -o lab
TIN_MESH_BLUETOOTH_ALLOW=btm:0123456789abcdef0123456789abcdef \
TIN_MESH_BLUETOOTH_KEYCHAIN=lab TIN_MODEL=mock ./lab
```

The mock gives a single response. To see it grow offline, run a local streaming
model with weights already on the Mac. With `tin model serve` running, set
`TIN_MODEL=tin`. Lab uses `radio.serve()` to announce itself, passes visible
text fragments to `replyPart` and sends the complete result with `reply`.
Set `TIN_MESH_BLUETOOTH_CHAT=1` on the Mac to also accept ordinary private text
from allowed people while serving. A chat in **Everyone** cannot start a turn.

## Talk to OpenAI through Tin

This optional program runs on a computer near the phone. The phone only needs
Bluetooth. The computer needs internet access and an OpenAI API key with model
access and billing enabled. Bluetooth encryption ends at that computer. The
program sends questions, one-way notes, attached photos and voice requests to OpenAI. Check
the operator and full program ID first. The phone never needs the key.

1. Install Node 24 or newer. Use a trusted checkout of [Tin](https://github.com/cagataycali/tin)
   and install its dependencies with `npm ci` there. The program imports Tin’s
   Responses and Realtime providers directly from that checkout. On macOS, the
   Xcode command line tools let it find phones already connected to the Mac.
2. Set `OPENAI_API_KEY` in the host environment. Keep it out of shell history,
   source files and chat. Set `TIN_DIR` to the absolute path of the Tin checkout
   if the two repositories are not side by side.
3. Run the following from the Bluetooth Messaging checkout. Replace the example
   ID with the one verified in the phone’s profile. Each allowed device can
   incur API charges. Wildcards are refused.

```sh
cd agents/typescript
npm install --no-package-lock
npm run tin -- btm:0123456789abcdef0123456789abcdef
```

Open **Programs → Tin · OpenAI** in a current Mesh build. Compare the ID with
the one printed by the computer. **Ask** streams text from
[GPT-6.3 Astra](https://developers.openai.com/api/docs/models/gpt-6.3-astra).
The host requests [Fast mode](https://developers.openai.com/api/docs/guides/fast-mode),
which can cost more. Pass `--standard` after the double dash to request standard
processing. A **Send note** request also incurs usage and has no answer.

For voice on iPhone or Android, tap **Voice**, hold to speak, then
release and keep the screen open. The computer sends audio to
[GPT-Realtime-2.1](https://developers.openai.com/api/docs/models/gpt-realtime-2.1)
and sends speech and captions back to the phone. Each press starts a fresh
turn. If you attach a photo, Tin passes it to the same model before the audio.
One speaker at a time can use the program. A lost audio packet can cause a gap.
The Watch uses short text previews through its paired iPhone.

Pass `--text-only` to disable voice and photo input. The program ignores personal chats,
ordinary walkie-talkie calls and video. It has no tools and keeps no
conversation history. Use Ctrl+C to stop. Its device identity persists at
`~/.config/bluetooth-messaging/tin-openai`. Its Bluetooth transport opens
connections as a central, so another central needs a relay.

For an offline test, set `TIN_DIR` and run `npm test` in `agents/typescript`.
The tests use scripted API responses, simulated radios and generated audio.
No API key is needed.

## Write a program in another language

Use the [agent protocol](../agents/PROTOCOL.md). Sign a short public description on
`agents/<your full ID>` and refresh it when a peer arrives. Listen for private
agent data from allowed senders. Match the question ID, send private live text
when requested, then send the entire answer once. The
[Python, TypeScript and Rust agents](../agents/README.md) already support discovery
and complete replies. Live previews are optional.

A relay can see routing information. It cannot read private questions or answers.
A program can forward text to an online service or perform actions. Check who runs
it and what it does before sharing anything private.

## Try it without a radio

Launch the iPhone simulator with `-program YES -name Ada` and choose **Tin Station**.
This fixture sends a scripted answer a few words at a time through a simulated relay.
Add `-programVoice YES` to try camera and voice with a moving test picture,
generated tones and scripted captions. The Watch uses the same iPhone state.
On hardware, compare a direct exchange with a
route through two relay devices, then disconnect a relay during an answer. Check
that any received final answer replaces the preview exactly once.
