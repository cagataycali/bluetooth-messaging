# bluetooth-messaging for Android

Encrypted messages, files and published data between nearby devices over Bluetooth, without internet, servers or
accounts. Every device passes packets on for the others.

The Kotlin library, for Android 10 or newer. Nobody outside the project has audited it for security yet.

```kotlin
val mesh = Messenger(Identity.keystore(context), "Ada", BleTransport(context))
mesh.start()
mesh.events.collect { event ->
    if (event is MeshEvent.Message) event.message.text?.let { mesh.send("You said: $it", event.message.from) }
}
```

## Try it without a phone

`LoopbackTransport` connects devices inside one program. Here Ada reaches Ben only through a third device:

```kotlin
fun device(name: String): Pair<Messenger, LoopbackTransport> {
    val transport = LoopbackTransport()
    val mesh = Messenger(Identity.random(), name, transport)
    mesh.start()
    return mesh to transport
}

val (ada, a) = device("Ada")
val (relay, r) = device("Relay")
val (ben, b) = device("Ben")
LoopbackTransport.connect(a, r)
LoopbackTransport.connect(r, b)

ada.send("Hello through somebody else's device", ben.localId)
val text = ben.events.filterIsInstance<MeshEvent.Message>().first().message.text
ada.events.filterIsInstance<MeshEvent.Delivered>().first() // Ben's device has confirmed it
```

This is [a test of the library](src/test/kotlin/technology/tiny/bluetoothmessaging/ReadmeTest.kt). Run it on a computer,
from the folder [apps/android](../apps/android):

```sh
./gradlew :bluetooth-messaging:testDebugUnitTest
```

## Add it to your app

1. **Include this folder as a module.** There is no package to download yet. In `settings.gradle.kts`:

   ```kotlin
   include(":bluetooth-messaging")
   project(":bluetooth-messaging").projectDir = file("path/to/bluetooth-messaging/android")
   ```

   and in the `build.gradle.kts` of your app:

   ```kotlin
   dependencies { implementation(project(":bluetooth-messaging")) }
   ```

   Gradle needs the Android NDK, version 28.2.13676358.
   [apps/android/settings.gradle.kts](../apps/android/settings.gradle.kts) is a complete example.

2. **Ask for the permissions** in `BleTransport.permissions` while the app runs. Android 12 and newer call them "Nearby
   devices", and your manifest needs no entry for them. Android 10 and 11 tie Bluetooth scanning to the location
   permission, which your app declares itself:

   ```xml
   <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30" />
   ```

3. **Keep one messenger for the whole app**, not one per screen. This complete small app also talks to the room
   "Everyone nearby" of our app Mesh:

   ```kotlin
   class ChatApp : Application() {
       val mesh by lazy { Messenger(Identity.keystore(this), "Ada", BleTransport(this)) }
       val lines = MutableStateFlow("")

       override fun onCreate() {
           super.onCreate()
           mesh.subscribe("chat/public")
           MainScope().launch {
               mesh.events.collect { event ->
                   when (event) {
                       is MeshEvent.PeerUp -> lines.value += "${event.peer.name} is in range\n"
                       is MeshEvent.Published -> lines.value += "${event.name}: ${event.data.decodeToString()}\n"
                       else -> {}
                   }
               }
           }
       }
   }

   class ChatActivity : Activity() {
       private val app get() = application as ChatApp
       private val scope = MainScope()

       override fun onCreate(state: Bundle?) {
           super.onCreate(state)
           val lines = TextView(this)
           val hello = Button(this)
           hello.text = "Say hello"
           hello.setOnClickListener { app.mesh.publish("Hello".encodeToByteArray(), "chat/public") }
           setContentView(LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; fitsSystemWindows = true; addView(hello); addView(lines) })
           scope.launch { app.lines.collect { lines.text = it } }
           requestPermissions(BleTransport.permissions.toTypedArray(), 1)
       }
       override fun onRequestPermissionsResult(request: Int, permissions: Array<out String>, results: IntArray) = app.mesh.start()
       override fun onDestroy() { super.onDestroy(); scope.cancel() }
   }
   ```

   In the manifest, name `ChatApp` in `<application android:name=".ChatApp">` and declare the activity.

## What you can do

| You want to | Call | The other side gets |
|---|---|---|
| send a text to one person | `send(text, peer)` | `MeshEvent.Message` |
| send a photo or another file of any size | `send(file, peer, MessageKind.IMAGE, "image/jpeg")` | `Offered`, `Receiving`, `Message` |
| know that it arrived | wait for `MeshEvent.Delivered` with the number that `send` returned | |
| tell everybody something, up to 320 bytes | `publish(data, "chat/public")` | `Published`, if it called `subscribe("chat/public")` |
| the same for a closed group | the same with a `channelKey` of 32 bytes | `Published`, if it also called `join(channelKey)` |
| send small things that are worthless when late | `datagram(data, peer)` | `Datagram` |
| share where you are | `send(position, peer)` | `Located` |
| send live voice, video or typing | `send(packet, peer)` or `publish(packet, topic)` | `Stream` or `Published` |
| see who is there | `peers`, and `neighbors(peer)` for who is next to whom | |

- **Peer**: another device. Nobody can fake its `PeerId`, but two people can both call themselves Ada. Compare the IDs
  once, for example with a QR code.
- **Hops**: how many devices are in between. 0 is your own Bluetooth range.
- **Transfer**: one message or file on its way. Its number connects `send` with `Sending`, `Delivered` and `Failed`.
- **Topic**: the subject of a publication, such as `sensors/kitchen/temperature`. `subscribe("sensors/*/temperature")`
  and `subscribe("sensors/**")` both match it.

Private messages are encrypted from end to end. Publications are signed, but without a channel key everybody in the mesh
can read them.

Nobody confirms a publication. `publish` returns how many devices next to you took it at once. When one that has only
just connected takes it too, `PassedOn` brings the new total:

```kotlin
val sent = mesh.publish("Anybody there?".encodeToByteArray(), "chat/public")
var phones = sent.passedTo // "Passed to 2 phones"

// later, where you read mesh.events
is MeshEvent.PassedOn -> if (event.publication == sent.number) phones = event.neighbors
```

With 0 and nobody connected it is lost: publish it again at the next `PeerUp`.

## What arrives

Collect `mesh.events` in one place only, and pass on from there what others need.

| Event | Meaning |
|---|---|
| `Bluetooth` | switched on, off, or a permission is missing |
| `PeerUp`, `PeerUpdated`, `PeerDown` | somebody is reachable, has another name or distance, is gone |
| `Secured` | the encryption with a peer is ready; needed only if your first call is `datagram` |
| `Message` | a complete text, piece of data or file |
| `Offered` | something larger begins to arrive. If `accepted` is false it waits for `accept` or `reject` |
| `Receiving`, `Sending` | progress in bytes |
| `Delivered`, `Failed` | how a message that you sent has ended |
| `Published` | something on a topic that you subscribe to |
| `PassedOn` | one more device next to you took something that you published |
| `Datagram`, `Located`, `Stream` | small values, positions, and live voice, video or typing |
| `Signal` | how well you hear a device next to you, while `measuresSignal` is on |
| `OtherVersion` | a device nearby speaks another version of the protocol, and one of the two needs an update |

## Identity

`Identity.keystore(context)` creates the private keys at the first start and finds them again later. They lie in a file
of your app, encrypted with a key that the phone's Keystore does not give away.

- **After reinstalling, the phone is somebody new.** Uninstalling the app or clearing its data deletes the identity, and
  backups do not contain it.
- **If it throws, do not create a new one silently.** With another one your friends would see a stranger.
- `Identity.random()` is not stored, for tests.

## Before you build

- **People come and go.** A message to somebody who is out of range waits, by default for two minutes
  (`transferTimeoutMs`). Then comes `MeshEvent.Failed` with the reason `TIMEOUT`. To deliver it later, send it again at
  the next `PeerUp`.
- **Received files** are written into `MessengerOptions.downloads` and are yours to move or delete. Above
  `autoAcceptLimit` (64 MB) the sender waits until you call `accept` or `reject`.
- **In the background** Android stops ordinary apps. To keep passing packets on, hold the messenger in a foreground
  service of the type `connectedDevice`. [Service.kt](../apps/android/src/main/kotlin/technology/tiny/mesh/Service.kt) of
  our app shows one.

Speeds and background behaviour: [What has been tested](../docs/STATUS.md).

## When something does not work

- `MeshEvent.Bluetooth` with `UNAUTHORIZED`: a permission is missing. Ask, then call `start()` again. After `OFF` the
  library goes on by itself when Bluetooth is switched on.
- `MeshEvent.OtherVersion` means that a device next to you has a version that yours cannot talk to. Update the older of
  the two.
- `MeshException` with the code `FULL`: too much is waiting already. Send again after the next `Delivered` or `Failed`.
- `MeshException` with the code `NO_SESSION`: the first datagram only sets up the encryption. Send it again after `Secured`.
- `adb shell setprop log.tag.BluetoothMessaging DEBUG` shows connections and searches in the log, without contents.
- Two phones do not find each other? Let one of them run
  [SearchTest](src/androidTest/kotlin/technology/tiny/bluetoothmessaging/SearchTest.kt): it counts what the phone hears.

## Where things are

| | |
|---|---|
| [Messenger.kt](src/main/kotlin/technology/tiny/bluetoothmessaging/Messenger.kt) | the class you use |
| [Types.kt](src/main/kotlin/technology/tiny/bluetoothmessaging/Types.kt) | events, peers, messages, errors |
| [BleTransport.kt](src/main/kotlin/technology/tiny/bluetoothmessaging/BleTransport.kt) | Bluetooth: searching, advertising, connections |
| [Transport.kt](src/main/kotlin/technology/tiny/bluetoothmessaging/Transport.kt) | the interface to write a transport of your own |
| [src/main/jni](src/main/jni) | the bridge to the C core in [core](../core), which all platforms share |
| [apps/android](../apps/android) | the app Mesh, built on this library |

The tests in `src/test` run on a computer. Those in `src/androidTest` need a phone; the ones that use the radio say at
the top how to start them.
