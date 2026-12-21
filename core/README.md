# The C core

The mesh, the encryption and the file transfers, in plain C99. Swift, Kotlin, Python, Rust, JavaScript and Arduino all
run this code.

The core contains no Bluetooth code. You give it the bytes that have arrived on a connection, and it tells you which
bytes to send. It allocates no memory, starts no threads and needs only the C library. The cryptography comes from
[Monocypher](https://monocypher.org), which is included.

## Two devices in one program

Ada and Ben are two nodes in memory, and `carry` takes the place of the radio. The file is
[examples/hello.c](examples/hello.c).

```c
/* Two devices in one program: Ada writes to Ben. No Bluetooth. */
#include "btm.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct {
    const char *name;
    btm_node *node;
    int done;
} device;

static uint32_t ms; /* the time in this little world */

static uint32_t now(void *user) {
    (void)user;
    return ms;
}

static void random_bytes(void *user, uint8_t *buf, size_t len) {
    FILE *f = fopen("/dev/urandom", "rb");
    (void)user;
    if (!f || fread(buf, 1, len, f) != len) abort();
    fclose(f);
}

static void on_event(void *user, const btm_event *ev) {
    device *me = user;
    if (ev->type == BTM_EV_PEER_UP) {
        printf("%s sees %s\n", me->name, ev->name);
    } else if (ev->type == BTM_EV_MESSAGE) {
        printf("%s reads: %.*s\n", me->name, (int)ev->len,
               (const char *)ev->data);
    } else if (ev->type == BTM_EV_DELIVERED) {
        printf("%s knows that it has arrived\n", me->name);
        me->done = 1;
    }
}

static void start(device *d) {
    btm_config c;
    memset(&c, 0, sizeof c);
    c.host.user = d; /* comes back in every callback */
    c.host.now = now;
    c.host.random = random_bytes;
    c.host.on_event = on_event;
    random_bytes(NULL, c.seed, sizeof c.seed); /* store it! */
    c.name = d->name;
    c.caps = BTM_CAP_RELAY | BTM_CAP_MEDIA;
    c.unix_time = (uint32_t)time(NULL);
    d->node = malloc(btm_node_size());
    if (!d->node || btm_init(d->node, &c) != BTM_OK) abort();
}

/* This replaces Bluetooth: what a wants to send arrives at b. */
static void carry(device *a, device *b) {
    uint8_t frame[BTM_FRAME_MAX];
    size_t len;
    while ((len = btm_link_next(a->node, 0, frame)) > 0)
        btm_link_rx(b->node, 0, frame, len);
}

int main(void) {
    static const char text[] = "Hello Ben!";
    device ada = {"Ada", NULL, 0}, ben = {"Ben", NULL, 0};
    btm_peer to;

    start(&ada);
    start(&ben);
    btm_link_up(ada.node, 0, 1, 185); /* Ada has connected */
    btm_link_up(ben.node, 0, 0, 185);

    btm_self(ben.node, &to);
    btm_send(ada.node, &to.id, BTM_TEXT, "", "",
             (const uint8_t *)text, strlen(text), 0, NULL);

    for (; !ada.done && ms < 10000; ms += 10) {
        btm_tick(ada.node);
        btm_tick(ben.node);
        carry(&ada, &ben);
        carry(&ben, &ada);
    }
    btm_wipe(ada.node);
    btm_wipe(ben.node);
    free(ada.node);
    free(ben.node);
    return ada.done ? 0 : 1;
}
```

Run this in the folder `core`:

```sh
cc -Iinclude examples/hello.c src/*.c src/monocypher/*.c \
   -lm -o hello
./hello
```

```text
Ada sees Ben
Ben sees Ada
Ben reads: Hello Ben!
Ada knows that it has arrived
```

Between the second and the third line the two have agreed on keys. The core confirms a message only after `on_event` has
returned.

## The life of a node

1. **Create it.** Fill in a `btm_config`, allocate `btm_node_size()` bytes, aligned to 8, and call `btm_init`.
2. **Report connections.** `btm_link_up` when a connection is ready, `btm_link_down` when it has ended. You choose the
   number of the link, from 0 to `BTM_MAX_LINKS - 1`.
3. **Pass on what arrives.** Each write and each notification goes to `btm_link_rx` as it is.
4. **Keep the clock going.** `btm_tick` returns after how many milliseconds it wants to be called again.
5. **Send what is waiting.** `btm_link_next` gives you the next frame for a link, or 0 if there is none.

After everything that happens, do steps 4 and 5. In this sketch the functions that begin with `my_` are yours:

```c
void after_anything(btm_node *node) {
    uint8_t frame[BTM_FRAME_MAX];
    size_t len;
    uint32_t wait = btm_tick(node);
    for (int i = 0; i < BTM_MAX_LINKS; i++)
        while (my_stack_has_room(i) &&
               (len = btm_link_next(node, i, frame)) > 0)
            my_stack_send(i, frame, len);
    my_timer_start(wait, after_anything);
}
```

Take a frame only when Bluetooth has room for it. What stays in the core can still be overtaken by something urgent, and
what you have taken counts as sent.

### What you give it

| In `btm_host` | What the core expects |
|---|---|
| `random` | Random bytes that nobody can guess, from the operating system or a hardware generator. All security depends on them. |
| `now` | Milliseconds from a clock that never goes back. It may overflow, and it should go on while the device sleeps. |
| `on_event` | Everything that happens: people, messages, progress, failures. |
| `read` | Only for large files: it supplies the bytes when you call `btm_send` without `data`. |

The pointers in an event are valid only until your callback returns. Inside the callback you may send, accept, publish
and ask. You must not call `btm_tick`, `btm_init` or the `btm_link_` functions there.

[btm.h](include/btm.h) describes every function and every event.

### Threads

A node belongs to one thread or one queue. Do all calls from there, also those that only read. The core has no global
variables that change, so several nodes in one program do not disturb each other.

## Memory

You choose the size of all tables when you compile. `-DBTM_SMALL` selects the profile for small boards.

| Profile | One node | Suits |
|---|---|---|
| default | 605,872 bytes | phones and computers: 12 connections, 512 people |
| `BTM_SMALL` | 13,616 bytes | microcontrollers: 2 connections, 8 people |

These settings change the size:

| Setting | Default, small | Bytes for each |
|---|---|---|
| `BTM_MAX_LINKS`, connections at once, at most 16 | 12, 2 | 27,820 or 3,316 |
| `BTM_MAX_PEERS`, people it remembers | 512, 8 | 356 or 200 |
| `BTM_MAX_SESSIONS`, encrypted conversations | 64, 3 | 232 |
| `BTM_MAX_TX`, messages being sent | 32, 2 | 480 or 256 |
| `BTM_SEEN`, packets it recognises as copies | 2,048, 48 | 8 or 4 |
| `BTM_PAST`, people who have left | 512, 4 | 32 |

With `-DBTM_MAX_LINKS=4 -DBTM_MAX_PEERS=64` a node takes 223,824 bytes. The sizes were measured with clang on a 64-bit
Mac. `btm_node_size()` tells you yours.

Use the same settings for the core and for every file that includes `btm.h`. Devices with different settings understand
each other. When the table of people is full, the nearest ones stay in it.

## What Bluetooth has to do

| Your platform code | Details |
|---|---|
| Search and be found | Both at the same time if the platform can do it. Advertise the service, and the first 8 digits of the ID as name. |
| Offer the service | One service with two characteristics: RX for writing, TX for notifications. No pairing. |
| Report a link | When the notifications are switched on. `initiator` is 1 on the side that has connected. |
| Say how much fits | `mtu` is the longest write or notification, from 20 to 512 bytes. Give 0 if the platform does not say, and the core measures it. |
| Keep frames whole | One frame is one write or one notification. A notification goes to one device only, not to all. |
| Close links | When `BTM_EV_LINK_CLOSE` asks for it, for example because two devices have connected twice. |

The UUIDs are in `btm.h`, and
[section 3 of the protocol](../docs/PROTOCOL.md#3-gatt-and-advertising) has the exact rules. Finished transports to look
at: [CoreBluetooth](../swift/Sources/BluetoothMessaging/CoreBluetoothTransport.swift) in Swift,
[Android](../android/src/main/kotlin/technology/tiny/bluetoothmessaging/BleTransport.kt) in Kotlin,
[BlueZ](../python/src/bluetooth_messaging/bluez.py) in Python and
[NimBLE](../arduino/src/btm_radio_nimble.cpp) in C++.

## What you have to store

- **The seed.** These 32 random bytes are the identity of the device. Create them once and keep them where the platform
  keeps secrets. Whoever has them can speak in your name, and whoever loses them becomes somebody new. Never run two
  nodes with the same seed at the same time.
- **The time.** Set `unix_time` if the device has a clock. Others can then tell your new packets from old recordings.
- **Messages.** The core keeps none. If your program ends before `BTM_EV_DELIVERED`, send the message again the next time.
- **The last transfer numbers.** If the recipient restarts at the moment when a confirmation gets lost, the same message
  appears a second time after the restart. Compare `peer` and `xfer` with the messages you have already stored.

Set topics, channel keys and `btm_set_wide` again after each `btm_init`.

## Testing

```sh
make hello     # the program above, exactly as printed
make test      # everything, takes several minutes
make measure   # large networks, simulated
```

`make test` uses the address and undefined behaviour sanitizers of clang or gcc, and runs most tests in both profiles.
Two tests run without the sanitizers: the one with hundreds of devices, and the one that lets both profiles talk to each
other.

`make measure` simulates up to 300 devices that share the air as slowly as real radios do. It leaves out radio
interference and the time that connecting takes, see [tests/scale.c](tests/scale.c).
[Results](../docs/STATUS.md#in-simulation).

To port the core, start with two nodes in memory as above, then put your Bluetooth code in the place of `carry`.
