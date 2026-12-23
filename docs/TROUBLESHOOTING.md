# Troubleshooting

Jump to: [Finding each other](#devices-do-not-find-each-other) [Messages](#messages-do-not-arrive)
[Apple Watch](#on-apple-watch) [Mac](#on-a-mac) [Linux](#on-linux) [Browser](#in-the-browser)

## Devices do not find each other

### Two devices are next to each other and do not see each other

Check in this order:

1. Bluetooth is switched on, and the app or program is allowed to use it.
2. Both have the same version. 0.2 cannot talk to 0.1. The libraries report such a neighbour, in Python as the event
   `OtherVersion`.
3. At least one of the two can be found. Web pages, the Rust library and the agents for Node only look for others. Two
   of them need a phone or a computer in between.

The first contact took between 2 and 31 seconds in our tests.

### An Android phone does not find an iPhone

The app on the iPhone is in the background. An iPhone then advertises in a form that only Apple's devices understand.

Open the app on the iPhone. Or wait: the iPhone looks for the Android phone by itself, and in our tests it was connected
2 to 10 seconds after the Android phone had started.

### People disappear when I close the app

iPhone and Android limit what apps may do in the background. See [what we
measured](STATUS.md#phones-in-a-pocket). Keep the app open if it matters, and do not swipe it away: iOS then stops it completely.

### Two people have the same name

Names are free to choose. Compare the IDs, or scan the QR code in the app. Nobody else can use somebody's ID.

## Messages do not arrive

### My message was not delivered, but the other person has it

The message arrived and the answer got lost. Ask the person before you send something important twice.

### A message to somebody who is away fails after two minutes

The message waits on your own device, and the libraries give up after two minutes. Give `send` a longer time, or send it
again when the person appears. The apps do that by themselves.

### It says "encryption is being set up"

You have sent a live packet (`datagram`) before the two devices have exchanged their keys. Try again a moment later, or
use `send`, which waits.

### It says "too much is waiting already"

The radio cannot keep up, or 32 messages are under way at the same time. Wait until one of them is
finished.

## On Apple Watch

- **Mesh isn’t on the Watch?** Update Mesh from the App Store on the paired iPhone. Then open the **Watch**
  app on the iPhone and install Mesh under **Available Apps**. The Watch needs [watchOS 10 or later](DOWNLOAD.md#apple-watch).
- **iPhone unavailable** or **Waiting for iPhone** refers to the link between your Watch and your own
  phone. Bring the phone closer, unlock it, open Mesh and tap **Try again** on the Watch.
- **No one in range** refers to the Bluetooth mesh. Your Watch can reach your iPhone, but your iPhone
  needs a route to your friend. Open Mesh on both phones and move closer.
- **Chats hidden** means the iPhone privacy setting is on. Open your profile in Mesh to change it.
  If only one chat is missing, check for duplicate names and send a private text on iPhone first.
  Once it says **Delivered**, tap **Refresh** on your Watch.

[Check Watch setup](APPLE_WATCH.md#set-up-your-watch) or [check a reply’s status](APPLE_WATCH.md#did-it-arrive).

## On a Mac

### Nothing happens, or it says "Bluetooth: unauthorized"

The terminal needs the permission, not Python. Open System Settings, Privacy & Security, Bluetooth, and switch on your
terminal program. Then start the command again.

### Others do not find my Mac

On our test Mac the Android phone did not find the program in a whole night, although macOS reported that it was
advertising. We suspect another app that advertised at the same time, but have not proved it.

Your Mac still finds phones and Linux computers and connects to them. If that is not enough, close other Bluetooth apps.

### A transfer with my Mac stops in the middle

Version 0.1 of the Python library had this fault, above all with a phone in between. Update to 0.2, which frees the
connection by itself after a second. [The stall](STATUS.md#the-stall) says what we have not been able to check yet.

## On Linux

### It says "no Bluetooth adapter found"

```sh
bluetoothctl list
rfkill list
systemctl status bluetooth
```

The first one should show an adapter. If the second one says "blocked", run `rfkill unblock bluetooth`. The third one
shows whether the Bluetooth service runs.

### It says "AccessDenied"

On many distributions your user has to be in the group `bluetooth`. Run this, then log out and in again:

```sh
sudo usermod -aG bluetooth $USER
```

### Only one device connects to my Linux computer

BlueZ, the Bluetooth service of Linux, cannot answer several incoming connections separately. The computer accepts one
at a time and opens all others itself.

### Bluetooth on Linux stops for a moment

Update the Python library to version 0.2.1 or newer. BlueZ, the Bluetooth service of Linux, has a bug before version 5.84: if a device refuses our
subscription to its messages, or leaves before it has confirmed it, `bluetoothd` uses memory that it has already freed
and crashes about 30 seconds later. The system starts it again by itself, but every Bluetooth connection of the computer
ends.

Version 0.2.0 of the library could set this off: on our test machine (BlueZ 5.72) it happened six times. Since 0.2.1 the library
subscribes in another way (`StartNotify` instead of `AcquireNotify`) that does not have this bug. Other programs can
still set it off until you have BlueZ 5.84 or newer. `bluetoothctl --version` shows yours.

## In the browser

### The browser says that it cannot use Bluetooth

| Browser | What to do |
|---|---|
| Any browser on iPhone and iPad, Safari, Firefox | they have no Web Bluetooth: use another device or browser |
| Chrome, Edge on a computer or an Android phone | these work |
| Chrome on Linux | switch on `chrome://flags/#enable-experimental-web-platform-features` |

The page has to come from `https://` or from `localhost`.

### The browser's list of devices stays empty

The list shows only devices that run this mesh, and a page cannot find another page. Open the app on a phone nearby, or
run this on a computer that has the [Python library](../python/README.md):

```sh
bluetooth-messaging listen
```

## It is something else

The pages of the libraries have tables of their own: [Web](../js/README.md#errors-and-what-to-do),
[Python](../python/README.md#errors), [Swift](../swift/README.md#when-something-does-not-work),
[Kotlin](../android/README.md#when-something-does-not-work) and
[Arduino](../arduino/README.md#when-something-does-not-work).
