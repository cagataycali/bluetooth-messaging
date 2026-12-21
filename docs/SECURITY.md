# Security

What other people can learn about you, what they can disturb, and what you can do about it. The exact mechanisms are in
[The wire protocol](PROTOCOL.md).

> [!IMPORTANT]
> This page describes version 0.2.0. **Nobody outside the project has audited the design
> or the code.** See [what we tested](#what-was-tested) or [report a problem privately](#reporting-a-problem).

## In short

- Private messages, files, voice and positions between two people are encrypted from device to device. The devices in
  between cannot read them, or change them unnoticed.
- **Who you are, who you write to and who is next to you is not hidden.**
- The public room can be read, recorded and passed on by anybody nearby.
- A name proves nothing. Compare the ID, for example by scanning the QR code.
- Anybody in range can disturb the network. A hostile device can slow messages down, and stop them if it is the only
  way. [The list](#disturbing-the-network) says how.

## Who can do what

### Somebody listening nearby with a radio receiver

You cannot notice them. Bluetooth's own encryption is not used, so they see every packet.

| They can learn | They cannot learn |
|---|---|
| the ID and the name of every device in the mesh, not only of those in range | the content of private messages, files, live voice and positions |
| which devices are next to each other | whether a private message is text, a photo or a position, other than by guessing from size and rhythm |
| who sends to whom, when, and how much | MIME types and file names |
| everything that is published without a channel key, such as the public room | the content and the topic of publications with a channel key |

### A device that passes your packets on

It sees the same as a listener. In addition it can

- drop or delay packets. If a private message is not confirmed, your device looks for another way, see
  [below](#disturbing-the-network). It cannot find out who is at fault;
- change how far packets travel and how far away their author seems to be, because these numbers are not protected. So
  it can attract the packets for somebody. It still cannot read them.

It cannot change a packet, invent one in your name, or play back an old private message: such packets are rejected.

**Who else sees that you write to somebody.** Normally a private message takes one way. If your device does not know
one, it gives the message to all its neighbours. If no answer comes, it repeats the message and also gives it to one
other neighbour, the next one each time. After some repetitions every neighbour may have had it. They see both IDs, not
the content. If the other person is your direct neighbour, nobody else gets it.

An app can switch on that repetitions go to all neighbours at once. That finds another way sooner, but hardly more
often: in a simulation 92 instead of 85 of 100 private messages arrived within 5 seconds, and about 96 instead of 95
within a minute. It also shows more devices at once who writes to whom. It is off by default.

### A member of the mesh who wants to do harm

There is no registration. Anybody can take part, with as many identities as they like and under any name. They can

- call themselves by your friend's name. Their ID will be different;
- write to you, and send you files up to the size that your app accepts without asking. The libraries accept 64 MB by
  default;
- claim false neighbours or a false position of *their own* device;
- play back a publication that they have recorded, to a device that does not remember it. That works for up to four
  days, and longer if one of the two devices has no clock. Your device remembers the last 512 authors, so this works
  mostly with people who have just arrived. The publication contains the time when it was written;
- disturb the network, see below.

They cannot use your ID, read messages for others, or sign publications in your name.

### Somebody who has your phone

**If it is unlocked,** they can read everything that the app shows, and write as you. The app has no lock of its own.

**If it is locked,** the phone's own protection applies. On an iPhone the private identity is in the Keychain and cannot
move to another device. The app can use it from the first unlock after a restart, because it has to pass packets on in
the background. Chats are stored with the same level of protection.

**Messages that somebody recorded earlier** cannot be decrypted with the private identity, see [forward
secrecy](#keys-and-forward-secrecy). Messages that are still stored in the app can be read there.

> [!WARNING]
> An identity cannot be revoked. If your device is gone, tell the people you write to that your old ID is no longer you.

On a computer the identity is a file that only your user account can read. In a web browser it is stored without
encryption. Whoever can read it can act as you from then on.

## Being tracked

Your ID never changes, and your device announces it every 30 seconds together with your name, the beginnings of your
neighbours' IDs and the time. The advertised Bluetooth name contains the first eight digits of the ID as well. Since
version 0.2.0 most publications also contain your public keys, so your ID can be read from a single one. So

- somebody with receivers in several places can follow a device from place to place, although phones change their
  Bluetooth address regularly to prevent exactly that;
- somebody who knows which ID is yours can tell that you are near, from anywhere in the same mesh;
- neighbour lists show who spends time with whom.

You can choose a name that does not point to you. The only way to a new ID is a new identity, which your contacts then
have to verify again. If being found is dangerous for you, switch the app or Bluetooth off.

## What verifying by QR code means

The QR code contains the ID, a fingerprint of the public keys of a device. If you scan the code on the screen of
somebody who stands in front of you and it matches the chat, then this chat is encrypted for *that device*, and nobody
in between has slipped in.

It does not show that the person is who they say they are, or that nobody else uses the device later. A code that was
sent to you through some other channel is only as trustworthy as that channel.

Compare all 32 digits. An ID with the same first eight can be found by trying.

## Keys and forward secrecy

Two devices agree on fresh keys with the Noise protocol (`Noise_XX_25519_ChaChaPoly_BLAKE2b`), so messages that somebody
recorded stay secret even if the private identity of one side, or both, becomes known later.

The keys of a session are only kept in memory. They are replaced after 6 hours if the other device is reachable at that
time, otherwise at the next contact after that. Somebody who can read the memory of a running device can read the
messages of the current session.

This does **not** hold for channels. Whoever gets a channel key can read everything that was ever published with it, as
far as they recorded it. Members of a channel cannot be removed; use a new key instead.

## Finding people

A position is only sent to people you choose, and it is encrypted for them. Its sender can still lie about where they
are.

The signal strength belongs to a Bluetooth connection. The device at the other end has to sign a random number to show
who it is, so a recording is not enough. But somebody who is connected to you and to the person you are looking for can
pass the question and the answer through, and then you measure the distance to *them*. Verify the person when you meet.

> [!NOTE]
> **Maps use the internet if there is any.** The Android app loads its pictures from OpenStreetMap, the iPhone app from
> Apple. Those services can then see which area somebody looks at, and from which internet address. They learn nothing
> about messages or about who is nearby. The apps use the internet for nothing else.

## Disturbing the network

Everybody in range can block Bluetooth with a radio transmitter. Against everything else there are limits: devices pass
on only so much for each author and each neighbour, refuse recordings that they recognise, and check who is at the other
end of a connection.

We attacked this ourselves, in simulation, and repaired the mechanisms until most attacks had no effect any more. This
is what remains:

**A device on the way can stay silent.** It passes on who is there, so it looks fine, and swallows messages. Your device
notices only that no answer comes. It then looks for another way, and after two such messages it avoids the silent
device for some minutes.

- In our test the first message took about 4 seconds instead of 0.1, the following ones 0.1 seconds again, and every few
  minutes one took 1.6 seconds.
- In a simulation of 60 devices, 12 of them silent in this way, 85 of 100 private messages arrived within 5 seconds and
  95 in the end.
- If there is no other way, nothing gets through.
- Nobody can prove who was silent.

**A device next to both of you can look like a direct connection.** It passes the question "who are you?" through to the
other one, and the answer back. If it then swallows messages, the first one took 4 to 6 seconds in our test. The
following ones were as fast as usual. It cannot read them.

**Invented people take up room.** Identities cost nothing. A device remembers up to 512 others and shares these places between its neighbours. So
somebody can fill your list with strangers, but can hardly drive out the people that others introduce.

**The limits are shared.** Calls for help have an allowance of their own for people who have introduced themselves, and
a smaller one for all others, because those can be invented. Many invented calls can use up the smaller one, and a real
call from somebody who has only just arrived can then get lost. In our test with two attackers all such calls arrived
over two connections, and 12 or 13 of 19 over three.

**One person at a time can speak to everybody.** Somebody who talks without a pause keeps the others from it. This does
not affect calls between two people.

**Devices without a clock are easier to deceive.** Small boards often do not know the time. Somebody who recorded them
before they were restarted can make them hard to reach for a while. In our tests others had the right way to such a
device for 76 to 90% of the time during the attack.

> [!NOTE]
> None of this shows the content of private messages. A private message that is not confirmed has possibly not arrived,
> and the app says so. A public message is never confirmed.

## What strangers can send you

The libraries remove control characters from names, never use a received file name as a path, and store files under
random names. They do not check what a file contains. Programs must treat all of it as untrusted: show text as text and
never as HTML, and do not run or unpack files automatically.

## Advice for developers

- Give permissions to IDs, never to names, and compare all 32 digits.
- Send commands as private messages. For publications that matter, look at the time in the event.
- Store a message before you return from the code that receives it, and refuse it if that fails. The sender is told
  "delivered" directly afterwards.
- If a message must not count twice, put a number into it. A message can arrive a second time if the receiving device
  restarts before its confirmation has arrived.
- Give the library the current time if the device knows it. Without a clock, recordings from before a restart are harder
  to recognise.
- Use the secure random numbers of the platform. All keys depend on them.
- Keep the seed secret, and never use the same seed on two devices.

## What was tested

- The handshake gives the results of the published test vectors for its Noise pattern.
- The cryptographic functions come from Monocypher 4.0.2, unchanged.
- Automatic tests try to impersonate devices, play back recordings, forge handshakes, occupy all places for files,
  damage 10% of all frames, and read messages as a relay, with the memory checks of the compiler switched on.
- We sent 400,000 random and damaged frames to a device, once in the version for phones and once in the one for boards,
  also with these checks. No error was found.
- The automatic tests include attacks on the mechanisms that are new in version 0.2.0, for example false routes,
  invented people and recordings.
- A second implementation, which follows the protocol document and uses none of the library's code, exchanges messages
  with the library.

These tests do not replace an audit.

## Reporting a problem

Please email **cagatay.developer@gmail.com** privately with the subject **Bluetooth messaging security**.
Keep the details out of public issues and pull requests.

Include the version or commit, the affected app or library, the platform, what happened and who could be affected.
If you can reproduce it, describe the steps with test devices and invented data. Leave out private keys, real names,
device IDs, locations, chat contents and raw logs.
