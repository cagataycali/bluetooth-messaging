/* What JavaScript cannot do itself: structs and 64-bit numbers. Every other core function is
 * exported as it is, see build.py. The host pointer "user" is the address of the node. */
#include "../../core/include/btm.h"

#define IMPORT(name) __attribute__((import_module("env"), import_name(#name)))
#define EXPORT(name) __attribute__((export_name(#name)))

IMPORT(random) void js_random(uint8_t *buf, size_t len);
IMPORT(now) uint32_t js_now(void);
IMPORT(read) int js_read(void *user, uint32_t xfer, double offset, uint8_t *buf, uint32_t len);
IMPORT(event) void js_event(void *user, int type, const uint8_t *peer, int link, uint32_t xfer, int kind, int hops,
                            int reason, int outgoing, int accepted, int encrypted, int caps, double size, double offset,
                            const uint8_t *data, uint32_t len, const char *name, const char *mime, const char *topic,
                            const uint8_t *channel_key, uint32_t time, int urgent, int version);
IMPORT(peer) void js_peer(const uint8_t *id, const char *name, int caps, int hops, int secure);
IMPORT(packet) void js_packet(int codec, int flags, int stream, int seq, const uint8_t *data, uint32_t len);
IMPORT(position) void js_position(int has_position, double lat, double lon, double accuracy, int age, int has_signal,
                                  int rssi, int stop);

/* core.js knows these numbers. */
_Static_assert(BTM_EV_PEER_UP == 1 && BTM_EV_PASSED == 17 && BTM_REASON_READ == 6 && BTM_TEXT == 1 && BTM_DATA == 6 &&
               BTM_FRAME_MAX == 512 && BTM_PUBLISH_MAX == 320 && BTM_DATAGRAM_MAX == 440 && BTM_STREAM_MAX == 312 &&
               BTM_STREAM_HEADER == 8 && BTM_POSITION_LEN == 15 && BTM_MAX_LINKS <= 200, "adapt core.js");

/* Arguments and results pass through here. Larger than any frame, packet or publication. */
static uint8_t scratch[4096];
EXPORT(scratch) uint8_t *js_scratch(void) { return scratch; }
EXPORT(jitter_size) size_t jitter_size(void) { return sizeof(btm_jitter); }
EXPORT(max_links) int max_links(void) { return BTM_MAX_LINKS; }

static void host_random(void *user, uint8_t *buf, size_t len) { (void)user; js_random(buf, len); }
static uint32_t host_now(void *user) { (void)user; return js_now(); }
static int host_read(void *user, uint32_t xfer, uint64_t offset, uint8_t *buf, uint32_t len) {
    return js_read(user, xfer, (double)offset, buf, len);
}
static void host_event(void *user, const btm_event *e) {
    js_event(user, e->type, e->peer.b, e->link, e->xfer, e->kind, e->hops, e->reason, e->outgoing, e->accepted,
             e->encrypted, e->caps, (double)e->size, (double)e->offset, e->data, e->len, e->name, e->mime, e->topic,
             e->channel_key, e->time, e->urgent, e->version);
}

/* Reads and erases the seed. */
EXPORT(init) int init(btm_node *n, uint8_t *seed, const char *name, int caps, uint32_t announce_ms,
                      uint32_t timeout_ms, uint32_t auto_accept, uint32_t unix_time) {
    btm_config c = {.host = {.user = n, .random = host_random, .now = host_now, .on_event = host_event, .read = host_read},
                    .name = name, .caps = (uint16_t)caps, .announce_ms = announce_ms, .timeout_ms = timeout_ms,
                    .auto_accept = auto_accept, .unix_time = unix_time};
    for (int i = 0; i < BTM_SEED_LEN; i++) {
        c.seed[i] = seed[i];
        seed[i] = 0;
    }
    int r = btm_init(n, &c);
    for (int i = 0; i < BTM_SEED_LEN; i++) ((volatile uint8_t *)c.seed)[i] = 0;
    return r;
}

/* Returns the transfer number, which is never 0, or a negative btm_result. */
EXPORT(send) double send(btm_node *n, const btm_id *to, int kind, const char *mime, const char *name, double size,
                         uint32_t timeout_ms) {
    uint32_t x = 0;
    int r = btm_send(n, to, (btm_kind)kind, mime, name, NULL, (uint64_t)size, timeout_ms, &x);
    return r ? r : (double)x;
}

/* Returns to how many neighbours it was handed. Full queues are an error here, so that 0 means nobody is there.
 * Only an urgent one waits until there is room. */
EXPORT(publish) int publish(btm_node *n, const char *topic, const uint8_t *data, size_t len, const uint8_t *key, int urgent) {
    btm_stats before, after;
    btm_get_stats(n, &before);
    int r = btm_publish_flags(n, topic, data, len, key, urgent ? BTM_URGENT : 0);
    btm_get_stats(n, &after);
    return !r && !urgent && after.dropped_queue != before.dropped_queue ? BTM_ERR_FULL : r;
}

EXPORT(peers) void peers(const btm_node *n) {
    static btm_peer p[BTM_MAX_PEERS];
    int c = btm_peers(n, p, BTM_MAX_PEERS);
    for (int i = 0; i < c; i++) js_peer(p[i].id.b, p[i].name, p[i].caps, p[i].hops, p[i].secure);
}

EXPORT(peer_get) void peer_get(const btm_node *n, const btm_id *id) {
    btm_peer p;
    if (!btm_peer_get(n, id, &p)) js_peer(p.id.b, p.name, p.caps, p.hops, p.secure);
}

EXPORT(stats) void stats(const btm_node *n, uint32_t *out) {
    btm_stats s;
    btm_get_stats(n, &s);
    out[0] = s.rx_packets;
    out[1] = s.tx_packets;
    out[2] = s.forwarded;
    out[3] = s.duplicates;
    out[4] = s.dropped_queue;
    out[5] = s.dropped_invalid;
    out[6] = s.frames_lost;
    out[7] = s.retransmits;
    out[8] = s.handshakes;
}

EXPORT(position_encode) void position_encode(int has_position, double lat, double lon, double accuracy, int age,
                                             int has_signal, int rssi, int stop, uint8_t *out) {
    btm_position p = {.has_position = (uint8_t)has_position, .has_signal = (uint8_t)has_signal, .stop = (uint8_t)stop,
                      .lat = lat, .lon = lon, .accuracy_m = (float)accuracy, .age_s = (uint16_t)age, .rssi = (int8_t)rssi};
    btm_position_encode(&p, out);
}
EXPORT(position_decode) int position_decode(const uint8_t *data, size_t len) {
    btm_position p;
    int r = btm_position_decode(data, len, &p);
    if (!r) js_position(p.has_position, p.lat, p.lon, p.accuracy_m, p.age_s, p.has_signal, p.rssi, p.stop);
    return r;
}

EXPORT(stream_encode) int stream_encode(int codec, int flags, int stream, int seq, const uint8_t *data, uint32_t len,
                                        uint8_t *out) {
    btm_stream_packet p = {.codec = (uint8_t)codec, .flags = (uint8_t)flags, .stream = (uint16_t)stream,
                           .seq = (uint16_t)seq, .data = data, .len = len};
    return btm_stream_encode(&p, out);
}
EXPORT(stream_decode) int stream_decode(const uint8_t *data, size_t len) {
    btm_stream_packet p;
    int r = btm_stream_decode(data, len, &p);
    if (!r) js_packet(p.codec, p.flags, p.stream, p.seq, p.data, p.len);
    return r;
}
EXPORT(jitter_push) void jitter_push(btm_jitter *j, int flags, int seq, const uint8_t *data, uint32_t len) {
    btm_stream_packet p = {.flags = (uint8_t)flags, .seq = (uint16_t)seq, .data = data, .len = len};
    btm_jitter_push(j, &p);
}
