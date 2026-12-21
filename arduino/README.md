# Bluetooth messaging for Arduino

Connect a small Arduino board to the phones and computers around it, over Bluetooth and without internet, server or
account.

With it a board can

- send "Help needed" when somebody presses a button,
- switch a light when the right person writes "on",
- tell everybody nearby how warm the kitchen is,
- pass messages on between people who are too far apart.

```text
Ada's phone <--> your board <--> Ben's laptop
```

Private messages are encrypted all the way.

> [!IMPORTANT]
> This is version 0.2.0. The library compiles for four boards and passes its tests on a computer, with
> simulated phones. **It has not run on a real board yet.** See [What has been
> tested](../docs/STATUS.md).

## What you need

- **A board:** Nano 33 BLE, Nicla Vision, Nicla Sense ME or Nicla Voice. An Uno does not work, see [Boards](#boards).
- **A USB cable** that carries data. Some cables only charge.
- **A computer** with the [Arduino IDE](https://www.arduino.cc/en/software).
- **Something to talk to:** Chrome or Edge, on a computer or an Android phone.
- **The folder `arduino`** from a [local copy of the repository](../docs/GETTING_STARTED.md).

## Install in three steps

**1. Prepare the Arduino IDE.** Open *Tools > Board > Boards Manager* and install the package for your board:

| Board | Package |
|---|---|
| Nano 33 BLE | Arduino Mbed OS Nano Boards |
| Nicla Vision, Nicla Sense ME, Nicla Voice | Arduino Mbed OS Nicla Boards |

Then open *Tools > Manage Libraries* and install **ArduinoBLE**.

**2. Add this library.** Copy the folder `arduino` into `Documents/Arduino/libraries`. Rename the copy to
`BluetoothMessaging`. Start the IDE again.

**3. Upload the first sketch.** Connect the board. Choose the board and its port under *Tools*. Open
*File > Examples > BluetoothMessaging > Hello* and press *Upload*. The first time takes a few minutes.

### The same in a terminal

With [arduino-cli](https://arduino.github.io/arduino-cli/), in the folder of this repository:

```sh
arduino-cli core install arduino:mbed_nano
arduino-cli lib install ArduinoBLE
arduino-cli board list
arduino-cli compile --library arduino -u -p PORT \
  -b arduino:mbed_nano:nano33ble arduino/examples/Hello
arduino-cli monitor -p PORT -c baudrate=115200
```

`board list` shows what to write for `PORT`. For a Nicla install `arduino:mbed_nicla`. The boards are then called
`arduino:mbed_nicla:nicla_vision`, `arduino:mbed_nicla:nicla_sense` and `arduino:mbed_nicla:nicla_voice`.

## The first sketch

[Hello](examples/Hello/Hello.ino) shows who is in reach, prints what they write, and answers. The heart of it:

```cpp
#include <BluetoothMessaging.h>

BluetoothMessaging mesh;

// Somebody wrote to this board.
void message(const MeshMessage &m) {
  Serial.print(m.name);
  Serial.print(" wrote: ");
  Serial.println(m.text);
  mesh.send(m.from, "The board got your message.");
}

void setup() {
  Serial.begin(115200);
  mesh.onMessage(message);
  if (!mesh.begin("My board")) {
    Serial.println(mesh.error());
  }
}

void loop() {
  mesh.poll();
}
```

**1. Open the serial monitor** and set it to **115200 baud**. You should see:

```text
Ready. My ID: 3a33f2138bf24f01e3a4794c4168d28b
```

Your board makes its own ID on the first start and keeps it.

**2. Open the [test page](https://cagataycali.github.io/bluetooth-messaging/examples/plain/)** in Chrome or Edge. Enter
your name and press *Connect to a device*. Your board is in the list under the **first 8 digits of its ID**, here
`3a33f213`.

**3. Write to the board.** Choose *My board*, type "Hi board" and press *Send*. The page shows "(Delivered)", then the answer.
The serial monitor shows your side of it:

```text
Ready. My ID: 3a33f2138bf24f01e3a4794c4168d28b
In reach: b6c9baf65348dc1324ed384bd18372bc  Ada
Ada wrote: Hi board
The answer has arrived.
Ada to everyone: Good morning
Gone: b6c9baf65348dc1324ed384bd18372bc
```

"Gone" comes up to two minutes after somebody has left.

> [!NOTE]
> These lines are from a run with a simulated phone, not from a real board.

Instead of the test page you can use the [iPhone or Android app](../docs/APP.md) or the [Python program](../python/README.md).
Browsers on an iPhone cannot use Bluetooth.

### What the light says

| Built-in LED | Meaning |
|---|---|
| steady | connected to somebody |
| a short flash every two seconds | running, but nobody is connected |
| fast blinking | the board did not start. The serial monitor says why |

### Two rules for your own sketch

1. **Call `mesh.poll()` often**, best in every round of `loop()`. It calls all your functions.
2. **Avoid `delay()`.** Use `mesh.wait(ms)`, which waits while the mesh goes on.

## Help button

One press sends "Help needed" to one person and to everybody nearby. Sketch:
[HelpButton](examples/HelpButton/HelpButton.ino).

```text
pin 2 ---[ push button ]--- GND
pin 3 ---[ + buzzer -  ]--- GND
```

The buzzer is optional. It beeps when the message has arrived.

1. Upload the sketch and connect the person's phone. The serial monitor lists everybody in reach with their ID.
2. Find the person. Compare the ID with the one in that person's app.
3. Copy the 32 digits into the sketch, at `PERSON`, and upload again.
4. Press the button.

```text
Pressed
Devices in range that pass it on: 1
Delivered
```

- **To the person** the message is encrypted and repeated until the phone confirms it, also if the person comes into
  range later. Until then the LED blinks fast, afterwards it stays on for 10 seconds.
- **To everybody** it goes once, marked as urgent. Nobody confirms it: "pass it on" counts only the devices in range
  that took it.

> [!WARNING]
> Anybody can call themselves "Ada". Never choose a person by name, only by ID.

## Remote light

The board obeys one person and refuses all others. Sketch: [RemoteLight](examples/RemoteLight/RemoteLight.ino).

```text
pin 5 ---[ 220 ohm ]---[ LED ]--- GND
```

The long leg of the LED points to the resistor.

Put your own ID into the sketch at `OWNER`, the same way as above. Then write to the board "on", "off" or "blink". It answers "The
light is on." If somebody else tries, their app shows that the message was not delivered.

> [!CAUTION]
> Use a small LED first. Never connect mains voltage (110 or 230 V) to a board. For a real lamp use a finished, closed smart plug
> or relay that is made for it.

## More examples

| Sketch | What it does |
|---|---|
| [Sensor](examples/Sensor/Sensor.ino) | sends the temperature every 30 seconds, under the topic `sensors/kitchen/temperature`. Wiring: sensor TMP36, flat side towards you, left pin to 3.3 V, middle pin to A0, right pin to GND |
| [Relay](examples/Relay/Relay.ino) | passes messages on between people and does nothing else. Wiring: only power. Not for Nicla Sense ME and Voice |

> [!WARNING]
> The pin numbers and voltages in these examples fit the **Nano 33 BLE** (3.3 V). On a Nicla the pins have other numbers. Parts of it
> work with 1.8 V. Look at the pin diagram of your board first. 5 V on a pin can destroy any of these boards.

## Everything a sketch can do

Write `mesh.` in front of each name. `id` is a person or device. `f` is the name of your own function.

| Function | What happens |
|---|---|
| **Start** | |
| `begin("Name")` | joins the mesh. `false` means that it did not work |
| `begin("Name", caps)` | the same. With `BTM_CAP_SENSOR` for `caps` the board passes nothing on for others |
| `begin("Name", caps, time)` | for a board with a clock. `caps` is usually `BTM_CAP_RELAY`, `time` is in seconds since 1970. Others then see how old a message to everybody is |
| `error()` | why `begin` failed, as text |
| **Keep it running** | |
| `poll()` | does all the work. Call it often |
| `wait(500)` | waits 500 milliseconds while the mesh goes on |
| **Send** | |
| `send(id, "text")` | private message, encrypted, repeated until confirmed, for up to two minutes. Returns `BTM_OK` or an [error](#results-of-send-and-publish) |
| `send(id, "text", &nr)` | the same. `nr` (a `uint32_t`) tells you later in `onSent` which message it was |
| `send(id, data, length, kind, mime)` | private message of bytes, for example with `BTM_DATA` and `"application/octet-stream"` |
| `sayToEveryone("text")` | to the public room, "Everyone nearby" in the apps. Returns how many devices in range took it |
| `sayToEveryone("text", true)` | the same as an urgent call for help, at most 240 bytes. Others pass on three at once, then one every 20 seconds |
| `publish(topic, "text")` | to everybody who wants this topic, for example `"home/door"`. Anybody can read it. Returns how many devices in range took it |
| `publish(topic, "text", key)` | only devices with the same key can read it. `key` is 32 secret bytes |
| `publish(topic, data, length)` | bytes instead of text |
| `sendPosition(id, lat, lon, m)` | shows the board on one person's compass. `m` is the accuracy in metres. Repeat it every few seconds |
| `datagram(id, data, length)` | one small encrypted packet that is not repeated. For things that are soon out of date |
| **Receive** | |
| `onMessage(f)` | private message. `void f(const MeshMessage &m)` with `m.from`, `m.name`, `m.text`, `m.length` |
| `refuse()` | inside that function: "I could not use this". The sender sees "not delivered" |
| `subscribe(topic)` | asks for a topic, for example `"sensors/*/temperature"`. `*` is any one word, `**` any number of words. `"chat/public"` is the public room |
| `unsubscribe(topic)` | ends that |
| `addChannel(key)` | reads what others publish with this key |
| `onPublication(f)` | something for everybody. `void f(const MeshPublication &p)` with `p.from`, `p.name`, `p.topic`, `p.text`, `p.urgent`, `p.encrypted`, `p.time` |
| `onPosition(f)` | somebody shares a place. `void f(const btm_id &from, const btm_position &p)` with `p.lat`, `p.lon` |
| `onDatagram(f)` | a small packet. `void f(const btm_id &from, const uint8_t *data, size_t length)` |
| **What happened** | |
| `onSent(f)` | your private message has arrived, or was given up. `void f(const btm_id &to, uint32_t nr, bool delivered)` |
| `onPassedOn(f)` | one more device in range took your newest message to everybody. `void f(int devices)` |
| `onPeer(f)` | somebody can be reached, or no longer. `void f(const btm_id &id, const char *name, bool reachable)` |
| `onOtherVersion(f)` | a device nearby needs an update, or this board does. `void f(int version)` |
| **About the mesh** | |
| `id()`, `idText()` | this board's ID, also as 32 digits of text |
| `status()` | `MESH_STOPPED`, `MESH_FAILED`, `MESH_ALONE` or `MESH_CONNECTED` |
| `led()` | whether the status light should be lit now |
| `connections()` | how many devices are connected directly |
| `peers(list, 4)` | writes up to 4 reachable devices into `list` (a `btm_peer list[4]`, better global). Returns how many |
| `peer(id, &info)` | `true` if this device can be reached. `info` (a `btm_peer`) has its name and distance |
| `stats(&s)` | counters, for example `s.forwarded` (a `btm_stats`): packets passed on for others |

These three work without `mesh.`:

| Function | What happens |
|---|---|
| `setBuiltinLed(on)` | switches the built-in LED, on every board in the same way. Needs `#include <MeshLed.h>` |
| `btm_id_parse("3a33...", &id)` | makes an ID from its 32 digits. `BTM_OK` if they are valid |
| `btm_id_hex(&id, digits)` | makes text from an ID. `digits` needs 33 places |

> [!IMPORTANT]
> The text and data that your function receives are gone when it returns. Copy what you want to keep.

Without an `onMessage` function the board refuses private messages.

### Results of send and publish

| Result | Meaning and what to do |
|---|---|
| `BTM_OK` (0) from `send` | accepted. `onSent` tells you later whether it arrived |
| 1 or more from `publish` | so many devices in range took it and pass it on |
| 0 from `publish` | nobody has taken it yet. If somebody has just connected, it still goes out within a minute, and `onPassedOn` tells you. So wait a minute before you send it again |
| `BTM_ERR_ARG` (-1) | the board has not started, or the topic is empty or too long. Look at `mesh.error()` |
| `BTM_ERR_FULL` (-2) | too many messages are waiting. Try again later |
| `BTM_ERR_TOO_BIG` (-3) | too long, see [Limits](#limits) |
| `BTM_ERR_NO_SESSION` (-5) | only from `datagram` and `sendPosition`: the encryption is being set up. Try again after a second |

## Boards

| Board | What it can do |
|---|---|
| Nano 33 BLE, also the Sense versions | 4 connections, passes messages on |
| Nicla Vision | 4 connections, passes messages on |
| Nicla Sense ME, Nicla Voice | **1 connection**, cannot pass messages on |
| Portenta H7 | should work like the Nicla Vision. Hello compiles for it |
| GIGA R1 WiFi, Opta WiFi | should work like the Nicla Vision, but was never compiled for them |
| ESP32 with Bluetooth LE | 3 connections. The code is there, but was never compiled for an ESP32. Needs the library NimBLE-Arduino 2 |

The Nicla Sense ME and the Nicla Voice reach the whole mesh through their single connection.

**These boards do not work.** The compiler stops and says why:

- **Uno R3, Nano, Mega:** far too little memory. They have 2 to 8 KB, and about 30 KB are needed.
- **Nano RP2040 Connect:** no random number generator that is good enough for secret keys.
- **Nano 33 IoT, MKR boards, Uno R4 WiFi:** the library does not know their random numbers and their flash memory.

> [!NOTE]
> **Two boards do not connect to each other.** They need a phone or a computer in between.

## Power and range

**Power.**

| Board | Without a computer |
|---|---|
| Nano 33 BLE | USB charger or power bank, or a supply at the pins VIN and GND. It has no battery connector and cannot charge a battery |
| Nicla boards | USB charger or power bank, or one 3.7 V lithium battery at the small battery connector |

The radio is always on and the board never sleeps. We have not measured how much power that takes. Some power banks
switch off because a board takes so little.

**Range.** We have not measured it. Bluetooth of this kind usually reaches through a room or two, and further outdoors.
To find out for your place:

1. Upload Hello and connect your phone with the test page.
2. Walk away. The LED is steady as long as you are connected.
3. It notices some seconds late that you are gone, so stop now and then.

Put the board high up and away from metal.

## Memory

What the sketch Hello takes, as the compiler reports it, with ArduinoBLE 1.4.1:

| Board | Program (flash) | Variables (RAM) |
|---|---|---|
| Nano 33 BLE | 397 of 983 KB | 146 of 262 KB |
| Nicla Vision | 343 of 1966 KB | 130 of 524 KB |
| Nicla Sense ME, Nicla Voice | 332 of 528 KB | 43 of 64 KB |

The other example sketches take up to 8 KB more flash and up to 0.5 KB more RAM.

> [!IMPORTANT]
> **The two small Niclas are nearly full.** Bluetooth alone takes 16 KB more when it starts. After that the examples have **2.0 to 2.5 KB** left,
> and your own variables must fit in there. If they are not enough, `mesh.begin()` fails and `mesh.error()` says so.

For the small Niclas:

- Make large arrays global or `static`. `loop()` has only 3 KB for local variables, and `mesh.poll()` needs up to 2.3 KB of them.
- Use `setBuiltinLed()` from this library. Arduino's own `pinMode(LED_BUILTIN, OUTPUT)` takes 2 KB there.
- For more room, set smaller tables in `src/btm_board.h`. `#define BTM_MAX_PEERS 6` remembers 6 devices instead of 8 and
  saves 400 bytes.

The numbers for the small Niclas come from the compiled program and an emulator, not from a board.

## Limits

| | Nicla Sense ME, Voice | Other boards |
|---|---|---|
| Longest private message to send | 200 bytes | 400 bytes |
| Longest private message to receive | about 400 bytes | 2000 bytes |
| Longest message to everybody | 320 bytes, urgent 240 | 320 bytes, urgent 240 |
| Own messages that wait for confirmation | 2 | 4 |
| Devices it remembers | 8 | 32 |

A letter like "a" is one byte, "ä" is two and an emoji is four.

- **No photos, no files.** The board refuses them and the sender is told. Larger boards do pass them on for others.
- **People who are away block a place.** A private message waits up to two minutes. If all places are taken, `send` returns
  `BTM_ERR_FULL`.
- **The board can fall silent for a moment** when somebody walks out of range, until Bluetooth notices it.
- **Bluetooth belongs to this library.** No other Bluetooth code in the same sketch.
- **Version 0.2 and 0.1 do not understand each other.** Update the board together with the apps.

## When something does not work

### It does not compile

| Message | What to do |
|---|---|
| `ArduinoBLE.h: No such file or directory` | install the library ArduinoBLE |
| `BluetoothMessaging.h: No such file or directory` | the folder must be called `BluetoothMessaging` and lie in `Documents/Arduino/libraries`. Then start the IDE again |
| `... AVR boards such as the Uno, Nano and Mega ... cannot run it` | choose the right board under *Tools*. If it is right, this board does not work |
| `heap region overflowed into stack` | your variables are too large for this board |

### It does not upload

- No port in the list? Try another cable. Then press the small reset button twice, quickly. The board now waits for a new sketch, perhaps
  under another port.
- Close other programs that use the port.

### The serial monitor stays empty

- Set it to 115200 baud.
- Press the reset button once. Hello prints its first line only at the start.

### The LED blinks fast: the board did not start

The serial monitor shows one of these lines:

| `mesh.error()` | What to do |
|---|---|
| `Too little memory is left for Bluetooth. Use fewer or smaller variables.` | see [Memory](#memory) |
| `Bluetooth does not start.` | unplug the board and plug it in again. Remove other Bluetooth code from the sketch |
| `The Bluetooth controller does not answer.` | unplug the board and plug it in again |
| `The board cannot make itself visible over Bluetooth.` | the same |
| `The sketch is so large that no flash is left for the identity.` | leave out other libraries |
| `The flash sector for the identity holds data of another program.` | an earlier sketch has stored something there, and the library does not overwrite it. Erase the flash memory if you do not need that any more |
| `The identity cannot be written to flash.`, `The flash memory cannot be read.` | try again. If it stays, the flash memory may be worn out |
| `There can be only one BluetoothMessaging object.` | use one object in the whole sketch |

### It runs, but nobody connects

- Is Bluetooth on? Is the page or the app open?
- The test page connects only after you press *Connect to a device*. Your board is listed under the first 8 digits of its ID.
- A Nicla Sense ME or Voice has only one connection. Is somebody else using it? Then it is invisible for others.
- `onOtherVersion` is called? Then update the app, the page or the board.
- Two boards alone never find each other. See [Boards](#boards).

### A message does not arrive

- `onSent` says `false`: the person could not be reached for two minutes, or has refused the message.
- Did you use the ID of the right person? `onPeer` shows everybody in reach.
- Is there a long `delay()` in your sketch? Use `mesh.wait()`.

## Identity and security

On the first start the board makes a secret key with its hardware random number generator and stores it near the end of
the flash memory. It keeps its ID, also after you upload another sketch. Without good random numbers the board does not
start.

- Whoever has the board in hand can read its key.
- Messages to everybody are signed but not secret, unless you use a key.
- Nobody outside the project has audited the security. [Security](../docs/SECURITY.md) explains what others can see and do.

## Working on the library

| File | Content |
|---|---|
| `src/BluetoothMessaging.*` | what sketches use |
| `src/btm_board.h` | supported boards and the size of all tables |
| `src/btm_platform_*.cpp` | random numbers, identity, memory, the radio thread |
| `src/btm_radio_*.cpp` | Bluetooth through ArduinoBLE or NimBLE |
| `src/core/` | a copy of the C core. Never edit it: change `core/` and run `./sync.sh`. `./sync.sh --check` tells whether the copy is current |

`make -C test` runs the library on a computer, for boards with one, two and four connections. ArduinoBLE itself, the
radio and the clock are imitated.

## Licence

[MIT](LICENSE).
