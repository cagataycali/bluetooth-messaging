# The wire protocol, version 2

Every byte that two devices exchange. The idea behind it is in [How it works](CONCEPTS.md), what it protects against in
[Security](SECURITY.md).

- **"Must"** marks what other devices depend on.
- **"The reference implementation"** is our library, version 0.2.0. It marks choices that others may make differently.

A second implementation in Python follows this text, computes the [test vectors](#18-test-vectors) and exchanges messages
with the library.

> [!IMPORTANT]
> Version 2 cannot talk to version 1, which was used by release 0.1.0. [Section 17](#17-changes-since-version-1) lists
> the differences.

## 1. Overview

From bottom to top:

| Layer | Job | Section |
|---|---|---|
| GATT | a connection between two devices that are in Bluetooth range | 3 |
| Link | cuts packets into frames that fit one write or notification, and shows who is at the other end | 4, 7 |
| Packet | addresses, hop limit, forwarding through the mesh | 5, 8 |
| Announcement | who exists, under which keys, next to whom, how far away | 6 |
| Trees | leaves out copies that a neighbour already has | 9 |
| Publication | signed data for everyone, optionally encrypted for a group | 10 |
| Session | end-to-end encryption between two devices | 11, 12 |
| Transfer | messages of any size, confirmed and repeated | 13, 14 |
| Datagram | single encrypted packets, not repeated | 13, 15 |

### Conventions

- All integers are unsigned and little-endian. `u16`, `u32` and `u64` have 2, 4 and 8 bytes.
- `a || b` joins bytes. `x[0..4]` is the first four bytes of `x`.
- Numbers that count upwards and wrap are compared by their signed difference: `a` is newer than `b` if `(a - b) mod
  2^32` is between 1 and 2^31 - 1.
- "Time" is the number of seconds since 1970 in UTC as `u32`.
- Text is UTF-8 without a terminating zero.
- `BLAKE2b-n(m)` is unkeyed BLAKE2b (RFC 7693) with a digest of `n` bytes. `BLAKE2b-n(key, m)` is its keyed mode. The
  digest length is part of BLAKE2b's parameters, so a 16-byte digest is not a shortened 64-byte one.
- X25519 is RFC 7748, Ed25519 is RFC 8032 (with SHA-512), ChaCha20-Poly1305 is RFC 8439, and XChaCha20-Poly1305 is the
  same construction with a 24-byte nonce (draft-irtf-cfrg-xchacha).
- Receivers must ignore what they do not know: unknown flags, unknown payload types and extra bytes where this document
  allows them.

## 2. Identity

A device has one secret, the **seed**: 32 random bytes that it keeps for good.

```text
ed25519_seed   = BLAKE2b-32(key = seed, "btm-ed25519-v1")
x25519_private = BLAKE2b-32(key = seed, "btm-x25519-v1")
ID             = BLAKE2b-16("btm-id-v1" || ed25519_public
                                        || x25519_public)
```

`ed25519_seed` is called "secret key" in RFC 8032.
The strings are ASCII without a terminating zero. The **ID** has 16 bytes and is the device's address. It is written as
32 hexadecimal digits. Because it is a hash of both public keys, nobody can use an ID without its private keys, and
comparing IDs is enough to verify a device.

Only the last line of the code above matters to others.

A verification QR code contains the text `btm:` followed by the 32 digits.

Two devices must not use the same seed at the same time: each ignores all packets that carry its own ID as source.

## 3. GATT and advertising

Every device should be central and peripheral at the same time.

| | UUID | Properties |
|---|---|---|
| Service (primary) | `DEEA7EB2-D4B1-4386-BFD9-FF5F948EBB5B` | |
| RX: central to peripheral | `D69CB6C8-0F90-4021-8CCB-FFE38E88DB42` | write, write without response |
| TX: peripheral to central | `7081A1BA-C1A4-4695-9877-924F7222F23B` | notify |

Neither characteristic requires pairing or an encrypted Bluetooth connection.

**Advertising.** Connectable, with the service UUID and, as local name, the first 8 digits of the ID in lower case. The
name is only a hint that helps to avoid connecting to the same device twice. It proves nothing, and some platforms leave
it out, for example iOS in the background.

**Connecting.** A central connects to devices that advertise the service, discovers the two characteristics and
subscribes to TX. The link is **up** for the central when the subscription is confirmed, and for the peripheral when it
sees the subscription. The link is down when the connection ends or the central unsubscribes.

**Data.** Each write to RX and each notification on TX carries exactly one frame. Centrals should write without
response. One peripheral can serve several centrals; each of them is a link of its own, and notifications must go to one
central only, not to all subscribers. An implementation that cannot do that must accept one central at a time.

Two devices that find each other at the same moment may end up with two links, one in each direction. Section 7 says
which one stays.

## 4. Links and frames

A packet has at most 511 bytes. A link sends it as one or more frames of at most `frame size` bytes, including the one
header byte. The frame size is between 20, which every Bluetooth LE device supports, and 512.

```text
byte 0    0x80 FIRST   first frame of a packet
          0x40 LAST    last frame of a packet
          0x20 CONTROL this is a control frame, see below
          0x1f SEQ     sequence number
byte 1..  a piece of the packet
```

**Sending.** `SEQ` starts at 0 when the link comes up and counts every data frame in that direction modulo 32. It goes
on from packet to packet. A packet that fits into one frame has FIRST and LAST. The frames of two packets are never
mixed.

**Receiving.**

1. A frame with FIRST starts a new packet, whatever its sequence number. An unfinished packet is discarded.
2. Any other frame must follow a started packet and carry the previous number plus 1, modulo 32. Otherwise the started
   packet is discarded, and frames are ignored until the next FIRST.
3. If the packet grows beyond 511 bytes it is discarded.
4. LAST completes the packet.

Lost frames are not repeated on this layer. A lost frame costs its packet, and transfers (section 14) repeat what
matters.

### Finding the frame size

Where the platform tells how long a write or notification can be, use that value, limited to the range 20 to 512. Both
directions are independent. Where the platform does not tell, start with 20 and measure:

| Control frame | Byte 0 | Bytes 1 to 2 | Rest |
|---|---|---|---|
| PROBE | `0x21` | total length of this frame, `u16` | zeros up to that length |
| PROBE_OK | `0x22` | a length, `u16` | none, the frame has 3 bytes |

- The measuring side sends probes of 512, 244, 182 and 100 bytes, one after the other. Those that are too long get lost
  or cut off.
- A receiver that gets a PROBE whose length field equals the length it really received must answer with PROBE_OK and
  that length. For several probes one answer with the largest length is enough.
- On PROBE_OK the measuring side raises its frame size to that length if it is larger than the current one and at most
  512.
- The reference implementation probes when the link comes up and, while the frame size is still 20, again at its first
  timer run, after 2 and after 4 seconds.

### Control frames

Control frames use no sequence numbers and may arrive between the frames of a packet. They only concern the two ends of
a link and are never passed on.

| Byte 0 | Name | Content | Section |
|---|---|---|---|
| `0x21` | PROBE | see above | 4 |
| `0x22` | PROBE_OK | see above | 4 |
| `0x23` | HELLO | a nonce of 8 random bytes | 7 |
| `0x24` | HAVE | one or more entries of 11 bytes | 9 |
| `0x25` | WANT | one or more entries of 10 bytes | 9 |
| `0x26` | PRUNE | one or more entries of 6 bytes | 9 |

Everything else with the CONTROL bit is ignored, and so are control frames shorter than 3 bytes and incomplete entries
at the end.

## 5. Packets

Every packet starts with this header:

| Offset | Size | Field |
|---|---|---|
| 0 | 1 | bits 4 to 7: version, 2. Bit 3: WIDE. Bits 0 to 2: type |
| 1 | 1 | hops left, 0 to 255 |
| 2 | 4 | packet number, `u32` |
| 6 | 16 | source ID |

| Type | Name | Addressed | Queue |
|---|---|---|---|
| 1 | ANNOUNCE | to everyone | high |
| 2 | PUBLISH | to everyone | high, or urgent |
| 3 | HANDSHAKE | to one device | high |
| 4 | DATA | to one device | high |
| 5 | BULK | to one device | low |
| 6 | RESET | to one device | high |
| 7 | SEEK | to one device | high |

Addressed packets continue with the **destination ID** at offset 22 (16 bytes), and their content starts at offset 38.

A packet must be dropped if it has another version, type 0, or the bit WIDE with another type than 3, 4 or 6.

**Byte 1 changes on the way.** Wherever a packet is signed, encrypted with additional data or compared with earlier
ones, byte 1 counts as `0x00`. So it is not protected: any relay can change it.

**Hops left.** The sender sets byte 1 to its *reach*, the number of links the packet may cross: 30 in the reference
implementation, 1 to 127 if the application wants something else. Every device that passes the packet on lowers it by 1.

**Packet numbers.** A device counts its packets to everyone (types 1 and 2) in one sequence and its addressed packets in
another. Both grow by 1 with every new packet, so no two packets of a device are equal.

- The sequence for everyone matters to receivers, see "Numbers" in section 6. It must start at `time * 16` modulo 2^32
  if the device knows the time, and at a random number otherwise.
- The sequence for addressed packets starts at a random number. Receivers do not look at it.

**WIDE.** A packet with this bit goes over all links like a publication instead of along a route. It is meant for a
second attempt when no confirmation comes. The bit is covered by the encryption of DATA. Receivers and relays must treat
such packets as described here; the reference implementation does not send any yet.

**Order of sending.** Each link has a high and a low queue. The low queue is only served when the high one is empty.
Urgent publications (section 10) overtake both but use at most about a quarter of the link while something else waits.

The reference implementation keeps 8192 bytes in the high, 16384 bytes in the low and 2048 bytes in the urgent queue per
link, counts each packet with 2 extra bytes, and drops a packet that no longer fits.

### Receiving and forwarding

For every complete packet:

1. Drop it if it is shorter than 22 bytes or invalid as described above, or if the source is this device.
2. Set byte 1 to zero and remember its old value, `left`. Compare the packet with those seen before. The reference
   implementation keeps a keyed 8-byte hash of the last 2048 packets, together with the `left` of each. The comparison
   must cover the whole packet and not only source and number, otherwise anybody could block a packet by sending junk
   with the same number first.
3. If it was seen before, stop here, with one exception: if `left` is at least `2 * before + 2`, where `before` is the
   value of the last copy that counted, go on with step 6. Otherwise a relay could stop a packet by being first with a
   copy that has no hops left.
   - A packet that turned out to be invalid or was meant for this device is never passed on again.
   - An announcement that only fails because of its byte 1 does not count as seen (section 6).
4. ANNOUNCE and PUBLISH: handle it as in sections 6 and 10. If that shows that it must not be passed on, stop here.
5. Other types: drop it if it is shorter than 38 bytes. If the destination is this device, handle it and stop.
6. Forward it only if `left` is greater than 1 and this device offers to relay (capability bit 0). The new byte 1 is
   `left - 1`. Nothing else changes.
7. ANNOUNCE and PUBLISH go to all links except the one they came from, the one that leads to their author, and those
   where a tree leaves them out (section 9). HANDSHAKE, DATA and RESET with the bit WIDE go to all links except the one
   they came from. SEEK and the other addressed packets follow section 8.

### Limits for relays

A relay must limit what it passes on, so that nobody can fill the network alone, with one identity or with many. These
are the limits of the reference implementation. Each allows a burst at once, which then refills at the given rate. What
exceeds them is dropped.

| What | Rate in bytes per second | Burst in bytes |
|---|---|---|
| publications of one author | 1000 | 8000 |
| publications, WIDE packets and packets with an unknown route from one link | 2000 | 8000 |
| live publications, all together | 5000 | 10000 |
| urgent publications from one link, author known from an announcement | 3000 | 6000 |
| urgent publications from one link, author not known | 1500 | 4000 |
| SEEK from one link | 200 | 1000 |
| announcements from one link | 2200 | 120000 |
| its own packets whose route is unknown, from the second copy on | 4000 | 32000 |

Two more limits count packets and not bytes:

- An announcement is not passed on within 1.5 s after the previous one of the same author.
- An author can send three urgent publications at once and then one every 20 s. Further ones travel like ordinary ones.

## 6. Announcements

| Offset | Size | Field |
|---|---|---|
| 0 | 22 | header, type 1 |
| 22 | 32 | Ed25519 public key |
| 54 | 32 | X25519 public key |
| 86 | 2 | capabilities, `u16` |
| 88 | 1 | length of the name `n`, at most 32 |
| 89 | n | name |
| 89 + n | 1 | number of neighbours `c`; senders list at most 12 |
| 90 + n | 4 c | the first 4 bytes of each neighbour's ID |
| e = 90 + n + 4 c | 1 | flags: 1 = the stamp is a time, 2 = a nonce follows |
| e + 1 | 1 | reach: the value that byte 1 had at the start |
| e + 2 | 1 | interval until the next announcement, see below |
| e + 3 | 4 | stamp, `u32`: the time, or a random number if the device does not know it |
| e + 7 | 8 | only with flag 2: the nonce from a HELLO, see section 7 |
| end - 64 | 64 | Ed25519 signature over everything before it, with byte 1 as zero |

| Capability | Meaning |
|---|---|
| 1 RELAY | forwards packets for others |
| 2 MEDIA | accepts large transfers; information for the user interface only |
| 4 SENSOR | an embedded device that mostly publishes |
| 8 DIALS | can accept few incoming connections, see section 7 |

**Distance.** `hops = reach - left` is the number of devices between the author and this one, where `left` is byte 1 on
arrival.

**Interval.** A value `v` below 128 means `v * 250 ms`, from 128 on `32 s + (v - 128) * 8 s`. Senders round up. 0 is
taken as 120, which is 30 s.

**Stamp.** A device that knows the time writes the current time. A device without a clock chooses one random number when
it starts and uses it until it is restarted.

The neighbour list is a claim of the sender about itself. It is only used to draw a map and to notice departures, never
for routing. It contains devices on links that are up, identified (section 7) and not redundant.

Names are shown to people and come from strangers. Replace control characters (0x00 to 0x1f and 0x7f); the reference
implementation writes `?`. Also expect invalid UTF-8.

### Checks

A receiver must drop an announcement, and not pass it on, if

1. a field does not fit before the signature, the name is longer than 32 bytes, or `left` is greater than the reach.
   Extra bytes between the last field and the signature are allowed and ignored;
2. the ID computed from both keys is not the source ID, or the signature is wrong;
3. `hops` is 0, unless the link is already identified as the source or the announcement contains the nonce that this
   device sent on this link last. In both cases it comes from the device at the other end;
4. it is old, see below.

Byte 1 is not signed. So if only the reach in rule 1 or rule 3 fails, the packet must not count as seen: the next copy
of the same announcement, from another neighbour, can be right.

**Old announcements.** Anybody can record an announcement and send it again later, to attract packets or to make
somebody seem present. So a receiver keeps the stamp and the number of the newest announcement of every author, also for
some time after the author has left.

The reference implementation remembers 512 of those. If that memory is full, the neighbour that has introduced most
authors loses its oldest one, so that nobody can make a device forget the others by inventing authors.

An announcement with the right nonce is always new. Any other one must be dropped if

- it is more than 3600 s older than the own clock, where both sides know the time and `hops` is not 0;
- its stamp and that of the newest one are both times, and the stamp is lower, or equal while the number is not newer.
  This does not apply if the newest stamp is more than 300 s ahead of the own clock, because that was a wrong clock;
- at least one of the two stamps is not a time, they are equal, and the number is not newer;
- at least one of the two stamps is not a time, the stamp is the one that this author used before its present one, and
  the number is not newer than the last one from that time.

If a stamp without a clock changes and there is no nonce, the device may have been restarted, or somebody plays back a
recording. The reference implementation accepts the announcement and asks with a SEEK (section 8). If the author is
still in its former run, its answer sets everything right again.

**Wrong clocks.** A time before June 2025 (1750000000) counts as no clock. Besides, the reference implementation
compares its clock with those of its direct neighbours. If at least one of them has a clock, and all of those say that
the own one is more than 1800 s behind, the device

- signs the random number of its run instead of the time in its announcements;
- leaves the time out of its publications too if the difference is 95 hours or more.

One neighbour that agrees is enough to keep the own time, because anybody can claim another one.

A device whose clock was ahead and is then set right sends lower times than before. If it was ahead by less than 300 s,
others refuse its announcements until the time has caught up.

### Numbers

Announcements and publications of an author share one sequence. For each author a receiver remembers the newest number
and which of the 63 before it have arrived. A number that is newer, or among those 63 and has not arrived, is new.
Everything else is a repetition.

The sequence of an author starts anew when an announcement is accepted that shows a restart: two times where the number
is not newer although the stamp is, or a stamp without a clock that differs from the newest one.

### When to announce

| Occasion | Where | When |
|---|---|---|
| regularly | all links | every 30 s, with a random deviation of up to one eighth |
| HELLO arrives (section 7) | that link only, with the nonce | at once, but at most every 300 ms |
| a link comes up, goes down or is identified | all links | soon |
| SEEK arrives for this device, or the name changes | all links | soon |
| a new device appears while at most 16 are known | all links | soon |

With more than 120 known devices the interval is 250 ms for each of them, so that together they send about four
announcements a second.

"Soon" means after a random 200 to 999 ms, but not within 3 s of the last announcement to all links. In networks of more
than 16 devices only three such announcements can follow each other, then one per interval; further ones keep a distance
of half an interval.

Every announcement has a new packet number and is therefore a new packet. An announcement with a nonce is meant for one
neighbour and is not passed on.

**Forgetting devices.** A device without a direct link is forgotten when it has not announced itself for 3.5 of the
intervals that *it* stated. So the stated interval must be true. When the last link to a direct neighbour goes down and
nobody else lists it as a neighbour, or when no link is left at all, the reference implementation cuts the remaining
time to 10 s.

## 7. Who is at the other end of a link

Each end asks:

1. When a link comes up, both ends send **HELLO** (`0x23`) with 8 new random bytes, before anything else.
2. Whoever receives a HELLO answers on this link with an announcement that has flag 2 and contains these 8 bytes. Byte 1
   has the full reach, so `hops` is 0.
3. If the announcement is valid and contains the nonce this end has sent last on this link, its source ID **identifies**
   the link.

The nonce is covered by the signature. A recorded announcement therefore does not identify a link. A device that is
connected to both ends can still pass the question and the answer through, as if it were a cable.

The HELLO is repeated with the same nonce after 0.5, 1, 2, 4 and 8 s and then every 8 s, until the link is identified.
An unidentified link carries packets like any other. The reference implementation closes it after 60 s.

**Is the neighbour still there?** If nothing has arrived on a link for 10 s plus 1.5 of the neighbour's intervals, or a
message to the neighbour gets no answer for 4 s, the reference implementation sends a HELLO with a new nonce and repeats
it every 3 s. An answer ends the doubt. After ten questions without an answer the link counts as dead: it is not used
any more, and the central closes it.

**Two links to the same device.** When a second link to the same device is identified, one of the two is **redundant**.
Both ends must come to the same result:

- The links were opened in different directions: if exactly one of the two devices has the capability DIALS, the link
  that it opened stays. Otherwise the link opened by the device with the lower ID stays, compared byte by byte.
- Both links were opened in the same direction: the newer one stays, because the older one is probably dead.

If by this rule the older link stays, it has to prove with a HELLO that it still works; if no answer arrives within 3 s,
the new link is used.

Nothing is queued on a redundant link any more, except some repetitions (section 8), but packets that arrive on it are
still handled. The device that opened it, the central, closes it. If the other link goes down before that, the redundant
one is used again.

**Another version.** If the first announcement on a link has another version, the two devices cannot talk. The link
should be left open but unused, because the two would only connect again.

## 8. Routes

Each device remembers one thing about every other device: the link on which the **first** copy of its most recent
announcement arrived.

The first copies of one flooded announcement form a tree, so routes have no loops. If a later copy of the same
announcement arrives on another link with a lower `hops`, that link is used from then on.

A link is *usable* if it is up, not redundant, not dead (section 7) and the Bluetooth stack has taken a frame from its
queue in the last 10 s.

A packet for D goes, whether it was created here or is being forwarded, to

1. a usable link that is identified as D itself; otherwise
2. the link remembered for D, if it is usable; otherwise
3. all usable links except the one it came from, within the limits of section 5.

If 1 or 2 leads back to the link the packet came from, 3 applies.

**SEEK.** In case 3 the device also asks where D is. SEEK is an addressed packet without content, 38 bytes long, that
goes to all links. When it reaches D, D announces itself soon, and that sets up new routes everywhere.

- A device asks for the same D at most every 5 s, and at most five times a second altogether.
- It passes on somebody else's SEEK to all other links, for the same D at most every 2.5 s. From each link it takes
  about 26 at once and then five a second (section 5).
- If it has a message for a device that it has never heard of, it asks after 5 s, and then after another 10, 20, 40 and
  40 s and so on.

The hop count of a device, as shown to people, is 0 for a direct neighbour and otherwise `hops` from its most recent
announcement.

### When no answer comes

A broken or hostile device on the usual way can pass on announcements and swallow everything else. The reference
implementation then looks for another way:

- **Repetitions.** A repeated handshake message (section 11) and a repeated OFFER (section 14) go over the usual link
  and to one other neighbour. Each time it is the next one, until an answer has come over one of them.
- **A direct neighbour** is different: what is for it only goes over a second link to itself, if there is one. Nobody
  else has to know about it.
- **Answers.** If a packet for this device arrives on another link than the usual one to its sender, the answer goes
  over both.
- **Avoiding a way.** After two messages in a row that needed a repetition, everything for that device also goes where
  the answer came from, for 2 minutes. Then the usual way is tried alone again. If it fails again, the time doubles, up
  to 32 minutes.

> [!NOTE]
> The other neighbours see the header of these packets: who sends something to whom, and when. They do not see the
> content. After several repetitions without an answer, all of them may have seen it.

An application can switch on with `btm_set_wide` that repetitions go to all neighbours at once, also those for a direct
neighbour. That finds another way sooner, hardly more often, and shows the header to more devices at once. It is off
unless the application switches it on.

In both cases a way is only found if one of the neighbours has a usual way of its own that avoids the bad device.

## 9. Trees

Three control frames avoid most copies of announcements and publications in a crowd. They name an author by the first 6
bytes of its ID.

| Frame | Entry | Meaning |
|---|---|---|
| HAVE `0x24` | author (6), packet number `u32`, hops (1) | I have this packet. Between me and the author are this many devices. |
| WANT `0x25` | author (6), packet number `u32` | Send me this packet, and this author's packets in full from now on. |
| PRUNE `0x26` | author (6) | I get this author's packets from somebody else. Only tell me what you have. |

For each author and each link a device remembers whether the neighbour wants packets in full (the start) or only HAVE.

**Rules that others depend on**

- After PRUNE, send HAVE instead of this author's announcements and publications. After WANT, send them in full again.
- Urgent publications are always sent in full.
- Answer WANT with the packet if you still have it, and otherwise with the author's most recent announcement. If you
  have neither, do not answer.
- A HAVE for a packet that you do not have must be followed by a WANT, unless the packet arrives in another way.

Sending PRUNE is optional. Without it a device simply gets more copies.

> [!IMPORTANT]
> Use all three frames, or none of them. When the reference implementation knows more than 16 devices, it offers new
> authors only by HAVE. A neighbour that has received a HAVE and sends none of the three frames for 3 s is taken for a
> small device that does not know them, and from then on gets everything in full.

**What the reference implementation does**

- **PRUNE:** it sends one when a second copy of a packet arrives on a link that is not the route to its author, unless
  the packet is urgent or the neighbour is the author.
- **HAVE:** it collects entries for 100 ms. It lists the newest announcement of an author and its newest publication, if
  it still has that one. If a frame is too small for both, the publication follows in a frame of its own.
- **WANT:** for an author it knows it waits 400 ms for the usual path before it asks, for an unknown author it asks at
  once. If the packet does not come within 2 s, it asks another neighbour that has offered it too, first the one that
  has broken such promises least often.
- **Answers to WANT:** it keeps the last 16 publications for 10 s.
- **Shorter ways:** a HAVE that promises a shorter way to the author is also answered with WANT, so that the next packet
  comes from there.

## 10. Publications

A publication is signed data for everyone, without confirmation. Nobody repeats it for devices that come much later.

| Offset | Size | Field |
|---|---|---|
| 0 | 22 | header, type 2 |
| 22 | 1 | flags |
| 23 | 4 | only with TIME: the time when it was sent, `u32` |
| | 64 | only with KEYS: Ed25519 and X25519 public key of the author |
| | | body, see below |
| end - 64 | 64 | Ed25519 signature over everything before it, with byte 1 as zero |

| Flag | Meaning |
|---|---|
| 1 CHANNEL | the body is encrypted for a channel |
| 2 KEYS | the keys of the author are included, so that devices that never heard of the author can check the signature |
| 4 URGENT | a call for help. Relays pass it on before everything else |
| 8 LIVE | voice for everybody. Relays pass on one speaker at a time |
| 16 TIME | the time is included |
| 32 | reserved, changes nothing today: will ask devices to keep the publication for others |
| 64, 128 | reserved: the body is something else than described here |

The plain body is

```text
topic length t (u8, 1 to 63) || topic (t bytes)
                             || data (0 to 320 bytes)
```

With the flag CHANNEL the body is instead

```text
nonce (24 random bytes) || MAC (16) || ciphertext
```

where the ciphertext is the plain body encrypted with XChaCha20-Poly1305 under the 32-byte **channel key**, with the
first 23 bytes of the packet (byte 1 as zero) as additional data. Note that the MAC stands before the ciphertext. There
is no hint which channel is meant: a receiver tries the keys it has.

**What a sender includes.** Topics under `live/` have the flag LIVE and no keys. All others should include the keys if
the packet then stays within 511 bytes, and devices that know the time should include it if it still fits after that.
URGENT requires KEYS and a packet of at most 500 bytes; with at most 240 bytes of data that is always the case. The
flags URGENT and LIVE are not combined.

**Receiving.** The signature is checked with the key from the author's announcement. If the author is unknown and the
keys are included, the ID computed from them must be the source ID, and they are used instead.

- Author unknown and no keys: the publication cannot be checked. Do not deliver it, but forward it.
- The included keys do not belong to the source ID, or the signature is wrong: drop it, do not forward it.
- Both sides know the time and it is more than 96 hours old: drop it.
- Its number is a repetition (section 6): drop it, unless it includes a time that is later than the latest stamp or time
  known from this author. Then the author has restarted, and its sequence starts anew.
- Right, but one of the flags 64 and 128 is set: do not deliver it, but forward it within the same limits. So later
  versions can add something without dividing the mesh.
- Right, but no key opens it, or the topic length is 0, more than 63 or beyond the end: do not deliver it, but forward
  it.

So a receiver must also remember the numbers of authors it only knows from publications. How many it can remember is
limited, to 512 in the reference implementation together with those who have left.

> [!WARNING]
> A publication that is played back to a device that does not remember its author, within 96 hours, looks new.
> Applications that care should look at the time, which the signature covers. A publication without a time gives no such
> hint.

**URGENT.** A relay passes an urgent publication on before everything else if it includes the keys, has at most 500
bytes and stays within the limits of section 5. Otherwise it treats it like an ordinary one.

**LIVE.** A relay passes on only one author at a time. Another one gets a turn when nothing live has arrived from the
first for 1 s. Only an author whose announcement the relay knows can take the turn, because otherwise nobody could check
the signature. A live publication is left out on links where more than 2048 bytes are waiting already.

**Own publications.** The reference implementation sends a publication at once over all links. It keeps its last four
for a minute, and sends them once more to a neighbour that is identified (section 7) in that time, because the first
copy may have come too early for it.

### Topics and key expressions

A topic is a path with `/` between its levels, such as `sensors/kitchen/temperature`. Subscriptions are local, they are
never sent. A subscription is a pattern in the manner of Zenoh's key expressions:

| Pattern | Matches |
|---|---|
| `*` as a whole level | exactly one level |
| `**` as a whole level | any number of levels, also none |
| anything else | itself, byte by byte |

| Pattern | Topic | Match |
|---|---|---|
| `a/*` | `a/b` | yes |
| `a/*` | `a/b/c` | no |
| `a/*` | `a` | no |
| `a/**` | `a` | yes |
| `a/**/d` | `a/d` | yes |
| `**/c` | `a/b/c` | yes |

There are no wildcards inside a level: `a*` only matches the topic `a*`. Topics are not normalised, so an empty level is
a level. In the reference implementation a pattern can use at most nine `**` that are followed by further levels. A
publication that matches several subscriptions is delivered once.

## 11. Handshake

Two devices agree on keys with **Noise_XX_25519_ChaChaPoly_BLAKE2b** (Noise protocol framework, revision 34). The static
keys are the X25519 keys of section 2.

```text
prologue = "btm-hs-v1" || ID of the initiator
                       || ID of the responder

-> e
<- e, ee, s, es    payload: Ed25519 public key of the responder
-> s, se           payload: Ed25519 public key of the initiator
```

The prologue has 9 + 16 + 16 = 41 bytes, and each payload 32.

Each message travels in a HANDSHAKE packet:

| Offset | Size | Field |
|---|---|---|
| 0 | 38 | header, type 3, with destination |
| 38 | 1 | step: 1, 2 or 3 |
| 39 | 4 | session tag: 4 random bytes chosen by the initiator, the same in all three messages |
| 43 | | Noise message: 32, 128 or 96 bytes |

The payload of message 1 is empty. Receivers accept Noise messages of 32 to 128 bytes.

All the operations, without a Noise library. `h` and `ck` have 64 bytes. HMAC uses BLAKE2b-64 with a block size of 128
bytes. The 16-byte tag of ChaCha20-Poly1305 stands at the end of `c`.

```text
Start         h = "Noise_XX_25519_ChaChaPoly_BLAKE2b",
                  followed by zeros up to 64 bytes
              ck = h
              MixHash(prologue)
MixHash(d)    h = BLAKE2b-64(h || d)
HKDF(ck, d)   t  = HMAC(ck, d)
              o1 = HMAC(t, 0x01)
              o2 = HMAC(t, o1 || 0x02)
MixKey(d)     ck, t = HKDF(ck, d);  k = t[0..32];  n = 0
Encrypt(p)    before the first MixKey: c = p
              after it:
                c = ChaCha20-Poly1305(key k, nonce(n),
                                      additional data h, text p)
                n = n + 1
              then MixHash(c)
nonce(n)      4 zero bytes || n as u64

message 1     send e;                 MixHash(e);  Encrypt(empty)
message 2     send e;                 MixHash(e)
              MixKey(X25519(e, e))
              send Encrypt(s of the responder)
              MixKey(X25519(s of the responder, e of the initiator))
              send Encrypt(Ed25519 public key of the responder)
message 3     send Encrypt(s of the initiator)
              MixKey(X25519(s of the initiator, e of the responder))
              send Encrypt(Ed25519 public key of the initiator)
split         k1, k2 = HKDF(ck, empty), each cut to 32 bytes
```

`k1` encrypts from initiator to responder, `k2` from responder to initiator. If an X25519 result is all zeros, the
handshake must fail. Ephemeral keys must be new for every handshake.

**Checking who it is.** After decrypting message 2 (initiator) or 3 (responder), the receiver must compute the ID from
the Ed25519 key in the payload and the static X25519 key of the handshake, and compare it with the ID it is talking to.
If they differ, the handshake must not produce a session. This check is what ties the session to the ID; the source
field in the header is not protected.

**Rules for a handshake with a given device.**

- The initiator starts by itself when it has something to send, knows the other device from an announcement and has no
  session. If a message 1 from the other device has arrived, it first waits 2 s for that handshake.
- It repeats its message 1 after 2, 6, 14, 22 and 30 s and gives up after 38 s. The device with the higher ID does all
  this 0.5 s later, so that two devices do not repeat themselves in step. Repetitions also look for another way (section
  8).
- The responder repeats message 2 after 2 and 6 s and gives up after 14 s.
- Message 1 arrives. The first of these that applies counts:
  1. The current session has this tag: ignore it.
  2. This device has started a handshake itself and has the **lower ID**: ignore it, but send the own message 1 again if
     that is more than 300 ms old.
  3. This very message 1 was already answered (same tag and same key): send the same message 2 again.
  4. Otherwise answer with a new handshake and keep the own one open, because this message 1 may be a forgery. Whichever
     is completed first wins.
- Message 2 arrives with the tag of our handshake: answer with message 3. The session is now ready for the initiator. If
  the tag belongs to the session that we have already started with this device, message 3 got lost: send the same one
  again.
- Message 3 arrives: the session is ready for the responder.
- A message that cannot be decrypted or fails the identity check must leave the handshake as it was. Anybody nearby can
  answer a message 1 with keys of their own, and the right answer may still be on its way.
- A new session replaces the old one with the same device and ends all other handshakes with it. Until then the old one
  stays in use.

## 12. Session packets

DATA and BULK packets have the same form:

| Offset | Size | Field |
|---|---|---|
| 0 | 38 | header, type 4 or 5, with destination |
| 38 | 4 | session tag |
| 42 | 4 | counter, `u32` |
| 46 | p | ciphertext of the payload, at least 1 byte, at most 449 |
| 46 + p | 16 | MAC |

The encryption is ChaCha20-Poly1305 with the key for this direction, the nonce `4 zero bytes || counter as u64`, and the
first 46 bytes of the packet (byte 1 as zero) as additional data.

**Counter.** It starts at 0 for each direction of a session and grows by 1 with every packet, DATA and BULK together. It
must never repeat under the same key.

**Replay window.** Packets overtake each other, because DATA is sent before BULK. A receiver accepts a counter that is
higher than all before, or that is at most 127 below the highest and was not seen yet. It must mark a counter as seen
only after the MAC was found to be right. The counter 2^32 - 1 is not accepted.

**New keys.** The initiator of a session starts a new handshake when the session is older than 6 hours or either counter
has passed 2^31, provided that the other device is reachable. It tries at most once a minute.

**RESET.** A device that restarts loses its sessions. When a DATA or BULK packet arrives with a tag that is not the one
of the current session with its source,

- and this device is a responder waiting for message 3 with exactly this tag, it sends message 2 again if the last one
  is more than 300 ms old;
- otherwise it answers with a RESET packet: at most one every 100 ms for each known device, and one every 500 ms per
  link for unknown ones.

| Offset | Size | Field |
|---|---|---|
| 0 | 38 | header, type 6, with destination |
| 38 | 4 | the unknown session tag |

A RESET is not protected, so it is only a hint. The receiver acts on it if the tag is that of its current session with
the source, the session is at least 1 s old and the last reset of this session was at least 3 s ago. It then starts a
new handshake and keeps the old session until the new one is complete.

## 13. Payloads

The first byte of a decrypted payload is its type. Payloads of other types, and those that are too short, are ignored.

### 1: OFFER, the start of a message

| Offset | Size | Field |
|---|---|---|
| 0 | 1 | `0x01` |
| 1 | 4 | transfer number, not 0 |
| 5 | 1 | kind: 1 text, 2 image, 3 video, 4 audio, 5 file, 6 data |
| 6 | 1 | flags: bit 0 = the content follows in this packet |
| 7 | 8 | size of the content in bytes, `u64` |
| 15 | 2 | chunk size, `u16`, 1 to 440 |
| 17 | 1 | length of the MIME type `m`, at most 39 |
| 18 | 1 | length of the file name `f`, at most 63 |
| 19 | m | MIME type |
| 19 + m | f | file name |
| 19 + m + f | | the content, if flag bit 0 is set: exactly `size` bytes |

The content is sent inside the offer whenever the payload then has at most 449 bytes, and always when the size is 0.
Otherwise it follows in chunks. The reference implementation always uses chunks of 440 bytes. The number of chunks,
`(size - 1) / chunk size + 1` rounded down, must be below 2^32.

Transfer numbers are chosen by the sender: a random odd number at start, then plus 1, leaving out 0. They are unique per
sender, not in the whole mesh. MIME type and file name come from a stranger; never use the name as a path.

### 2: CHUNK

| Offset | Size | Field |
|---|---|---|
| 0 | 1 | `0x02` |
| 1 | 4 | transfer number |
| 5 | 4 | index of the chunk, from 0 |
| 9 | | content from `index * chunk size`: a whole chunk, or what is left for the last one |

A chunk with any other length is ignored. Chunks travel in BULK packets, everything else by default in DATA packets.

### 3: ACK, from the receiver of a transfer

| Offset | Size | Field |
|---|---|---|
| 0 | 1 | `0x03` |
| 1 | 4 | transfer number |
| 5 | 1 | state, see below |
| 6 | 1 | window: how many chunks beyond the cumulative number the receiver can take, at most 64 |
| 7 | 4 | cumulative: the number of chunks received without a gap from the start |
| 11 | 8 | bitmap: bit `i`, counted from the lowest, says that chunk `cumulative + 1 + i` has arrived too |

| State | Meaning |
|---|---|
| 0 pending | a person has to accept it first |
| 1 active | the receiver takes chunks |
| 2 done | delivered, see [what "delivered" means](#what-delivered-means) |

With state 2 the last two fields are 0 and have no meaning.

### 4: CANCEL

| Offset | Size | Field |
|---|---|---|
| 0 | 1 | `0x04` |
| 1 | 4 | transfer number |
| 5 | 1 | reason |
| 6 | 1 | 1 if it goes to the sender of the transfer, 0 if it goes to the receiver |

| Reason | Meaning |
|---|---|
| 1 | rejected: a person or the application does not want it, or could not store it |
| 2 | cancelled, by either side |
| 3 | timeout |
| 4 | unknown transfer: the receiver has lost it, probably by restarting |
| 5 | busy: the receiver has no room for another transfer, try again |
| 6 | the content could not be read; used inside a device |

### 5: DATAGRAM

`0x05` followed by 0 to 440 bytes for the application. Section 15 lists the formats that are in use.

## 14. Transfers

A transfer needs a session. The sender waits without sending anything until it knows the other device and has one.

### What "delivered" means

ACK with state 2, done, means: **the complete content was handed to the application on the receiving device, and the
application has not refused it.**

- A library must send it only after the application's code for this message has returned. It must give the application a
  way to refuse at that point, for example because the disk is full. After a refusal it sends CANCEL with reason 1 or 2
  instead, and the sender learns that the message failed.
- An application must store the message before it returns, if "delivered" is to mean stored.
- It does not mean that a person has seen the message.
- If the sender has received neither answer when its time is up, it does not know. The message may have arrived while
  the confirmation was lost.

### Receiver

On an OFFER:

1. The transfer was completed or refused before: give the same answer again, ACK done or CANCEL rejected, and do not
   hand it to the application a second time. The reference implementation remembers the last 256 finished transfers of
   all senders, and the last 64 numbers that arrived from each device it has a session with.
2. The transfer is running: answer with its current ACK.
3. The content is inside: if its length is right, hand it to the application and then answer ACK done, or CANCEL
   rejected if it refuses.
4. Otherwise reserve room. If there is none, answer CANCEL busy. Answer ACK active if the transfer is accepted, ACK
   pending if a person has to decide. When they accept, send ACK active; when they refuse, CANCEL rejected.

One sender must not be able to occupy all places. In the reference implementation it gets at most a quarter of them, and
the last quarter is reserved for devices that the own user has written to.

On a CHUNK of a transfer that is not known: the same answer as in rule 1 if it was finished before, otherwise CANCEL
unknown. Chunks of a transfer that is not accepted yet are ignored. A chunk that was already received, or lies 64 or
more beyond the cumulative number, is answered with the current ACK at once. A new chunk is stored, and answered

- if it was the last one missing: with ACK done, after the application has taken the content, or with CANCEL if it
  refuses;
- at once if there is a gap, or if it is the second chunk since the last ACK (the fourth, once 16 chunks have arrived in
  a row);
- otherwise within 30 ms.

A receiver gives up after 120 s without a packet for the transfer.

Because of rule 1 a message is delivered once, even when confirmations get lost. This holds as long as the receiver
still remembers the transfer, so not if it is restarted at that moment. Applications for which a second delivery would
be harmful should use their own number.

### Sender

The sender repeats the OFFER until it gets an answer: after 1.5 s, then 3 s later, 6 s later, and then every 12 s; to a
direct neighbour every 3 s from the second repetition on. Repetitions also look for another way (section 8).

| Answer | What the sender does |
|---|---|
| ACK active | starts to send chunks |
| ACK pending | asks again after 5 s |
| CANCEL busy | asks again after 3 s |
| CANCEL unknown, in the middle of a transfer | starts over with the same number, at most three times |
| any other CANCEL | ends the transfer |

It gives up after 120 s without progress and then sends CANCEL timeout. Progress is the first ACK active, a newly
confirmed chunk, and ACK pending, so a person can take as long as they like to decide. CANCEL busy is not progress.

The time also starts again when the other device appears or a new session is ready. When a lost route returns, what
waits is sent at once, or within half a second if the device is not a neighbour.

**Window.** Chunks in flight are those sent and neither confirmed nor taken for lost. The sender must not send a chunk
that lies `window` or more beyond the cumulative number, with the window from the latest ACK, 8 before the first one,
and never more than 64 chunks. Devices with little memory offer a window of 8.

**Congestion control of the reference implementation.** Others may do it differently, but must reduce their rate when
chunks get lost: everybody in range shares the radio.

| | |
|---|---|
| Congestion window | starts at 4 chunks; at least 2, at most 64 |
| Growth | plus 1 chunk per confirmed chunk below the threshold, above it about 1 chunk per window |
| A chunk is lost | when a chunk at least 3 places later is confirmed and it was sent more than 1.25 round trips ago |
| Reaction | window and threshold become 70%, at most once per round trip |
| Round trip time, first | `srtt = rtt`, `rttvar = rtt / 2`; only from chunks that were sent once |
| Round trip time, then | `rttvar = (3 rttvar + abs(srtt - rtt)) / 4`, then `srtt = (7 srtt + rtt) / 8` |
| Timeout | `srtt + 4 rttvar + 30 ms`, between 400 ms and 8 s; 2 s before the first measurement |
| After a timeout | everything unconfirmed counts as lost; the window becomes 2 and the timeout doubles |
| Threshold then | half the window before, at least 4 |

New chunks are only put into the low queue of a link while it holds at most 2560 bytes. That keeps the delay low for
everything else and lets the flow control of the Bluetooth stack set the pace.

## 15. Datagram formats

The first byte of an application's datagram says what it is. `0x01` and `0x02` are taken as follows, so other
applications should start with another value: some libraries turn every datagram that looks like a position into a
position.

### Position, 15 bytes

| Offset | Size | Field |
|---|---|---|
| 0 | 1 | `0x01` |
| 1 | 1 | flags: 1 position present, 2 signal present, 4 the sender stops sharing |
| 2 | 4 | latitude in 10^-7 degrees, signed, WGS 84 |
| 6 | 4 | longitude in 10^-7 degrees, signed |
| 10 | 2 | accuracy in 0.1 m, the radius that is right 68% of the time; 65535 = unknown or worse |
| 12 | 2 | age of the position in seconds |
| 14 | 1 | how strongly the sender receives the receiver of this datagram, in dBm, signed |

Fields that are not present are 0. With flag 4 everything else is 0. A latitude beyond 90 or a longitude beyond 180
degrees makes the datagram invalid. Extra bytes are ignored.

### Stream packet, 8 to 320 bytes

For live voice, small video and text while it is typed. It is sent as a datagram, or as the data of a publication.

| Offset | Size | Field |
|---|---|---|
| 0 | 1 | `0x02` |
| 1 | 1 | codec: 0 control, 1 Opus, 2 H.264, 3 text |
| 2 | 1 | flags: 1 START, 2 END, 4 KEY (belongs to a video key frame), 8 MORE (the frame goes on in the next packet) |
| 3 | 1 | 0 |
| 4 | 2 | stream number, random for each stream |
| 6 | 2 | sequence number, from 0, starts over after 65535 |
| 8 | | content, at most 312 bytes |

| Codec | Content |
|---|---|
| control | one byte: 1 asks for a key frame of the stream with this number |
| Opus | one to three packets of 20 ms, mono, each after one byte with its length |
| H.264 | a piece of one access unit in Annex B form; key frames include SPS and PPS |
| text | everything typed so far, UTF-8; replaces the content of the packet before |

Lost packets are not repeated. The last packet is sent three times with the same sequence number.

How the apps use topics, datagrams and streams is described in [The Mesh app](APP.md).

## 16. Timers and limits

| | Value |
|---|---|
| Packet | at most 511 bytes |
| Frame | 20 to 512 bytes |
| Hops | 30 by default, at most 127 from the sender |
| Payload of a session packet | 1 to 449 bytes |
| Datagram | 0 to 440 bytes |
| Publication | topic 1 to 63 bytes, data 0 to 320 bytes; urgent: the packet at most 500 bytes |
| Name of a device | 0 to 32 bytes |
| MIME type, file name | 39 and 63 bytes |
| Announcement interval | 30 s or 250 ms for each known device, the longer of both, plus or minus one eighth |
| Device forgotten | after 3.5 of its intervals, so 105 s in a small network |
| Oldest announcement and publication accepted | 1 hour and 96 hours |
| HELLO repeated | after 0.5, 1, 2, 4, 8 s, then every 8 s |
| Handshake repeated | after 2, 6, 14, 22, 30 s; given up after 38 s |
| New session keys | after 6 hours or 2^31 packets |
| Replay window | 128 packets in a session, 64 broadcasts of an author |
| Transfer given up | after 120 s without progress |

Memory of the reference implementation, which another one may choose freely:

| | Phones and computers | Microcontrollers |
|---|---|---|
| Links | 12 | 2 |
| Known devices | 512 | 8 |
| Authors remembered after they left | 512 | 4 |
| Sessions | 64 | 3 |
| Handshakes at a time | 8 | 2 |
| Transfers at a time, each way | 32 | 2 |
| Remembered packets | 2048 | 48 |
| Remembered finished transfers | 256 | 8 |
| Window | 64 | 8 |
| Queues per link: high, low, urgent | 8192, 16384, 2048 bytes | 1100, 1030 bytes, none |

**When the table of known devices is full,** the reference implementation gives up one of these to make room for a new
one:

- the one that is farthest away, if it is farther than the new one;
- or one that is reached over the link that leads to most devices, if those are more than twice as many as over the link
  of the new one. So a neighbour that invents devices cannot drive out those of others.

It never gives up a neighbour, a device with a session, or one it is exchanging a message with.

## 17. Changes since version 1

Version 1 was used by release 0.1.0. The two versions do not understand each other's packets. They use the same GATT
service and the same frames, so they do connect; section 7 says what to do then.

| | Version 1 | Version 2 |
|---|---|---|
| Byte 1 | hops and TTL, 4 bits each, at most 15 | hops left, 8 bits, 30 at the start |
| Who is at the other end | whoever claims 0 hops | proved with a nonce |
| Announcement | | also reach, interval and stamp |
| Publication | | also keys, time, urgent and live |
| Recorded packets | accepted after a while | refused, within the limits in sections 6 and 10 |
| Copies in a crowd | one per neighbour | trees with HAVE, WANT and PRUNE |
| Unknown route | all links | all links and SEEK |
| Limits for relays | none | section 5 |
| "Done" | sent before the application had the message | sent after it has taken it |
| Second link in the same direction | the older one stays | the newer one stays |

## 18. Test vectors

Made with the reference implementation and fixed "random" numbers. Every value is hexadecimal. A packet is shown without
its frame header, and `hello_b`, `have`, `want` and `prune` are whole control frames.

```text
seed_a            = 000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f
seed_b            = 202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f
seed_c            = 404142434445464748494a4b4c4d4e4f505152535455565758595a5b5c5d5e5f
ed25519_a         = b7b9cf99965824c05a72c2ba8f9d8ef9f52d1a7697720ebfdeb6a1617b7bfb34
x25519_a          = ac476dfe28c4ec4aa6c502fab4ba4c036678bbca50429b3381545016704f4527
id_a              = b1f4ec210cd45611e7469ad0614ce882
ed25519_b         = b20aa2c1fc96e6d9178092569f6243181d93f911da65c261eb644c13a82caf11
x25519_b          = e6827aa95ba66b94ae300bda942373fc905b01515183f47932c7a095e783e271
id_b              = f40fd558ff87a97c969c003ac4469462
id_c              = 3f73c548e6b4c9c59234c75a289d7d45
hello_b           = 23d0d1d2d3d4d5d6d7
announce_a        = 211e00343c93b1f4ec210cd45611e7469ad0614ce882b7b9cf99965824c05a72c2ba8f9d8ef9f52d1a7697720ebfdeb6a1617b7bfb34ac476dfe28c4ec4aa6c502fab4ba4c036678bbca50429b3381545016704f452703000341646100031e7840c33369d0d1d2d3d4d5d6d78822df3aa6c87ff1264340384d3736ef789c5ae65a550be7b2a7352838a054d1bce8a4b6ec009a122296e47f47a763c374f3c4a41c860c83ecf65cb594029000
announce_a_to_all = 211e01343c93b1f4ec210cd45611e7469ad0614ce882b7b9cf99965824c05a72c2ba8f9d8ef9f52d1a7697720ebfdeb6a1617b7bfb34ac476dfe28c4ec4aa6c502fab4ba4c036678bbca50429b3381545016704f452703000341646101f40fd558011e7840c3336900d7080568f7941205510ea8a206b9af6975949bfef8d3de6d5932f8d834e4a8ab4b9dfa9910388b0688d1bb05bbee18c374a4b49733ee1c8e101c763da43e07
ephemeral_a       = 404142434445464748494a4b4c4d4e4f505152535455565758595a5b5c5d5e5f
ephemeral_b       = 606162636465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f
handshake_1       = 231e01020304b1f4ec210cd45611e7469ad0614ce882f40fd558ff87a97c969c003ac4469462010102030479a631eede1bf9c98f12032cdeadd0e7a079398fc786b88cc846ec89af85a51a
handshake_2       = 231e01020304f40fd558ff87a97c969c003ac4469462b1f4ec210cd45611e7469ad0614ce8820201020304675dd574ed7789310b3d2e7681f3790b466c773b1521fecf36577958371ea52f9eda9954fea3d70576cd3d50c73e80bcb258bf6ae72998f0c7b09126d8a9c8c457cbc69ea2427114158d68cd9aa9cd77561007095f910bb6373549a24419a72aff5e02259073dd4ce9dd2eabf05fd7c78ae5e33fa0624a9cd7522395c67c7c56
handshake_3       = 231e02020304b1f4ec210cd45611e7469ad0614ce882f40fd558ff87a97c969c003ac446946203010203042d7c101abdfedd368145a9903a73b798a5fa368d27d6c05accec827c8ec4f54cee49950824b098e1b6dfd41f0ddddc818f301b7c9e67e735c04bcc9812c1e987898ce927965a2584f095e5e7b183976be11c3d5c368446a43e3a481ac8af5ea7
k1                = b3c08df5c1f5d3f5eff9e19eabb5baa6300c10749c352ced47b1580e0f86d198
k2                = c57fc7e09afc7a3c4eb533db5f16a955171a79ebacf4d728acd4134c5c47668d
text              = 241e03020304b1f4ec210cd45611e7469ad0614ce882f40fd558ff87a97c969c003ac44694620102030400000000374087985f4486a5dd733cf4bf685227c4ff085d9b5cc275475319475e1934604b736b5e6513e47c9f6d73f93f8d8c828377
ack               = 241e02020304f40fd558ff87a97c969c003ac4469462b1f4ec210cd45611e7469ad0614ce8820102030400000000addee5ae8999724ab09c34906b59b941af9e570fb4515e2735b39697829db289ca1bac
channel_key       = 808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f
publish           = 221e02343c93b1f4ec210cd45611e7469ad0614ce8821242c33369b7b9cf99965824c05a72c2ba8f9d8ef9f52d1a7697720ebfdeb6a1617b7bfb34ac476dfe28c4ec4aa6c502fab4ba4c036678bbca50429b3381545016704f4527086c61622f74656d7032312e3540393059245c5acdce7b9a4dd66e6ca76cfba17b39a289b8e1e9470359f5c8d87264791eb47055ee549c679dc2c212a3accc76031b59ba733b66c98a78b02209
publish_channel   = 221e03343c93b1f4ec210cd45611e7469ad0614ce8821342c33369b7b9cf99965824c05a72c2ba8f9d8ef9f52d1a7697720ebfdeb6a1617b7bfb34ac476dfe28c4ec4aa6c502fab4ba4c036678bbca50429b3381545016704f4527a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b77fcb1c3542721926ed959eb605b56c37f6f2d040f5d9308bdb368f37dcdbba81d072367c8028413075bad85f3fa5ae12510086dc05104237b9c78be27bff0a695f3e537f1ba77e6981b6396adb32fab76b5b81fd8fd5320ece664bb603
publish_urgent    = 221e04343c93b1f4ec210cd45611e7469ad0614ce8821642c33369b7b9cf99965824c05a72c2ba8f9d8ef9f52d1a7697720ebfdeb6a1617b7bfb34ac476dfe28c4ec4aa6c502fab4ba4c036678bbca50429b3381545016704f45270468656c70416964206e65656465644c3d301d9369598596d71451a486b8e0aef96cbd07748c744000ff24a1a9b2d89ff301d90f5b89ced05db8f050e45b43ff15125550909879017367ae1a2f3900
have              = 24b1f4ec210cd401343c9300b1f4ec210cd404343c9300
want              = 25b1f4ec210cd401343c93b1f4ec210cd404343c93
prune             = 263f73c548e6b4
```

`ephemeral_a` and `ephemeral_b` are the private ephemeral keys of the handshake. All clocks start at the time
1765000000. Device A is called "Ada" and B "Ben", both with the capabilities 3.

- `hello_b` is what B asks when the link comes up, `announce_a` is A's answer. `announce_a_to_all` is sent a moment
  later and lists B as a neighbour.
- A is the initiator of the session and sends the text "hello" with the MIME type `text/plain`. B confirms it with
  `ack`.
- `publish` has the topic `lab/temp` and the data `21.5`. `publish_channel` is the same, encrypted with `channel_key`.
  `publish_urgent` has the topic `help` and the data `Aid needed`.
- Then a third device C with the ID `id_c` connects to B. `have`, from B to C, offers A's last announcement and last
  publication, `want` is the answer. `prune` is sent by B to A later, when A and C are connected too and B gets the
  packets of C twice.
