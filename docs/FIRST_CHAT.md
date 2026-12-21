# Your first Bluetooth chat

At a concert, you and your friend Cem can use Mesh to agree on a meeting spot over Bluetooth, even without
Wi-Fi or cell service.

## Open Mesh on two phones

1. [Install Mesh](DOWNLOAD.md) while you’re online. You can use an iPhone and an Android phone together.
2. Turn on Bluetooth and open Mesh. Choose a name your friend will recognise. People on the mesh can see it.
   You don’t need an account or phone number.
3. Allow **Bluetooth** on iPhone or **Nearby devices** on Android. Older Android versions may ask for location
   access to scan. The phones connect automatically without pairing in Settings.

Only have one phone? [Try the demo](https://cagataycali.github.io/bluetooth-messaging/#try) in your browser.
It runs the messaging library on three simulated devices.

## Send a private message

1. Stand a few steps apart with both apps open. In **Chats**, tap your friend’s name under **Start a chat** or
   **People in range**, depending on your version.
2. Names can repeat. Tap **Verify device** in a new chat or **Verify** in the chat menu and compare codes
   in person.
3. Send “Meet by the stage?” Look for **Delivered** under your message. It means your friend’s phone accepted
   the whole message. Mesh doesn’t send read receipts.

Using a paired Apple Watch? Once your text says **Delivered**, you can
[reply from your wrist](APPLE_WATCH.md#reply-to-a-message). Keep your iPhone nearby to send over Bluetooth.

## Try a third phone

Ask Ben to open Mesh and stand between you and Cem. Move apart until you and Cem are out of direct range
but both still within reach of Ben. Keep chatting with Cem. Ben’s phone can pass your messages along automatically.

Look under Cem’s name at the top of the chat. **Nearby** means a direct connection. **Via 1 device**
means one device is passing messages along. On iPhone, tap Cem’s name to see who is relaying the
conversation. The route can change as people move.

Tap the Bluetooth summary in **Chats** to see who's connected. On an open iPhone Duo or a wide
iPad window, you can see the network beside your chats. In this example, four people are in
direct range and the other eight are reachable through them.

![Chats and the Bluetooth network on iPhone Duo. Each line connects two devices in range of one another.](../site/app/duo-network.webp)

Private messages are encrypted from phone to phone. Ben’s phone can see device IDs and the amount of traffic,
but it can’t read the text. Learn [how the relay works](CONCEPTS.md) and [what others can see](PRIVACY.md).

## Talk to everyone nearby

Open **Everyone nearby** to ask “What time does the band start?” Anyone connected to the mesh can read and
share your message, including people beyond your own Bluetooth range.

**Passed to 2 phones** counts the direct connections that took your message. It doesn’t count readers or
confirm that a particular person got it. For a private conversation, go back to **Chats** and tap a name.

## If a message is waiting

- **No names appear.** Keep both apps open, move closer and check Bluetooth permissions on both phones.
  Check the versions too. Version 0.1 can’t talk to 0.2.
- **Sends when in range** or **Sends when back in range** means your phone is holding the message. A complete
  chain of devices has to be connected at the same time. Phones in between won’t carry a copy away for later.
- **Try again** means the last attempt failed. Bring the phones closer, then tap it to resend.

See [troubleshooting](TROUBLESHOOTING.md) or [what’s been tested](STATUS.md). Mesh can’t
reach emergency services.
