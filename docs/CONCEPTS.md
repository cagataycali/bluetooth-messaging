# How it works

When a friend is beyond your Bluetooth range, a phone in between can pass your message along.
All three phones run Mesh. None needs an internet connection.

## Neighbours

Two devices with Bluetooth can connect directly if they are close enough: usually in the same room or the next one, and
farther in the open air. Walls shorten the distance. We have not measured it yet.

All devices that run the app, or a program built with this library, form a **mesh**.

<!-- film: discover -->

## Neighbours pass it on

Ada wants to write to Cem, but he is too far away for her Bluetooth. Two other people are in between:

```text
Ada ------ Ben ------ Dana ------ Cem
   in range   in range    in range
```

Ben's and Dana's phones pass the message on by themselves, as long as the app is running. It can travel over up to 30
connections.

Every device introduces itself about twice a minute, and the others pass that on. Each device remembers which neighbour
it heard about Cem from, and gives messages for Cem to that neighbour.

<!-- film: grow -->

> [!IMPORTANT]
> There has to be a chain of devices **at that moment**. If Ben leaves and there is no other way, nothing arrives until
> somebody closes the gap.

## Strangers carry it, but cannot read it

Only Cem's device has the key for the message, and that key never leaves it.

<!-- film: seal -->

```text
  Ada               Ben                Cem
"I am fine"  -->  k7#Qz!x2p  -->  "I am fine"
 locks it         carries it        opens it
```

Ben's phone sees that something goes from Ada to Cem, and how large it is. If it changes anything, Cem's phone notices
and throws the message away.

**How does Ada know that it is really Cem?** Anybody can call themselves Cem. But every device has an **ID** of 32 digits
and letters, calculated from its keys, that nobody else can use. When they meet, one scans the QR code on the other's
screen.

## What "delivered" means

```text
Ada  ---- message --->  Cem's device keeps it ...
Ada  <--- received ---  ... and only then says so
```

If no answer comes, Ada's device sends the message again. "Delivered" means that Cem's device has accepted the whole
message, not that Cem has read it.

If the time runs out, either the message or only the answer got lost. Ada cannot tell which.

## Messages for everybody

A device can also **publish** something, like on a notice board, and all others pass it on. Each notice has a **topic**,
for example `chat/public` for the room in which everybody nearby can write, or `sensors/kitchen/temperature` for a
thermometer. A program chooses which topics it wants to see.

A signature ties a notice to a device ID. Two people can still use the same display name. Anyone on the mesh can
read messages in **Everyone nearby**. The count shows how many direct connections took the message. There’s no
confirmation from each reader. A call for help is marked as **urgent** and goes first.

## When somebody is away

A message waits on **your** device. The app sends it as soon as the other person can be reached again. In your own
programs it waits two minutes, or as long as you say. A notice only reaches those who are there when it is sent.

## Why it is slow

Bluetooth was made to save energy. Between a computer and a phone next to each other we measured about 15 kilobytes per
second:

| What | Takes about |
|---|---|
| A text | a fraction of a second |
| A photo of 218 kilobytes | 14 seconds |
| The same photo, one phone in between | 17 to 23 seconds |
| A video of 10 megabytes | 11 minutes |

The first two lines were measured, the other two are calculated. A device in between has to receive everything and send
it again with the same radio, so it takes longer.

<!-- film: pieces -->

## What others can see

| Everybody nearby can see | Only you and the other person |
|---|---|
| your name and your ID | what you write to each other |
| that your device is here, and next to whom | photos, files and calls |
| who writes to whom, and how much | your position, if you share it |
| everything in the public room | |

> [!NOTE]
> Your ID stays the same. Somebody who knows it can tell when you are nearby. [Security](SECURITY.md) has the details.

## What to read next

- [Send a message on two phones](FIRST_CHAT.md) and try a third phone as a relay.
- [Write your first program](GETTING_STARTED.md) or explore [the wire protocol](PROTOCOL.md).
