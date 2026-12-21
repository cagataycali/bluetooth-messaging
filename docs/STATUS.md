# What has been tested

Jump to: [Overview](#overview) [The two apps](#the-two-apps-with-each-other) [Speed](#speed-on-real-radios) [The
stall](#the-stall) [Pockets](#phones-in-a-pocket) [iPhone model host](#iphone-model-host) [Simulation](#in-simulation)
[Apple Watch](#apple-watch-simulators) [Open](#what-is-still-open)

> [!NOTE]
> The authors measured everything here, mostly in one night and in one place, without measuring distances. Nobody outside
> the project has checked the security.

## Overview

The original radio tests cover version 0.2.0 through 15 December 2026. We tested the
[Watch simulators](#apple-watch-simulators) on 18 December and an [iPhone model host](#iphone-model-host)
on 19 December. Versions 0.1 and 0.2 cannot talk to each other.

| Part | On a real radio | Not tried there yet |
|---|---|---|
| iPhone and Android app | 0.2.0: used with each other by hand, see below | two iPhones; hours in a pocket |
| Kotlin library | 0.2.0: texts and files with a Mac. 0.1.0: also through an iPhone | days of operation |
| Swift library, iPhone | 0.1.0: texts, a photo received, packets passed on. 0.2.0: in the app and hosting a model for a Mac | A model reply through a verified chain of physical relays |
| Swift library, Mac | Received a streaming reply from a model on an iPhone | The same test with a verified relay in between |
| Python, Mac | 0.2.0: texts and files with Android. 0.1.0: also iPhone and Linux | 0.2.0 with a device in between |
| Python, Linux | 0.1.0: texts and files on one Jetson board | 0.2.0; other boards |
| Rust | 0.1.0: found a device, connected, saw a second one behind it | messages and files; Windows |
| Web pages | nothing | everything |
| Arduino | nothing | everything, on any board |
| AI agents | A Node host and a Python client on the same Mac exchanged live text, a complete answer and Opus through a Bluetooth route reporting two relays. The model responses were scripted. The client decoded 300 ms of generated sound. | A live OpenAI session with a physical phone |
| Example programs | nothing | everything |

Without a radio, all of them have automated tests:

| Part | What the tests do |
|---|---|
| Protocol core | chains and crowds of devices, lost packets, restarts, attackers, random data |
| Python, Swift, Kotlin, Rust | several devices in one program, also through a relay |
| Web pages | in Node and Chrome, with an imitation of the browser's Bluetooth |
| Arduino | on a computer with simulated phones, with the five example sketches. They compile for the Nano 33 BLE, Nicla Vision and Nicla Sense ME, and Hello also for the Nicla Voice and Portenta H7. Nothing has been compiled for the ESP32 |
| AI agents | with scripted models in three languages, and with a small local model. See [phone program tests](#phone-program-tests). |
| Example programs | each one with several devices inside one program, through a relay |

## The two apps with each other

On 15 December 2026 a person used both apps with version 0.2.0 for the first time, an iPhone and an Android phone in
direct range: texts, a photo, a place and the walkie-talkie. From the logs, which hold no messages:

| What | Result |
|---|---|
| Android finds the iPhone | 7.3 s after its Bluetooth was switched on, connected after 11.2 s |
| Private message from the iPhone | arrived |
| Live voice and video, iPhone to Android | 4.74 s of sound played, no error in the decoders |
| First minutes on both phones | no crash, no lost connection, no stall |

The iPhone had begun to talk about 5 seconds before the Android phone played anything. We do not know yet whether that
was a fault, or whether the chat was not open there.

## Speed on real radios

One KB is 1,000 bytes. **With version 0.2.0**, on 15 December, between an Android phone and a Mac in direct range:

| What | Result |
|---|---|
| Files of 200 KB | 9 of 9 arrived in 3 runs, at 7.0 to 16.3 KB/s |
| Short texts | 24 of 24 arrived, in 0.05 to 0.15 s |
| Finding each other | 2.3 s, 9.8 s and 31.3 s |

The last of the three runs had the final code of version 0.2.0 on the Android phone.

**With version 0.1.0**, on 14 and 15 December:

| What | Result |
|---|---|
| Photo of 218 KB, Mac to iPhone | 14.1 s, 15.4 KB/s, nothing had to be repeated |
| Short text, Mac and iPhone | 0.12 to 0.15 s |
| First connection, Linux board to iPhone | 3.3 s |
| 200 KB, Mac to Linux board, through an iPhone | 9.3 and 10.1 KB/s |
| the same, while the Mac did not search for devices | 11.9 and 12.7 KB/s |
| 200 KB, Android and Mac, direct | 17 of 18 arrived, mostly at 7 to 12 KB/s, once at 18 to 21 |
| 200 KB, Android and Mac, through an iPhone | **5 of 6 runs stalled**, see below |
| Short texts, Android to Mac, direct | 36 of 36, mostly 0.06 to 0.2 s |
| Short texts, Android to Mac, through an iPhone | mostly 0.09 to 0.2 s, none during a stall |

The one file that did not arrive was cut off by the time limit of the test, at about 5 KB/s. The first five rows are
single measurements. The Android phone was locked and ran a test of the library, not the app. We do not know why the
speed varies so much.

## The stall

With version 0.1.0, transfers between an Android phone and a Mac stopped in 5 of 6 runs when they went through an
iPhone, once for almost six minutes. In that time nothing got out of the Mac.

- **What happened.** On a Mac, Apple's Bluetooth interface says "ready for more" after each write. Now and then one of
  these calls was missing, and our Python package waited for ever. Sending one more frame freed the connection each time.
- **What was changed.** Version 0.2.0 talks to the interface in another way, with which 2 test runs had no stall. And if
  it hears nothing for a second, it sends one frame anyway.
- **What we do not know.** Whether the old way was the cause. The repair has not been tried with a phone in between yet.
  Direct runs had no stalls with 0.1.0 either, so they prove nothing.

## Phones in a pocket

iPhone and Android limit what an app may do while it is not open.

| Situation | Result |
|---|---|
| iPhone app in the background, next to a Mac | reachable for all of 588 s, never silent for more than 33.5 s (0.1.0, one run) |
| iPhone app in the background, Android phone returns | connected again after 2.4, 2.9 and 4.6 s (0.2.0, one run) |
| Android phone searches for an iPhone app in the background | hears nothing in 5 minutes; with the app open 2 to 3 times a second |
| iPhone app in the background, Mac returns | not connected again within 3 and 4 minutes (two tries) |

- **An Android phone cannot find an iPhone in a pocket**, but the iPhone finds the Android phone. We saw this while the
  two were connected. Without a connection it has not been tried.
- Before the 2.4 to 4.6 seconds the Android phone had been away for up to 5 minutes. The iPhone opened the connection
  each time.
- The last row is most likely the fault of that Mac. The Android phone never saw it in the whole night either, and we do
  not know why.

[How the app behaves](APP.md#staying-reachable) says what follows from this for the apps.

## iPhone model host

On 19 December 2026 an iPhone running [loopl](https://loopl.dev/app/mesh/)
served a downloaded model over Bluetooth. The tester started **Share on Mesh**
on the phone and asked a question from the Mesh Guest test app on a Mac.
The tester saw the reply stream onto the Mac and **Answer delivered** on
the iPhone. We did not measure the route, speed or battery use in this session.

To repeat the check with a second phone, follow
[Ask a friend’s phone](PROGRAMS.md#ask-a-friends-phone). Watch for the
first words on the guest and the delivery confirmation on the host.

## In simulation

The same C code as on the devices, on a computer, with an imitated radio:

| Network | Result |
|---|---|
| 6 devices in a line, 3 of 100 packets lost on every connection | 100 KB arrive complete at the other end |
| 12 devices, connected at random | everybody finds everybody, publications arrive once |
| 50 devices: two crowds of 25, joined by one connection | all texts arrive, half of them within 0.19 s |
| 150 devices: two crowds of 75 | all texts arrive, half of them within 0.36 s |
| 300 devices: two crowds of 150 | all texts arrive, half of them within 0.36 s |
| 300 devices on a grid | all texts arrive, half of them within 0.93 s |

In the crowds the way was up to 7, 10 and 13 connections long, on the grid, where each device is only connected to the
ones next to it, up to 28.

In the last four rows the connections are as fast as we measured them on phones, and one text per second is sent in the
whole network, between two devices chosen at random. Each was repeated with ten different starting numbers: every text
arrived in all 40 runs, and half of them within 0.19 to 0.27, 0.26 to 0.36, 0.31 to 0.59 and 0.93 to 1.17 seconds.

**300 people in one hall were too many.** A second simulation also imitates how radio packets collide. With 150 people
in a hall of 30 by 30 metres everything arrived. With 300, only 27 of 100 public messages arrived within 10 seconds, and
8 of 100 private ones arrived at all. Nobody has checked yet how well the imitation fits a real hall that full.

To repeat them:

```sh
make -C core test
make -C core measure
```

The first command runs the first two and shorter versions of the others, the second one the last four.

> [!IMPORTANT]
> A simulation knows nothing of walls, other radio traffic, phones that sleep and the time it takes to find each other.
> It can show that something does not work, but not that it will work in a street.

## Phone program tests

### Simulated links to a local model

On 19 December 2026 two iPhone simulators exchanged a note and a question
through two simulated relays. The host ran Qwen3 0.6B. All five replies
included the blue tent, 6 pm and sandwiches from the note. In a separate
direct simulation, a 2.1-second interruption dropped 143 frames. The guest
resumed displaying text and received the complete 810-byte answer.

In a separate one-hour run on a Mac, the host ran loopl 0.8B. The Swift
guest used two simulated relays and discarded every third live text packet
after receipt. It still displayed 181 updates and received all 13 final
answers, including three replies to sample photos. A note sent 20 seconds
before the hour ended did not extend the session.

### Tin voice and camera

On 18 December 2026 the iPhone simulator and Android emulator displayed streaming
Markdown, sent a camera still and received audio and captions over simulated links.
The paired Watch simulator asked a text question through the iPhone and displayed
the answer. These interface tests used scripted replies.

In a separate offline check, a Swift client sent a generated JPEG and synthesized
speech over two simulated relays to the Tin bridge. A test adapter used a local
Gemma 4 E4B model and synthesized the reply audio. The model had to identify the
color in the picture and add a word spoken only in the recording. The client
received “Yellow river” and “Red tiger” in separate runs and decoded both audio
replies. The second run dropped 11 frames.

We also switched from a red circle in a text question to a yellow one in a
voice question. Both photos arrived byte for byte. With eight microphone
packets missing, the model answered “Yellow” and missed the spoken word
“piano”. We changed the Tin bridge to use the Opus decoder’s loss concealment
for gaps in the stream. With the same eight packets omitted, the client
received “Yellow piano” in the final caption and decoded the spoken reply.
This is one test case. The decoder cannot recover every missing word.

We also ran that local adapter with the iPhone and Android interfaces, using
temporary test builds with simulated radios and synthesized microphone input.
The iPhone displayed “Yellow river” and Android displayed “Green forest”.
The model mistook the Android emulator’s pixelated robot for a house in a
separate text answer. Check the model’s interpretation as well as delivery.
Live OpenAI and physical Bluetooth still need testing together for this flow.

### App appearance and input

On 18 December 2026 we switched between System, Light and Dark in the iPhone
simulator and Android emulator. We checked larger text and reopened the app to
check the saved choice. On the iPhone Duo simulator we opened a private chat
beside the inbox and folded the device. The latest reply stayed above the
message field. We also checked the side-by-side layout on a 13-inch iPad simulator.

The photo and voice examples in the [Mesh preview](https://cagataycali.github.io/bluetooth-messaging/#app)
use a concert poster, simulated peers and a scripted Tin Station. We tested a
quick tap with a photo attached and a deliberate hold on both platforms. A tap
left the photo on the device. The hold sent the request to the simulated program.

## Apple Watch simulators

On 18 December 2026 we tested the [Watch companion](APPLE_WATCH.md) with paired iPhone and Watch
simulators. The 40 mm SE ran watchOS 11.2. The 42 mm Series 11 and 49 mm Ultra 2 ran watchOS 26.4.
Each pair used Watch Connectivity. The Bluetooth links between Mesh devices were simulated.

On all three sizes we opened a private chat, edited a draft with larger text and sent a reply through
one relay. With the recipient out of range, the iPhone saved one reply. We restarted the iPhone app
with the route restored. The reply appeared once, kept its original ID and changed to **Delivered**.

We also replied from a system notification on the iPhone simulator. We still need to check notification
mirroring, wrist-down privacy and Bluetooth delivery with a physical Watch and phones.

On a 49 mm Ultra 3 simulator paired with an iPhone 17 Pro Max simulator, we
reinstalled the Watch app and opened Tin Station. We confirmed sharing on the
Watch and received the answer through the phone. We also checked a private
reply and resumed a draft with larger text.

After one Watch preview stopped at the first word, we repeated the program
test with live updates deliberately withheld. The Watch initially timed out.
With automatic inbox checks enabled, it retrieved the complete answer from
the phone. We then withheld both the phone’s initial confirmation and all
live updates. The Watch matched the answer by request ID on its next inbox
check. It sent the question once in each test.

## What is still open

- Battery use, long distances, real crowds and days of operation have not been measured.
- On a radio, no more than three of our devices have worked together.
- On our Linux test machine the system's Bluetooth service crashed six times, see
  [Troubleshooting](TROUBLESHOOTING.md#bluetooth-on-linux-stops-for-a-moment).
- The encryption has been checked against public test vectors. Nobody has audited the code.

**You can help** with a test on devices that are missing above. See [how to report a device test](../CONTRIBUTING.md#report-a-device-test).
