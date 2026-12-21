# Privacy

Mesh sends chats over Bluetooth. It needs no account or messaging server.
The app has no analytics, advertising or tracking. If you choose to use a
[program](#programs-and-apple-watch), its operator can receive what you send
and may use an online service.

Last changed 19 December 2026.

## What stays on your phone

Your name, your secret key, your chats, pictures, voice messages and the people you blocked. Deleting a chat deletes its
files. Deleting the app deletes the chats. Your key can stay in the phone's keychain after that.

## Muted words

On iPhone and iPad, the list in **You and the mesh** → **Message privacy** →
**Muted words** starts empty. Your device checks new incoming chat text and
place labels against up to 32 entries. A match anywhere in the text counts,
ignoring differences in case, accents, character width and extra spaces.

For a match, Mesh keeps the sender and time with **Message hidden** in place
of the body. It skips the notification, unread count and Watch preview. You
cannot recover the text by removing the word. While the list has entries, Mesh
also hides incoming live typing and text messages over 4 MiB. The filter leaves
existing history, names, media, programs and calls for help unchanged.

## When you use the Apple Watch app

When you use [Mesh on Apple Watch](APPLE_WATCH.md), your paired iPhone shares up to eight recent private chats.
Each can include a name, up to three short text previews, delivery status and whether the person is reachable.
The Watch sends your reply to your iPhone. The phone keeps the message queue and your identity key.
The Watch also shows nearby programs and short answers, including captions.
Program photos and audio stay off the Watch.

The Watch app clears its chat list from memory when it enters the background. It does not save a chat
archive. A draft or a reply awaiting confirmation can stay in memory on the Watch. Quitting the app
can erase the draft.

In your profile on iPhone, **Hide chats and programs on Apple Watch** turns off the companion app’s chat view.
**Hide private text in alerts** hides message bodies in new private message alerts. Notification mirroring
is a separate setting on your devices. Dictation uses the system input method and its settings.

## What other people nearby can see

- **Your name and your code.** Everybody in the mesh sees them while Mesh is running.
- **Messages to everyone nearby, and calls for help.** Anybody in the mesh can read them, including the position in a
  call for help.
- **Private messages are encrypted.** Phones that pass them on can see who writes to whom, and when, but not what.
- **Your position.** It is only sent when you share it or call for help.

What you have sent to another phone is stored there. We cannot delete it. [Security](SECURITY.md) has the details.

## Programs and Apple Watch

A program announces its name, description and ID publicly. Mesh sends questions
and notes privately to the selected device. The program may save a question,
use an online model or take an action. Check its identity and operator first.
Mesh keeps recent program exchanges in memory, outside your saved chat history.
Mesh asks for permission for each program connection. The Watch asks separately.
On the phone, open **Program details** and choose **Ask before sharing again**
to reset permission. This cannot recall a request that has already gone out.

On iPhone and iPad, tapping the speaker beside a completed answer reads it
aloud on your device with an installed Apple voice. This uses no microphone
and sends nothing to the program. Mesh stores your voice choice for each
language locally. Choose **Automatic** to clear a preference.

With [Share on Mesh in loopl](https://loopl.dev/app/mesh/), the person
hosting the downloaded model must approve your device. Their phone or
tablet receives your request and generates the answer locally. Your
invitation phrase stays in your private Mesh chat until you delete it.

The optional **Tin · OpenAI** program forwards questions, notes, attached photos
and the speech you send with **Voice** to OpenAI. The camera preview stays on
your phone. Tapping **Ask** or holding the microphone sends one attached photo
with that request. The program gets a resized JPEG made from the preview pixels.
The computer running the program decrypts the Bluetooth request before sending
it to OpenAI. The API key stays on that computer. The example ignores ordinary
walkie-talkie calls and personal chats. Other programs can have different practices.

## What the app asks for

| Permission | What for |
|---|---|
| Bluetooth | Finding people and sending messages |
| Location | Showing the way to people and places, and sharing your position when you want to |
| Microphone | Voice messages, the walkie-talkie and speaking to a program |
| Camera | Scanning a contact's code, live video and taking a photo for a program |
| Notifications | Telling you about new messages and calls for help |

Without a permission, only that part of the app does not work.

## Siri and Shortcuts on the iPhone

If you ask Siri to send a message with Mesh, Apple processes what you say under its own privacy policy, and the settings
of your phone decide whether that happens on the phone. Mesh itself still sends the message only over Bluetooth.

## Maps

With internet, your phone loads maps from Apple on the iPhone, and from OpenStreetMap on Android. They then receive your
internet address and the area that is shown, under their own privacy policies.

## If you write to us

We receive your address and what you wrote. We use it only to deal with your message and delete it when you ask.

## Test versions on the iPhone

If you got Mesh through TestFlight, Apple gives us some facts about the test: that you joined, your device and system,
how often you opened the app, crash reports, and the feedback that you send. Apple collects them, not the Mesh app.

## Children

Mesh connects people nearby who may not know each other. It is not meant for children under 13.

## Contact

cagatay.developer@gmail.com
