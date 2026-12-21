/* What the library needs from the board and from its Bluetooth stack. Internal. */
#ifndef BTM_PORT_H
#define BTM_PORT_H
#include "btm_queue.h"
#include "core/include/btm.h"

/* ---- The board: btm_platform_*.cpp ---- */
namespace btm_platform {
/* Called before everything else. Returns NULL or what is wrong. */
const char *prepare_memory();
/* Bytes from the hardware generator. Waits until there are enough: going on without would give keys away. */
void random(uint8_t *buf, size_t len);
/* Reads the identity from flash, creating it on the first start. Returns NULL or what went wrong. */
const char *load_seed(uint8_t seed[BTM_SEED_LEN]);
/* Calls btm_radio::step again and again, in a thread of its own. */
void start_radio_thread();
}

/* ---- The Bluetooth stack: btm_radio_*.cpp ---- */
enum { BTM_REC_FRAME = 0, BTM_REC_UP = 0x10, BTM_REC_DOWN = 0x20 }; /* high half of an inbox tag; the low half is the link */

struct BtmBuffers {
    BtmQueue<BTM_INBOX> inbox;   /* what happened on the links, in order. An UP record carries the largest frame, 2 bytes */
    BtmQueue<BTM_OUTBOX> outbox; /* frames to send, tagged with the link */
    uint8_t frame[BTM_RADIO_FRAME]; /* the one that the core is working on */
    struct Outgoing { uint8_t used; uint32_t transfer; uint8_t data[BTM_SEND_MAX]; };
    Outgoing out[BTM_MAX_TX]; /* the core reads a message from here until it is delivered */
#if defined(ARDUINO_ARCH_MBED)
    /* The radio thread needs about 1050 bytes of stack, or 1300 with full-length frames. */
    alignas(8) unsigned char radio_stack[BTM_RADIO_FRAME > 150 ? 2048 : 1248];
#endif
};
extern BtmBuffers &btm_buffers;
/* Each link can have one UP and one DOWN in the inbox. Frames leave room for them, so they never get lost. */
enum { BTM_INBOX_KEEP = BTM_MAX_LINKS * (3 + 2 + 3) };

namespace btm_radio {
const char *begin();                 /* switch Bluetooth on; returns NULL or what went wrong */
const char *advertise(const char *short_id); /* become visible; the text must stay valid */
bool ready();                        /* send() can take another frame */
void send(int link, const uint8_t *frame, size_t len);
void released(int link);             /* the core has dealt with the end of this link: its number is free again */
void close(int link);                /* end this link; a BTM_REC_DOWN follows */
void spare(int link);                /* this link is of no use: end it after a minute if its place is needed */
void step(uint32_t wait_ms);         /* one round of work, waiting at most wait_ms for something to happen */
}
#endif
