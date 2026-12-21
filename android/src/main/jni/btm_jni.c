/* Glue between Core.kt and the C core. One node is only ever used from one thread. Text crosses as
 * zero-terminated UTF-8 bytes, because JNI strings use a different encoding for emoji. */
#include "../../../../core/include/btm.h"
#include <jni.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifdef __linux__
#include <sys/random.h>
#endif

#define FN(ret, name) JNIEXPORT ret JNICALL Java_technology_tiny_bluetoothmessaging_Core_##name
#define CTX ctx *c = (ctx *)(intptr_t)h; c->env = env

typedef struct {
    JNIEnv *env; /* of the call that is running now */
    jobject host;
    jmethodID on_event, read;
    btm_node *node;
} ctx;

/* ---- What the core asks of us ---- */

static void host_random(void *u, uint8_t *buf, size_t len) {
    (void)u;
#ifdef __linux__
    while (len) {
        ssize_t n = getrandom(buf, len > 256 ? 256 : len, 0);
        if (n <= 0) continue;
        buf += n;
        len -= (size_t)n;
    }
#else
    arc4random_buf(buf, len);
#endif
}

/* Counts the time the phone sleeps too: it wakes up for packets and must then notice what is overdue. */
static uint32_t host_now(void *u) {
    (void)u;
    struct timespec t;
#ifdef __linux__
    clock_gettime(CLOCK_BOOTTIME, &t);
#else
    clock_gettime(CLOCK_MONOTONIC, &t);
#endif
    return (uint32_t)((uint64_t)t.tv_sec * 1000u + (uint64_t)t.tv_nsec / 1000000u);
}

static jbyteArray bytes(JNIEnv *env, const void *p, size_t len) {
    jbyteArray a = (*env)->NewByteArray(env, (jsize)len);
    if (a && len) (*env)->SetByteArrayRegion(env, a, 0, (jsize)len, (const jbyte *)p);
    return a;
}

/* The core confirms received data to the sender when this returns, so Kotlin stores it in here. */
static void host_event(void *u, const btm_event *e) {
    ctx *c = u;
    JNIEnv *env = c->env;
    if ((*env)->PushLocalFrame(env, 8)) return;
    (*env)->CallVoidMethod(env, c->host, c->on_event, (jint)e->type, bytes(env, e->peer.b, BTM_ID_LEN), (jint)e->link,
        (jint)e->xfer, (jint)e->kind, (jint)e->hops, (jint)e->reason, (jboolean)(e->outgoing != 0),
        (jboolean)(e->accepted != 0), (jboolean)(e->encrypted != 0), (jboolean)(e->urgent != 0), (jint)e->version,
        (jint)e->caps, (jlong)e->size, (jlong)e->offset,
        bytes(env, e->data, e->data ? e->len : 0), bytes(env, e->name, strlen(e->name)),
        bytes(env, e->mime, strlen(e->mime)), bytes(env, e->topic, strlen(e->topic)));
    if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionDescribe(env); (*env)->ExceptionClear(env); }
    (*env)->PopLocalFrame(env, NULL);
}

static int host_read(void *u, uint32_t xfer, uint64_t off, uint8_t *buf, uint32_t len) {
    ctx *c = u;
    JNIEnv *env = c->env;
    jbyteArray a = (*env)->CallObjectMethod(env, c->host, c->read, (jint)xfer, (jlong)off, (jint)len);
    if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); return -1; }
    if (!a) return -1;
    int ok = (*env)->GetArrayLength(env, a) == (jsize)len;
    if (ok) (*env)->GetByteArrayRegion(env, a, 0, (jsize)len, (jbyte *)buf);
    (*env)->DeleteLocalRef(env, a);
    return ok ? 0 : -1;
}

/* ---- Arguments ---- */

/* Copies at most max bytes of a into out and returns the true length; 0 for null. */
static size_t get(JNIEnv *env, jbyteArray a, void *out, size_t max) {
    if (!a) return 0;
    size_t n = (size_t)(*env)->GetArrayLength(env, a);
    (*env)->GetByteArrayRegion(env, a, 0, (jsize)(n < max ? n : max), out);
    return n;
}
static btm_id get_id(JNIEnv *env, jbyteArray a) {
    btm_id id;
    memset(&id, 0, sizeof id);
    get(env, a, id.b, BTM_ID_LEN);
    return id;
}
/* Text arguments: longer ones are cut or refused by the core, which sees one byte more than it allows. */
typedef struct { char s[257]; } text;
static text get_text(JNIEnv *env, jbyteArray a) {
    text t;
    memset(&t, 0, sizeof t);
    get(env, a, t.s, sizeof t.s - 1);
    return t;
}

/* ---- Node ---- */

FN(jlong, create)(JNIEnv *env, jclass k, jobject host, jbyteArray seed, jbyteArray name, jint caps,
                  jint announce, jint timeout, jint accept) {
    (void)k;
    size_t head = (sizeof(ctx) + 15) & ~(size_t)15;
    ctx *c = calloc(1, head + btm_node_size());
    if (!c) return 0;
    jclass cls = (*env)->GetObjectClass(env, host);
    c->env = env;
    c->node = (btm_node *)((char *)c + head);
    c->on_event = (*env)->GetMethodID(env, cls, "onEvent", "(I[BIIIIIZZZZIIJJ[B[B[B[B)V");
    c->read = (*env)->GetMethodID(env, cls, "read", "(IJI)[B");
    if (!c->on_event || !c->read) { free(c); return 0; }
    c->host = (*env)->NewGlobalRef(env, host);
    text n = get_text(env, name);
    btm_config cfg;
    memset(&cfg, 0, sizeof cfg);
    cfg.host = (btm_host){c, host_random, host_now, host_event, host_read};
    get(env, seed, cfg.seed, BTM_SEED_LEN);
    cfg.name = n.s;
    cfg.caps = (uint16_t)caps;
    cfg.announce_ms = (uint32_t)announce;
    cfg.timeout_ms = (uint32_t)timeout;
    cfg.auto_accept = (uint32_t)accept;
    time_t t = time(NULL);
    cfg.unix_time = t > 1700000000 ? (uint32_t)t : 0; /* before 2023: this device does not know the time */
    int r = btm_init(c->node, &cfg);
    volatile uint8_t *wipe = cfg.seed;
    for (int i = 0; i < BTM_SEED_LEN; i++) wipe[i] = 0;
    if (r == BTM_OK) return (jlong)(intptr_t)c;
    (*env)->DeleteGlobalRef(env, c->host);
    free(c);
    return 0;
}
FN(void, destroy)(JNIEnv *env, jclass k, jlong h) {
    (void)k;
    CTX;
    btm_wipe(c->node);
    (*env)->DeleteGlobalRef(env, c->host);
    free(c);
}
FN(jint, setName)(JNIEnv *env, jclass k, jlong h, jbyteArray name) {
    (void)k;
    CTX;
    text n = get_text(env, name);
    return btm_set_name(c->node, n.s);
}

FN(jint, linkUp)(JNIEnv *env, jclass k, jlong h, jint link, jboolean initiator, jint mtu) {
    (void)k;
    CTX;
    return btm_link_up(c->node, link, initiator, mtu);
}
FN(void, linkDown)(JNIEnv *env, jclass k, jlong h, jint link) {
    (void)k;
    CTX;
    btm_link_down(c->node, link);
}
FN(void, linkReceive)(JNIEnv *env, jclass k, jlong h, jint link, jbyteArray data) {
    (void)k;
    CTX;
    uint8_t buf[BTM_FRAME_MAX];
    size_t n = get(env, data, buf, sizeof buf);
    if (n <= sizeof buf) btm_link_rx(c->node, link, buf, n);
}
FN(jbyteArray, linkNext)(JNIEnv *env, jclass k, jlong h, jint link) {
    (void)k;
    CTX;
    uint8_t buf[BTM_FRAME_MAX];
    size_t n = btm_link_next(c->node, link, buf);
    return n ? bytes(env, buf, n) : NULL;
}
FN(jboolean, linkPending)(JNIEnv *env, jclass k, jlong h, jint link) {
    (void)k;
    CTX;
    return btm_link_pending(c->node, link) != 0;
}
FN(jbyteArray, linkPeer)(JNIEnv *env, jclass k, jlong h, jint link) {
    (void)k;
    CTX;
    btm_id id;
    return btm_link_peer(c->node, link, &id) == BTM_OK ? bytes(env, id.b, BTM_ID_LEN) : NULL;
}
FN(jint, tick)(JNIEnv *env, jclass k, jlong h) {
    (void)k;
    CTX;
    return (jint)btm_tick(c->node);
}

/* Returns the transfer number, or a negative btm_result. */
FN(jlong, send)(JNIEnv *env, jclass k, jlong h, jbyteArray to, jint kind, jbyteArray mime, jbyteArray name, jlong size,
                jint timeout) {
    (void)k;
    CTX;
    btm_id id = get_id(env, to);
    text m = get_text(env, mime), n = get_text(env, name);
    uint32_t x = 0;
    int r = btm_send(c->node, &id, (btm_kind)kind, m.s, n.s, NULL, (uint64_t)size, (uint32_t)timeout, &x);
    return r ? r : (jlong)x;
}
FN(jint, accept)(JNIEnv *env, jclass k, jlong h, jbyteArray from, jint xfer) {
    (void)k;
    CTX;
    btm_id id = get_id(env, from);
    return btm_accept(c->node, &id, (uint32_t)xfer);
}
FN(jint, reject)(JNIEnv *env, jclass k, jlong h, jbyteArray from, jint xfer) {
    (void)k;
    CTX;
    btm_id id = get_id(env, from);
    return btm_reject(c->node, &id, (uint32_t)xfer);
}
FN(jint, cancel)(JNIEnv *env, jclass k, jlong h, jbyteArray peer, jint xfer, jboolean outgoing) {
    (void)k;
    CTX;
    btm_id id = get_id(env, peer);
    return btm_cancel(c->node, &id, (uint32_t)xfer, outgoing);
}
FN(jint, datagram)(JNIEnv *env, jclass k, jlong h, jbyteArray to, jbyteArray data, jboolean bulk) {
    (void)k;
    CTX;
    uint8_t buf[BTM_DATAGRAM_MAX];
    btm_id id = get_id(env, to);
    size_t n = get(env, data, buf, sizeof buf);
    return n > sizeof buf ? BTM_ERR_TOO_BIG : btm_datagram(c->node, &id, buf, n, bulk);
}
/* Returns the number of neighbours that got it in the upper half and btm_publication in the lower, or a negative btm_result. */
FN(jlong, publish)(JNIEnv *env, jclass k, jlong h, jbyteArray topic, jbyteArray data, jbyteArray key, jboolean urgent) {
    (void)k;
    CTX;
    uint8_t buf[BTM_PUBLISH_MAX], kb[BTM_KEY_LEN];
    text t = get_text(env, topic);
    size_t n = get(env, data, buf, sizeof buf);
    get(env, key, kb, sizeof kb);
    if (n > sizeof buf) return BTM_ERR_TOO_BIG;
    btm_stats before, after;
    btm_get_stats(c->node, &before);
    int to = btm_publish_flags(c->node, t.s, buf, n, key ? kb : NULL, urgent ? BTM_URGENT : 0);
    if (to < 0) return to;
    /* An urgent one waits for room by itself. */
    btm_get_stats(c->node, &after);
    if (!to && !urgent && after.dropped_queue != before.dropped_queue) return BTM_ERR_FULL;
    return (jlong)to << 32 | btm_publication(c->node);
}
FN(jint, subscribe)(JNIEnv *env, jclass k, jlong h, jbyteArray pattern, jboolean on) {
    (void)k;
    CTX;
    text t = get_text(env, pattern);
    return on ? btm_subscribe(c->node, t.s) : btm_unsubscribe(c->node, t.s);
}
FN(jint, channel)(JNIEnv *env, jclass k, jlong h, jbyteArray key, jboolean on) {
    (void)k;
    CTX;
    uint8_t kb[BTM_KEY_LEN] = {0};
    get(env, key, kb, sizeof kb);
    return on ? btm_add_channel(c->node, kb) : btm_remove_channel(c->node, kb);
}

/* Per peer: ID, hops, secure, capabilities (2 bytes, little endian), name with zero padding. */
#define PEER_LEN (BTM_ID_LEN + 4 + BTM_NAME_MAX)
FN(jbyteArray, peers)(JNIEnv *env, jclass k, jlong h) {
    (void)k;
    CTX;
    btm_peer *p = malloc(sizeof *p * BTM_MAX_PEERS);
    uint8_t *out = calloc(BTM_MAX_PEERS, PEER_LEN);
    int n = p && out ? btm_peers(c->node, p, BTM_MAX_PEERS) : 0;
    for (int i = 0; i < n; i++) {
        uint8_t *o = out + i * PEER_LEN;
        memcpy(o, p[i].id.b, BTM_ID_LEN);
        o[16] = p[i].hops;
        o[17] = p[i].secure;
        o[18] = (uint8_t)p[i].caps;
        o[19] = (uint8_t)(p[i].caps >> 8);
        memcpy(o + 20, p[i].name, strnlen(p[i].name, BTM_NAME_MAX));
    }
    jbyteArray a = bytes(env, out, (size_t)n * PEER_LEN);
    free(p);
    free(out);
    return a;
}
FN(jbyteArray, neighbors)(JNIEnv *env, jclass k, jlong h, jbyteArray of) {
    (void)k;
    CTX;
    btm_id id = get_id(env, of), out[BTM_MAX_LINKS + BTM_MAX_NEAR];
    int n = btm_neighbors(c->node, of ? &id : NULL, out, BTM_MAX_LINKS + BTM_MAX_NEAR);
    return bytes(env, out, n > 0 ? (size_t)n * sizeof *out : 0);
}
FN(jlongArray, stats)(JNIEnv *env, jclass k, jlong h) {
    (void)k;
    CTX;
    btm_stats s;
    btm_get_stats(c->node, &s);
    jlong v[9] = {s.rx_packets, s.tx_packets, s.forwarded, s.duplicates, s.dropped_queue, s.dropped_invalid,
                  s.frames_lost, s.retransmits, s.handshakes};
    jlongArray a = (*env)->NewLongArray(env, 9);
    if (a) (*env)->SetLongArrayRegion(env, a, 0, 9, v);
    return a;
}

/* ---- Functions without a node ---- */

FN(jbyteArray, idFromSeed)(JNIEnv *env, jclass k, jbyteArray seed) {
    (void)k;
    uint8_t s[BTM_SEED_LEN] = {0};
    btm_id id;
    get(env, seed, s, sizeof s);
    btm_id_from_seed(s, &id);
    volatile uint8_t *wipe = s;
    for (int i = 0; i < BTM_SEED_LEN; i++) wipe[i] = 0;
    return bytes(env, id.b, BTM_ID_LEN);
}

/* Positions cross as {has position, has signal, stop, latitude, longitude, accuracy, age, rssi}. */
FN(jbyteArray, positionEncode)(JNIEnv *env, jclass k, jdoubleArray v) {
    (void)k;
    double d[8];
    uint8_t out[BTM_POSITION_LEN];
    (*env)->GetDoubleArrayRegion(env, v, 0, 8, d);
    btm_position p = {d[0] != 0, d[1] != 0, d[2] != 0, d[3], d[4], (float)d[5], (uint16_t)d[6], (int8_t)d[7]};
    btm_position_encode(&p, out);
    return bytes(env, out, sizeof out);
}
FN(jdoubleArray, positionDecode)(JNIEnv *env, jclass k, jbyteArray data) {
    (void)k;
    uint8_t in[BTM_DATAGRAM_MAX];
    btm_position p;
    size_t n = get(env, data, in, sizeof in);
    if (n > sizeof in || btm_position_decode(in, n, &p)) return NULL;
    double d[8] = {p.has_position, p.has_signal, p.stop, p.lat, p.lon, p.accuracy_m, p.age_s, p.rssi};
    jdoubleArray a = (*env)->NewDoubleArray(env, 8);
    if (a) (*env)->SetDoubleArrayRegion(env, a, 0, 8, d);
    return a;
}
FN(jdoubleArray, direction)(JNIEnv *env, jclass k, jdouble lat1, jdouble lon1, jdouble lat2, jdouble lon2) {
    (void)k;
    double d[2] = {0, 0};
    btm_direction(lat1, lon1, lat2, lon2, d, d + 1);
    jdoubleArray a = (*env)->NewDoubleArray(env, 2);
    if (a) (*env)->SetDoubleArrayRegion(env, a, 0, 2, d);
    return a;
}
FN(jdouble, signalDistance)(JNIEnv *env, jclass k, jint rssi) { (void)env; (void)k; return btm_signal_distance(rssi); }

FN(jbyteArray, streamEncode)(JNIEnv *env, jclass k, jint codec, jint flags, jint stream, jint seq, jbyteArray data) {
    (void)k;
    uint8_t in[BTM_STREAM_MAX], out[BTM_STREAM_HEADER + BTM_STREAM_MAX];
    size_t n = get(env, data, in, sizeof in);
    if (n > sizeof in) return NULL;
    btm_stream_packet p = {(uint8_t)codec, (uint8_t)flags, (uint16_t)stream, (uint16_t)seq, in, (uint32_t)n};
    int r = btm_stream_encode(&p, out);
    return r < 0 ? NULL : bytes(env, out, (size_t)r);
}
/* {codec, flags, stream, seq}; the data starts at BTM_STREAM_HEADER. */
FN(jintArray, streamDecode)(JNIEnv *env, jclass k, jbyteArray data) {
    (void)k;
    uint8_t in[BTM_DATAGRAM_MAX];
    btm_stream_packet p;
    size_t n = get(env, data, in, sizeof in);
    if (n > sizeof in || btm_stream_decode(in, n, &p)) return NULL;
    jint v[4] = {p.codec, p.flags, p.stream, p.seq};
    jintArray a = (*env)->NewIntArray(env, 4);
    if (a) (*env)->SetIntArrayRegion(env, a, 0, 4, v);
    return a;
}

/* The jitter buffer is plain memory, so it lives in a direct ByteBuffer that Java frees by itself. */
FN(jint, jitterSize)(JNIEnv *env, jclass k) { (void)env; (void)k; return (jint)sizeof(btm_jitter); }
FN(void, jitterInit)(JNIEnv *env, jclass k, jobject mem, jint depth) {
    (void)k;
    btm_jitter_init((*env)->GetDirectBufferAddress(env, mem), depth);
}
FN(void, jitterPush)(JNIEnv *env, jclass k, jobject mem, jint flags, jint seq, jbyteArray data) {
    (void)k;
    uint8_t in[BTM_STREAM_MAX];
    size_t n = get(env, data, in, sizeof in);
    btm_stream_packet p = {0, (uint8_t)flags, 0, (uint16_t)seq, in, (uint32_t)n};
    if (n <= sizeof in) btm_jitter_push((*env)->GetDirectBufferAddress(env, mem), &p);
}
/* The packet's data, or null with the negative BTM_JITTER_* code in state[0]. */
FN(jbyteArray, jitterPop)(JNIEnv *env, jclass k, jobject mem, jintArray state) {
    (void)k;
    uint8_t out[BTM_STREAM_MAX], flags = 0;
    jint r = btm_jitter_pop((*env)->GetDirectBufferAddress(env, mem), out, &flags);
    (*env)->SetIntArrayRegion(env, state, 0, 1, &r);
    return r < 0 ? NULL : bytes(env, out, (size_t)r);
}
