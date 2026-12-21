# How the app behaves

For people who build, translate or test the app **Mesh** for iPhone and Android: what both versions do, and which words
they use. For a walkthrough on your own phones, see [Your first Bluetooth chat](FIRST_CHAT.md).

The wording in quotation marks is used literally on both platforms. Where iOS and Android have different habits (back
button, sheets, icons), follow the platform. The iPhone app is the reference for everything that is not described here.

> [!NOTE]
> Features vary by build. The App Store version for iPhone includes the welcome demo, invitations and drafts.
> The [Apple Watch guide](APPLE_WATCH.md) covers setup and replies on a paired Watch.

## Conventions on the wire

Public messages are publications with a **topic**, see [The wire protocol](PROTOCOL.md#10-publications):

| Topic | What it carries |
|---|---|
| `chat/public` | the public room: UTF-8 text, at most 320 bytes |
| `live/public` | live voice in the public room, one stream packet each |
| `sos` | a call for help, see [Emergency](#emergency) |
| `sos/seen` | answers to a call |
| `safe` | "I am safe" |

Everything between two people is private and encrypted:

| What | How |
|---|---|
| Live voice, video and typing | `btm_datagram`, one stream packet each |
| Position for the compass | `btm_datagram` with a `btm_position` |
| A place | a text message that is only a `geo:` address, see [Places](#places) |
| Photo | JPEG, long side at most 1600 px |
| Video | MP4 with H.264 and AAC, medium quality |
| Voice note | M4A with AAC, 24 kbit/s, mono |
| Speed test | MIME type `application/x-benchmark`: receive and discard, show nothing |

And for the app itself:

| What | Value |
|---|---|
| Device verification QR code | `btm:` followed by the 32 hex digits of the ID |
| Invitation QR code | The public download URL, without a device ID |
| Advertised Bluetooth name | the first 8 hex digits of the ID |
| Options of the core | passes on for others, takes media, accepts up to 100 MB without asking |

## Screens

| Screen | What it shows |
|---|---|
| Setup | "Chat over Bluetooth", an optional demo, then "Choose a name", permissions explained and links to the terms and privacy policy |
| Chats | Bluetooth reach, "Everyone nearby" marked Public, conversations, name search and "Start a chat" |
| [Apple Watch](APPLE_WATCH.md) | recent private texts, Bluetooth reach through the iPhone, replies and delivery receipts |
| Chat | audience, messages and delivery status, places, private attachments and voice notes |
| Invite a friend | a QR code and share button for the app download page |
| Verify | our QR code, and the camera for theirs |
| Block and report | in the menu of a received message and of a private chat; a blocked person is ignored completely, also their calls for help |
| You and the mesh | name, appearance, ID, verification QR code, connections, packets passed on for others, blocked people, demo, invite, contact, terms, privacy |
| Find people | two views, "Compass" and "Network" |
| Walkie-talkie | live voice, video and text; in the public room voice only |
| Lock Screen and Dynamic Island (iPhone) | a running call for help with the number of phones that have it, and a walkie-talkie that keeps listening |
| Siri and Shortcuts (iPhone) | send a message, who is nearby, open the walkie-talkie, I am safe; each asks before it sends. A call for help only works in the app |

### Make Mesh easier to read

From **Chats**, open **You and the mesh**. On iPhone and iPad, if you don’t
see the profile button, look in **More** (…).

Under **Appearance**, choose **System**, **Light** or **Dark**.
System follows the device, including scheduled changes.
Mesh remembers your choice on this device. It applies to open conversations,
the network map and programs too.

On iPhone Duo and iPad, a wide window can show Chats beside the network or the
selected conversation. If a private chat says **Via 1 device**, tap the name
at the top of the chat to see the relay above the network map. This works
even when the diagram at the start of the chat has scrolled out of view.
When you fold the phone, the conversation stays open. If you scroll back to
read older messages, tap the down arrow to return to the latest one.

![On the open iPhone Duo, Ada keeps Chats beside a private conversation with Kim through one Bluetooth relay.](../site/app/duo-chat.webp)

On iPhone and iPad, choose **Message privacy** → **Muted words**. Enter a word
or phrase and tap **Add**. New matching texts in private chats and **Everyone
nearby** show **Message hidden**. You can still report or block the sender.
Removing an entry affects future messages. [What the filter covers](PRIVACY.md#muted-words).

### Programs and Apple Watch

[Programs in Mesh](PROGRAMS.md) explains how to discover a compatible program,
ask a private question, send a one-way note and read a growing Markdown answer.
When available, **Camera** attaches a photo and **Voice** lets you hold to
speak and read captions as you listen. Program announcements are public.
Questions and answers travel over private connections to the program, which
can use an online service. Compare the full device ID with the operator and
review what you are sharing before the first request on each connection.

A nearby iPhone or iPad can [share a model from loopl](PROGRAMS.md#ask-a-friends-phone)
without internet access. On iPhone or iPad, tap the speaker beside a finished
answer to [read it aloud](PROGRAMS.md#listen-to-an-answer-on-iphone-or-ipad).

A paired Apple Watch can also show recent private texts and reply through the
iPhone. When a contact goes out of range, the iPhone can hold a private chat
reply for later. A program request needs a reachable program. The Watch cannot
start a new mesh independently.

### A first conversation

On the first launch, "Send demo message" tries a private conversation on one phone. Three temporary messengers
run the normal protocol over two in-memory links. Sam is the only link between you and Mia. The demo shows Mia’s reply
after it arrives and her device confirms delivery of your message. It uses no radio and adds nothing to Chats.
"How Bluetooth messaging works" in "You and the mesh" lets you play it again. It also shows how to use
voice notes, talk live and message a nearby computer that runs a [program](PROGRAMS.md).

"Get started" goes straight to the name screen. A nickname is enough. Other devices can see your name, device ID and who you message.
After "Start messaging", allow Bluetooth or nearby devices. Older Android versions need location access for scanning.
Notifications are optional. If Bluetooth access is denied, Chats explains how to allow it. The demo still works.
A phone with a saved name opens directly to Chats.

Open Mesh on two nearby phones with Bluetooth on. Once a name appears under "Start a chat", tap it for a private
conversation. The phones connect automatically. A chain of other devices running Mesh can extend that range.
Tap the Bluetooth summary to see the network without opening the compass.

Names can be shared by several people. Use "Verify device" in a new private chat or "Verify" in the chat menu
to compare codes with the person you intend to reach. A verified device stays in Chats even before the first message.

If a friend needs the app, "Invite a friend" shares the download link. Downloading needs internet. Once installed,
the phones can chat without it. The QR code under "Your code" serves a separate purpose. It verifies a device’s identity.

**Distance** reads "Nearby", "Via 1 device", "Via 2 devices" or "Out of range".

**Drafts** stay in memory when switching chats. Sending the text or deleting the conversation clears the draft.

**Private delivery** reads "Sends when back in range", "Sending" or "Delivered". A timeout returns the message to
waiting until the person is reachable again. "Delivered" means their device accepted the whole message. For a failed
send, tap "Try again" below the message.

### Reply from Apple Watch

See [Mesh on Apple Watch](APPLE_WATCH.md) for installation, a reply walkthrough and delivery states.
The Watch hands each reply to the paired iPhone using Watch Connectivity. The phone stores the queue and identity key.
The Watch keeps drafts in memory. It never advertises a mesh service or relays a message itself.

The iPhone sends at most eight recent private chats and three text previews per chat. A preview is limited
to 240 UTF-8 bytes of the original text. A reply can contain up to 512 UTF-8 bytes. The iPhone checks the
conversation again before accepting a reply. If a handoff times out, **Try again** keeps the original
message ID so the iPhone can recognise a copy it already saved.

An eligible private text alert on iPhone offers **Reply privately**. Expanding the alert may open the text
field directly. The system requires authentication to send. The iPhone checks the original incoming text,
its sender and the chat, so a stale alert cannot reopen a deleted conversation.

For walkie-talkie and call Live Activities, the small display labels practice calls with a flag and the
word **Practice**. If the status expires, the display drops the old count and asks you to check the iPhone.

### Public messages say what is true

The composer shows the UTF-8 byte count near the 320-byte limit and keeps the draft if it is too long.
A public message is never "Delivered". If nobody is connected, it reads "Waiting for someone to connect"
and is sent when a connection is made. Otherwise it reads "Passed to 3 phones", with the number of direct connections
that took it. The number can grow for a minute, when a phone that was just connecting takes the message too.
Siri also reports the number of direct handoffs when you send a public message on iPhone.

### Trying the app on one computer

On an iPhone simulator, start Mesh with the launch arguments `-story YES -concert YES -name Ada`.
Four people are directly connected and eight more are reachable through them. Reply to Kim with
"Meet by the stage?" to try a private chat through another phone. The iOS UI test `testConcert` runs this example.
Use `-alone YES -name Ada` instead to try the app without any other devices.
On an Android emulator, the instrumentation test `MessagingTest` tries setup, a public message and a private chat
from one side of a three-device mesh to the other. Both use the real messaging library with simulated Bluetooth links.

#### Try it with two simulators

1. In a checkout with the **MeshWatch** target, pair fresh iPhone and Watch simulators in Xcode.
   Generate the project as described in the [README](../README.md). In the **Mesh** scheme, run
   `MeshUITests.testConcert` on that iPhone.
2. Relaunch Mesh on the same iPhone with the arguments
   `-name Ada -offline YES -silent YES -story YES -concert YES -alone NO`. Keep it open.
3. In the **MeshWatch** scheme, run `MeshWatchUITests` on the paired Watch. The tests open Kim’s chat,
   save and clear a draft with larger text, then send a reply through another phone and check **Delivered**.
4. Relaunch the iPhone app with the same arguments and replace `-alone NO` with `-alone YES`. Rerun
   `testReplyAtConcert` to check **Saved on iPhone**. Restart Mesh on iPhone with `-alone NO`. The queued
   “I’m here” should appear once in Kim’s chat and change to **Delivered**.

These tests use Watch Connectivity between the simulators and simulated Bluetooth links between Mesh peers.
With notifications allowed on the iPhone simulator, `MeshUITests.testReplyFromPrivateAlert` expands a
system banner, sends a reply and checks that Mesh stays running in the background.
Check notification forwarding, system text input, wrist-down privacy and radio range on paired hardware.

### Checking a conversation on phones

1. Install Mesh on an iPhone and an Android phone. Keep Bluetooth on, turn off Wi-Fi and mobile data, and open both apps.
2. Choose different names. Each name should appear on the other phone without pairing. Tap it and send a private message.
   Check that the recipient sees the message and the sender sees "Delivered".
3. To try a relay, put a third phone running Mesh between the two. Move the outer phones out of direct range.
   On an outer phone, open Network and check that the diagram shows a path through the middle phone.
4. After the middle phone leaves and the sender shows "Out of range", send another private message.
   Check for "Sends when back in range". Reconnect the middle phone. The message should arrive without another tap.

## Emergency

A button "Emergency" at the top of the chat list opens two large choices with a symbol and few words. The text next to
the button: "This reaches phones nearby that use Mesh. Call the emergency number too if your phone has service."

### I need help

**Sending the call.** Hold the button for 3 seconds. Before that it says: "Everyone nearby will see where you are." The
call goes out at once. After that the person can add details, and each addition is an update:

- what is wrong: hurt, trapped, fire, water or food, medicine, cannot walk, child alone
- how many people, the floor, and a short text

> [!IMPORTANT]
> Measure the 3 seconds with a clock and not with the animation. With animations switched off in the system, an
> animation ends at once, and a short touch would send the call. Screen readers get a question instead, which says
> whether it is practice.

**Repeating**, until the person ends it:

| Time since the start | Repeated |
|---|---|
| the first minute | after 0, 10 and 30 seconds |
| the next 10 minutes | every minute |
| later | every 5 minutes |
| below 20% battery | every 15 minutes |

**What the caller sees.** Only what is known: "Nobody in range yet. Keeps trying.", "Passed to 3 phones", "Ben has read
it, 14:06", "Ben is on the way".

**What the others see.** The call stands above their chats, with name, distance, direction, age and battery. They can
answer "I have read it", "On my way" or "I told the emergency services". Answers are only sent by people, never by the
app. One caller makes one loud notification, and updates are silent. Anybody can be hidden on one's own phone.

### I am safe

One press. Everybody who has a chat with this person sees it in that chat and in the list. No place is sent unless it is
ticked.

### Practice

"Practice" sends the same with a mark, and everything on both sides is labelled "Practice".

### What is urgent

Real calls, their updates and their end are published as urgent, so phones pass them on before everything else. Practice
calls, answers and "I am safe" are not urgent, because room for urgent messages is small.

## Staying reachable

The search for others goes on in the background as far as the system allows. The status screen says in one line what is
limited at the moment, for example low power mode.

### On an iPhone

- A frame from a neighbour wakes the suspended app for a few seconds, and it then announces itself at once.
- If nobody writes, nothing wakes it. It stays connected to its neighbours, but people further away lose sight of it
  after about 105 seconds.
- If the app was closed completely, a notification planned ahead appears. Its title is "Mesh may be closed", and its
  text "Open it so that others can reach you."

### On Android

- A service with a permanent notification keeps Mesh running in the background. It starts again after a restart of the
  phone or an update of the app.
- If somebody stops Mesh in the list of active apps, the same reminder appears when the phone is used two hours or more
  later.
- After a forced stop in the settings nothing runs until Mesh is opened, and no reminder can appear.
- Some manufacturers stop background apps more strictly.

> [!NOTE]
> The points about Android come from the code and from Android's documentation. They have not been tried on a phone yet.

### An iPhone in a pocket and an Android phone

The Android phone cannot find the iPhone, because an iPhone with the app in the background advertises in a form that
only iOS devices can find. The iPhone finds the Android phone instead. That took 2 to 5 seconds in our test.

### Two iPhones in two pockets

They should find each other, because Mesh searches for exactly that form. It can take longer than with the app open.
Once they are connected, a message from one wakes the other, which shows a notification. If the connection is lost, each
phone asks iOS to connect again, without a time limit.

What cannot work:

- Between messages both apps are suspended, and neither announces itself. The two stay connected, but people who know
  one of them only through the other lose sight of it after about 105 seconds, until a message or another device wakes
  it. An Android phone or a computer nearby that is awake prevents that, because it writes about every 30 seconds.
- Nothing is received after the app was closed by swiping it away, or Bluetooth was switched off in Settings, until Mesh
  is opened again.

> [!NOTE]
> This section comes from Apple's documentation and from our code. Nobody has tried two iPhones yet.

## Find people

### Compass

Up is where the phone points. Everybody who shares a position is on the dial, and farther out means farther away: the
inner ring is 10 m, the middle one 100 m, the outer one 1 km. If two people are closer than the combined error of their
positions, it says "Too close for GPS. Follow the signal bars."

Sharing is off until it is switched on for a person. It lasts one hour, is encrypted for that person, and is sent every
3 seconds.

Without a position there is only the signal strength. Never invent a direction from it:

| Signal | Shown as |
|---|---|
| above -55 dBm | "Very close" |
| above -67 dBm | "Close" |
| above -78 dBm | "In the area" |
| weaker | "Far away" |

<!-- film: compass -->

### Network

A live drawing of the web of devices. We are in the centre, every device is a node, and every known Bluetooth connection
is a line. Devices further than one hop sit on outer rings behind the device that reaches them.

- With relays, the headline might read "12 people, 4 in your own range" followed by "Phones in between extend your Bluetooth range."
- Tap a person to highlight a known path and open their chat. "Via Sam" means there is a path through Sam’s phone.
  The path can change. If a link is unknown, the app shows the number of devices in between.
  The list below the drawing also opens chats.
- It is built from `btm_peers` and `btm_neighbors`. A device without known neighbours still appears, on the ring of its
  distance, without a line.
- Nothing on this screen needs the location permission.

## Places

"Location" in the attachment menu, in private chats and in the public room, opens a map with our own position and its
accuracy. Move the map to choose another place, such as a meeting point, and add a label if wanted.

- "Send my location" and "Send this place" are two different buttons.
- In the public room it says first: "Everyone in the mesh will see this place."
- A place is sent once and does not move. To share a position that moves, use the compass.

**In the chat** the message is a small map with a pin, the label, and "1.2 km north-east of you" when our own position
is known. Touching it opens a full screen with the pin, our own position, the accuracy circle, and the buttons "Show on
compass", "Open in Maps" and "Copy coordinates". "Show on compass" opens Find people pointing at this place.

**On the wire** it is text, so that every client can show it:

```text
geo:41.00824,28.97836;u=8;label=Meeting%20point
```

| Part | Meaning |
|---|---|
| `geo:` | latitude and longitude as in RFC 5870, with 5 or 6 decimals |
| `;u=` | accuracy in metres, optional |
| `;label=` | percent-encoded UTF-8, at most 60 bytes, optional |

Only a message that is nothing but such an address becomes a map. Check the ranges (90 and 180 degrees), ignore unknown
parameters, and show anything invalid as plain text.

> [!IMPORTANT]
> Places must work without internet: sending, receiving, distance, direction, compass and coordinates. Map pictures that
> are already on the phone are used. Without any, the same space shows a plain drawing with north up, both points, a
> scale and the distance.

No map is requested for a message until it is visible in the open chat, because the request tells the map service about
that place.

## Walkie-talkie

A large round button: hold to talk, release to stop. For accessibility services it also works as a switch. While
somebody is talking, the button is disabled and reads "Ada is talking".

<!-- film: talk -->

**When voice plays aloud.** Only while this screen is open, or while "Keep listening" is on for that chat. That is off
by default and ends when the person has been out of range for 10 minutes. Otherwise there is a notification "Ada is
talking" and a line in the chat.

The notification also appears while the app is open, except in that chat itself: there a bar says "Ada is talking" and
has a "Listen" button.

> [!IMPORTANT]
> A stranger must never be able to make a phone speak.

- "Camera" (two people only) adds small live video to what is sent while talking.
- "Live typing" (two people only, off by default) shows the other side the text while it is typed. Sending it turns it
  into a normal, confirmed message.
- Received live voice is not recorded or kept.

## Live streams

For developers. The packets are described in [The wire protocol](PROTOCOL.md#15-datagram-formats).

The sender picks a random number for each stream and counts packets from 0. The first packet has the mark `START`. The
last one has `END` and is sent three times with the same sequence number. A receiver treats a stream as over after `END`
was played, or after 2 seconds without packets.

| Voice | |
|---|---|
| Codec | Opus, 16 kHz mono, 16 kbit/s |
| Packets | 3 frames of 20 ms, each after its length byte; sent with `bulk = 0` |
| A packet is lost | repeat the last sound and fade it, or let the decoder conceal it |
| Buffer | `btm_jitter`, depth 3, 60 ms each time |

| Video | |
|---|---|
| Codec | H.264 Baseline, Annex B, no B-frames, 240 x 320 portrait, 10 pictures a second |
| Rate | 60 kbit/s at the start, between 24 and 120; sent with `bulk = 1` |
| Key frames | at the start and every 4 seconds |
| A packet is lost | drop the picture and wait for a key frame; ask with `CONTROL` 1 at most every second |
| Buffer | none, always the newest picture |

| Live typing | |
|---|---|
| Content | the whole text so far: its last 312 bytes, cut between characters |
| Sent | on each change, at most every 200 ms, with `bulk = 0` |
| A packet is lost | the next one replaces it |

Video and voice are two streams with different numbers, and voice always wins over video. When `btm_datagram` returns
`BTM_ERR_FULL` for video, skip the rest of that picture, reduce the bit rate by a third, and go on with a key frame.
Raise it by 10% after every 3 seconds without a skip.

There is no video in the public room: it would leave no room for messages.
