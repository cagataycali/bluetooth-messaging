/*
 * btm - Bluetooth messaging core.
 *
 * A mesh messaging protocol with no I/O and no allocation of its own: you feed
 * it bytes that arrived on a Bluetooth link and it tells you which bytes to send.
 * The same C99 source runs on iOS, macOS, Linux, Android, in browsers (WASM) and
 * on Arduino. docs/PROTOCOL.md describes the wire format.
 *
 * Threading: a node is not thread-safe; call it from one thread or queue.
 * Callbacks: inside on_event you may call btm_send, btm_accept, btm_reject,
 * btm_cancel, btm_publish, btm_datagram, btm_subscribe and the getters. You must
 * not call btm_tick, btm_link_*, btm_init.
 */
#ifndef BTM_H
#define BTM_H
#include "../../btm_board.h" /* added by arduino/sync.sh */
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

#define BTM_VERSION "0.2.0"

/* ---- Capacity. Override with -D. Defaults suit phones and computers; the
 * small profile suits microcontrollers with about 64 KB of RAM. ---- */
#if defined(BTM_SMALL) || (defined(ARDUINO) && !defined(BTM_LARGE))
#define BTM_DEF(big, small) small
#else
#define BTM_DEF(big, small) big
#endif
#ifndef BTM_MAX_LINKS
#define BTM_MAX_LINKS BTM_DEF(12, 2)
#endif
#ifndef BTM_MAX_PEERS
#define BTM_MAX_PEERS BTM_DEF(512, 8)
#endif
#ifndef BTM_MAX_SESSIONS
#define BTM_MAX_SESSIONS BTM_DEF(64, 3)
#endif
#ifndef BTM_MAX_HANDSHAKES
#define BTM_MAX_HANDSHAKES BTM_DEF(8, 2)
#endif
#ifndef BTM_MAX_TX
#define BTM_MAX_TX BTM_DEF(32, 2)
#endif
#ifndef BTM_MAX_RX
#define BTM_MAX_RX BTM_DEF(32, 2)
#endif
#ifndef BTM_SEEN
#define BTM_SEEN BTM_DEF(2048, 48)
#endif
#ifndef BTM_DONE /* finished transfers of all peers that are remembered, see BTM_EV_MESSAGE */
#define BTM_DONE BTM_DEF(256, 8)
#endif
#ifndef BTM_MAX_NEAR /* neighbours remembered per peer, for drawing the network */
#define BTM_MAX_NEAR BTM_DEF(12, 4)
#endif
#ifndef BTM_WINDOW /* chunks in flight per transfer: a multiple of 8, at most 64 */
#define BTM_WINDOW BTM_DEF(64, 8)
#endif
#ifndef BTM_CTRL_QUEUE /* bytes queued per link, high and low priority */
#define BTM_CTRL_QUEUE BTM_DEF(8192, 1100)
#endif
#ifndef BTM_BULK_QUEUE
#define BTM_BULK_QUEUE BTM_DEF(16384, 1030)
#endif
#ifndef BTM_MAX_SUBS
#define BTM_MAX_SUBS BTM_DEF(32, 4)
#endif
#ifndef BTM_MAX_CHANNELS
#define BTM_MAX_CHANNELS BTM_DEF(16, 2)
#endif
#ifndef BTM_TREES /* 1: learn one path per sender instead of sending everything over every link */
#define BTM_TREES BTM_DEF(1, 0)
#endif
#ifndef BTM_RECENT /* publications kept for a few seconds to repair such a path */
#define BTM_RECENT BTM_DEF(16, 0)
#endif
#ifndef BTM_PAST /* peers and authors that left and whose old packets are recognised as recordings */
#define BTM_PAST BTM_DEF(512, 4)
#endif
#ifndef BTM_URGENT_QUEUE /* bytes queued per link for urgent publications; 0: they use the high priority queue */
#define BTM_URGENT_QUEUE BTM_DEF(2048, 0)
#endif

#define BTM_ID_LEN 16
#define BTM_SEED_LEN 32
#define BTM_KEY_LEN 32
#define BTM_PACKET_MAX 511
#define BTM_FRAME_MAX 512  /* largest GATT write or notification */
#define BTM_FRAME_MIN 20   /* ATT payload every Bluetooth LE device supports */
#define BTM_NAME_MAX 32    /* peer display name, bytes */
#define BTM_MIME_MAX 39
#define BTM_FILE_MAX 63
#define BTM_TOPIC_MAX 63
#define BTM_PUBLISH_MAX 320  /* bytes of data in one btm_publish */
#define BTM_DATAGRAM_MAX 440 /* bytes of data in one btm_datagram */

/* GATT layout shared by every transport. */
#define BTM_SERVICE_UUID "DEEA7EB2-D4B1-4386-BFD9-FF5F948EBB5B"
#define BTM_RX_UUID "D69CB6C8-0F90-4021-8CCB-FFE38E88DB42" /* central writes */
#define BTM_TX_UUID "7081A1BA-C1A4-4695-9877-924F7222F23B" /* peripheral notifies */

/* A peer's address. It is a hash of the peer's public keys, so nobody can claim
 * an ID without holding the matching private keys. */
typedef struct { uint8_t b[BTM_ID_LEN]; } btm_id;

typedef enum {
    BTM_TEXT = 1, BTM_IMAGE = 2, BTM_VIDEO = 3, BTM_AUDIO = 4, BTM_FILE = 5, BTM_DATA = 6
} btm_kind;

enum { /* capability bits carried in announcements */
    BTM_CAP_RELAY = 1,  /* forwards packets for others */
    BTM_CAP_MEDIA = 2,  /* accepts large transfers */
    BTM_CAP_SENSOR = 4, /* embedded device that mostly publishes */
    BTM_CAP_DIALS = 8   /* can accept few incoming connections: of two links to this node, keep
                           the one it opened itself */
};

typedef enum {
    BTM_OK = 0,
    BTM_ERR_ARG = -1,
    BTM_ERR_FULL = -2,     /* a fixed-size table is full; try again later */
    BTM_ERR_TOO_BIG = -3,
    BTM_ERR_NOT_FOUND = -4,
    BTM_ERR_NO_SESSION = -5 /* handshake started; try again shortly */
} btm_result;

typedef enum {
    BTM_REASON_NONE = 0,
    BTM_REASON_REJECTED = 1,
    BTM_REASON_CANCELLED = 2,
    BTM_REASON_TIMEOUT = 3,
    BTM_REASON_UNKNOWN = 4, /* the other side lost the transfer, e.g. it restarted */
    BTM_REASON_BUSY = 5,    /* internal: receiver is full, the sender retries */
    BTM_REASON_READ = 6     /* the read callback failed */
} btm_reason;

typedef enum {
    BTM_EV_PEER_UP = 1,  /* peer, name, caps, hops: a peer became reachable */
    BTM_EV_PEER_UPDATE,  /* same fields: its name, caps, distance or neighbours changed */
    BTM_EV_PEER_DOWN,    /* peer */
    BTM_EV_SESSION,      /* peer: end-to-end encryption is established */
    BTM_EV_MESSAGE,      /* peer, xfer, kind, mime, name, data, len: complete small message.
                            The sender gets DELIVERED only after this callback has returned. If you could
                            not keep the message, call btm_reject inside the callback and the sender gets
                            FAILED. A confirmation can get lost, and then the sender repeats the message;
                            it is recognised and you do not see it again, as long as no more than 63
                            later messages by that sender or BTM_DONE messages by anybody have arrived. */
    BTM_EV_OFFER,        /* peer, xfer, kind, mime, name, size, accepted: if accepted is 0,
                            call btm_accept or btm_reject now or later */
    BTM_EV_CHUNK,        /* peer, xfer, offset, data, len: store data at offset; chunks may
                            arrive out of order but never twice. If you cannot store it, call
                            btm_cancel(peer, xfer, 0) inside the callback: the sender gets FAILED */
    BTM_EV_RECEIVED,     /* peer, xfer, kind, size, mime, name: all chunks were delivered. The sender gets
                            DELIVERED after this callback, or FAILED if you call btm_cancel inside it */
    BTM_EV_PROGRESS,     /* peer, xfer, offset (bytes acknowledged), size: outgoing transfer */
    BTM_EV_DELIVERED,    /* peer, xfer, size: the recipient confirmed the whole message */
    BTM_EV_FAILED,       /* peer, xfer, reason, outgoing */
    BTM_EV_PUBLISH,      /* peer, name, topic, data, len, encrypted, channel_key, urgent, time. The name is
                            empty if we know the author only from the keys in this publication */
    BTM_EV_DATAGRAM,     /* peer, data, len */
    BTM_EV_LINK_PEER,    /* link, peer: who is at the other end of a link */
    BTM_EV_LINK_CLOSE,   /* link, peer: a redundant second link, one that has died without Bluetooth
                            noticing, one from which no frame was taken for 30 seconds although some
                            are waiting, or one whose other end never said who it is. The transport should
                            close it. If it cannot, because the other side has opened it, it should
                            forget it: call btm_link_down, and btm_link_up if frames arrive again */
    BTM_EV_LINK_VERSION, /* link, version: the neighbour there speaks another version of the wire format
                            (1: library 0.1, 2: library 0.2), so one of the two needs an update. The link
                            stays open and quiet; closing it would only make both connect again. Close it
                            if you need the place, and wait some minutes before you connect again. */
    BTM_EV_PASSED        /* xfer, offset, peer, link: one more neighbour got a publication of ours that had
                            waited for it, offset of them by now. xfer is what btm_publication returned */
} btm_event_type;

/* Pointers are valid only during the callback. Unused fields are zero; strings are never NULL. */
typedef struct {
    btm_event_type type;
    btm_id peer;
    int32_t link;
    uint32_t xfer;
    uint8_t kind, hops, reason, outgoing, accepted, encrypted;
    uint16_t caps;
    uint64_t size, offset;
    const uint8_t *data;
    uint32_t len;
    const char *name, *mime, *topic;
    const uint8_t *channel_key; /* PUBLISH: which of our channel keys opened it, 32 bytes, or NULL */
    uint32_t time;              /* PUBLISH: seconds since 1970 when it was sent, by the author's clock, or 0 */
    uint8_t urgent;             /* PUBLISH: the author used BTM_URGENT */
    uint8_t version;            /* LINK_VERSION */
} btm_event;

typedef struct {
    void *user;
    /* Cryptographically secure random bytes. Security depends on this. */
    void (*random)(void *user, uint8_t *buf, size_t len);
    /* Milliseconds from any monotonic clock; may wrap. It should go on while the device sleeps: after a
     * pause btm_tick announces us at once and gives everybody ten seconds to be heard again. */
    uint32_t (*now)(void *user);
    void (*on_event)(void *user, const btm_event *ev);
    /* Source of outgoing message bytes when btm_send got data == NULL. Copy exactly
     * len bytes from offset into buf and return 0, or nonzero to fail the transfer.
     * It can be asked for the same range again until DELIVERED or FAILED. */
    int (*read)(void *user, uint32_t xfer, uint64_t offset, uint8_t *buf, uint32_t len);
} btm_host;

typedef struct {
    btm_host host;
    uint8_t seed[BTM_SEED_LEN]; /* the private identity: random, stored securely, kept forever */
    const char *name;           /* shown to other peers */
    uint16_t caps;              /* BTM_CAP_*; without BTM_CAP_RELAY nothing is forwarded */
    uint8_t ttl;                /* maximum hops, 1-127; 0 means 30. Better leave it at 0: others are not
                                   loaded more by it, because every packet passes every device only once */
    uint32_t announce_ms;       /* 0 means 30000; longer by itself with more than 120 peers */
    uint32_t timeout_ms;        /* fail a transfer after this long without progress; 0 means 120000 */
    uint32_t auto_accept;       /* accept incoming transfers up to this size without asking */
    uint32_t unix_time;         /* seconds since 1970 right now, or 0 if this device has no clock (a
                                   time before June 2025 counts as none). It is
                                   signed into announcements and publications so that others can tell them
                                   from recordings. Nothing has to be stored for this. Without a clock
                                   recordings from before a restart can be mistaken for new packets. */
} btm_config;

typedef struct {
    btm_id id;
    uint8_t sign_key[32]; /* Ed25519 public key */
    uint8_t dh_key[32];   /* X25519 public key */
    char name[BTM_NAME_MAX + 1];
    uint16_t caps;
    uint8_t hops;         /* 0 = directly connected */
    uint8_t secure;       /* a session is established */
    uint32_t age_ms;      /* since its last announcement */
} btm_peer;

typedef struct {
    uint32_t rx_packets, tx_packets, forwarded, duplicates, dropped_queue, dropped_invalid,
        frames_lost, retransmits, handshakes;
} btm_stats;

typedef struct btm_node btm_node;

size_t btm_node_size(void); /* bytes to allocate, 8-byte aligned */
int btm_init(btm_node *n, const btm_config *cfg);
void btm_wipe(btm_node *n); /* erase keys */

void btm_self(const btm_node *n, btm_peer *out);
int btm_set_name(btm_node *n, const char *name);
/* What happens to a private message that gets no answer. Usually it is repeated on the usual way and over one
 * other neighbour, the next one each time, in case somebody on the way does not pass it on; so after some
 * repetitions without an answer every neighbour may have had it. With on = 1 it is repeated over all of them
 * at once, which finds a way around broken or hostile devices more often and sooner. Whoever gets a message or
 * passes it on can see our ID and that of the addressee, so who writes to whom, but not the content. If
 * the addressee is a neighbour, only on = 1 shows this to others. If we know no way to it, a message goes to
 * all neighbours in either case. Off after btm_init; not stored. */
void btm_set_wide(btm_node *n, int on);
void btm_id_from_seed(const uint8_t seed[BTM_SEED_LEN], btm_id *out);
void btm_id_hex(const btm_id *id, char out[33]);
int btm_id_parse(const char *hex, btm_id *out);

/* ---- Transport side ---- */

/* A link came up. link is any index in [0, BTM_MAX_LINKS) that is not in use.
 * initiator: 1 if we are the central that connected, 0 if we are the peripheral.
 * mtu: largest write or notification we can send, or 0 if the platform does not
 * say; the core then measures it. */
int btm_link_up(btm_node *n, int link, int initiator, int mtu);
void btm_link_down(btm_node *n, int link);
/* One received write or notification. */
void btm_link_rx(btm_node *n, int link, const uint8_t *data, size_t len);
/* Next frame to send on link, or 0. buf must hold BTM_FRAME_MAX bytes. Call it
 * again whenever the Bluetooth stack can take more. */
size_t btm_link_next(btm_node *n, int link, uint8_t *buf);
int btm_link_pending(const btm_node *n, int link);
/* The peer at the other end; BTM_ERR_NOT_FOUND until it has announced itself. */
int btm_link_peer(const btm_node *n, int link, btm_id *out);
/* What is going on at a link, to find out why something does not arrive. */
typedef struct {
    btm_id peer;        /* all zero while known is 0 */
    uint8_t known;      /* the peer has proved who it is */
    uint8_t initiator;  /* as given to btm_link_up */
    uint8_t spare;      /* another link to the same peer is in use; this one only receives */
    uint8_t doubt;      /* questions to the peer without an answer since the last one; 10: the link is dead */
    uint16_t mtu;
    uint32_t age_ms;    /* since btm_link_up */
    uint32_t heard_ms;  /* since the last frame arrived */
    uint32_t waiting;   /* bytes queued for this link in the core */
} btm_link_info;
int btm_link_get(const btm_node *n, int link, btm_link_info *out);
/* Drive timers. Returns the milliseconds until it should be called again. */
uint32_t btm_tick(btm_node *n);

/* ---- Application side ---- */

/* Send a message of any size, encrypted end to end, with delivery confirmation.
 * data must stay valid until DELIVERED or FAILED; pass NULL to use host.read.
 * The peer need not be reachable yet. timeout_ms: 0 uses the configured default. */
int btm_send(btm_node *n, const btm_id *to, btm_kind kind, const char *mime, const char *name,
             const uint8_t *data, uint64_t size, uint32_t timeout_ms, uint32_t *xfer);
int btm_accept(btm_node *n, const btm_id *from, uint32_t xfer);
int btm_reject(btm_node *n, const btm_id *from, uint32_t xfer);
/* Stop an outgoing (outgoing = 1) or incoming transfer. */
int btm_cancel(btm_node *n, const btm_id *peer, uint32_t xfer, int outgoing);
/* One small encrypted packet with no retransmission. BTM_ERR_FULL means that it was not sent because
 * the queue is full or no link is up. With bulk = 1 it waits behind everything else, and BTM_ERR_FULL
 * means the radio cannot keep up: skip or shrink the next video frame. */
int btm_datagram(btm_node *n, const btm_id *to, const uint8_t *data, size_t len, int bulk);

/* Publish to everyone in the mesh. Signed by us; readable by all unless
 * channel_key is given, in which case only holders of that key can read it.
 * BTM_OK also if nobody is connected; BTM_ERR_FULL if all queues were full and nothing was sent.
 * Relays pass on about one publication a second for each author after a burst of some, and of
 * topics under "live/" one speaker at a time. */
int btm_publish(btm_node *n, const char *topic, const uint8_t *data, size_t len,
                const uint8_t channel_key[BTM_KEY_LEN]);
/* The same with options. Returns to how many neighbours it was handed, or a negative btm_result. Only those count
 * that have shown who they are and that they can read it: not a link that came up a moment ago, one to
 * another version of this library, or one that has stopped answering. To such links it goes as soon as the
 * neighbour shows itself within the next minute, and an urgent one also as soon as a full queue has room;
 * each time BTM_EV_PASSED brings the new number. Handed over means queued for a working link, not read.
 * An urgent publication, e.g. a call for help, overtakes everything
 * else on its way; each author can send three at once and then one every 20 seconds, and further ones
 * travel like ordinary ones. */
enum {
    BTM_WITH_KEYS = 2, /* include our public keys (64 bytes), so that even those can read it who never heard
                          of us. Done by itself where it fits, except for topics under "live/" */
    BTM_URGENT = 4     /* implies BTM_WITH_KEYS */
};
#define BTM_URGENT_MAX 240 /* this much data always fits into one with options */
int btm_publish_flags(btm_node *n, const char *topic, const uint8_t *data, size_t len,
                      const uint8_t channel_key[BTM_KEY_LEN], int flags);
/* The number of our newest publication, right after btm_publish_flags has returned. See BTM_EV_PASSED. */
uint32_t btm_publication(const btm_node *n);
/* Key expressions as in Zenoh: "*" matches one level, "**" any number of levels. */
int btm_subscribe(btm_node *n, const char *pattern);
int btm_unsubscribe(btm_node *n, const char *pattern);
int btm_topic_match(const char *pattern, const char *topic);
int btm_add_channel(btm_node *n, const uint8_t key[BTM_KEY_LEN]);
int btm_remove_channel(btm_node *n, const uint8_t key[BTM_KEY_LEN]);

int btm_peers(const btm_node *n, btm_peer *out, int max); /* returns how many were written */
int btm_peer_get(const btm_node *n, const btm_id *id, btm_peer *out);
/* Who a peer is directly connected to, as far as we know those devices too; of = NULL means us.
 * Together with btm_peers this is the map of the whole network. Returns how many were written. */
int btm_neighbors(const btm_node *n, const btm_id *of, btm_id *out, int max);
void btm_get_stats(const btm_node *n, btm_stats *out);

/* ---- Finding each other ----
 * Bluetooth tells roughly how near a device is but not in which direction. So peers that
 * want to be found send each other this small datagram: the position from their own GPS,
 * which needs no internet, plus how strongly they receive the other side. */
#define BTM_POSITION_LEN 15
typedef struct {
    uint8_t has_position, has_signal;
    uint8_t stop;          /* the sender no longer shares */
    double lat, lon;       /* WGS 84 degrees */
    float accuracy_m;      /* 68% radius, at most 6553 m */
    uint16_t age_s;        /* how old the position is */
    int8_t rssi;           /* signal of the receiver of this message, as the sender hears it, in dBm */
} btm_position;
void btm_position_encode(const btm_position *p, uint8_t out[BTM_POSITION_LEN]);
int btm_position_decode(const uint8_t *data, size_t len, btm_position *out); /* BTM_ERR_ARG if it is something else */
/* Great-circle distance in metres and initial bearing in degrees clockwise from true north. */
void btm_direction(double lat1, double lon1, double lat2, double lon2, double *distance_m, double *bearing_deg);
/* Very rough distance for a signal strength: walls and bodies easily change it threefold. */
double btm_signal_distance(int rssi);

/* ---- Live streams: push-to-talk voice, small video, text as it is typed ----
 * A stream is a run of small packets, each sent with btm_datagram to one peer or with btm_publish
 * to everyone. Lost packets are not repeated: late speech is useless. Payloads by codec:
 *   BTM_CODEC_OPUS   one to three Opus packets of 20 ms, mono, each preceded by its length (1 byte)
 *   BTM_CODEC_H264   a piece of one access unit in Annex B form; key frames include SPS and PPS
 *   BTM_CODEC_TEXT   the complete text typed so far, UTF-8, replacing the previous packet's
 *   BTM_CODEC_CONTROL one byte: 1 = "please send a key frame" for the stream with this number */
enum { BTM_CODEC_CONTROL = 0, BTM_CODEC_OPUS = 1, BTM_CODEC_H264 = 2, BTM_CODEC_TEXT = 3 };
enum {
    BTM_STREAM_START = 1, /* first packet */
    BTM_STREAM_END = 2,   /* last packet; send it three times, it may carry no data */
    BTM_STREAM_KEY = 4,   /* belongs to a video key frame */
    BTM_STREAM_MORE = 8   /* the frame continues in the next packet */
};
#define BTM_STREAM_HEADER 8
#define BTM_STREAM_MAX 312 /* data per packet, so that it also fits btm_publish */
typedef struct {
    uint8_t codec, flags;
    uint16_t stream; /* random number chosen by the sender for each stream */
    uint16_t seq;    /* counts packets from 0 and wraps */
    const uint8_t *data;
    uint32_t len;
} btm_stream_packet;
/* out needs BTM_STREAM_HEADER + len bytes. Returns the size, or a negative btm_result. */
int btm_stream_encode(const btm_stream_packet *p, uint8_t *out);
/* out->data points into data. BTM_ERR_ARG if this is not a stream packet. */
int btm_stream_decode(const uint8_t *data, size_t len, btm_stream_packet *out);

/* Jitter buffer: puts packets of one stream back in order and absorbs uneven arrival. Push packets
 * as they arrive, pop one per packet duration. Plain memory, no pointers inside. */
#define BTM_JITTER_SLOTS 32
typedef struct {
    uint16_t next, highest, len[BTM_JITTER_SLOTS];
    uint8_t started, playing, depth, ended, have[BTM_JITTER_SLOTS], flags[BTM_JITTER_SLOTS];
    uint8_t data[BTM_JITTER_SLOTS][BTM_STREAM_MAX];
} btm_jitter;
/* depth: packets to collect before playing starts, e.g. 3 for 60 ms packets. */
void btm_jitter_init(btm_jitter *j, int depth);
void btm_jitter_push(btm_jitter *j, const btm_stream_packet *p);
enum {
    BTM_JITTER_WAIT = -1, /* still collecting, or ran dry: play silence and ask again */
    BTM_JITTER_LOST = -2, /* this packet is missing: conceal it */
    BTM_JITTER_DONE = -3  /* the stream has ended and everything was played */
};
/* Returns the length copied to out (room for BTM_STREAM_MAX bytes) or one of the codes above. */
int btm_jitter_pop(btm_jitter *j, uint8_t *out, uint8_t *flags);

#ifdef __cplusplus
}
#endif
#endif
