/* Bluetooth messaging core. See include/btm.h for the API and docs/PROTOCOL.md for the format. */
#include "../include/btm.h"
#include "btm_noise.h"
#include "monocypher/monocypher-ed25519.h"
#include "monocypher/monocypher.h"
#include <string.h>

#if BTM_WINDOW % 8 || BTM_WINDOW > 64 || BTM_WINDOW < 8
#error "BTM_WINDOW must be a multiple of 8 between 8 and 64"
#endif
#if BTM_MAX_LINKS > 16
#error "BTM_MAX_LINKS must be at most 16"
#endif

/* ---- Wire constants ---- */
enum { VERSION = 2 };
enum { P_ANNOUNCE = 1, P_PUBLISH = 2, P_HANDSHAKE = 3, P_DATA = 4, P_BULK = 5, P_RESET = 6, P_SEEK = 7 };
/* Added to HANDSHAKE, DATA or RESET: for one device, but everybody passes it on, like a publication. Meant
 * for a second try when no receipt comes. Relays and receivers honour it; nothing here sends it yet, because
 * it shows more devices who writes to whom. The MAC of DATA covers the bit, so the sender has to seal again. */
enum { P_WIDE = 8 };
enum { D_OFFER = 1, D_CHUNK = 2, D_ACK = 3, D_CANCEL = 4, D_DATAGRAM = 5 };
enum { ACK_PENDING = 0, ACK_ACTIVE = 1, ACK_DONE = 2 };
enum { F_FIRST = 0x80, F_LAST = 0x40, F_CTRL = 0x20, F_SEQ = 0x1f };
enum { C_PROBE = 1, C_PROBE_OK = 2, C_HELLO = 3, C_HAVE = 4, C_WANT = 5, C_PRUNE = 6 };
enum { SPEAKS_TREES = 1, NO_TREES = 2 }; /* what we know of a neighbour; 0: nothing yet */
enum { EXT_TIMED = 1, EXT_ECHO = 2 }; /* flags in announcements */
enum { PUB_CHANNEL = 1, PUB_KEYS = 2, PUB_URGENT = BTM_URGENT, PUB_LIVE = 8, PUB_TIME = 16, PUB_KEPT = 32, PUB_OTHER = 64 | 128 }; /* in publications */
enum {
    HDR_B = 22,                  /* ver|type, hops left, id(4), src(16) */
    HDR_U = 38,                  /* + dst(16) */
    HDR_S = HDR_U + 8,           /* + session tag(4), counter(4) */
    MAC = 16,
    SIG = 64,
    PLAIN_MAX = BTM_PACKET_MAX - HDR_S - MAC, /* 449 */
    CHUNK_MAX = PLAIN_MAX - 9,                /* 440 */
    OFFER_HDR = 19,
    ACK_LEN = 19,
    HS_MSG_MAX = 128,
    NONCE = 8,
    EXT = 7,                     /* flags, reach, interval, stamp(4); then the echoed nonce if EXT_ECHO */
    WHO = 6                      /* leading ID bytes that stand for a peer between neighbours */
};
enum { CTRL = 0, BULK = 1, FIRST = 2, QUEUES = BTM_URGENT_QUEUE ? 3 : 2 }; /* FIRST: calls for help, up to a quarter of the bytes */
enum { TX_OFFER = 1, TX_SENDING = 2 };

#define HS_RETRY_MS 2000u
#define HS_TRIES 6
#define REKEY_MS (6u * 3600u * 1000u)
#define ACK_DELAY_MS 30u
#define RTO_MIN 400u
#define RTO_MAX 8000u
#define PUMP_LOW (BTM_BULK_QUEUE / 2 < 2560 ? BTM_BULK_QUEUE / 2 : 2560)
static const uint16_t PROBES[] = {512, 244, 182, 100};
#define N_PROBES 4
#define ANNOUNCED_NEAR 12
#define REACH 30            /* hops a packet travels if the host does not say */
#define PER_PEER_MS 250u    /* together all nodes send at most four regular announcements per second */
#define QUICK_MS 3000u      /* shortest time between two announcements */
#define QUICK_MAX 3         /* this many in a row; then one per regular interval */
#define SMALL_NET 16        /* up to here speed matters more than saving packets */
#define WANT_MS 400u        /* how long to wait for the usual path before asking another neighbour */
#define RECENT_MS 10000u
#define SEEKS BTM_DEF(8, 2)
#define SEEK_MS 5000u       /* ask at most this often where somebody is */
#define DEAD 10             /* so many questions without an answer, 3 s apart, and a link is dead */
#define TOO_OLD 3600u              /* seconds: older announcements are recordings */
#define TOO_OLD_PUB (96u * 3600u)  /* publications may have been carried around for some days */
#define CLOCKS_DIFFER 300u         /* seconds: a time farther ahead than this comes from a wrong clock */
#define OLDEST_CLOCK 1750000000u   /* June 2025; a clock that shows less has never been set */
#define URGENT_PACKET 500
#define OWN BTM_DEF(4, 1)
#define OWN_MS 60000u       /* so long they wait for neighbours that have not shown themselves yet */
#define LIVE_ROOM 2048u     /* voice for everybody waits behind at most this much */

#define PER_AUTHOR BTM_DEF(1, 0) /* limits for each author too, not only for each link */
typedef BTM_DEF(uint64_t, uint32_t) seen_t;

/* ---- State ---- */
typedef struct { uint16_t head, len; } ring_t;
typedef struct { uint32_t at, spent; } bucket_t; /* bytes used of an allowance that refills with time */

typedef struct {
    uint8_t up, initiator, has_peer, dup; /* dup: a spare link to a peer, it only receives */
    uint8_t doubt, begs;       /* how often we asked whether it is still alive, and how often the peer did */
    uint8_t version;           /* not 0: the neighbour speaks this other version, so leave the link alone */
    uint32_t heard, doubt_at, begged_at;
    uint32_t taken_at;         /* when the host last took a frame, or had none to take */
    uint8_t tx_seq, rx_seq, rx_active, probe_next, probe_rounds, hellos;
    uint8_t trees, broken;     /* see tree_silent; how often it did not give what it said it has */
    uint32_t told_at;          /* first HAVE to this neighbour */
    uint8_t hello, asked, answer, gossip, owes, turn, probing; /* hello: send our nonce; asked: theirs arrived */
    uint16_t mtu, probe_ok, rx_len, tx_len, tx_off, owe_pos, half; /* half: see tree_frame */
    uint32_t probe_at, since, hello_at, answer_at, gossip_at;
    btm_id peer;
    uint8_t nonce[NONCE], theirs[NONCE];
    ring_t q[QUEUES];
#if BTM_URGENT_QUEUE
    int16_t credit;            /* above 0: an urgent packet may go before the others */
#endif
    bucket_t posts, calls, strangers, asks, announced; /* what this neighbour may make us pass on */
    uint32_t reset_at;
    uint8_t rx_buf[BTM_PACKET_MAX], tx_buf[BTM_PACKET_MAX];
    uint8_t ctrl[BTM_CTRL_QUEUE], bulk[BTM_BULK_QUEUE];
#if BTM_URGENT_QUEUE
    uint8_t first[BTM_URGENT_QUEUE];
#endif
} link_t;

typedef struct {
    uint8_t used, hops;
    int8_t link; /* next hop, -1 unknown */
    uint8_t slow;              /* so many messages in a row were not answered at once, see answered */
    uint16_t caps;
    int8_t bad;                /* the link that led nowhere then */
    int8_t other;              /* the link last tried instead, or that an answer came over: see other_way */
    uint8_t proven;            /* 1: the latter */
    uint8_t via[2];            /* start of the ID of the neighbour that introduced it */
    uint32_t last, since;
    btm_id id;
    uint8_t ed[32], dh[32];
    char name[BTM_NAME_MAX + 1];
    uint8_t n_near, near[BTM_MAX_NEAR][4]; /* ID prefixes of its direct neighbours */
    uint8_t flags, reach, interval; /* from its announcement; see interval_pack */
    uint32_t stamp, ann_id;    /* newest signed time or number of its run; ID of its newest announcement */
    uint32_t old_stamp, old_id; /* the same of the run before */
    uint32_t around;           /* until then the way there over link bad is not to be trusted; 0: it is */
    uint32_t newest;           /* ID of its newest broadcast */
    uint64_t got;              /* bit i: broadcast newest - i arrived */
    uint32_t passed_at;
#if PER_AUTHOR
    uint32_t reset_at;
    bucket_t posts, calls;     /* what we pass on for it */
#endif
#if BTM_TREES
    uint8_t weak;              /* its newest publication came with few hops left: somebody cuts them short */
    uint8_t first, left;       /* link of the latest first copy; hops left for its announcement, 0: cannot pass it on */
    uint16_t lazy, tell, prune, pruned, owe; /* one bit per link, see "Trees" */
    uint8_t echo[NONCE], sig[SIG];           /* the rest of its announcement, to pass it on later */
#endif
} peer_t;

/* What we remember of authors who are not in the table, so that nobody can play back recordings of them. */
typedef struct { uint8_t used, flags, who[8], via[2]; uint32_t newest, stamp, ann_id; uint64_t got; } past_t;

/* A broadcast that a neighbour has and we do not. */
typedef struct {
    uint8_t used, asked, graft, who[WHO]; /* graft: we have it, but want that path from now on */
    int8_t link;
    uint16_t others;           /* links whose neighbours have it too */
    uint32_t id, at;
} want_t;

typedef struct {
    uint8_t used, initiator, msg3_len, ours; /* ours: our user has sent something to this peer */
    btm_id peer;
    uint32_t tag, born, last_used, reset_at;
    uint8_t ktx[32], krx[32];
    uint32_t ntx, rx_max, rx_win[4]; /* rx_max is the highest counter + 1 */
    uint32_t xfer;             /* newest message that arrived completely */
    uint64_t xfers;            /* bit i: message xfer - i arrived */
    uint8_t msg3[96];
} session_t;

typedef struct {
    uint8_t used, initiator, tries, msg_len, step;
    int8_t link; /* where it came from, -1 for our own */
    btm_id peer;
    uint32_t tag, retry_at, sent_at, since; /* since: when this peer first wrote to us */
    btm_noise ns;
    uint8_t msg[HS_MSG_MAX];
} hs_t;

typedef struct {
    uint8_t used, state, kind, rwnd, backoff, restarts;
    btm_id peer;
    uint32_t id;
    const uint8_t *data;
    uint64_t size;
    uint32_t nchunks, base, next;
    uint64_t acked, lost, rtx; /* bit i refers to chunk base + i */
    uint32_t sent[BTM_WINDOW];
    uint16_t cwnd, ssthresh;   /* sixteenths of a chunk */
    uint32_t srtt, rttvar, rto, recover_at, offer_at, progress_at, timeout;
    char mime[BTM_MIME_MAX + 1], name[BTM_FILE_MAX + 1];
} tx_t;

typedef struct {
    uint8_t used, kind, accepted, since_ack, ack_pending;
    btm_id peer;
    uint32_t id;
    uint64_t size;
    uint16_t chunk;
    uint32_t nchunks, cum;
    uint64_t sack; /* bit i refers to chunk cum + 1 + i */
    uint32_t ack_at, last_rx;
    int8_t link;               /* where its latest packet came from */
    char mime[BTM_MIME_MAX + 1], name[BTM_FILE_MAX + 1];
} rx_t;

struct btm_node {
    btm_host host;
    btm_id id;
    uint8_t ed_sk[64], ed_pk[32], dh_sk[32], dh_pk[32], seen_key[32];
    char name[BTM_NAME_MAX + 1];
    uint16_t caps;
    uint8_t ttl;
    uint32_t announce_ms, timeout_ms, auto_accept;
    uint32_t packet_id, cast_id, clock, clock_at, next_xfer, announce_at, last_announce;
    uint32_t quick_at, seek_at, ticked_at;
    uint16_t grace;            /* milliseconds awake during which nobody expires, see woke_up */
    struct { uint32_t id, at; uint16_t len, wait, done; uint8_t gone, pkt[BTM_PACKET_MAX]; } own[OWN]; /* our newest publications, see own_pass */
    uint8_t own_pos;
    bucket_t unknown, live;    /* our packets to unknown places, voice for everybody */
    uint8_t speaker[8];        /* who is talking to everybody */
    uint32_t speaker_at;
    uint8_t timed, quick, spread, wide;
    uint8_t odd;               /* see compare_clocks */
    int8_t came;               /* link of the packet we are answering right now, or -1 */
    uint32_t run;              /* random number of this run */
    uint32_t pub_id;           /* ID of our newest publication */
    uint32_t handing;          /* the message the application is looking at right now */
    btm_id handing_to;
    uint16_t seen_pos, done_pos, past_pos, n_peers, n_wants, recent_pos;
    struct { btm_id id; uint32_t at; } seeks[SEEKS];
    btm_stats stats;
    link_t links[BTM_MAX_LINKS];
    peer_t peers[BTM_MAX_PEERS];
    session_t sessions[BTM_MAX_SESSIONS];
    hs_t hs[BTM_MAX_HANDSHAKES];
    tx_t tx[BTM_MAX_TX];
    rx_t rx[BTM_MAX_RX];
    seen_t seen[BTM_SEEN]; /* hash of each packet, with its hops left in the lowest byte */
    past_t past[BTM_PAST];
    struct { uint32_t peer, xfer; } done[BTM_DONE];
    char subs[BTM_MAX_SUBS][BTM_TOPIC_MAX + 1];
    struct { uint8_t used, key[BTM_KEY_LEN]; } channels[BTM_MAX_CHANNELS];
#if BTM_TREES
    want_t wants[BTM_MAX_PEERS];
    struct { uint16_t len; uint32_t at; uint8_t pkt[BTM_PACKET_MAX]; } recent[BTM_RECENT];
#endif
    uint8_t out[BTM_PACKET_MAX]; /* outgoing packet under construction */
    uint8_t pt[BTM_PACKET_MAX];  /* decrypted incoming payload, live during events */
};

/* ---- Helpers ---- */
static void put16(uint8_t *p, uint32_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
static void put32(uint8_t *p, uint32_t v) { put16(p, v); put16(p + 2, v >> 16); }
static void put64(uint8_t *p, uint64_t v) { put32(p, (uint32_t)v); put32(p + 4, (uint32_t)(v >> 32)); }
static uint32_t get16(const uint8_t *p) { return (uint32_t)p[0] | (uint32_t)p[1] << 8; }
static uint32_t get32(const uint8_t *p) { return get16(p) | get16(p + 2) << 16; }
static uint64_t get64(const uint8_t *p) { return get32(p) | (uint64_t)get32(p + 4) << 32; }
static int same(const btm_id *a, const btm_id *b) { return !memcmp(a->b, b->b, BTM_ID_LEN); }
static uint32_t now(const btm_node *n) { return n->host.now(n->host.user); }
/* Seconds since 1970, or without a clock the random number of this run. */
static uint32_t wall(const btm_node *n) { return n->timed ? n->clock + (now(n) - n->clock_at) / 1000 : n->clock; }
/* Wrap-safe: has time t been reached? */
static int due(uint32_t t_now, uint32_t t) { return (int32_t)(t_now - t) >= 0; }
static uint32_t rnd32(btm_node *n) { uint8_t b[4]; n->host.random(n->host.user, b, 4); return get32(b); }
static uint64_t shr(uint64_t v, uint32_t by) { return by >= 64 ? 0 : v >> by; }

static size_t bounded_len(const char *s, size_t max) {
    size_t i = 0;
    while (s && i < max && s[i]) i++;
    return i;
}
/* Copy at most max bytes without splitting a UTF-8 character; control bytes become '?'. */
static void copy_text(char *dst, const uint8_t *src, size_t len, size_t max) {
    if (len > max) {
        len = max;
        while (len && (src[len] & 0xC0) == 0x80) len--;
    }
    for (size_t i = 0; i < len; i++) dst[i] = (src[i] < 0x20 || src[i] == 0x7f) ? '?' : (char)src[i];
    dst[len] = 0;
}

static btm_event ev_new(btm_event_type t, const btm_id *peer) {
    btm_event e;
    memset(&e, 0, sizeof e);
    e.type = t;
    e.link = -1;
    if (peer) e.peer = *peer;
    e.name = e.mime = e.topic = "";
    return e;
}
static void emit(btm_node *n, const btm_event *e) {
    if (n->host.on_event) n->host.on_event(n->host.user, e);
}

static peer_t *peer_find(btm_node *n, const btm_id *id) {
    for (int i = 0; i < BTM_MAX_PEERS; i++)
        if (n->peers[i].used && same(&n->peers[i].id, id)) return &n->peers[i];
    return NULL;
}
static session_t *session_find(btm_node *n, const btm_id *id) {
    for (int i = 0; i < BTM_MAX_SESSIONS; i++)
        if (n->sessions[i].used && same(&n->sessions[i].peer, id)) return &n->sessions[i];
    return NULL;
}
static hs_t *hs_find(btm_node *n, const btm_id *id, int initiator, const uint32_t *tag) {
    for (int i = 0; i < BTM_MAX_HANDSHAKES; i++) {
        hs_t *h = &n->hs[i];
        if (h->used && h->initiator == initiator && same(&h->peer, id) && (!tag || h->tag == *tag)) return h;
    }
    return NULL;
}
static tx_t *tx_find(btm_node *n, const btm_id *id, uint32_t x) {
    for (int i = 0; i < BTM_MAX_TX; i++)
        if (n->tx[i].used && n->tx[i].id == x && same(&n->tx[i].peer, id)) return &n->tx[i];
    return NULL;
}
static rx_t *rx_find(btm_node *n, const btm_id *id, uint32_t x) {
    for (int i = 0; i < BTM_MAX_RX; i++)
        if (n->rx[i].used && n->rx[i].id == x && same(&n->rx[i].peer, id)) return &n->rx[i];
    return NULL;
}
static int has_transfer(btm_node *n, const btm_id *id) {
    for (int i = 0; i < BTM_MAX_TX; i++) if (n->tx[i].used && same(&n->tx[i].peer, id)) return 1;
    for (int i = 0; i < BTM_MAX_RX; i++) if (n->rx[i].used && same(&n->rx[i].peer, id)) return 1;
    return 0;
}

#define BIT(link) ((uint16_t)(1u << (link)))

/* ---- Link queues ---- */
static int take(bucket_t *b, uint32_t t, uint32_t rate, uint32_t burst, size_t len) {
    uint32_t gone = t - b->at, back = gone > burst * 1000 / rate ? burst : gone * rate / 1000;
    if (back >= b->spent) { b->spent = 0; b->at = t; }
    else { b->spent -= back; b->at += back * 1000 / rate; }
    if (b->spent + len > burst) return 0;
    b->spent += (uint32_t)len;
    return 1;
}

static uint8_t *ring_buf(link_t *l, int q, uint16_t *cap) {
#if BTM_URGENT_QUEUE
    if (q == FIRST) { *cap = BTM_URGENT_QUEUE; return l->first; }
#endif
    *cap = q == CTRL ? BTM_CTRL_QUEUE : BTM_BULK_QUEUE;
    return q == CTRL ? l->ctrl : l->bulk;
}
static void ring_copy_in(uint8_t *b, uint16_t cap, ring_t *r, const uint8_t *src, size_t len) {
    size_t tail = ((size_t)r->head + r->len) % cap, first = cap - tail;
    if (first > len) first = len;
    memcpy(b + tail, src, first);
    memcpy(b, src + first, len - first);
    r->len = (uint16_t)(r->len + len);
}
static void ring_copy_out(uint8_t *b, uint16_t cap, ring_t *r, uint8_t *dst, size_t len) {
    size_t first = (size_t)cap - r->head;
    if (first > len) first = len;
    memcpy(dst, b + r->head, first);
    memcpy(dst + first, b, len - first);
    r->head = (uint16_t)(((size_t)r->head + len) % cap);
    r->len = (uint16_t)(r->len - len);
}
static int enqueue(btm_node *n, int li, const uint8_t *pkt, size_t len, int q) {
    link_t *l = &n->links[li];
    uint16_t cap;
    uint8_t *b, hdr[2];
    if (!l->up || (l->dup && !n->spread)) return 0;
#if !BTM_URGENT_QUEUE
    if (q == FIRST) {
        q = CTRL;
        if (BTM_CTRL_QUEUE - l->q[q].len < (int)len + 2) l->q[q].len = 0; /* a call for help is worth more than what waits */
    }
#endif
    b = ring_buf(l, q, &cap);
    if ((size_t)cap - l->q[q].len < len + 2) {
        n->stats.dropped_queue++;
        return 0;
    }
    put16(hdr, (uint32_t)len);
    ring_copy_in(b, cap, &l->q[q], hdr, 2);
    ring_copy_in(b, cap, &l->q[q], pkt, len);
    n->stats.tx_packets++;
    return 1;
}

static void flood(btm_node *n, const uint8_t *pkt, size_t len, int q, int except) {
    for (int i = 0; i < BTM_MAX_LINKS; i++)
        if (i != except && n->links[i].up) enqueue(n, i, pkt, len, q);
}
/* Can it carry something now? Not if it is a spare one, if nobody answers there, or if the Bluetooth
 * stack has taken nothing from its queue for 10 seconds. */
static int usable(const btm_node *n, const link_t *l) {
    return l->up && !l->dup && !l->version && l->doubt < DEAD && now(n) - l->taken_at < 10000;
}
/* The link that leads to a peer, or -1 if unknown. A direct link always wins. */
static int egress(btm_node *n, const btm_id *dst) {
    int found = -1;
    for (int i = 0; i < BTM_MAX_LINKS; i++) {
        link_t *l = &n->links[i];
        if (usable(n, l) && l->has_peer && same(&l->peer, dst) && (found < 0 || !l->doubt)) found = i;
    }
    if (found >= 0) return found;
    peer_t *p = peer_find(n, dst);
    if (p && p->link >= 0 && usable(n, &n->links[p->link])) return p->link;
    return -1;
}
static void seek(btm_node *n, const btm_id *dst);

/* ---- A neighbour on the usual way that swallows packets ----
 * It may be broken or hostile, and it passes on announcements, so it looks fine. The only sign is that answers
 * do not come. So repeated messages also go to another neighbour, the next one each time, or to all of them if the user
 * allows it (btm_set_wide): whoever gets one sees the ID of the addressee. What was asked for by a way that is
 * not our usual one is answered on both. After two messages in a row that needed a repetition everything for this
 * peer also goes where the answer came from, for some minutes, and then we try the usual way alone again. This
 * finds a way only if one of our neighbours has a usual way of its own that avoids the bad one. */
static int around(btm_node *n, const btm_id *id) {
    const peer_t *q = peer_find(n, id);
    return q && q->around && !due(now(n), q->around) && q->bad == egress(n, id);
}
static int twin(const btm_node *n, int li, int spare);
static void prefer(btm_node *n, int keep, int drop);
static void answered(btm_node *n, const btm_id *id, int late) { /* late: only after a repetition */
    peer_t *q = peer_find(n, id);
    int li = egress(n, id), other;
    if (!q || (late && li < 0)) return;
    if (n->came >= 0 && n->came != li) { q->other = n->came; q->proven = 1; } /* the answer came over this one */
    if (!late) { if (!around(n, id)) q->slow = 0; return; }
    if (q->slow < 6) q->slow++;
    if (q->slow < 2) return;
    if (!n->links[li].has_peer || !same(&n->links[li].peer, id)) { q->around = (now(n) + (60000u << (q->slow - 1))) | 1; q->bad = (int8_t)li; }
    else if ((other = twin(n, li, 1)) >= 0) { prefer(n, other, li); q->slow = 0; } /* a neighbour with a second link */
}
/* One link to try besides li, the usual one, or -1. For a neighbour only a second link to itself: nobody else has to
 * know whom we write to. */
static int other_way(btm_node *n, const btm_id *id, int li) {
    peer_t *q = peer_find(n, id);
    const link_t *l = &n->links[li];
    if (l->has_peer && same(&l->peer, id)) return twin(n, li, 1);
    if (!q) return -1;
    int from = q->other + (n->spread && (!q->proven || around(n, id))); /* that one was silent too: the next */
    if (n->spread) q->proven = 0;
    for (int k = 0; k < BTM_MAX_LINKS; k++) {
        int i = (from + k) % BTM_MAX_LINKS;
        if (i == li || !usable(n, &n->links[i]) || (l->has_peer && n->links[i].has_peer && same(&n->links[i].peer, &l->peer))) continue;
        q->other = (int8_t)i;
        return i;
    }
    return -1;
}
/* Returns on how many links the packet was queued. */
static int unicast(btm_node *n, const uint8_t *pkt, size_t len, int q, int except) {
    btm_id dst;
    memcpy(dst.b, pkt + HDR_B, BTM_ID_LEN);
    int li = egress(n, &dst), tries = 0, sent = 0, repeat = n->spread, start = 0;
    if (except < 0 && li >= 0 && !(n->links[li].has_peer && same(&n->links[li].peer, &dst)) && around(n, &dst)) repeat = 1;
    if (li >= 0 && li != except && !repeat) {
        sent = enqueue(n, li, pkt, len, q);
        if (except < 0 && n->came >= 0 && n->came != li && usable(n, &n->links[n->came])) sent += enqueue(n, n->came, pkt, len, q);
        return sent;
    }
    if (repeat && !n->wide && li >= 0) {
        int asked = n->came >= 0 && n->came != li && usable(n, &n->links[n->came]); /* answer there in any case */
        int i = asked ? n->came : other_way(n, &dst, li), spread = n->spread;
        n->spread = 1; /* over a spare link too */
        if (i >= 0) sent += enqueue(n, i, pkt, len, q);
        n->spread = (uint8_t)spread;
        return sent + enqueue(n, li, pkt, len, q); /* it may have been only a loss */
    }
    if (!repeat) seek(n, &dst);
    else start = (int)(n->packet_id % BTM_MAX_LINKS); /* the others in turn, and the usual way last */
    /* The way is unknown: try every direction. The copies are limited for each link they come from, so that
     * packets to addresses that do not exist neither fill the network nor use up what others may send. */
    bucket_t *b = except >= 0 ? &n->links[except].posts : &n->unknown;
    for (int k = 0; k <= BTM_MAX_LINKS; k++) {
        int i = k < BTM_MAX_LINKS ? (start + k) % BTM_MAX_LINKS : li;
        if (i < 0 || i == except || (repeat && k < BTM_MAX_LINKS && i == li) || (!repeat && k == BTM_MAX_LINKS)) continue;
        if (!n->links[i].up || n->links[i].version || (!repeat && !usable(n, &n->links[i]))) continue;
        if (tries++ && !take(b, now(n), except >= 0 ? 2000 : 4000, except >= 0 ? 8000 : 32000, len)) { n->stats.dropped_queue++; break; }
        int spread = n->spread;
        n->spread = (uint8_t)repeat; /* over spare links too */
        sent += enqueue(n, i, pkt, len, q);
        n->spread = (uint8_t)spread;
    }
    return sent;
}

static void header(btm_node *n, uint8_t *p, int type, const btm_id *dst) {
    p[0] = (uint8_t)(VERSION << 4 | type);
    p[1] = 0; /* hops left: set after signing, changes in flight */
    put32(p + 2, dst ? n->packet_id++ : n->cast_id++); /* broadcasts count on their own: see cast_new */
    memcpy(p + 6, n->id.b, BTM_ID_LEN);
    if (dst) memcpy(p + HDR_B, dst->b, BTM_ID_LEN);
}

/* Where is dst? It answers with an announcement, which sets up new routes everywhere. */
static void seek(btm_node *n, const btm_id *dst) {
    uint32_t t = now(n);
    int slot = 0;
    for (int i = 0; i < SEEKS; i++) {
        if (same(&n->seeks[i].id, dst) && t - n->seeks[i].at < SEEK_MS) return; /* asked or passed on recently */
        if (t - n->seeks[i].at > t - n->seeks[slot].at) slot = i;
    }
    if (t - n->seek_at < 200) return;
    n->seek_at = n->seeks[slot].at = t;
    n->seeks[slot].id = *dst;
    uint8_t p[HDR_U];
    header(n, p, P_SEEK, dst);
    p[1] = n->ttl;
    flood(n, p, sizeof p, CTRL, -1);
}

/* ---- Broadcasts received from a peer: each counts once, old recordings never ---- */
static int cast_new(uint32_t newest, uint64_t got, uint32_t id) {
    int32_t d = (int32_t)(id - newest);
    return d > 0 || (d > -64 && !(got >> -d & 1));
}
#if BTM_TREES
/* Is it worth asking for? Yes also if the number is far off: perhaps the author has started again. */
static int cast_odd(uint32_t newest, uint64_t got, uint32_t id) { return (int32_t)(id - newest) <= -64 || cast_new(newest, got, id); }
#endif
static void cast_mark(uint32_t *newest, uint64_t *got, uint32_t id) {
    int32_t d = (int32_t)(id - *newest);
    if (d > 0) {
        *got = (d < 64 ? *got << d : 0) | 1;
        *newest = id;
    } else if (d > -64) *got |= 1ull << -d;
}
/* If the memory is full, the neighbour who has introduced most authors loses its oldest. So nobody can make
 * us forget what came from others by inventing authors. */
static past_t *past_find(btm_node *n, const btm_id *id, const uint8_t *via) { /* via not NULL: add it */
    for (int i = 0; i < BTM_PAST; i++) if (n->past[i].used && !memcmp(n->past[i].who, id->b, 8)) return &n->past[i];
    if (!via) return NULL;
    past_t *p = NULL;
    int most = 0;
    for (int i = 0; i < BTM_PAST && most < BTM_PAST; i++) { /* the oldest first */
        past_t *o = &n->past[(n->past_pos + i) % BTM_PAST];
        int c = o->used ? 0 : BTM_PAST;
        for (int k = 0; o->used && k < BTM_PAST; k++) c += n->past[k].used && !memcmp(n->past[k].via, o->via, 2);
        if (c > most) { most = c; p = o; }
    }
    int at = (int)(p - n->past);
    if (at == n->past_pos) n->past_pos = (uint16_t)((at + 1) % BTM_PAST);
    memset(p, 0, sizeof *p);
    p->used = 1;
    memcpy(p->via, via, 2);
    memcpy(p->who, id->b, 8);
    return p;
}

/* ---- Trees ----
 * Sending every broadcast over every link wastes most of the radio time in a dense crowd, where
 * a device would receive everything from each of its neighbours. So a device that gets a second
 * copy asks the neighbour it came from to leave out packets of that author (PRUNE). What remains
 * is a tree of fastest paths per author. Instead of the packet that neighbour then only says what
 * it has (HAVE: a few bytes, collected for a moment). If the usual path breaks, the missing
 * packet is asked for (WANT), which also makes that neighbour send in full again.
 * The same HAVE tells a new neighbour whom we know, so it learns the whole network at once. */
#if BTM_TREES
static void gossip(btm_node *n, int li, uint32_t delay) {
    link_t *l = &n->links[li];
    uint32_t at = now(n) + delay;
    if (!l->gossip || !due(at, l->gossip_at)) l->gossip_at = at;
    l->gossip = 1;
}
static peer_t *peer_who(btm_node *n, const uint8_t *who) {
    for (int i = 0; i < BTM_MAX_PEERS; i++)
        if (n->peers[i].used && !memcmp(n->peers[i].id.b, who, WHO)) return &n->peers[i];
    return NULL;
}
static void tell(btm_node *n, peer_t *q, int li) {
    q->tell |= BIT(li);
    gossip(n, li, 100);
}
static int recent_find(btm_node *n, const uint8_t *who, uint32_t id) {
    uint32_t t = now(n);
    for (int i = 0; i < BTM_RECENT; i++)
        if (n->recent[i].len && t - n->recent[i].at < RECENT_MS && get32(n->recent[i].pkt + 2) == id &&
            !memcmp(n->recent[i].pkt + 6, who, WHO)) return i;
    return -1;
}
/* The announcement of a peer, put together again from what we know. */
static size_t rebuild(const peer_t *q, uint8_t *p) {
    size_t nl = strlen(q->name), len = 89;
    p[0] = VERSION << 4 | P_ANNOUNCE;
    p[1] = q->left;
    put32(p + 2, q->ann_id);
    memcpy(p + 6, q->id.b, BTM_ID_LEN);
    memcpy(p + 22, q->ed, 32);
    memcpy(p + 54, q->dh, 32);
    put16(p + 86, q->caps);
    p[88] = (uint8_t)nl;
    memcpy(p + len, q->name, nl);
    len += nl;
    p[len++] = q->n_near;
    memcpy(p + len, q->near, 4u * q->n_near);
    len += 4u * q->n_near;
    p[len] = q->flags;
    p[len + 1] = q->reach;
    p[len + 2] = q->interval;
    put32(p + len + 3, q->stamp);
    len += EXT;
    if (q->flags & EXT_ECHO) { memcpy(p + len, q->echo, NONCE); len += NONCE; }
    memcpy(p + len, q->sig, SIG);
    return len + SIG;
}
/* A second copy of a broadcast arrived: one path too many. */
static void tree_dup(btm_node *n, int li, const uint8_t *p) {
    btm_id src;
    memcpy(src.b, p + 6, BTM_ID_LEN);
    peer_t *q = peer_find(n, &src);
    if ((p[0] & 15) == P_PUBLISH && p[HDR_B] & PUB_URGENT) return; /* these go everywhere on purpose */
    if (!q || q->link < 0 || (n->links[li].has_peer && same(&n->links[li].peer, &src))) return;
    if (li == q->link) li = q->first; /* the usual path was the slower one this time */
    if (li == q->link || !n->links[li].up || q->pruned & BIT(li)) return;
    q->prune |= BIT(li);
    q->pruned |= BIT(li);
    gossip(n, li, 0);
}
static want_t *want_add(btm_node *n, int li, const uint8_t *who, uint32_t id, uint32_t delay) {
    want_t *w = NULL;
    for (int i = 0; i < BTM_MAX_PEERS; i++) {
        want_t *o = &n->wants[i];
        if (o->used && o->id == id && !memcmp(o->who, who, WHO)) { /* already waiting for it */
            if (o->link == li) return NULL;
            o->others |= BIT(li);
            if (!o->asked && n->links[li].broken < n->links[o->link].broken) { /* better ask this one */
                o->others = (uint16_t)((o->others | BIT(o->link)) & ~BIT(li));
                o->link = (int8_t)li;
            }
            return NULL;
        }
        if (!o->used && !w) w = o;
    }
    if (!w) { /* the neighbour that has announced most gives way */
        uint16_t count[BTM_MAX_LINKS] = {0};
        for (int i = 0; i < BTM_MAX_PEERS; i++) count[n->wants[i].link]++;
        for (int i = 0; i < BTM_MAX_PEERS; i++) if (!w || count[n->wants[i].link] > count[w->link]) w = &n->wants[i];
        if (w->link == li) return NULL;
        n->n_wants--;
    }
    memset(w, 0, sizeof *w);
    w->used = 1;
    w->link = (int8_t)li;
    w->id = id;
    memcpy(w->who, who, WHO);
    w->at = now(n) + delay;
    n->n_wants++;
    if (!delay) gossip(n, li, 0);
    return w;
}
static int peer_room(btm_node *n, const uint8_t *who, int hops, int li);
static void tree_graft(btm_node *n, peer_t *q, int li) {
    q->pruned &= (uint16_t)~BIT(li);
    q->prune &= (uint16_t)~BIT(li);
    want_t *w = want_add(n, li, q->id.b, q->ann_id ^ 0x80000000u, 0);
    if (w) w->graft = 1;
}
static void tree_have(btm_node *n, int li, const uint8_t *e) {
    uint32_t id = get32(e + WHO);
    int hops = e[WHO + 4] + 1;
    peer_t *q = peer_who(n, e);
    if (!memcmp(e, n->id.b, WHO)) return;
    if (q ? cast_odd(q->newest, q->got, id) : peer_room(n, e, hops, li)) want_add(n, li, e, id, q && q->link >= 0 ? WANT_MS : 0);
    else if (q && id == q->ann_id && hops < q->hops && li != q->link) tree_graft(n, q, li); /* shorter: next time from there */
    else if (q && id == q->newest && q->weak && li != q->first) {
        want_t *w = want_add(n, li, e, id, 0);
        if (w) w->graft = 1;
    }
}
/* The fastest path now leads through a link we had pruned. */
static void tree_route(btm_node *n, peer_t *q, int li) {
    q->first = (uint8_t)li;
    if (q->pruned & BIT(li)) tree_graft(n, q, li);
}
static void tree_want(btm_node *n, int li, const uint8_t *e) {
    uint32_t id = get32(e + WHO);
    peer_t *q = peer_who(n, e);
    if (!q) return;
    q->lazy &= (uint16_t)~BIT(li);
    int r = recent_find(n, e, id);
    if (r >= 0) enqueue(n, li, n->recent[r].pkt, n->recent[r].len, CTRL);
    else if (q->left) { /* its announcement, perhaps a newer one by now */
        q->owe |= BIT(li);
        n->links[li].owes = 1;
    }
}
static void tree_prune(btm_node *n, int li, const uint8_t *e) {
    peer_t *q = peer_who(n, e);
    if (q) q->lazy |= BIT(li);
}
/* The next frame of gossip for a link, or 0. */
static size_t tree_frame(btm_node *n, int li, uint8_t *out) {
    link_t *l = &n->links[li];
    uint32_t t = now(n);
    size_t len = 1, room = l->mtu;
    if (!l->gossip || !due(t, l->gossip_at)) return 0;
    if (l->half) { /* the frame before had no room for the publication of this peer */
        const peer_t *q = &n->peers[l->half - 1];
        l->half = 0;
        if (q->used) {
            out[0] = F_CTRL | C_HAVE;
            memcpy(out + 1, q->id.b, WHO);
            put32(out + 1 + WHO, q->newest);
            out[WHO + 5] = q->hops;
            return WHO + 6;
        }
    }
    for (int i = 0; i < BTM_MAX_PEERS && len + WHO <= room; i++) {
        peer_t *q = &n->peers[i];
        if (!q->used || !(q->prune & BIT(li))) continue;
        q->prune &= (uint16_t)~BIT(li);
        memcpy(out + len, q->id.b, WHO);
        len += WHO;
    }
    if (len > 1) { out[0] = F_CTRL | C_PRUNE; return len; }
    for (int i = 0; n->n_wants && i < BTM_MAX_PEERS && len + WHO + 4 <= room; i++) {
        want_t *w = &n->wants[i];
        if (!w->used || w->asked || w->link != li || !due(t, w->at)) continue;
        w->asked = 1;
        w->at = t + 2000;
        memcpy(out + len, w->who, WHO);
        put32(out + len + WHO, w->id);
        len += WHO + 4;
    }
    if (len > 1) { out[0] = F_CTRL | C_WANT; return len; }
    for (int i = 0; i < BTM_MAX_PEERS && len + 2 * (WHO + 5) <= room + WHO + 5; i++) {
        peer_t *q = &n->peers[i];
        if (!q->used || !(q->tell & BIT(li))) continue;
        int also = q->newest != q->ann_id && recent_find(n, q->id.b, q->newest) >= 0;
        if (also && len + 2 * (WHO + 5) > room) {
            if (len > 1) break;
            also = 0;
            l->half = (uint16_t)(i + 1);
        }
        q->tell &= (uint16_t)~BIT(li);
        for (int k = 0; k <= also; k++) {
            memcpy(out + len, q->id.b, WHO);
            put32(out + len + WHO, k ? q->newest : q->ann_id);
            out[len + WHO + 4] = q->hops;
            len += WHO + 5;
        }
    }
    if (len > 1) {
        if (!l->told_at) l->told_at = t | 1;
        out[0] = F_CTRL | C_HAVE;
        return len;
    }
    l->gossip = 0;
    return 0;
}
/* An announcement the neighbour asked for, written to p. */
static size_t tree_owed(btm_node *n, int li, uint8_t *p) {
    link_t *l = &n->links[li];
    for (int k = 0; l->owes && k < BTM_MAX_PEERS; k++) {
        peer_t *q = &n->peers[l->owe_pos];
        l->owe_pos = (uint16_t)((l->owe_pos + 1) % BTM_MAX_PEERS);
        if (!q->used || !(q->owe & BIT(li))) continue;
        q->owe &= (uint16_t)~BIT(li);
        return rebuild(q, p);
    }
    l->owes = 0;
    return 0;
}
/* Small devices know neither HAVE nor WANT, so they must get everything in full. They do not say so, but whoever
 * has been told what we have, and does not say or ask anything for three seconds, is one of them. */
static void tree_silent(btm_node *n, int li, uint32_t t) {
    link_t *l = &n->links[li];
    if (!l->up || l->trees || !l->told_at || t - l->told_at < 3000) return;
    l->trees = NO_TREES;
    for (int i = 0; i < BTM_MAX_PEERS; i++) {
        peer_t *q = &n->peers[i];
        if (!q->used || !(q->lazy & BIT(li))) continue;
        q->lazy &= (uint16_t)~BIT(li);
        if (q->left && t - q->since < 10000) { q->owe |= BIT(li); l->owes = 1; } /* it has missed this one */
    }
}
static uint32_t tree_tick(btm_node *n, uint32_t t) {
    uint32_t wake = 1000;
    for (int i = 0; n->n_wants && i < BTM_MAX_PEERS; i++) {
        want_t *w = &n->wants[i];
        if (!w->used) continue;
        if (due(t, w->at)) {
            peer_t *q = peer_who(n, w->who);
            int missing = !w->graft && !(q && !cast_odd(q->newest, q->got, w->id)), next = -1;
            link_t *l = &n->links[w->link];
            /* It said that it has it, but did not send it: ask somebody else. Not while the link is busy, as then
             * the answer is only late. And an announcement of somebody new is repeated anyway. */
            if (w->asked && missing && q && !l->owes && l->q[CTRL].len < 500) {
                if (l->broken < 255) l->broken++;
                for (int k = 0; k < BTM_MAX_LINKS; k++)
                    if (w->others & BIT(k) && n->links[k].up && (next < 0 || n->links[k].broken < n->links[next].broken)) next = k;
                if (next >= 0) {
                    w->link = (int8_t)next;
                    w->others &= (uint16_t)~BIT(next);
                    w->asked = 0;
                    w->at = t;
                }
            } else if (w->asked && !w->graft && !missing) l->broken /= 2;
            if (next < 0 && (w->asked || !(missing || w->graft))) { w->used = 0; n->n_wants--; }
            else gossip(n, w->link, 0);
        } else if (w->at - t < wake) wake = w->at - t;
    }
    for (int i = 0; i < BTM_MAX_LINKS; i++) {
        link_t *l = &n->links[i];
        tree_silent(n, i, t);
        if (l->up && l->gossip && !due(t, l->gossip_at) && l->gossip_at - t < wake) wake = l->gossip_at - t;
    }
    return wake;
}
static void tree_link_up(btm_node *n, int li) { /* tell the new neighbour whom we know */
    if (!(n->caps & BTM_CAP_RELAY)) return; /* it could not reach them through us */
    for (int i = 0; i < BTM_MAX_PEERS; i++)
        if (n->peers[i].used && n->peers[i].left && n->peers[i].link != li) tell(n, &n->peers[i], li);
}
static void tree_link_down(btm_node *n, int li) {
    uint16_t keep = (uint16_t)~BIT(li);
    for (int i = 0; i < BTM_MAX_PEERS; i++) {
        peer_t *q = &n->peers[i];
        q->lazy &= keep; q->tell &= keep; q->prune &= keep; q->pruned &= keep; q->owe &= keep;
        want_t *w = &n->wants[i];
        w->others &= keep;
        if (w->used && w->link == li) {
            int k = 0;
            while (k < BTM_MAX_LINKS && !(w->others & BIT(k))) k++;
            if (k < BTM_MAX_LINKS) { w->link = (int8_t)k; w->others &= (uint16_t)~BIT(k); w->asked = 0; w->at = now(n); }
            else { w->used = 0; n->n_wants--; }
        }
    }
}
#endif

/* Send on a broadcast by q (NULL if it is ours or the author is unknown) except to where it came from.
 * Returns on how many links it was queued. */
static int cast(btm_node *n, peer_t *q, const uint8_t *p, size_t len, int except, int urgent) {
    int flags = (p[0] & 15) == P_PUBLISH ? p[HDR_B] : 0, sent = 0;
#if BTM_TREES
    if (q && (p[0] & 15) == P_PUBLISH) {
        n->recent[n->recent_pos].len = (uint16_t)len;
        n->recent[n->recent_pos].at = now(n);
        memcpy(n->recent[n->recent_pos].pkt, p, len);
        n->recent_pos = (uint16_t)((n->recent_pos + 1) % BTM_RECENT);
    }
#endif
    (void)q;
    for (int i = 0; i < BTM_MAX_LINKS; i++) {
        link_t *l = &n->links[i];
        if (i == except || !l->up || l->dup || l->version || (l->has_peer && !memcmp(l->peer.b, p + 6, BTM_ID_LEN))) continue;
#if BTM_TREES
        /* Calls for help go everywhere at once: they must not depend on a single path. */
        if (q && q->lazy & BIT(i) && !urgent) { tell(n, q, i); continue; }
#endif
        if (flags & PUB_LIVE && l->q[CTRL].len > (BTM_CTRL_QUEUE / 4 < LIVE_ROOM ? BTM_CTRL_QUEUE / 4 : LIVE_ROOM)) continue;
        int ok = enqueue(n, i, p, len, urgent ? FIRST : CTRL);
        sent += ok;
#if BTM_TREES
        if (q && !ok) tell(n, q, i);
#endif
    }
    return sent;
}

/* ---- Our own publications ----
 * Only neighbours that have shown who they are count as reached: a link alone may lead to something that does
 * not answer, or to a library that cannot read this. The others get it at once too, in case they can, and once
 * more when they have shown themselves; whoever has it already recognises it. */
static int shown(const btm_node *n, int li) { return n->links[li].has_peer && usable(n, &n->links[li]); }
static int own_reached(btm_node *n, int k) { /* each neighbour counts once, also with two links */
    int c = 0;
    for (int i = 0; i < BTM_MAX_LINKS; i++) {
        int first = n->own[k].done >> i & 1;
        for (int j = 0; j < i && first; j++) first = !(n->own[k].done >> j & 1 && same(&n->links[j].peer, &n->links[i].peer));
        c += first;
    }
    return c + n->own[k].gone;
}
static void own_pass(btm_node *n) {
    for (int k = 0; k < OWN; k++) {
        if (!n->own[k].wait) continue;
        if (now(n) - n->own[k].at > OWN_MS) n->own[k].wait = 0;
        for (int i = 0; i < BTM_MAX_LINKS; i++) {
            if (!(n->own[k].wait & BIT(i))) continue;
            if (n->links[i].version || n->links[i].dup) n->own[k].wait &= (uint16_t)~BIT(i);
            if (n->links[i].version || !shown(n, i)) continue;
            int before = own_reached(n, k);
            if (!enqueue(n, i, n->own[k].pkt, n->own[k].len, n->own[k].pkt[HDR_B] & PUB_URGENT ? FIRST : CTRL)) continue;
            n->own[k].wait &= (uint16_t)~BIT(i);
            n->own[k].done |= BIT(i);
            if (own_reached(n, k) == before) continue;
            btm_event e = ev_new(BTM_EV_PASSED, &n->links[i].peer);
            e.link = i;
            e.xfer = n->own[k].id;
            e.offset = (uint64_t)before + 1;
            emit(n, &e);
        }
    }
}
static int own_cast(btm_node *n, const uint8_t *p, size_t len) {
    int flags = p[HDR_B], urgent = flags & PUB_URGENT, k = n->own_pos;
    if (flags & PUB_LIVE) return cast(n, NULL, p, len, -1, 0);
    n->own_pos = (uint8_t)((k + 1) % OWN);
    n->own[k].id = n->pub_id;
    n->own[k].at = now(n);
    n->own[k].len = (uint16_t)len;
    n->own[k].wait = n->own[k].done = n->own[k].gone = 0;
    memcpy(n->own[k].pkt, p, len);
    for (int i = 0; i < BTM_MAX_LINKS; i++) {
        const link_t *l = &n->links[i];
        if (!l->up || l->dup || l->version) continue;
        int ready = shown(n, i), ok = enqueue(n, i, p, len, urgent ? FIRST : CTRL);
        if (ready && ok) n->own[k].done |= BIT(i);
        else if (!ready || urgent) n->own[k].wait |= BIT(i);
    }
    return own_reached(n, k);
}

/* ---- Announcements ---- */
/* With many peers everybody announces less often, so that the sum stays the same. */
static uint32_t interval(const btm_node *n) {
    uint32_t ms = n->n_peers * PER_PEER_MS;
    return ms > n->announce_ms ? ms : n->announce_ms;
}
/* The interval travels in one byte: below 128 in quarters of a second, so up to 31.75 s, and from there
 * in steps of 8 s, 32 s to 17 minutes. Rounded up. */
static uint8_t interval_pack(uint32_t ms) {
    if (ms <= 127 * 250u) return (uint8_t)(ms ? (ms + 249) / 250 : 1);
    return (uint8_t)(ms >= 1048000 ? 255 : (ms - 32000 + 7999) / 8000 + 128);
}
static uint32_t interval_ms(uint8_t v) { return v < 128 ? v * 250u : 32000u + (v - 128) * 8000u; }
/* How long a peer may be silent before it counts as gone: three and a half intervals. */
static uint32_t life(const peer_t *p) { return interval_ms(p->interval) * 7 / 2; }

/* To everybody, or only to the neighbour at one link, then with the nonce it sent: that proves
 * that we are really there, and not somebody who has recorded an announcement of ours. */
static void announce(btm_node *n, int only_link) {
    uint8_t *p = n->out;
    size_t nl = strlen(n->name);
    uint32_t every = interval(n);
    header(n, p, P_ANNOUNCE, NULL);
    memcpy(p + 22, n->ed_pk, 32);
    memcpy(p + 54, n->dh_pk, 32);
    put16(p + 86, n->caps);
    p[88] = (uint8_t)nl;
    memcpy(p + 89, n->name, nl);
    size_t len = 89 + nl, count = len++;
    p[count] = 0;
    for (int i = 0; i < BTM_MAX_LINKS && p[count] < ANNOUNCED_NEAR; i++) {
        const link_t *l = &n->links[i];
        if (!l->up || l->dup || !l->has_peer) continue;
        memcpy(p + len, l->peer.b, 4);
        len += 4;
        p[count]++;
    }
    int echo = only_link >= 0 && n->links[only_link].asked;
    int timed = n->timed && !n->odd;
    p[len] = (uint8_t)((timed ? EXT_TIMED : 0) | (echo ? EXT_ECHO : 0));
    p[len + 1] = n->ttl;
    p[len + 2] = interval_pack(every);
    put32(p + len + 3, timed ? wall(n) : n->run);
    len += EXT;
    if (echo) { memcpy(p + len, n->links[only_link].theirs, NONCE); len += NONCE; }
    crypto_ed25519_sign(p + len, n->ed_sk, p, len);
    len += SIG;
    p[1] = n->ttl;
    if (only_link >= 0) {
        enqueue(n, only_link, p, len, CTRL);
        return;
    }
    flood(n, p, len, CTRL, -1);
    n->last_announce = now(n);
    n->announce_at = n->last_announce + every - every / 8 + rnd32(n) % (every / 4 + 1);
}
/* Announce soon, with jitter, because the topology changed. */
static void announce_soon(btm_node *n) {
    uint32_t t = now(n), at = t + 200 + rnd32(n) % 800, every = interval(n);
    if (t - n->quick_at >= every) { /* earn one quick announcement per interval */
        uint32_t earned = (t - n->quick_at) / every;
        n->quick = (uint8_t)(earned >= QUICK_MAX || n->quick + earned > QUICK_MAX ? QUICK_MAX : n->quick + earned);
        n->quick_at = t;
    }
    if (!due(n->announce_at, at)) return; /* it comes even sooner */
    uint32_t floor = n->last_announce + (n->quick || n->n_peers <= SMALL_NET ? QUICK_MS : every / 2);
    if (!due(at, floor)) at = floor;
    if (!due(n->announce_at, at)) return;
    if (n->quick) n->quick--;
    n->announce_at = at;
}

static void compute_id(const uint8_t ed[32], const uint8_t dh[32], btm_id *out) {
    crypto_blake2b_ctx c;
    crypto_blake2b_init(&c, BTM_ID_LEN);
    crypto_blake2b_update(&c, (const uint8_t *)"btm-id-v1", 9);
    crypto_blake2b_update(&c, ed, 32);
    crypto_blake2b_update(&c, dh, 32);
    crypto_blake2b_final(&c, out->b);
}

static void drop_peer(btm_node *n, peer_t *p) {
    btm_event e = ev_new(BTM_EV_PEER_DOWN, &p->id);
    past_t *o = past_find(n, &p->id, p->via);
    o->flags = p->flags;
    o->stamp = p->stamp;
    o->ann_id = p->ann_id;
    o->newest = p->newest;
    o->got = p->got;
    p->used = 0;
    n->n_peers--;
    emit(n, &e);
}

static int direct(const btm_node *n, const btm_id *id) {
    for (int i = 0; i < BTM_MAX_LINKS; i++)
        if (n->links[i].up && n->links[i].has_peer && n->links[i].doubt < DEAD && same(&n->links[i].peer, id)) return 1;
    return 0;
}
/* People we are in contact with always keep their place in the table. who: the first bytes of the ID */
static int needed(btm_node *n, const uint8_t *who) {
    for (int i = 0; i < BTM_MAX_LINKS; i++) {
        const link_t *l = &n->links[i];
        if (l->up && l->has_peer && l->doubt < DEAD && !memcmp(l->peer.b, who, WHO)) return 1;
    }
    for (int i = 0; i < BTM_MAX_SESSIONS; i++) if (n->sessions[i].used && !memcmp(n->sessions[i].peer.b, who, WHO)) return 1;
    for (int i = 0; i < BTM_MAX_TX; i++) if (n->tx[i].used && !memcmp(n->tx[i].peer.b, who, WHO)) return 1;
    for (int i = 0; i < BTM_MAX_RX; i++) if (n->rx[i].used && !memcmp(n->rx[i].peer.b, who, WHO)) return 1;
    return 0;
}
/* Who has to go when the table is full: somebody farther away than the newcomer, so that the table settles on
 * the nearest people instead of swapping strangers all the time. But no neighbour may fill the table with people
 * it has invented: if more than twice as many are reached through one link as through that of the newcomer
 * (li, -1 for somebody we need), one of those goes, and they cannot drive out the few others. */
static peer_t *peer_victim(btm_node *n, int hops, int li) {
    peer_t *far = NULL, *fair = NULL;
    uint16_t count[BTM_MAX_LINKS + 1] = {0}; /* the last one: those whom we cannot reach right now */
    uint32_t t = now(n);
    int most = 0;
#define GROUP(p) ((p)->link < 0 ? BTM_MAX_LINKS : (p)->link)
    for (int i = 0; i < BTM_MAX_PEERS; i++) count[GROUP(&n->peers[i])]++;
    for (int i = 1; i < BTM_MAX_LINKS; i++) if (count[i] > count[most]) most = i;
    for (int i = 0; i < BTM_MAX_PEERS; i++) {
        peer_t *p = &n->peers[i];
        int g = GROUP(p), is_far = g == BTM_MAX_LINKS || (p->hops > hops && (li < 0 || g == li || 2 * count[g] >= count[li]));
        int is_fair = li >= 0 && g == most && g != li && count[g] > 2 * (count[li] + 1);
        if (is_far && far && (p->hops < far->hops || (p->hops == far->hops && t - p->last <= t - far->last))) is_far = 0;
        if (is_fair && fair && (p->hops < fair->hops || (p->hops == fair->hops && t - p->last <= t - fair->last))) is_fair = 0;
        if ((!is_far && !is_fair) || needed(n, p->id.b)) continue;
        if (is_far) far = p;
        if (is_fair) fair = p;
    }
#undef GROUP
    return far ? far : fair;
}
static int peer_room(btm_node *n, const uint8_t *who, int hops, int li) {
    if (n->n_peers < BTM_MAX_PEERS) return 1;
    return needed(n, who) ? peer_victim(n, -1, -1) != NULL : peer_victim(n, hops, li) != NULL;
}
static peer_t *peer_alloc(btm_node *n, const btm_id *id, int hops, int li) {
    if (n->n_peers >= BTM_MAX_PEERS) {
        int must = needed(n, id->b);
        peer_t *v = peer_victim(n, must ? -1 : hops, must ? -1 : li);
        if (v) drop_peer(n, v);
    }
    for (int i = 0; i < BTM_MAX_PEERS; i++) {
        peer_t *p = &n->peers[i];
        if (p->used) continue;
        memset(p, 0, sizeof *p);
        p->used = 1;
        p->id = *id;
        p->link = -1;
        memcpy(p->via, hops ? n->links[li].peer.b : id->b, 2);
        p->since = now(n);
        n->n_peers++;
        return p;
    }
    return NULL;
}
/* Call a peer gone in 10 seconds unless it turns up again before. */
static void fade(btm_node *n, peer_t *p) {
    uint32_t t = now(n), l = life(p);
    if (l > 10000 && t - p->last < l - 10000) p->last = t - (l - 10000);
}
/* Does anybody claim to be connected to this peer? */
static int listed(btm_node *n, const uint8_t id[4]) {
    for (int i = 0; i < BTM_MAX_PEERS; i++)
        for (int k = 0; n->peers[i].used && k < n->peers[i].n_near; k++)
            if (!memcmp(n->peers[i].near[k], id, 4)) return 1;
    return 0;
}

/* ---- Two links to the same peer ----
 * Two nodes that both advertise and scan often connect to each other twice. Both ends apply the same
 * rule: keep the link opened by the node with BTM_CAP_DIALS if exactly one has it, otherwise by the
 * lower ID. The central of the other link closes it.
 * Somebody who opens a second link in the same direction had a reason, usually that the first one
 * is dead, which the other end may notice much later. So then the newer link stays. All this happens
 * only after the peer has signed our nonce on the new link, so a recording cannot take a link over. */
static void close_link(btm_node *n, int li);
static void prefer(btm_node *n, int keep, int drop) {
    link_t *k = &n->links[keep], *d = &n->links[drop];
    int revived = k->dup;
    k->dup = k->doubt = d->doubt = 0;
    d->dup = 1;
    for (int i = 0; i < QUEUES; i++) d->q[i].len = 0;
    for (int i = 0; i < BTM_MAX_PEERS; i++)
        if (n->peers[i].used && n->peers[i].link == drop) n->peers[i].link = (int8_t)keep;
#if BTM_TREES
    if (revived) tree_link_up(n, keep);
#else
    (void)revived;
#endif
    if (d->initiator) close_link(n, drop);
}
/* The other link to the peer at link li that is in use (spare = 0) or not (spare = 1), or -1. */
static int twin(const btm_node *n, int li, int spare) {
    int found = -1;
    for (int i = 0; i < BTM_MAX_LINKS; i++) {
        const link_t *l = &n->links[i];
        if (i != li && l->up && l->has_peer && l->dup == spare && same(&l->peer, &n->links[li].peer) &&
            (found < 0 || due(l->heard, n->links[found].heard))) found = i;
    }
    return found;
}
static void close_link(btm_node *n, int li) {
    btm_event e = ev_new(BTM_EV_LINK_CLOSE, &n->links[li].peer);
    e.link = li;
    emit(n, &e);
}
/* Is the peer still there, and do our frames arrive? Then it signs our nonce. */
static void ask(btm_node *n, int li) {
    link_t *l = &n->links[li];
    if (!l->doubt) n->host.random(n->host.user, l->nonce, NONCE);
    if (l->doubt < DEAD) l->doubt++;
    l->doubt_at = now(n);
    l->hello = 1;
}
/* Which of two working links to a peer should be used? Both ends must come to the same answer. */
static int better(btm_node *n, int li, int other) {
    const link_t *a = &n->links[li], *b = &n->links[other];
    if (a->initiator == b->initiator) return due(a->since, b->since) ? li : other;
    const peer_t *p = peer_find(n, &a->peer);
    int me = n->caps & BTM_CAP_DIALS, them = p ? p->caps & BTM_CAP_DIALS : 0;
    int keep_mine = me != them ? me != 0 : memcmp(n->id.b, a->peer.b, BTM_ID_LEN) < 0;
    return (a->initiator == 1) == keep_mine ? li : other;
}
static void dedupe_links(btm_node *n, int li) { /* the peer has just proved to be at li */
    int i = twin(n, li, 0);
    if (i < 0) return;
    if (better(n, li, i) == li) prefer(n, li, i);
    else { /* the other one would stay: let the peer prove first that it still works */
        n->links[i].doubt = 0;
        ask(n, i);
    }
}
/* Called once a second or so. A link can die in one direction, or at one end only, without Bluetooth
 * saying so. If there is a second link to the same peer, that one takes over; otherwise the central
 * closes the dead one, so that it connects again. */
static void check_links(btm_node *n, uint32_t t) {
    for (int i = 0; i < BTM_MAX_LINKS; i++) {
        link_t *l = &n->links[i];
        if (l->up && l->version) continue;
        if (l->up && !l->has_peer && t - l->doubt_at >= 60000) { /* nobody we could talk to */
            l->doubt_at = t;
            close_link(n, i);
        }
        if (l->up && !btm_link_pending(n, i)) l->taken_at = t;
        if (l->up && t - l->taken_at >= 30000) { /* it has been full for half a minute */
            l->taken_at = t - 11000;
            close_link(n, i);
        }
        if (!l->up || !l->has_peer) continue;
        int k = twin(n, i, 0);
        if (l->doubt) {
            if (t - l->doubt_at < 3000) continue;
            if (l->dup) l->doubt = 0;
            else if (k >= 0) prefer(n, k, i);
            else if (twin(n, i, 1) >= 0) prefer(n, twin(n, i, 1), i);
            else if (l->doubt < DEAD) {
                ask(n, i);
                if (l->doubt == DEAD) close_link(n, i);
            } else if (t - l->doubt_at >= 10000) ask(n, i); /* the host did not close it */
        } else if (l->dup) {
            /* The peer uses this one, while ours is silent. So the two ends do not agree, or ours is dead. */
            if (k >= 0 && t - l->heard < 2000 && t - n->links[k].heard > 4000 && !n->links[k].doubt && t - l->doubt_at > 8000)
                ask(n, better(n, i, k));
        } else {
            const peer_t *p = peer_find(n, &l->peer); /* it should have announced itself by now */
            if (t - l->heard > 10000 + (p ? interval_ms(p->interval) * 3 / 2 : 45000u)) ask(n, i);
        }
    }
    for (int i = 0; i < BTM_MAX_TX; i++) { /* a message to a neighbour that gets no answer at all */
        const tx_t *x = &n->tx[i];
        int li = x->used && t - x->progress_at > 4000 ? egress(n, &x->peer) : -1;
        if (li >= 0 && n->links[li].has_peer && same(&n->links[li].peer, &x->peer) && !n->links[li].doubt &&
            t - n->links[li].heard > 2000) ask(n, li);
    }
}

/* The way to a peer is open (again): what waits for it goes at once. With a delay if many others may be
 * waiting for the same peer. */
static void kick(btm_node *n, const btm_id *id, uint32_t delay, int progress) {
    uint32_t t = now(n);
    for (int i = 0; i < BTM_MAX_TX; i++)
        if (n->tx[i].used && same(&n->tx[i].peer, id)) {
            n->tx[i].offer_at = t + delay;
            n->tx[i].backoff = 0;
            if (progress) n->tx[i].progress_at = t;
        }
    hs_t *h = hs_find(n, id, 1, NULL);
    if (h) h->retry_at = t + delay;
}

/* If all neighbours with a clock say that ours is far behind, others would take our packets for recordings. Then
 * we sign a number for this run instead of the time: in announcements if it is more than half an hour, in
 * publications only if it is so much that nobody would accept them. One neighbour that agrees with us is
 * enough to keep our time, because anybody can claim another one. */
static void compare_clocks(btm_node *n) {
    uint32_t most = 0, t = now(n);
    int agree = 0;
    for (int i = 0; i < BTM_MAX_LINKS && n->timed; i++) {
        const peer_t *q = n->links[i].up && n->links[i].has_peer ? peer_find(n, &n->links[i].peer) : NULL;
        if (!q || !(q->flags & EXT_TIMED)) continue;
        int32_t ahead = (int32_t)(q->stamp + (t - q->last) / 1000 - wall(n));
        if (ahead < (int32_t)TOO_OLD / 2) agree = 1;
        else if ((uint32_t)ahead > most) most = (uint32_t)ahead;
    }
    int odd = agree || !most ? 0 : most < TOO_OLD_PUB - TOO_OLD ? 1 : 2;
    if (odd == n->odd) return;
    n->odd = (uint8_t)odd;
    for (int i = 0; i < BTM_MAX_LINKS; i++) n->links[i].answer = n->links[i].asked; /* tell the neighbours again */
    n->quick = QUICK_MAX;
    announce_soon(n);
}

/* Returns 1: pass it on, 0: do not, -1: do not, but the same packet from somebody else may be good. */
static int on_announce(btm_node *n, int li, const uint8_t *p, size_t len, int left) {
    /* keys, capabilities and name; neighbours; flags, reach, interval and stamp; perhaps our nonce */
    size_t at = 89, end = len - SIG;
    if (len < 89 + 1 + EXT + SIG || p[88] > BTM_NAME_MAX || (at += p[88]) + 1 + EXT > end) return 0;
    const uint8_t *near_list = p + at, *ext = near_list + 1 + 4u * near_list[0];
    if (ext + EXT > p + end || (ext[0] & EXT_ECHO && ext + EXT + NONCE > p + end)) return 0;
    if (left > ext[1]) return -1; /* the hops left are not signed, so this says nothing about the packet */
    link_t *l = &n->links[li];
    btm_id src, id;
    memcpy(src.b, p + 6, BTM_ID_LEN);
    compute_id(p + 22, p + 54, &id);
    if (!same(&id, &src)) { n->stats.dropped_invalid++; return 0; }

    uint32_t t = now(n), pid = get32(p + 2), stamp = get32(ext + 3);
    int hops = ext[1] - left, timed = ext[0] & EXT_TIMED, restarted = 0, doubtful = 0;
    peer_t *q = peer_find(n, &src);
    past_t *o = q ? NULL : past_find(n, &src, NULL);

    /* Whoever claims to be at the other end of this link must have signed our nonce. */
    int here = hops == 0 && l->has_peer && same(&l->peer, &src), arrived = 0;
    int proof = hops == 0 && ext[0] & EXT_ECHO && !memcmp(ext + EXT, l->nonce, NONCE);
    if (hops == 0 && !here) {
        if (!proof) return -1;
        arrived = 1;
    }
    /* Recordings of earlier announcements must not redirect packets or bring back the departed.
     * A nonce is proof enough; otherwise the signed time has to advance. A peer without a clock has a
     * random number for each run instead: then we can only tell the order within one run. */
    if (timed && n->timed && !proof && !here && stamp + TOO_OLD < wall(n)) return 0;
    if (q || o) {
        uint32_t last = q ? q->stamp : o->stamp, last_id = q ? q->ann_id : o->ann_id;
        int was_timed = (q ? q->flags : o->flags) & EXT_TIMED, newer = (int32_t)(pid - last_id) > 0;
        if (timed && was_timed) {
            restarted = !newer;
            /* a time in the future was a wrong clock and proves nothing */
            if (!proof && (stamp < last || (stamp == last && !newer)) && !(n->timed && last > wall(n) + CLOCKS_DIFFER)) return 0;
        } else if (stamp == last) {
            if (!newer) return 0;
        } else {
            /* From the run before, unless that one is still going on and this is a recording. */
            if (!proof && q && stamp == q->old_stamp && (int32_t)(pid - q->old_id) <= 0) return 0;
            restarted = 1;
            doubtful = !proof && q;
        }
    }
    /* One neighbour can introduce as many people as fit in our table, then about ten a second. */
    if (!take(&l->announced, t, 2200, 120000, len)) { n->stats.dropped_queue++; return 0; }
    if (!q && !peer_room(n, src.b, hops, li)) return 1; /* no place for it here, but others may have */
    if (crypto_ed25519_check(p + len - SIG, p + 22, p, len - SIG)) {
        n->stats.dropped_invalid++;
        return 0;
    }

    char name[BTM_NAME_MAX + 1];
    copy_text(name, p + 89, p[88], BTM_NAME_MAX);
    uint16_t caps = (uint16_t)get16(p + 86);
    int fresh = !q, changed = 0, pass = 1;
    if (fresh) {
        q = peer_alloc(n, &src, hops, li);
        if (!q) return 1;
        memcpy(q->ed, p + 22, 32);
        memcpy(q->dh, p + 54, 32);
        q->passed_at = t - 60000;
#if PER_AUTHOR
        q->reset_at = t - 60000;
#endif
        if (o) { q->newest = o->newest; q->got = o->got; o->used = 0; }
        else restarted = 1;
    }
    if (restarted) {
        if ((int32_t)(pid - q->newest) <= 0) { q->newest = pid - 1; q->got = 0; } /* it counts from somewhere else now */
        q->passed_at = t - 60000;
    }
    cast_mark(&q->newest, &q->got, pid);
    if (stamp != q->stamp && !timed) { q->old_stamp = q->stamp; q->old_id = q->ann_id; }
    if (doubtful) seek(n, &src); /* perhaps a recording: if it is still in its former run, it says so */
    q->ann_id = pid;
    q->stamp = stamp;
    q->flags = ext[0];
    q->reach = ext[1];
    q->interval = ext[2] ? ext[2] : 120;
    /* Always follow the first copy of the newest announcement: that path works right now,
     * while an older route with fewer hops may already be broken. Direct links are
     * preferred in egress(). Paths of one announcement form a tree, so no loops. */
    int lost = q->link < 0 || !usable(n, &n->links[q->link]);
    q->link = (int8_t)li;
    if (hops && direct(n, &src)) hops = 0;
    changed |= q->hops != hops || q->caps != caps || strcmp(q->name, name) != 0;
    q->hops = (uint8_t)hops;
    q->caps = caps;
    strcpy(q->name, name);
    q->last = t;
    uint8_t near[BTM_MAX_NEAR][4] = {{0}}, old[BTM_MAX_NEAR][4], c = 0, oc = q->n_near;
    for (; c < near_list[0] && c < BTM_MAX_NEAR; c++) memcpy(near[c], near_list + 1 + 4u * c, 4);
    memcpy(old, q->near, sizeof old);
    memcpy(q->near, near, sizeof near);
    q->n_near = c;
    if (c != oc || memcmp(near, old, sizeof near)) {
        changed = 1;
        for (int i = 0; i < oc; i++) { /* has it lost the last known connection to somebody? */
            if (listed(n, old[i])) continue;
            for (int k = 0; k < BTM_MAX_PEERS; k++)
                if (n->peers[k].used && !memcmp(n->peers[k].id.b, old[i], 4) && !direct(n, &n->peers[k].id)) fade(n, &n->peers[k]);
        }
    }
#if BTM_TREES
    if (ext[0] & EXT_ECHO) memcpy(q->echo, ext + EXT, NONCE);
    memcpy(q->sig, p + len - SIG, SIG);
    q->left = (uint8_t)(left > 1 ? left - 1 : 0);
    if (rebuild(q, n->out) != len || memcmp(n->out + 2, p + 2, len - 2)) q->left = 0; /* from a newer version */
    tree_route(n, q, li);
    if (fresh && n->n_peers > SMALL_NET) { /* let the neighbours ask, then nobody gets it twice */
        q->lazy = 0xffff;
        for (int i = 0; i < BTM_MAX_LINKS; i++) if (n->links[i].up && n->links[i].trees == NO_TREES) q->lazy &= (uint16_t)~BIT(i);
    }
#endif
    if (proof && l->doubt < DEAD) pass = 0; /* meant for us only; but if we had given it up, the others have too */
    else if (!proof && !usable(n, l)) pass = 0; /* we hear them but cannot send there: others must find another way */
    else if (t - q->passed_at < QUICK_MS / 2) pass = 0; /* nobody needs to announce itself more often */
    else q->passed_at = t;

    if (fresh) {
        if (n->n_peers <= SMALL_NET) announce_soon(n); /* in larger networks its neighbour tells it about us */
    }
    if (fresh || lost || arrived) kick(n, &src, hops ? rnd32(n) % 500 : 0, fresh);
    if (fresh || changed) {
        btm_event e = ev_new(fresh ? BTM_EV_PEER_UP : BTM_EV_PEER_UPDATE, &src);
        e.name = name;
        e.caps = caps;
        e.hops = q->hops;
        emit(n, &e);
    }
    if (arrived && l->up) {
        l->has_peer = 1;
        l->peer = src;
        l->dup = 0;
        btm_event e = ev_new(BTM_EV_LINK_PEER, &src);
        e.link = li;
        emit(n, &e);
        dedupe_links(n, li); /* needs the peer's capabilities */
        own_pass(n);
        compare_clocks(n);
        for (int i = 0; i < BTM_MAX_TX; i++) { /* perhaps those we have lost are behind this neighbour */
            const peer_t *w = n->tx[i].used ? peer_find(n, &n->tx[i].peer) : q;
            if (!w || w->link < 0) kick(n, &n->tx[i].peer, rnd32(n) % 500, 0);
        }
        announce_soon(n); /* our list of neighbours changed */
#if BTM_TREES
        if (!l->dup) tree_link_up(n, li);
#endif
    }
#if BTM_TREES
    if (proof && (arrived || restarted) && n->caps & BTM_CAP_RELAY) /* the others do not get this announcement */
        for (int i = 0; i < BTM_MAX_LINKS; i++) if (i != li && n->links[i].up && !n->links[i].dup) tell(n, q, i);
#endif
    if (here && proof && l->doubt) { /* alive, and no worse than the other link */
        l->doubt = 0;
        int k = twin(n, li, 0);
        if (k >= 0) prefer(n, li, k);
    }
    return pass;
}

/* ---- Sessions ---- */
static void hs_send(btm_node *n, hs_t *h) {
    uint8_t *p = n->out;
    header(n, p, P_HANDSHAKE, &h->peer);
    p[HDR_U] = h->step;
    put32(p + HDR_U + 1, h->tag);
    memcpy(p + HDR_U + 5, h->msg, h->msg_len);
    p[1] = n->ttl;
    h->sent_at = now(n);
    n->spread = h->tries > 0; /* no answer: the usual way may be blocked, so try all */
    unicast(n, p, HDR_U + 5u + h->msg_len, CTRL, -1);
    n->spread = 0;
}
static void hs_free(hs_t *h) { crypto_wipe(h, sizeof *h); }

static hs_t *hs_new(btm_node *n, const btm_id *peer, int initiator, uint32_t tag, int link) {
    hs_t *h = NULL;
    for (int i = 0; i < BTM_MAX_HANDSHAKES && !h; i++) if (!n->hs[i].used) h = &n->hs[i];
    if (!h) { /* a flood of half-open handshakes must not lock out the others: the link that
               * occupies most places gives up its oldest one */
        uint32_t t = now(n);
        int most = 0;
        for (int i = 0; i < BTM_MAX_HANDSHAKES; i++) {
            int c = n->hs[i].link == link;
            for (int k = 0; k < BTM_MAX_HANDSHAKES; k++) c += n->hs[k].link == n->hs[i].link;
            if (!h || c > most || (c == most && t - n->hs[i].sent_at > t - h->sent_at)) h = &n->hs[i], most = c;
        }
        if (initiator && h->initiator && t - h->sent_at < HS_RETRY_MS) return NULL;
    }
    memset(h, 0, sizeof *h);
    h->used = 1;
    h->initiator = (uint8_t)initiator;
    h->link = (int8_t)link;
    h->peer = *peer;
    h->tag = tag;
    uint8_t pro[9 + 2 * BTM_ID_LEN], e_sk[32];
    memcpy(pro, "btm-hs-v1", 9);
    memcpy(pro + 9, initiator ? n->id.b : peer->b, BTM_ID_LEN);
    memcpy(pro + 9 + BTM_ID_LEN, initiator ? peer->b : n->id.b, BTM_ID_LEN);
    n->host.random(n->host.user, e_sk, 32);
    btm_noise_init(&h->ns, initiator, pro, sizeof pro, n->dh_sk, n->dh_pk, e_sk);
    crypto_wipe(e_sk, sizeof e_sk);
    return h;
}

static void hs_start(btm_node *n, const btm_id *peer) {
    hs_t *h = hs_find(n, peer, 0, NULL);
    /* Under way. If it is the other side that began, wait only so long: that may be a forgery. */
    if (hs_find(n, peer, 1, NULL) || (h && now(n) - h->since < HS_RETRY_MS)) return;
    h = hs_new(n, peer, 1, rnd32(n), -1);
    if (!h) return;
    h->step = 1;
    h->msg_len = (uint8_t)btm_noise_write(&h->ns, h->msg, NULL, 0);
    /* If both begin and lose their messages, they must not repeat them at the same time again. */
    h->retry_at = now(n) + HS_RETRY_MS + (memcmp(n->id.b, peer->b, BTM_ID_LEN) < 0 ? 0 : 500);
    hs_send(n, h);
}

static void session_install(btm_node *n, hs_t *h) {
    session_t *s = session_find(n, &h->peer);
    uint32_t t = now(n);
    for (int i = 0; i < BTM_MAX_SESSIONS && !s; i++) if (!n->sessions[i].used) s = &n->sessions[i];
    if (!s) { /* least recently used, if possible of a peer our user never wrote to */
        for (int pass = 0; pass < 3 && !s; pass++)
            for (int i = 0; i < BTM_MAX_SESSIONS; i++) {
                session_t *c = &n->sessions[i];
                if ((pass < 1 && c->ours) || (pass < 2 && has_transfer(n, &c->peer))) continue;
                if (!s || t - c->last_used > t - s->last_used) s = c;
            }
    }
    int again = s->used && same(&s->peer, &h->peer), ours = again && s->ours;
    uint64_t old = again ? s->xfers : 0;
    uint32_t xfer = again ? s->xfer : 0;
    memset(s, 0, sizeof *s);
    s->used = 1;
    s->ours = (uint8_t)ours;
    s->initiator = h->initiator;
    s->peer = h->peer;
    s->tag = h->tag;
    s->born = s->last_used = t;
    s->reset_at = t - 60000;
    s->xfers = old;
    s->xfer = xfer;
    if (h->initiator) {
        btm_noise_split(&h->ns, s->ktx, s->krx);
        s->msg3_len = h->msg_len;
        memcpy(s->msg3, h->msg, h->msg_len);
    } else {
        btm_noise_split(&h->ns, s->krx, s->ktx);
    }
    n->stats.handshakes++;
    btm_id peer = h->peer;
    int h_tries = h->tries;
    for (int i = 0; i < BTM_MAX_HANDSHAKES; i++) if (n->hs[i].used && same(&n->hs[i].peer, &peer)) hs_free(&n->hs[i]);
    if (h_tries) answered(n, &peer, 1);
    kick(n, &peer, 0, 1);
    btm_event e = ev_new(BTM_EV_SESSION, &peer);
    emit(n, &e);
}

/* The handshake payload is the peer's Ed25519 key; together with the authenticated
 * X25519 key it must hash to the ID the peer claims. */
static int hs_verify(hs_t *h, const uint8_t *payload, int len) {
    btm_id id;
    if (len != 32) return 0;
    compute_id(payload, h->ns.rs, &id);
    return same(&id, &h->peer);
}

static void on_handshake(btm_node *n, int li, const btm_id *src, const uint8_t *b, size_t len) {
    if (len < 5 + 32 || len > 5 + HS_MSG_MAX) return;
    int step = b[0];
    uint32_t tag = get32(b + 1), t = now(n), since = t;
    const uint8_t *m = b + 5;
    size_t ml = len - 5;
    session_t *s = session_find(n, src);
    uint8_t payload[HS_MSG_MAX];
    if (step == 1) {
        if (s && s->tag == tag) return;
        hs_t *own = hs_find(n, src, 1, NULL);
        if (own && memcmp(n->id.b, src->b, BTM_ID_LEN) < 0) { /* both began: the lower ID leads */
            if (t - own->sent_at > 300) hs_send(n, own); /* ours seems to be lost */
            return;
        }
        /* Ours stays open: this one may be forged. Whichever is completed first wins. */
        for (int i = 0; i < BTM_MAX_HANDSHAKES; i++) {
            hs_t *h = &n->hs[i];
            if (!h->used || h->initiator || !same(&h->peer, src)) continue;
            if (h->tag == tag && !memcmp(h->ns.re, m, 32)) { hs_send(n, h); return; }
            if (t - h->since > t - since) since = h->since;
        }
        hs_t *h = hs_new(n, src, 0, tag, li);
        int w;
        if (!h) return;
        if (btm_noise_read(&h->ns, m, ml, payload) < 0 ||
            (w = btm_noise_write(&h->ns, h->msg, n->ed_pk, 32)) < 0) {
            hs_free(h);
            return;
        }
        h->since = since;
        h->step = 2;
        h->msg_len = (uint8_t)w;
        h->retry_at = t + HS_RETRY_MS;
        hs_send(n, h);
        return;
    }
    if (step != 2 && step != 3) return;
    for (int i = 0; i < BTM_MAX_HANDSHAKES; i++) {
        hs_t *h = &n->hs[i];
        if (!h->used || h->initiator != (step == 2) || h->tag != tag || !same(&h->peer, src)) continue;
        /* An answer from anybody else changes nothing: the real one may still be on its way. */
        btm_noise before = h->ns;
        int w = btm_noise_read(&h->ns, m, ml, payload);
        if (w >= 0 && !hs_verify(h, payload, w)) w = -1;
        if (w >= 0 && step == 2) w = btm_noise_write(&h->ns, h->msg, n->ed_pk, 32);
        if (w < 0) h->ns = before;
        crypto_wipe(&before, sizeof before);
        if (w < 0) { n->stats.dropped_invalid++; continue; }
        if (step == 2) {
            h->step = 3;
            h->msg_len = (uint8_t)w;
            hs_send(n, h);
        }
        session_install(n, h);
        return;
    }
    if (step == 2 && s && s->initiator && s->tag == tag && s->msg3_len) { /* our message 3 was lost */
        uint8_t *p = n->out;
        header(n, p, P_HANDSHAKE, src);
        p[HDR_U] = 3;
        put32(p + HDR_U + 1, tag);
        memcpy(p + HDR_U + 5, s->msg3, s->msg3_len);
        p[1] = n->ttl;
        n->spread = 1;
        unicast(n, p, HDR_U + 5u + s->msg3_len, CTRL, -1);
        n->spread = 0;
    }
}

/* Encrypt the plen bytes already placed at n->out + HDR_S and send them. */
static int seal_send(btm_node *n, session_t *s, size_t plen, int q) { /* 0 if nothing could be sent */
    uint8_t *p = n->out;
    header(n, p, q == BULK ? P_BULK : P_DATA, &s->peer);
    put32(p + HDR_U, s->tag);
    put32(p + HDR_U + 4, s->ntx);
    btm_aead_seal(s->ktx, s->ntx++, p, HDR_S, p + HDR_S, p + HDR_S + plen, p + HDR_S, plen);
    p[1] = n->ttl;
    s->last_used = now(n);
    return unicast(n, p, HDR_S + plen + MAC, q, -1);
}

static int replay_ok(const session_t *s, uint32_t ctr) {
    if (ctr >= s->rx_max) return ctr != UINT32_MAX;
    uint32_t back = s->rx_max - 1 - ctr;
    return back < 128 && !(s->rx_win[back / 32] >> (back % 32) & 1);
}
static void replay_mark(session_t *s, uint32_t ctr) {
    if (ctr >= s->rx_max) {
        uint32_t by = ctr + 1 - s->rx_max;
        uint32_t w[4] = {0, 0, 0, 0};
        for (uint32_t i = 0; i < 128; i++)
            if (i >= by && s->rx_win[(i - by) / 32] >> ((i - by) % 32) & 1) w[i / 32] |= 1u << (i % 32);
        memcpy(s->rx_win, w, sizeof w);
        s->rx_max = ctr + 1;
        s->rx_win[0] |= 1;
    } else {
        uint32_t back = s->rx_max - 1 - ctr;
        s->rx_win[back / 32] |= 1u << (back % 32);
    }
}

/* ---- Transfers ---- */
/* Confirmations and refusals get lost too, so the answer to a repeated offer must be the same as before.
 * The table holds the last BTM_DONE of all peers; each session also remembers 64 messages of its own. */
enum { ARRIVED = 1, REFUSED = 2 };
static void done_add(btm_node *n, const btm_id *peer, uint32_t x, int what) {
    session_t *s = what == ARRIVED ? session_find(n, peer) : NULL;
    n->done[n->done_pos].peer = (get32(peer->b) & ~1u) | (what == REFUSED);
    n->done[n->done_pos].xfer = x;
    n->done_pos = (uint16_t)((n->done_pos + 1) % BTM_DONE);
    if (!s) return;
    int32_t d = (int32_t)(x - s->xfer);
    if (d > 63 || d < -4096) s->xfers = 0; /* far back: the peer has started again with new numbers */
    if (d > 63 || d < -4096 || d > 0) {
        if (d > 0 && d < 64) s->xfers <<= d;
        s->xfer = x;
        s->xfers |= 1;
    } else if (d > -64) s->xfers |= 1ull << -d;
}
static int done_has(btm_node *n, const btm_id *peer, uint32_t x) {
    for (int k = 1; k <= BTM_DONE; k++) { /* the newest first */
        int i = (n->done_pos + BTM_DONE - k) % BTM_DONE;
        if (n->done[i].xfer == x && !((n->done[i].peer ^ get32(peer->b)) >> 1)) return n->done[i].peer & 1 ? REFUSED : ARRIVED;
    }
    const session_t *s = session_find(n, peer);
    return s && s->xfer - x < 64 && s->xfers >> (s->xfer - x) & 1 ? ARRIVED : 0;
}

static void send_ack(btm_node *n, session_t *s, uint32_t x, int status, uint32_t cum, uint64_t sack) {
    uint8_t *b = n->out + HDR_S;
    b[0] = D_ACK;
    put32(b + 1, x);
    b[5] = (uint8_t)status;
    b[6] = BTM_WINDOW;
    put32(b + 7, cum);
    put64(b + 11, sack);
    seal_send(n, s, ACK_LEN, CTRL);
}
static void rx_ack(btm_node *n, rx_t *r) {
    session_t *s = session_find(n, &r->peer);
    r->ack_pending = r->since_ack = 0;
    if (s) send_ack(n, s, r->id, r->accepted ? ACK_ACTIVE : ACK_PENDING, r->cum, r->sack);
}
static void send_cancel(btm_node *n, const btm_id *peer, uint32_t x, int reason, int to_sender) {
    session_t *s = session_find(n, peer);
    if (!s) return;
    uint8_t *b = n->out + HDR_S;
    b[0] = D_CANCEL;
    put32(b + 1, x);
    b[5] = (uint8_t)reason;
    b[6] = (uint8_t)to_sender;
    seal_send(n, s, 7, CTRL);
}
/* Tell the sender what became of its message. */
static void answer(btm_node *n, const btm_id *peer, uint32_t x, int what) {
    session_t *s = session_find(n, peer);
    if (what == REFUSED) send_cancel(n, peer, x, BTM_REASON_REJECTED, 1);
    else if (s) send_ack(n, s, x, ACK_DONE, 0, 0);
}
/* The application does not want it, or could not store it. */
static int refuse(btm_node *n, const btm_id *peer, uint32_t x, int reason) {
    rx_t *r = rx_find(n, peer, x);
    if (n->handing && n->handing == x && same(&n->handing_to, peer)) n->handing = 0; /* inside its MESSAGE event */
    else if (!r) return BTM_ERR_NOT_FOUND;
    if (r) r->used = 0;
    done_add(n, peer, x, REFUSED);
    send_cancel(n, peer, x, reason, 1);
    return BTM_OK;
}

static void tx_fail(btm_node *n, tx_t *t, int reason) {
    btm_event e = ev_new(BTM_EV_FAILED, &t->peer);
    e.xfer = t->id;
    e.kind = t->kind;
    e.size = t->size;
    e.reason = (uint8_t)reason;
    e.outgoing = 1;
    t->used = 0;
    emit(n, &e);
}
static void rx_fail(btm_node *n, rx_t *r, int reason) {
    btm_event e = ev_new(BTM_EV_FAILED, &r->peer);
    e.xfer = r->id;
    e.kind = r->kind;
    e.size = r->size;
    e.reason = (uint8_t)reason;
    r->used = 0;
    emit(n, &e);
}

static int tx_read(btm_node *n, const tx_t *t, uint64_t off, uint8_t *buf, uint32_t len) {
    if (!len) return 0;
    if (t->data) { memcpy(buf, t->data + off, len); return 0; }
    return n->host.read ? n->host.read(n->host.user, t->id, off, buf, len) : -1;
}

static int send_offer(btm_node *n, session_t *s, tx_t *t) {
    uint8_t *b = n->out + HDR_S;
    size_t ml = strlen(t->mime), nl = strlen(t->name), len = OFFER_HDR + ml + nl;
    int inl = t->size <= PLAIN_MAX - len;
    b[0] = D_OFFER;
    put32(b + 1, t->id);
    b[5] = t->kind;
    b[6] = (uint8_t)inl;
    put64(b + 7, t->size);
    put16(b + 15, CHUNK_MAX);
    b[17] = (uint8_t)ml;
    b[18] = (uint8_t)nl;
    memcpy(b + OFFER_HDR, t->mime, ml);
    memcpy(b + OFFER_HDR + ml, t->name, nl);
    if (inl) {
        if (tx_read(n, t, 0, b + len, (uint32_t)t->size)) return -1;
        len += (size_t)t->size;
    }
    seal_send(n, s, len, CTRL);
    return 0;
}

static int send_chunk(btm_node *n, session_t *s, tx_t *t, uint32_t idx) {
    uint8_t *b = n->out + HDR_S;
    uint64_t off = (uint64_t)idx * CHUNK_MAX, left = t->size - off;
    uint32_t len = left < CHUNK_MAX ? (uint32_t)left : CHUNK_MAX;
    b[0] = D_CHUNK;
    put32(b + 1, t->id);
    put32(b + 5, idx);
    if (tx_read(n, t, off, b + 9, len)) return -1;
    seal_send(n, s, 9 + len, BULK);
    t->sent[idx % BTM_WINDOW] = now(n);
    return 0;
}

/* Bulk data is only queued while the queues it would enter are short. That keeps latency
 * low and makes the Bluetooth stack's own flow control pace the sender. */
static int bulk_room(btm_node *n, const btm_id *dst) {
    int li = egress(n, dst), any = 0;
    if (li >= 0 && !around(n, dst)) return n->links[li].q[BULK].len <= PUMP_LOW;
    for (int i = 0; i < BTM_MAX_LINKS; i++)
        if (usable(n, &n->links[i])) {
            any = 1;
            if (n->links[i].q[BULK].len > PUMP_LOW) return 0;
        }
    return any;
}

static uint32_t tx_span(const tx_t *t) { return t->next - t->base; }
static uint32_t tx_inflight(const tx_t *t) {
    uint32_t c = 0;
    for (uint32_t i = 0; i < tx_span(t); i++) c += !((t->acked | t->lost) >> i & 1);
    return c;
}

static void pump_one(btm_node *n, tx_t *t) {
    if (!peer_find(n, &t->peer)) { /* never heard of it, or no place in the table: ask where it is */
        if (!due(now(n), t->offer_at)) return;
        if (t->backoff || n->n_peers >= BTM_MAX_PEERS) seek(n, &t->peer); /* the whole network passes this on, so give it a moment */
        t->offer_at = now(n) + (5000u << (t->backoff > 3 ? 3 : t->backoff));
        if (t->backoff < 8) t->backoff++;
        return;
    }
    session_t *s = session_find(n, &t->peer);
    if (!s) { hs_start(n, &t->peer); return; }
    uint32_t time = now(n);
    if (t->state == TX_OFFER) {
        if (!due(time, t->offer_at)) return;
        peer_t *q = peer_find(n, &t->peer);
        int most = q && q->link >= 0 && !q->hops ? 1 : 3; /* a neighbour: repeating costs nobody else anything */
        uint32_t wait = 1500u << (t->backoff > most ? most : t->backoff);
        if (t->backoff < 8) t->backoff++;
        t->offer_at = time + wait;
        s->ours = 1;
        n->spread = t->backoff > 1; /* no answer: a device on the usual way may be silent */
        if (send_offer(n, s, t)) tx_fail(n, t, BTM_REASON_READ);
        n->spread = 0;
        return;
    }
    uint32_t win = t->rwnd < BTM_WINDOW ? t->rwnd : BTM_WINDOW, inflight = tx_inflight(t);
    while (inflight < t->cwnd / 16u && bulk_room(n, &t->peer)) {
        uint32_t idx = t->next;
        if (t->lost) {
            uint32_t i = 0;
            while (!(t->lost >> i & 1)) i++;
            t->lost &= ~(1ull << i);
            t->rtx |= 1ull << i;
            idx = t->base + i;
            n->stats.retransmits++;
        } else if (t->next < t->nchunks && tx_span(t) < win) {
            t->next++;
        } else break;
        if (send_chunk(n, s, t, idx)) { tx_fail(n, t, BTM_REASON_READ); return; }
        inflight++;
    }
}
static void pump(btm_node *n) {
    for (int i = 0; i < BTM_MAX_TX; i++) if (n->tx[i].used) pump_one(n, &n->tx[i]);
}

static void rtt_sample(tx_t *t, uint32_t ms) {
    if (!t->srtt) {
        t->srtt = ms ? ms : 1;
        t->rttvar = ms / 2;
    } else {
        uint32_t d = ms > t->srtt ? ms - t->srtt : t->srtt - ms;
        t->rttvar = (3 * t->rttvar + d) / 4;
        t->srtt = (7 * t->srtt + ms) / 8;
        if (!t->srtt) t->srtt = 1;
    }
    t->rto = t->srtt + 4 * t->rttvar + ACK_DELAY_MS;
    if (t->rto < RTO_MIN) t->rto = RTO_MIN;
    if (t->rto > RTO_MAX) t->rto = RTO_MAX;
}
static void cwnd_cut(tx_t *t, uint32_t time) {
    if (time - t->recover_at < t->srtt) return; /* once per round trip */
    t->recover_at = time;
    t->cwnd = (uint16_t)(t->cwnd * 7u / 10u);
    if (t->cwnd < 32) t->cwnd = 32;
    t->ssthresh = t->cwnd;
}

static void on_ack(btm_node *n, const btm_id *src, const uint8_t *b, size_t len) {
    if (len < ACK_LEN) return;
    tx_t *t = tx_find(n, src, get32(b + 1));
    if (!t) return;
    uint32_t time = now(n), cum = get32(b + 7);
    uint64_t sack = get64(b + 11);
    if (t->state == TX_OFFER) answered(n, src, t->backoff > 1);
    if (b[5] == ACK_DONE) {
        btm_event e = ev_new(BTM_EV_DELIVERED, src);
        e.xfer = t->id;
        e.kind = t->kind;
        e.size = t->size;
        e.outgoing = 1;
        t->used = 0;
        emit(n, &e);
        return;
    }
    if (b[5] == ACK_PENDING) { /* the user at the other end has not decided yet */
        t->offer_at = time + 5000;
        t->progress_at = time;
        return;
    }
    if (t->state == TX_OFFER) {
        t->state = TX_SENDING;
        t->progress_at = time;
        t->recover_at = time - 60000;
    }
    t->rwnd = b[6] > 64 ? 64 : b[6];
    if (cum < t->base || cum > t->next) return;
    uint32_t span = tx_span(t), newly = 0, sample = UINT32_MAX;
    int hi = -1;
    for (uint32_t i = 0; i < span; i++) {
        uint32_t idx = t->base + i;
        int a = idx < cum || (idx > cum && (shr(sack, idx - cum - 1) & 1));
        if (!a) continue;
        hi = (int)i;
        if (t->acked >> i & 1) continue;
        t->acked |= 1ull << i;
        t->lost &= ~(1ull << i);
        newly++;
        if (!(t->rtx >> i & 1)) sample = time - t->sent[idx % BTM_WINDOW];
    }
    if (sample != UINT32_MAX) rtt_sample(t, sample);
    int cut = 0;
    for (int i = 0; i + 3 <= hi; i++) /* three later chunks arrived: this one is gone */
        if (!((t->acked | t->lost) >> i & 1) &&
            time - t->sent[(t->base + (uint32_t)i) % BTM_WINDOW] > t->srtt + t->srtt / 4) {
            t->lost |= 1ull << i;
            cut = 1;
        }
    if (cut) cwnd_cut(t, time);
    for (uint32_t i = 0; i < newly && t->cwnd < BTM_WINDOW * 16; i++)
        t->cwnd = (uint16_t)(t->cwnd + (t->cwnd < t->ssthresh ? 16 : 256 / t->cwnd + 1));
    uint32_t adv = cum - t->base;
    t->acked = shr(t->acked, adv);
    t->lost = shr(t->lost, adv);
    t->rtx = shr(t->rtx, adv);
    t->base = cum;
    if (newly) {
        t->progress_at = time;
        btm_event e = ev_new(BTM_EV_PROGRESS, src);
        uint64_t off = (uint64_t)cum * CHUNK_MAX;
        e.xfer = t->id;
        e.kind = t->kind;
        e.size = t->size;
        e.offset = off < t->size ? off : t->size;
        e.outgoing = 1;
        emit(n, &e);
    }
    if (t->used) pump_one(n, t);
}

static void on_offer(btm_node *n, session_t *s, const uint8_t *b, size_t len) {
    if (len < OFFER_HDR) return;
    uint32_t x = get32(b + 1);
    uint64_t size = get64(b + 7);
    uint32_t chunk = get16(b + 15);
    size_t ml = b[17], nl = b[18], head = OFFER_HDR + ml + nl;
    if (!x || len < head || ml > BTM_MIME_MAX || nl > BTM_FILE_MAX) return;
    btm_id src = s->peer;
    int known = done_has(n, &src, x);
    if (known) { answer(n, &src, x, known); return; }
    rx_t *r = rx_find(n, &src, x);
    if (r) { r->last_rx = now(n); rx_ack(n, r); return; }
    char mime[BTM_MIME_MAX + 1], name[BTM_FILE_MAX + 1];
    copy_text(mime, b + OFFER_HDR, ml, BTM_MIME_MAX);
    copy_text(name, b + OFFER_HDR + ml, nl, BTM_FILE_MAX);
    btm_event e = ev_new(BTM_EV_MESSAGE, &src);
    e.xfer = x;
    e.kind = b[5];
    e.size = size;
    e.mime = mime;
    e.name = name;
    if (b[6] & 1) {
        if (size != len - head) return;
        e.data = b + head;
        e.len = (uint32_t)size;
        n->handing = x;
        n->handing_to = src;
        emit(n, &e);
        if (!n->handing) return; /* refused */
        n->handing = 0;
        done_add(n, &src, x, ARRIVED); /* confirmed only now that the application has it */
        answer(n, &src, x, ARRIVED);
        return;
    }
    if (!size || !chunk || chunk > CHUNK_MAX || (size - 1) / chunk >= UINT32_MAX) return;
    /* One peer cannot take all places, and all strangers together leave some to the people we write to. */
    int mine = 0, all = 0;
    for (int i = 0; i < BTM_MAX_RX; i++) all += n->rx[i].used, mine += n->rx[i].used && same(&n->rx[i].peer, &src);
    int room = mine < (BTM_MAX_RX + 3) / 4 && (s->ours || all < BTM_MAX_RX - BTM_MAX_RX / 4);
    for (int i = 0; i < BTM_MAX_RX && !r && room; i++) if (!n->rx[i].used) r = &n->rx[i];
    if (!r) { send_cancel(n, &src, x, BTM_REASON_BUSY, 1); return; }
    memset(r, 0, sizeof *r);
    r->used = 1;
    r->peer = src;
    r->id = x;
    r->kind = b[5];
    r->size = size;
    r->chunk = (uint16_t)chunk;
    r->nchunks = (uint32_t)((size - 1) / chunk) + 1;
    r->last_rx = now(n);
    r->accepted = size <= n->auto_accept;
    strcpy(r->mime, mime);
    strcpy(r->name, name);
    e.type = BTM_EV_OFFER;
    e.accepted = r->accepted;
    rx_ack(n, r);
    emit(n, &e);
}

static void on_chunk(btm_node *n, session_t *s, const uint8_t *b, size_t len) {
    if (len < 10) return;
    uint32_t x = get32(b + 1), idx = get32(b + 5);
    btm_id src = s->peer;
    rx_t *r = rx_find(n, &src, x);
    if (!r) {
        int known = done_has(n, &src, x);
        if (known) answer(n, &src, x, known);
        else send_cancel(n, &src, x, BTM_REASON_UNKNOWN, 1);
        return;
    }
    if (!r->accepted || idx >= r->nchunks) return;
    uint64_t off = (uint64_t)idx * r->chunk, left = r->size - off;
    if (len - 9 != (left < r->chunk ? left : r->chunk)) return;
    r->last_rx = now(n);
    if (idx < r->cum || idx - r->cum >= BTM_WINDOW ||
        (idx > r->cum && (r->sack >> (idx - r->cum - 1) & 1))) { /* duplicate: our ack was lost */
        rx_ack(n, r);
        return;
    }
    int in_order = idx == r->cum && !r->sack;
    if (idx == r->cum) {
        r->cum++;
        while (r->sack & 1) { r->cum++; r->sack >>= 1; }
        r->sack >>= 1;
    } else r->sack |= 1ull << (idx - r->cum - 1);

    btm_event c = ev_new(BTM_EV_CHUNK, &src);
    c.xfer = x;
    c.kind = r->kind;
    c.size = r->size;
    c.offset = off;
    c.data = b + 9;
    c.len = (uint32_t)(len - 9);
    if (r->cum == r->nchunks) {
        char mime[BTM_MIME_MAX + 1], name[BTM_FILE_MAX + 1];
        btm_event e = ev_new(BTM_EV_RECEIVED, &src);
        strcpy(mime, r->mime);
        strcpy(name, r->name);
        e.xfer = x;
        e.kind = r->kind;
        e.size = r->size;
        e.mime = mime;
        e.name = name;
        emit(n, &c); /* here too the application can still refuse, e.g. if its disk is full */
        if (r->used) emit(n, &e);
        if (!r->used) return;
        r->used = 0;
        done_add(n, &src, x, ARRIVED);
        answer(n, &src, x, ARRIVED);
        return;
    }
    r->since_ack++;
    if (!in_order || r->since_ack >= (r->cum < 16 || BTM_WINDOW < 16 ? 2 : 4)) rx_ack(n, r);
    else if (!r->ack_pending) {
        r->ack_pending = 1;
        r->ack_at = now(n) + ACK_DELAY_MS;
    }
    emit(n, &c);
}

static void on_cancel(btm_node *n, const btm_id *src, const uint8_t *b, size_t len) {
    if (len < 7) return;
    uint32_t x = get32(b + 1), time = now(n);
    if (!b[6]) {
        rx_t *r = rx_find(n, src, x);
        if (r) rx_fail(n, r, b[5]);
        return;
    }
    tx_t *t = tx_find(n, src, x);
    if (!t) return;
    if (b[5] == BTM_REASON_BUSY) {
        t->offer_at = time + 3000; /* this does not count as progress, so it fails when its time is up */
    } else if (b[5] == BTM_REASON_UNKNOWN && t->restarts < 3) { /* receiver restarted: start over */
        if (t->state != TX_SENDING) return;
        t->restarts++;
        t->state = TX_OFFER;
        t->base = t->next = 0;
        t->acked = t->lost = t->rtx = 0;
        t->offer_at = time;
        t->backoff = 0;
    } else tx_fail(n, t, b[5]);
}

static void on_data(btm_node *n, int li, const btm_id *src, const uint8_t *p, size_t len) {
    if (len < HDR_S + 1 + MAC) return;
    uint32_t tag = get32(p + HDR_U), ctr = get32(p + HDR_U + 4), t = now(n);
    session_t *s = session_find(n, src);
    if (!s || s->tag != tag) {
        hs_t *h = hs_find(n, src, 0, &tag);
        peer_t *q = peer_find(n, src);
        /* Nothing proves who sent this. So each peer and each link has a limit of its own, and junk from
         * one does not keep us from answering another. */
        uint32_t *last = &n->links[li].reset_at;
#if PER_AUTHOR
        if (q) last = &q->reset_at;
#endif
        if (h) { /* message 3 got lost: ask for it again */
            if (t - h->sent_at > 300) hs_send(n, h);
        } else if (t - *last >= (q ? 100u : 500u)) { /* we lost this session, probably by restarting */
            uint8_t *o = n->out;
            *last = t;
            header(n, o, P_RESET, src);
            put32(o + HDR_U, tag);
            o[1] = n->ttl;
            unicast(n, o, HDR_U + 4, CTRL, -1);
        } else if (q && !s) hs_start(n, src); /* many of them: make a new session ourselves */
        return;
    }
    size_t plen = len - HDR_S - MAC;
    if (!replay_ok(s, ctr) ||
        btm_aead_open(s->krx, ctr, p, HDR_S, n->pt, p + len - MAC, p + HDR_S, plen)) {
        n->stats.dropped_invalid++;
        return;
    }
    replay_mark(s, ctr);
    s->last_used = t;
    switch (n->pt[0]) {
    case D_OFFER: on_offer(n, s, n->pt, plen); break;
    case D_CHUNK: on_chunk(n, s, n->pt, plen); break;
    case D_ACK: on_ack(n, src, n->pt, plen); break;
    case D_CANCEL: on_cancel(n, src, n->pt, plen); break;
    case D_DATAGRAM: {
        btm_event e = ev_new(BTM_EV_DATAGRAM, src);
        e.data = n->pt + 1;
        e.len = (uint32_t)plen - 1;
        emit(n, &e);
        break;
    }
    default: break; /* from a newer version: ignore */
    }
}

/* ---- Publish / subscribe ---- */
static const char *seg_end(const char *s) {
    while (*s && *s != '/') s++;
    return s;
}
static int topic_match(const char *p, const char *t, int depth) {
    for (;;) {
        const char *pe = seg_end(p), *te = t ? seg_end(t) : NULL;
        size_t pl = (size_t)(pe - p);
        if (pl == 2 && p[0] == '*' && p[1] == '*') {
            if (!*pe) return 1;
            if (depth > 8) return 0; /* bound the work a hostile pattern can cause */
            for (;;) {
                if (topic_match(pe + 1, t, depth + 1)) return 1;
                if (!t) return 0;
                te = seg_end(t);
                t = *te ? te + 1 : NULL;
            }
        }
        if (!t) return 0;
        if (!(pl == 1 && *p == '*') && (pl != (size_t)(te - t) || memcmp(p, t, pl))) return 0;
        if (!*pe) return !*te;
        p = pe + 1;
        t = *te ? te + 1 : NULL;
    }
}
int btm_topic_match(const char *pattern, const char *topic) {
    return pattern && topic && topic_match(pattern, topic, 0);
}

/* 0: no, 1: yes, 2: before everything else.
 * Nobody may fill the mesh alone, neither with one identity nor with many invented ones: there is an
 * allowance for each author and for each neighbour that hands us packets. */
static int may_pass(btm_node *n, peer_t *q, int li, uint8_t *p, size_t len) {
    uint32_t t = now(n);
    link_t *l = &n->links[li];
    int flags = p[HDR_B], ok = 1;
    if (flags & PUB_URGENT) { /* three calls at once, then one every 20 seconds; more count as ordinary */
#if PER_AUTHOR
        ok = !q || take(&q->calls, t, 50, 3000, 1000);
#endif
        /* People who have announced themselves have an allowance of their own: others can be invented in any number. */
        if (ok && flags & PUB_KEYS && len <= URGENT_PACKET &&
            (q ? take(&l->calls, t, 3000, 6000, len) : take(&l->strangers, t, 1500, 4000, len))) return 2;
    }
    if (flags & PUB_LIVE) { /* one speaker at a time, and only somebody whose signature we could check takes the place */
        if (memcmp(n->speaker, p + 6, 8) && t - n->speaker_at < 1000) return 0;
        if (q) { memcpy(n->speaker, p + 6, 8); n->speaker_at = t; }
        ok = take(&n->live, t, 5000, 10000, len);
    } else {
#if PER_AUTHOR
        ok = !q || take(&q->posts, t, 1000, 8000, len);
#endif
        ok = ok && take(&l->posts, t, 2000, 8000, len);
    }
    (void)q;
    if (!ok) n->stats.dropped_queue++;
    return ok;
}

static int on_publish(btm_node *n, int li, const uint8_t *p, size_t len, int left) {
    btm_id src, id;
    memcpy(src.b, p + 6, BTM_ID_LEN);
    size_t at = HDR_B + 1;
    int flags = len > HDR_B ? p[HDR_B] : 0;
    const uint8_t *when = p + at, *ed = NULL;
    if (flags & PUB_TIME) at += 4;
    const uint8_t *keys = p + at;
    if (flags & PUB_KEYS) at += 64;
    if (len < at + 2 + SIG) return 0;
    peer_t *q = peer_find(n, &src);
    if (q) ed = q->ed;
    else if (flags & PUB_KEYS) { /* it brings its keys, so nobody needs to know the author already */
        compute_id(keys, keys + 32, &id);
        if (!same(&id, &src)) { n->stats.dropped_invalid++; return 0; }
        ed = keys;
    }
    if (!ed) return 1; /* cannot verify, so do not deliver, but others may know the author */

    uint32_t pid = get32(p + 2), time = flags & PUB_TIME ? get32(when) : 0;
    past_t *o = q ? NULL : past_find(n, &src, NULL);
    if (time && n->timed && time + TOO_OLD_PUB < wall(n)) return 0;
    int restarted = 0;
    if (q || o) { /* an old recording, unless the signed time says that the author has started again */
        uint32_t last = (q ? q->flags : o->flags) & EXT_TIMED ? q ? q->stamp : o->stamp : 0;
        if (!cast_new(q ? q->newest : o->newest, q ? q->got : o->got, pid)) {
            if (!time || !last || time <= last) return 0;
            restarted = 1;
        }
    }
    if (crypto_ed25519_check(p + len - SIG, ed, p, len - SIG)) {
        n->stats.dropped_invalid++;
        return 0;
    }
    if (!q && !o) { o = past_find(n, &src, n->links[li].peer.b); restarted = 1; o->ann_id = pid - 1; }
    uint32_t *newest = q ? &q->newest : &o->newest, *stamp = q ? &q->stamp : &o->stamp;
    uint64_t *got = q ? &q->got : &o->got;
    if (restarted) { *newest = pid - 1; *got = 0; }
    cast_mark(newest, got, pid);
    if (time && o && !(o->flags & EXT_TIMED)) { o->flags |= EXT_TIMED; o->stamp = time; }
    else if ((q ? q->flags : o->flags) & EXT_TIMED && time > *stamp) *stamp = time;
#if BTM_TREES
    if (q) {
        q->first = (uint8_t)li;
        q->weak = left > 0 && 2 * left + 2 <= q->reach - q->hops;
    }
#else
    (void)li;
    (void)left;
#endif

    /* Later versions may add to this format. PUB_KEPT will ask devices to keep a publication for those who come
     * later, and changes nothing else. With PUB_OTHER the content is something else than topic and data: it is
     * signed, limited and passed on like any publication, but not shown. */
    if (flags & PUB_OTHER) return 1;
    const uint8_t *b = p + at, *key = NULL;
    size_t bl = len - at - SIG;
    if (flags & PUB_CHANNEL) {
        if (bl < 24 + MAC + 1) return 1;
        size_t cl = bl - 24 - MAC;
        for (int i = 0; i < BTM_MAX_CHANNELS && !key; i++)
            if (n->channels[i].used && !crypto_aead_unlock(n->pt, b + 24, n->channels[i].key, b, p,
                                                           HDR_B + 1, b + 24 + MAC, cl)) key = n->channels[i].key;
        if (!key) return 1;
        b = n->pt;
        bl = cl;
    }
    size_t tl = b[0];
    if (!tl || tl > BTM_TOPIC_MAX || bl < 1 + tl) return 1;
    char topic[BTM_TOPIC_MAX + 1];
    copy_text(topic, b + 1, tl, BTM_TOPIC_MAX);
    for (int i = 0; i < BTM_MAX_SUBS; i++)
        if (n->subs[i][0] && topic_match(n->subs[i], topic, 0)) {
            btm_event e = ev_new(BTM_EV_PUBLISH, &src);
            e.topic = topic;
            e.name = q ? q->name : "";
            e.data = b + 1 + tl;
            e.len = (uint32_t)(bl - 1 - tl);
            e.encrypted = key != NULL;
            e.channel_key = key;
            e.urgent = (flags & PUB_URGENT) != 0;
            e.time = time;
            emit(n, &e);
            break;
        }
    return 1;
}

/* ---- Packet intake and forwarding ---- */
static seen_t packet_hash(btm_node *n, const uint8_t *p, size_t len) {
    /* Keyed by content, so nobody can suppress a packet by sending junk with its ID first. */
    uint8_t h[8];
    crypto_blake2b_keyed(h, 8, n->seen_key, 32, p, len);
    return (seen_t)get64(h) & ~(seen_t)0xff;
}

/* A second copy of a broadcast. If it came later, but over a shorter path, take that one from now on.
 * Distances still shrink with every step, so this makes no loops. */
static void on_copy(btm_node *n, int li, const uint8_t *p, int left, int again) {
    btm_id src;
    memcpy(src.b, p + 6, BTM_ID_LEN);
    peer_t *q = peer_find(n, &src);
    if (!q || !n->links[li].up) return;
    if ((p[0] & 15) == P_ANNOUNCE && get32(p + 2) == q->ann_id && li != q->link && left < q->reach && usable(n, &n->links[li]) &&
        ((q->hops && q->reach - left < q->hops) || q->link < 0 || !usable(n, &n->links[q->link]))) {
        int old = q->link;
        q->link = (int8_t)li;
        q->hops = (uint8_t)(q->reach - left);
#if BTM_TREES
        q->first = (uint8_t)li;
        q->pruned &= (uint16_t)~BIT(li);
        if (left > q->left + 1) q->left = (uint8_t)(left - 1);
#endif
        li = old;
        if (old < 0) return;
    }
#if BTM_TREES
    if (again && (p[0] & 15) == P_PUBLISH && q->link >= 0 && li != q->link && q->hops && left < q->reach) {
        int old = q->link; /* the usual path cuts packets short: leave it */
        q->link = (int8_t)li;
        q->first = (uint8_t)li;
        q->weak = 0;
        q->pruned &= (uint16_t)~BIT(li);
        li = old;
    }
    if (li >= 0) tree_dup(n, li, p);
#else
    (void)again;
#endif
}

static void packet_rx(btm_node *n, int li, uint8_t *p, size_t len) {
    if (len < HDR_B || p[0] >> 4 != VERSION) {
        link_t *l = &n->links[li];
        n->stats.dropped_invalid++;
        if (len >= HDR_B + 64 + SIG && (p[0] & 15) == P_ANNOUNCE && !l->has_peer && !l->asked && !l->version) {
            l->version = p[0] >> 4 ? p[0] >> 4 : 16;
            btm_event e = ev_new(BTM_EV_LINK_VERSION, NULL);
            e.link = li;
            e.version = p[0] >> 4;
            emit(n, &e);
        }
        return;
    }
    int type = p[0] & 7, wide = p[0] & P_WIDE, left = p[1], fwd = 1, again = 0;
    if (!type || (wide && type != P_HANDSHAKE && type != P_DATA && type != P_RESET)) { n->stats.dropped_invalid++; return; }
    btm_id src;
    memcpy(src.b, p + 6, BTM_ID_LEN);
    if (same(&src, &n->id)) return;
    p[1] = 0;
    int broadcast = type == P_ANNOUNCE || type == P_PUBLISH;
    seen_t hash = packet_hash(n, p, len), *seen = NULL;
    for (int i = 0; i < BTM_SEEN && !seen; i++) if ((n->seen[i] & ~(seen_t)0xff) == hash) seen = &n->seen[i];
    if (seen) {
        n->stats.duplicates++;
        /* The hops left are not signed. A copy that can travel at least twice as far as the one before is
         * passed on again, so that nobody stops a packet by being first with a copy that ends here. */
        again = left >= 2 * (int)(*seen & 0xff) + 2;
        if (broadcast) on_copy(n, li, p, left, again);
        if (!again) return;
    } else {
        seen = &n->seen[n->seen_pos];
        n->seen_pos = (uint16_t)((n->seen_pos + 1) % BTM_SEEN);
        n->stats.rx_packets++;
    }
    *seen = hash | (unsigned)left;
    if (again) (void)0;
    else if (type == P_ANNOUNCE) fwd = on_announce(n, li, p, len, left);
    else if (type == P_PUBLISH) fwd = on_publish(n, li, p, len, left);
    else {
        if (len < HDR_U) { n->stats.dropped_invalid++; return; }
        if (!memcmp(p + HDR_B, n->id.b, BTM_ID_LEN)) {
            fwd = 0;
            n->came = (int8_t)li;
            if (type == P_HANDSHAKE) on_handshake(n, li, &src, p + HDR_U, len - HDR_U);
            else if (type == P_DATA || type == P_BULK) on_data(n, li, &src, p, len);
            else if (type == P_SEEK) announce_soon(n);
            else if (type == P_RESET && len >= HDR_U + 4) {
                session_t *s = session_find(n, &src);
                uint32_t t = now(n);
                /* Unauthenticated, so only a hint: the old session stays until a new one is proven. */
                if (s && s->tag == get32(p + HDR_U) && t - s->born >= 1000 && t - s->reset_at >= 3000) {
                    s->reset_at = t;
                    hs_start(n, &src);
                }
            }
            n->came = -1;
        }
    }
    if (!fwd) *seen |= 0xff; /* settled, whatever other copies say */
    if (fwd < 0) { *seen = 0; return; }
    if (!fwd || left <= 1 || !(n->caps & BTM_CAP_RELAY)) return;
    p[1] = (uint8_t)(left - 1);
    if (broadcast) {
        peer_t *q = peer_find(n, &src);
        int how = type == P_PUBLISH ? may_pass(n, q, li, p, len) : 1;
        if (!how) return;
        n->stats.forwarded++;
        cast(n, q, p, len, li, how == 2);
        return;
    }
    if (wide) { /* nothing proves who sent it: a limit for each sender would let anybody use up somebody else's */
        if (!take(&n->links[li].posts, now(n), 2000, 8000, len)) { n->stats.dropped_queue++; return; }
        flood(n, p, len, CTRL, li);
    } else if (type == P_SEEK) {
        btm_id dst;
        memcpy(dst.b, p + HDR_B, BTM_ID_LEN);
        uint32_t t = now(n);
        int slot = 0;
        for (int i = 0; i < SEEKS; i++) {
            if (same(&n->seeks[i].id, &dst) && t - n->seeks[i].at < SEEK_MS / 2) return;
            if (t - n->seeks[i].at > t - n->seeks[slot].at) slot = i;
        }
        if (!take(&n->links[li].asks, t, 200, 1000, len)) { n->stats.dropped_queue++; return; }
        n->seeks[slot].at = t;
        n->seeks[slot].id = dst;
        flood(n, p, len, CTRL, li);
    } else unicast(n, p, len, type == P_BULK ? BULK : CTRL, li);
    n->stats.forwarded++;
}

/* ---- Links ---- */
/* Answer the question of the other end who is here, but not too often. Returns the time to wait. */
static uint32_t say_hello(btm_node *n, int li, uint32_t t) {
    link_t *l = &n->links[li];
    if (!l->up || !l->answer) return 1000;
    if (!due(t, l->answer_at)) return l->answer_at - t;
    l->answer = 0;
    l->answer_at = t + 300;
    announce(n, li);
    return 1000;
}

int btm_link_up(btm_node *n, int link, int initiator, int mtu) {
    if (link < 0 || link >= BTM_MAX_LINKS || n->links[link].up) return BTM_ERR_ARG;
    link_t *l = &n->links[link];
    memset(l, 0, offsetof(link_t, rx_buf));
    l->up = 1;
    l->initiator = initiator ? 1 : 0;
    l->since = l->heard = l->taken_at = now(n);
    l->mtu = (uint16_t)(mtu > BTM_FRAME_MAX ? BTM_FRAME_MAX : mtu < BTM_FRAME_MIN ? BTM_FRAME_MIN : mtu);
    l->probing = mtu <= 0;
    l->probe_next = mtu > 0 ? N_PROBES : 0;
    l->probe_rounds = mtu > 0 ? 0 : 3;
    l->probe_at = l->since;
    l->hello = 1; /* we ask who is there; the answer is an announcement with our nonce in it */
    l->hellos = 4;
    l->hello_at = l->since + 500;
    l->answer_at = l->since;
    l->reset_at = l->since - 60000;
    l->doubt_at = l->since;
    n->host.random(n->host.user, l->nonce, NONCE);
    announce_soon(n);
    return BTM_OK;
}

void btm_link_down(btm_node *n, int link) {
    if (link < 0 || link >= BTM_MAX_LINKS || !n->links[link].up) return;
    link_t *l = &n->links[link];
    int others = 0, other = -1;
    l->up = 0;
    for (int k = 0; k < OWN; k++) {
        n->own[k].wait &= (uint16_t)~BIT(link);
        if (n->own[k].done & BIT(link)) {
            int before = own_reached(n, k);
            n->own[k].done &= (uint16_t)~BIT(link);
            if (own_reached(n, k) < before) n->own[k].gone++;
        }
    }
#if BTM_TREES
    tree_link_down(n, link);
#endif
    for (int i = 0; i < BTM_MAX_LINKS; i++) others |= n->links[i].up;
    if (l->has_peer && (other = twin(n, link, 0)) < 0 && (other = twin(n, link, 1)) >= 0) {
        n->links[other].dup = 0; /* the spare link takes over */
#if BTM_TREES
        tree_link_up(n, other);
#endif
    }
    for (int i = 0; i < BTM_MAX_PEERS; i++) {
        peer_t *p = &n->peers[i];
        if (!p->used || p->link != link) continue;
        p->link = (int8_t)other;
        if (other >= 0) continue;
        /* Give a peer 10 s to turn up through another route before calling it gone. */
        int was_direct = l->has_peer && same(&p->id, &l->peer);
        if ((was_direct && !listed(n, p->id.b)) || !others) fade(n, p);
    }
    if (others) announce_soon(n);
}

void btm_link_rx(btm_node *n, int link, const uint8_t *d, size_t len) {
    if (link < 0 || link >= BTM_MAX_LINKS || !n->links[link].up || !len) return;
    link_t *l = &n->links[link];
    uint8_t h = d[0];
    l->heard = now(n);
    if (l->doubt >= DEAD && l->heard - l->doubt_at > 300) ask(n, link); /* a sign of life */
    if (h & F_CTRL) {
        if (len < 3) return;
        uint32_t size = get16(d + 1);
        switch (h & F_SEQ) {
        case C_PROBE: if (size == len && size > l->probe_ok) l->probe_ok = (uint16_t)size; break;
        case C_PROBE_OK: if (l->probing && size <= BTM_FRAME_MAX && size > l->mtu) l->mtu = (uint16_t)size; break;
        case C_HELLO:
            if (len < 1 + NONCE) break;
            memcpy(l->theirs, d + 1, NONCE);
            l->version = 0;
            l->asked = l->answer = 1;
            if (now(n) - l->begged_at > 60000) l->begs = 0;
            l->begged_at = now(n);
            if (l->begs < 8) l->begs++;
            if (l->begs == 8 && l->initiator) { /* our answers do not arrive */
                l->begs = 0;
                close_link(n, link);
                return;
            }
#if BTM_TREES
            if (l->begs >= 3) tree_link_up(n, link); /* it has not heard us for a while: tell it everything again */
#endif
            say_hello(n, link, now(n));
            break;
#if BTM_TREES
        case C_HAVE: l->trees = SPEAKS_TREES; for (size_t i = 1; i + WHO + 5 <= len; i += WHO + 5) tree_have(n, link, d + i); break;
        case C_WANT: l->trees = SPEAKS_TREES; for (size_t i = 1; i + WHO + 4 <= len; i += WHO + 4) tree_want(n, link, d + i); break;
        case C_PRUNE: l->trees = SPEAKS_TREES; for (size_t i = 1; i + WHO <= len; i += WHO) tree_prune(n, link, d + i); break;
#endif
        default: break; /* from a newer version: ignore */
        }
        return;
    }
    if (h & F_FIRST) {
        if (l->rx_active) n->stats.frames_lost++;
        l->rx_active = 1;
        l->rx_len = 0;
    } else if (!l->rx_active || (h & F_SEQ) != ((l->rx_seq + 1) & F_SEQ)) {
        if (l->rx_active) n->stats.frames_lost++;
        l->rx_active = 0;
        return;
    }
    l->rx_seq = h & F_SEQ;
    if (l->rx_len + len - 1 > BTM_PACKET_MAX) {
        l->rx_active = 0;
        n->stats.dropped_invalid++;
        return;
    }
    memcpy(l->rx_buf + l->rx_len, d + 1, len - 1);
    l->rx_len = (uint16_t)(l->rx_len + len - 1);
    if (h & F_LAST) {
        l->rx_active = 0;
        packet_rx(n, link, l->rx_buf, l->rx_len);
    }
}

int btm_link_pending(const btm_node *n, int link) {
    if (link < 0 || link >= BTM_MAX_LINKS || !n->links[link].up) return 0;
    const link_t *l = &n->links[link];
    return l->hello || l->probe_ok || l->probe_next < N_PROBES || l->tx_off < l->tx_len || l->q[CTRL].len || l->q[BULK].len || l->q[QUEUES - 1].len ||
           l->owes || (l->gossip && due(now(n), l->gossip_at));
}

size_t btm_link_next(btm_node *n, int link, uint8_t *out) {
    if (link < 0 || link >= BTM_MAX_LINKS || !n->links[link].up) return 0;
    link_t *l = &n->links[link];
    l->taken_at = now(n);
    if (l->hello) {
        l->hello = 0;
        out[0] = F_CTRL | C_HELLO;
        memcpy(out + 1, l->nonce, NONCE);
        return 1 + NONCE;
    }
    if (l->probe_ok) {
        out[0] = F_CTRL | C_PROBE_OK;
        put16(out + 1, l->probe_ok);
        l->probe_ok = 0;
        return 3;
    }
    if (l->probe_next < N_PROBES) {
        uint16_t size = PROBES[l->probe_next++];
        memset(out, 0, size);
        out[0] = F_CTRL | C_PROBE;
        put16(out + 1, size);
        return size;
    }
    if (l->tx_off >= l->tx_len) {
        if (l->q[BULK].len <= PUMP_LOW) pump(n);
        l->tx_off = l->tx_len = 0;
        int q = l->q[CTRL].len ? CTRL : BULK;
#if BTM_URGENT_QUEUE
        if (l->q[FIRST].len && (l->credit >= 0 || !l->q[q].len)) q = FIRST;
#endif
#if BTM_TREES
        size_t g = tree_frame(n, link, out);
        if (g) return g;
        l->turn ^= 1; /* introducing others shares the link with bulk data */
        if (q == BULK && l->owes && (l->turn || !l->q[BULK].len)) l->tx_len = (uint16_t)tree_owed(n, link, l->tx_buf);
#endif
        if (!l->tx_len) {
            if (!l->q[q].len) return 0;
            uint16_t cap;
            uint8_t *b = ring_buf(l, q, &cap), hdr[2];
            ring_copy_out(b, cap, &l->q[q], hdr, 2);
            l->tx_len = (uint16_t)get16(hdr);
            ring_copy_out(b, cap, &l->q[q], l->tx_buf, l->tx_len);
#if BTM_URGENT_QUEUE
            if (q == FIRST) l->credit = (int16_t)(l->credit - 3 * l->tx_len);
            else l->credit = (int16_t)(l->credit + l->tx_len > 1500 ? 1500 : l->credit + l->tx_len);
#endif
        }
    }
    size_t left = (size_t)(l->tx_len - l->tx_off), take = l->mtu - 1u;
    if (take > left) take = left;
    out[0] = (uint8_t)((l->tx_off ? 0 : F_FIRST) | (take == left ? F_LAST : 0) | (l->tx_seq++ & F_SEQ));
    memcpy(out + 1, l->tx_buf + l->tx_off, take);
    l->tx_off = (uint16_t)(l->tx_off + take);
    return take + 1;
}

int btm_link_peer(const btm_node *n, int link, btm_id *out) {
    if (link < 0 || link >= BTM_MAX_LINKS || !n->links[link].up || !n->links[link].has_peer)
        return BTM_ERR_NOT_FOUND;
    *out = n->links[link].peer;
    return BTM_OK;
}

int btm_link_get(const btm_node *n, int link, btm_link_info *o) {
    memset(o, 0, sizeof *o);
    if (link < 0 || link >= BTM_MAX_LINKS || !n->links[link].up) return BTM_ERR_NOT_FOUND;
    const link_t *l = &n->links[link];
    uint32_t t = now(n);
    if (l->has_peer) o->peer = l->peer;
    o->known = l->has_peer;
    o->initiator = l->initiator;
    o->spare = l->dup;
    o->doubt = l->doubt;
    o->mtu = l->mtu;
    o->age_ms = t - l->since;
    o->heard_ms = t - l->heard;
    for (int i = 0; i < QUEUES; i++) o->waiting += l->q[i].len;
    o->waiting += (uint32_t)(l->tx_len - l->tx_off);
    return BTM_OK;
}

/* ---- Timers ---- */
static uint32_t until(uint32_t t, uint32_t at) { return due(t, at) ? 0 : at - t; }

/* The host did not run for a while, e.g. the phone slept. Everything that was due meanwhile is due now,
 * first of all an announcement, because the others may be about to give us up. And nobody counts as
 * gone before he had ten seconds to be heard again. */
static void woke_up(btm_node *n, uint32_t t) {
    n->announce_at = n->quick_at = t;
    n->last_announce = t - QUICK_MS;
    if (!n->grace) n->grace = 10000;
    for (int i = 0; i < BTM_MAX_HANDSHAKES; i++) if (n->hs[i].used) n->hs[i].retry_at = t;
    for (int i = 0; i < BTM_MAX_TX; i++) if (n->tx[i].used) { n->tx[i].offer_at = t; n->tx[i].backoff = 0; }
    for (int i = 0; i < BTM_MAX_RX; i++) n->rx[i].ack_at = t;
    for (int i = 0; i < BTM_MAX_LINKS; i++) {
        link_t *l = &n->links[i];
        l->hello_at = l->answer_at = l->probe_at = l->gossip_at = l->taken_at = t;
    }
#if BTM_TREES
    for (int i = 0; i < BTM_MAX_PEERS; i++) n->wants[i].at = t;
#endif
}

uint32_t btm_tick(btm_node *n) {
    uint32_t t = now(n), wake = 1000, gap = t - n->ticked_at;
    n->ticked_at = t;
    if (gap > 5000) woke_up(n, t);
    else n->grace = (uint16_t)(n->grace > gap ? n->grace - (gap > 1000 ? 1000 : gap) : 0);
    if (t - n->clock_at >= 1000 && n->timed) { /* in steps, as the milliseconds wrap after 49 days */
        uint32_t seconds = (t - n->clock_at) / 1000;
        n->clock += seconds;
        n->clock_at += seconds * 1000;
    }
#define WAKE(ms) do { uint32_t w_ = (ms); if (w_ < wake) wake = w_; } while (0)
    if (due(t, n->announce_at)) announce(n, -1);
    WAKE(until(t, n->announce_at));
    for (int i = 0; i < BTM_MAX_LINKS; i++) {
        link_t *l = &n->links[i];
        if (l->up && l->probe_rounds && l->mtu == BTM_FRAME_MIN && due(t, l->probe_at)) {
            l->probe_rounds--;
            l->probe_next = 0;
            l->probe_at = t + 2000;
        }
        if (l->up && !l->has_peer && !l->version && due(t, l->hello_at)) { /* no answer yet: ask again after 1, 2, 4, 8, 8 ... s */
            l->hello_at = t + (8000u >> l->hellos);
            if (l->hellos) l->hellos--;
            l->hello = 1;
        }
        WAKE(say_hello(n, i, t));
    }
    check_links(n, t);
    own_pass(n);
#if BTM_TREES
    WAKE(tree_tick(n, t));
#endif
    for (int i = 0; i < BTM_MAX_HANDSHAKES; i++) {
        hs_t *h = &n->hs[i];
        if (!h->used) continue;
        if (due(t, h->retry_at)) {
            /* The answering side repeats itself less, as the first message may be forged. */
            if (++h->tries >= (h->initiator ? HS_TRIES : 3)) { hs_free(h); continue; }
            h->retry_at = t + (HS_RETRY_MS << (h->tries > 2 ? 2 : h->tries));
            hs_send(n, h);
        }
        WAKE(until(t, h->retry_at));
    }
    for (int i = 0; i < BTM_MAX_SESSIONS; i++) {
        session_t *s = &n->sessions[i];
        if (s->used && s->initiator && (t - s->born > REKEY_MS || s->ntx > 0x7fffffffu || s->rx_max > 0x7fffffffu) &&
            t - s->reset_at >= 60000 && peer_find(n, &s->peer)) {
            s->reset_at = t;
            hs_start(n, &s->peer);
        }
    }
    for (int i = 0; i < BTM_MAX_TX; i++) {
        tx_t *x = &n->tx[i];
        if (!x->used) continue;
        if (t - x->progress_at > x->timeout && !n->grace) {
            send_cancel(n, &x->peer, x->id, BTM_REASON_TIMEOUT, 0);
            tx_fail(n, x, BTM_REASON_TIMEOUT);
            continue;
        }
        if (x->state == TX_SENDING && tx_inflight(x)) {
            uint32_t oldest = 0;
            for (uint32_t j = 0; j < tx_span(x); j++)
                if (!((x->acked | x->lost) >> j & 1)) {
                    uint32_t age = t - x->sent[(x->base + j) % BTM_WINDOW];
                    if (age > oldest) oldest = age;
                }
            if (oldest >= x->rto) { /* silence: assume everything in flight is gone and slow down */
                for (uint32_t j = 0; j < tx_span(x); j++)
                    if (!(x->acked >> j & 1)) x->lost |= 1ull << j;
                x->ssthresh = x->cwnd / 2 < 64 ? 64 : x->cwnd / 2;
                x->cwnd = 32;
                x->rto = x->rto * 2 > RTO_MAX ? RTO_MAX : x->rto * 2;
                if (t - x->progress_at > 3000 && !around(n, &x->peer)) answered(n, &x->peer, 1);
            } else WAKE(x->rto - oldest);
        }
    }
    pump(n);
    for (int i = 0; i < BTM_MAX_TX; i++)
        if (n->tx[i].used && n->tx[i].state == TX_OFFER && peer_find(n, &n->tx[i].peer))
            WAKE(until(t, n->tx[i].offer_at) + 1);
    for (int i = 0; i < BTM_MAX_RX; i++) {
        rx_t *r = &n->rx[i];
        if (!r->used) continue;
        if (t - r->last_rx > n->timeout_ms && !n->grace) { rx_fail(n, r, BTM_REASON_TIMEOUT); continue; }
        if (r->ack_pending) {
            if (due(t, r->ack_at)) rx_ack(n, r);
            else WAKE(until(t, r->ack_at));
        }
    }
    for (int i = 0; i < BTM_MAX_PEERS; i++) {
        peer_t *p = &n->peers[i];
        if (p->used && t - p->last > life(p) && !n->grace && !direct(n, &p->id)) drop_peer(n, p);
    }
    return wake ? wake : 1;
#undef WAKE
}

/* ---- Application API ---- */
int btm_send(btm_node *n, const btm_id *to, btm_kind kind, const char *mime, const char *name,
             const uint8_t *data, uint64_t size, uint32_t timeout_ms, uint32_t *xfer) {
    if (!to || same(to, &n->id) || (!data && !n->host.read && size)) return BTM_ERR_ARG;
    if (size && (size - 1) / CHUNK_MAX >= UINT32_MAX - BTM_WINDOW) return BTM_ERR_TOO_BIG;
    tx_t *t = NULL;
    for (int i = 0; i < BTM_MAX_TX && !t; i++) if (!n->tx[i].used) t = &n->tx[i];
    if (!t) return BTM_ERR_FULL;
    memset(t, 0, sizeof *t);
    t->used = 1;
    t->state = TX_OFFER;
    t->kind = (uint8_t)kind;
    t->peer = *to;
    t->id = n->next_xfer++;
    if (!n->next_xfer) n->next_xfer = 1;
    t->data = data;
    t->size = size;
    t->nchunks = size ? (uint32_t)((size - 1) / CHUNK_MAX) + 1 : 0;
    t->rwnd = 8;
    t->cwnd = 4 * 16;
    t->ssthresh = BTM_WINDOW * 16;
    t->rto = 2000;
    t->timeout = timeout_ms ? timeout_ms : n->timeout_ms;
    t->offer_at = t->progress_at = now(n);
    copy_text(t->mime, (const uint8_t *)(mime ? mime : ""), bounded_len(mime, 256), BTM_MIME_MAX);
    copy_text(t->name, (const uint8_t *)(name ? name : ""), bounded_len(name, 256), BTM_FILE_MAX);
    if (xfer) *xfer = t->id;
    return BTM_OK;
}

int btm_accept(btm_node *n, const btm_id *from, uint32_t x) {
    rx_t *r = rx_find(n, from, x);
    if (!r) return BTM_ERR_NOT_FOUND;
    if (!r->accepted) {
        r->accepted = 1;
        r->last_rx = now(n);
        rx_ack(n, r);
    }
    return BTM_OK;
}
int btm_reject(btm_node *n, const btm_id *from, uint32_t x) {
    return refuse(n, from, x, BTM_REASON_REJECTED);
}
int btm_cancel(btm_node *n, const btm_id *peer, uint32_t x, int outgoing) {
    if (!outgoing) return refuse(n, peer, x, BTM_REASON_CANCELLED);
    tx_t *t = tx_find(n, peer, x);
    if (!t) return BTM_ERR_NOT_FOUND;
    send_cancel(n, peer, x, BTM_REASON_CANCELLED, 0);
    t->used = 0;
    return BTM_OK;
}

int btm_datagram(btm_node *n, const btm_id *to, const uint8_t *data, size_t len, int bulk) {
    if (len > BTM_DATAGRAM_MAX) return BTM_ERR_TOO_BIG;
    if (!peer_find(n, to)) return BTM_ERR_NOT_FOUND;
    session_t *s = session_find(n, to);
    if (!s) { hs_start(n, to); return BTM_ERR_NO_SESSION; }
    s->ours = 1;
    if (bulk && !bulk_room(n, to)) return BTM_ERR_FULL;
    n->out[HDR_S] = D_DATAGRAM;
    if (len) memcpy(n->out + HDR_S + 1, data, len);
    return seal_send(n, s, len + 1, bulk ? BULK : CTRL) ? BTM_OK : BTM_ERR_FULL;
}

int btm_publish_flags(btm_node *n, const char *topic, const uint8_t *data, size_t len, const uint8_t *key, int flags) {
    size_t tl = bounded_len(topic, BTM_TOPIC_MAX + 1), bl = 1 + tl + len, room = BTM_PACKET_MAX - HDR_B - 1 - SIG;
    if (!tl || tl > BTM_TOPIC_MAX || flags & ~(BTM_URGENT | BTM_WITH_KEYS)) return BTM_ERR_ARG;
    if (len > BTM_PUBLISH_MAX) return BTM_ERR_TOO_BIG;
    if (key) bl += 24 + MAC;
    int wire = (key ? PUB_CHANNEL : 0) | flags;
    if (topic_match("live/**", topic, 0) && !(flags & BTM_URGENT)) wire |= PUB_LIVE;
    else if (bl + 64 <= room) wire |= PUB_KEYS; /* not everybody may know us, or still know us */
    if (flags) wire |= PUB_KEYS;
    if (wire & PUB_KEYS) bl += 64;
    if (n->timed && n->odd < 2 && bl + 4 <= room) { wire |= PUB_TIME; bl += 4; }
    if (bl > room || (flags & BTM_URGENT && HDR_B + 1 + bl + SIG > URGENT_PACKET)) return BTM_ERR_TOO_BIG;

    uint8_t *p = n->out, *b = p + HDR_B + 1;
    header(n, p, P_PUBLISH, NULL);
    p[HDR_B] = (uint8_t)wire;
    if (wire & PUB_TIME) { put32(b, wall(n)); b += 4; }
    if (wire & PUB_KEYS) { memcpy(b, n->ed_pk, 32); memcpy(b + 32, n->dh_pk, 32); b += 64; }
    uint8_t *body = key ? b + 24 + MAC : b;
    body[0] = (uint8_t)tl;
    memcpy(body + 1, topic, tl);
    if (len) memcpy(body + 1 + tl, data, len);
    if (key) {
        n->host.random(n->host.user, b, 24);
        crypto_aead_lock(body, b + 24, key, b, p, HDR_B + 1, body, 1 + tl + len);
    }
    size_t total = HDR_B + 1 + bl;
    crypto_ed25519_sign(p + total, n->ed_sk, p, total);
    p[1] = n->ttl;
    n->pub_id = get32(p + 2);
    return own_cast(n, p, total + SIG);
}
uint32_t btm_publication(const btm_node *n) { return n->pub_id; }
int btm_publish(btm_node *n, const char *topic, const uint8_t *data, size_t len, const uint8_t *key) {
    int sent = btm_publish_flags(n, topic, data, len, key, 0);
    for (int i = 0; i < BTM_MAX_LINKS && !sent; i++) if (n->links[i].up && !n->links[i].dup && shown(n, i)) return BTM_ERR_FULL;
    return sent < 0 ? sent : BTM_OK;
}

int btm_subscribe(btm_node *n, const char *pattern) {
    size_t l = bounded_len(pattern, BTM_TOPIC_MAX + 1);
    int slot = -1;
    if (!l || l > BTM_TOPIC_MAX) return BTM_ERR_ARG;
    for (int i = 0; i < BTM_MAX_SUBS; i++) {
        if (!strcmp(n->subs[i], pattern)) return BTM_OK;
        if (!n->subs[i][0] && slot < 0) slot = i;
    }
    if (slot < 0) return BTM_ERR_FULL;
    memcpy(n->subs[slot], pattern, l + 1);
    return BTM_OK;
}
int btm_unsubscribe(btm_node *n, const char *pattern) {
    for (int i = 0; i < BTM_MAX_SUBS; i++)
        if (n->subs[i][0] && !strcmp(n->subs[i], pattern)) { n->subs[i][0] = 0; return BTM_OK; }
    return BTM_ERR_NOT_FOUND;
}
int btm_add_channel(btm_node *n, const uint8_t key[32]) {
    int slot = -1;
    for (int i = 0; i < BTM_MAX_CHANNELS; i++) {
        if (n->channels[i].used && !crypto_verify32(n->channels[i].key, key)) return BTM_OK;
        if (!n->channels[i].used && slot < 0) slot = i;
    }
    if (slot < 0) return BTM_ERR_FULL;
    n->channels[slot].used = 1;
    memcpy(n->channels[slot].key, key, 32);
    return BTM_OK;
}
int btm_remove_channel(btm_node *n, const uint8_t key[32]) {
    for (int i = 0; i < BTM_MAX_CHANNELS; i++)
        if (n->channels[i].used && !crypto_verify32(n->channels[i].key, key)) {
            crypto_wipe(&n->channels[i], sizeof n->channels[i]);
            return BTM_OK;
        }
    return BTM_ERR_NOT_FOUND;
}

static void fill_peer(const btm_node *n, const peer_t *p, btm_peer *o) {
    memset(o, 0, sizeof *o);
    o->id = p->id;
    memcpy(o->sign_key, p->ed, 32);
    memcpy(o->dh_key, p->dh, 32);
    strcpy(o->name, p->name);
    o->caps = p->caps;
    o->hops = direct(n, &p->id) ? 0 : p->hops ? p->hops : 1;
    o->age_ms = now(n) - p->last;
    for (int i = 0; i < BTM_MAX_SESSIONS; i++)
        if (n->sessions[i].used && same(&n->sessions[i].peer, &p->id)) o->secure = 1;
}
int btm_peers(const btm_node *n, btm_peer *out, int max) {
    int c = 0;
    for (int i = 0; i < BTM_MAX_PEERS && c < max; i++) if (n->peers[i].used) fill_peer(n, &n->peers[i], &out[c++]);
    return c;
}
int btm_peer_get(const btm_node *n, const btm_id *id, btm_peer *out) {
    for (int i = 0; i < BTM_MAX_PEERS; i++)
        if (n->peers[i].used && same(&n->peers[i].id, id)) { fill_peer(n, &n->peers[i], out); return BTM_OK; }
    return BTM_ERR_NOT_FOUND;
}
int btm_neighbors(const btm_node *n, const btm_id *of, btm_id *out, int max) {
    int c = 0;
    if (!of || same(of, &n->id)) {
        for (int i = 0; i < BTM_MAX_LINKS && c < max; i++)
            if (n->links[i].up && !n->links[i].dup && n->links[i].has_peer) out[c++] = n->links[i].peer;
        return c;
    }
    for (int i = 0; i < BTM_MAX_PEERS; i++) {
        const peer_t *p = &n->peers[i];
        if (!p->used || !same(&p->id, of)) continue;
        for (int k = 0; k < p->n_near && c < max; k++) {
            if (!memcmp(p->near[k], n->id.b, 4)) { out[c++] = n->id; continue; }
            for (int j = 0; j < BTM_MAX_PEERS; j++)
                if (n->peers[j].used && !memcmp(n->peers[j].id.b, p->near[k], 4)) { out[c++] = n->peers[j].id; break; }
        }
    }
    return c;
}
void btm_get_stats(const btm_node *n, btm_stats *out) { *out = n->stats; }

/* ---- Identity and setup ---- */
static void derive(const uint8_t seed[32], uint8_t ed_sk[64], uint8_t ed_pk[32], uint8_t dh_sk[32], uint8_t dh_pk[32]) {
    uint8_t s[32];
    crypto_blake2b_keyed(s, 32, seed, 32, (const uint8_t *)"btm-ed25519-v1", 14);
    crypto_ed25519_key_pair(ed_sk, ed_pk, s); /* wipes s */
    crypto_blake2b_keyed(dh_sk, 32, seed, 32, (const uint8_t *)"btm-x25519-v1", 13);
    crypto_x25519_public_key(dh_pk, dh_sk);
}
void btm_id_from_seed(const uint8_t seed[32], btm_id *out) {
    uint8_t a[64], b[32], c[32], d[32];
    derive(seed, a, b, c, d);
    compute_id(b, d, out);
    crypto_wipe(a, sizeof a);
    crypto_wipe(c, sizeof c);
}
void btm_id_hex(const btm_id *id, char out[33]) {
    for (int i = 0; i < BTM_ID_LEN; i++) {
        out[2 * i] = "0123456789abcdef"[id->b[i] >> 4];
        out[2 * i + 1] = "0123456789abcdef"[id->b[i] & 15];
    }
    out[32] = 0;
}
int btm_id_parse(const char *s, btm_id *out) {
    if (bounded_len(s, 33) != 32) return BTM_ERR_ARG;
    for (int i = 0; i < 32; i++) {
        char c = s[i];
        int v = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
        if (v < 0) return BTM_ERR_ARG;
        out->b[i / 2] = (uint8_t)(i % 2 ? out->b[i / 2] | v : v << 4);
    }
    return BTM_OK;
}

size_t btm_node_size(void) { return sizeof(btm_node); }

int btm_init(btm_node *n, const btm_config *c) {
    if (!n || !c || !c->host.random || !c->host.now || c->ttl > 127) return BTM_ERR_ARG;
    memset(n, 0, sizeof *n);
    n->host = c->host;
    derive(c->seed, n->ed_sk, n->ed_pk, n->dh_sk, n->dh_pk);
    compute_id(n->ed_pk, n->dh_pk, &n->id);
    n->host.random(n->host.user, n->seen_key, 32);
    n->caps = c->caps;
    n->ttl = c->ttl ? c->ttl : REACH;
    n->announce_ms = c->announce_ms ? c->announce_ms : 30000;
    n->timeout_ms = c->timeout_ms ? c->timeout_ms : 120000;
    n->auto_accept = c->auto_accept;
    n->packet_id = rnd32(n);
    n->timed = c->unix_time >= OLDEST_CLOCK;
    n->cast_id = n->timed ? c->unix_time << 4 : rnd32(n); /* higher than before a restart */
    n->run = rnd32(n);
    n->clock = n->timed ? c->unix_time : n->run;
    n->came = -1;
    n->clock_at = now(n);
    n->quick = QUICK_MAX;
    n->quick_at = n->ticked_at = now(n);
    n->next_xfer = rnd32(n) | 1;
    n->announce_at = now(n) + n->announce_ms;
    n->last_announce = now(n) - 3000;
    n->seek_at = n->speaker_at = now(n) - 60000;
    return btm_set_name(n, c->name);
}
void btm_wipe(btm_node *n) { crypto_wipe(n, sizeof *n); }

void btm_set_wide(btm_node *n, int on) { n->wide = on != 0; }

int btm_set_name(btm_node *n, const char *name) {
    copy_text(n->name, (const uint8_t *)(name ? name : ""), bounded_len(name, 256), BTM_NAME_MAX);
    announce_soon(n);
    return BTM_OK;
}
void btm_self(const btm_node *n, btm_peer *o) {
    memset(o, 0, sizeof *o);
    o->id = n->id;
    memcpy(o->sign_key, n->ed_pk, 32);
    memcpy(o->dh_key, n->dh_pk, 32);
    strcpy(o->name, n->name);
    o->caps = n->caps;
    o->secure = 1;
}

/* Added by arduino/sync.sh */
static btm_node the_node;
btm_node *btm_the_node(void) { return &the_node; }
