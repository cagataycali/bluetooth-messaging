/* Deterministic simulation of nodes joined by imperfect Bluetooth-like links. */
#pragma GCC diagnostic ignored "-Wunused-function"
#include "../include/btm.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(c) do { if (!(c)) { printf("FAIL %s:%d: %s (t=%u)\n", __func__, __LINE__, #c, T - T0); exit(1); } } while (0)
#define MAXN 16
#define MAXL 64
#define FLIGHT 64

static uint32_t T, T0;
static uint64_t RS = 88172645463325252ull;
static uint32_t rnd(void) { RS ^= RS << 13; RS ^= RS >> 7; RS ^= RS << 17; return (uint32_t)(RS >> 16); }

typedef struct { int used; btm_id peer; uint32_t xfer; uint8_t *buf, *map; uint64_t size, got; } rxbuf;
typedef struct {
    btm_node *n;
    int idx;
    btm_id id;
    uint8_t seed[32];
    int up, down, sessions, msgs, offers, received, delivered, failed, pubs, dgrams, closes;
    int last_reason, last_hops, auto_reply;
    uint32_t last_xfer, peer_ms;
    uint8_t last[512];
    uint32_t last_len;
    char last_topic[80], last_name[80], last_mime[80];
    btm_id last_peer;
    rxbuf r[80];
    uint8_t *rx; /* most recently offered */
    uint64_t rx_got;
    const uint8_t *src;
    int reads;
} sim;
static sim N[MAXN];

typedef struct {
    int on, a, la, b, lb, phys, loss; /* loss in 1/1000 */
    struct { uint32_t at; int len; uint8_t d[BTM_FRAME_MAX]; } q[2][FLIGHT];
    int head[2], cnt[2];
    int gone[2];           /* this end (0: a, 1: b) has lost the link, the other one does not know yet */
    int deaf[2];           /* frames in this direction (0: from a) vanish */
    uint32_t stall[2];     /* until then the radio takes nothing in this direction */
} wire;
static wire W[MAXL];
static int (*tap)(int from, int to, uint8_t *d, int *len); /* man in the middle; return 1 to drop */

static int (*hook)(sim *s, const btm_event *e); /* sees events first; return 1 to keep them from the handler below */
static int AUTOCLOSE; /* obey BTM_EV_LINK_CLOSE, after 50 ms */
static struct { int node, link; uint32_t at; } closing[MAXL];
static void h_rand(void *u, uint8_t *b, size_t n) { (void)u; while (n--) *b++ = (uint8_t)rnd(); }
static uint32_t h_now(void *u) { (void)u; return T; }
static int h_read(void *u, uint32_t x, uint64_t o, uint8_t *b, uint32_t l) {
    sim *s = u; (void)x; s->reads++;
    if (!s->src) return -1;
    memcpy(b, s->src + o, l);
    return 0;
}
static rxbuf *rxb(sim *s, const btm_event *e, int make) {
    for (int i = 0; i < 80; i++) if (s->r[i].used && s->r[i].xfer == e->xfer && !memcmp(&s->r[i].peer, &e->peer, 16)) return &s->r[i];
    if (!make) return NULL;
    for (int i = 0; i < 80; i++) if (!s->r[i].used) { s->r[i].used = 1; s->r[i].peer = e->peer; s->r[i].xfer = e->xfer; return &s->r[i]; }
    abort();
}
static void h_ev(void *u, const btm_event *e) {
    sim *s = u;
    if (hook && hook(s, e)) return;
    if (e->type == BTM_EV_MESSAGE || e->type == BTM_EV_PUBLISH) s->last_peer = e->peer;
    switch (e->type) {
    case BTM_EV_PEER_UP: s->up++; s->last_hops = e->hops; s->peer_ms = T; break;
    case BTM_EV_PEER_UPDATE: break;
    case BTM_EV_PEER_DOWN: s->down++; break;
    case BTM_EV_SESSION: s->sessions++; break;
    case BTM_EV_MESSAGE:
        s->msgs++; s->last_len = e->len; memcpy(s->last, e->data, e->len); s->last_xfer = e->xfer;
        strcpy(s->last_name, e->name); strcpy(s->last_mime, e->mime);
        if (s->auto_reply) { s->auto_reply--; CHECK(btm_send(s->n, &e->peer, BTM_TEXT, "text/plain", "", (const uint8_t *)"pong", 4, 0, NULL) == 0); }
        break;
    case BTM_EV_OFFER:
        s->offers++; s->last_xfer = e->xfer;
        { rxbuf *r = rxb(s, e, 1); free(r->buf); free(r->map);
          r->buf = calloc(1, e->size); r->map = calloc(1, e->size); r->size = e->size; r->got = 0; s->rx = r->buf; s->rx_got = 0; }
        break;
    case BTM_EV_CHUNK:
        { rxbuf *r = rxb(s, e, 0); CHECK(r && e->offset + e->len <= r->size);
          for (uint32_t i = 0; i < e->len; i++) { CHECK(!r->map[e->offset + i]); r->map[e->offset + i] = 1; }
          memcpy(r->buf + e->offset, e->data, e->len); r->got += e->len; s->rx_got += e->len; }
        break;
    case BTM_EV_RECEIVED: { rxbuf *r = rxb(s, e, 0); s->received++; CHECK(r && r->got == r->size); r->used = 0; break; }
    case BTM_EV_PROGRESS: CHECK(e->offset <= e->size); break;
    case BTM_EV_DELIVERED: s->delivered++; s->last_xfer = e->xfer; break;
    case BTM_EV_FAILED: { rxbuf *r = e->outgoing ? NULL : rxb(s, e, 0); if (r) r->used = 0; } s->failed++; s->last_reason = e->reason; break;
    case BTM_EV_PUBLISH: s->pubs++; s->last_len = e->len; memcpy(s->last, e->data, e->len); strcpy(s->last_topic, e->topic); break;
    case BTM_EV_DATAGRAM: s->dgrams++; s->last_len = e->len; memcpy(s->last, e->data, e->len); break;
    case BTM_EV_LINK_PEER: case BTM_EV_LINK_VERSION: case BTM_EV_PASSED: break;
    case BTM_EV_LINK_CLOSE: {
        s->closes++;
        for (int i = 0; i < MAXL && AUTOCLOSE; i++) if (!closing[i].at) { closing[i].node = s->idx; closing[i].link = e->link; closing[i].at = (T + 50) | 1; break; }
        break;
    }
    }
}

static uint16_t CAPS = BTM_CAP_RELAY;
static uint32_t ACCEPT = 1u << 30;
static uint32_t CLOCK; /* seconds since 1970 when T == T0, or 0: the nodes have no clock */
static void boot(int i) { /* (re)start node i with its existing seed */
    sim *s = &N[i];
    btm_config c; memset(&c, 0, sizeof c);
    char nm[16]; snprintf(nm, sizeof nm, "node-%d", i);
    c.host.user = s; c.host.random = h_rand; c.host.now = h_now; c.host.on_event = h_ev; c.host.read = h_read;
    memcpy(c.seed, s->seed, 32); c.name = nm; c.caps = CAPS; c.auto_accept = ACCEPT;
    if (CLOCK) c.unix_time = CLOCK + (T - T0) / 1000;
    if (!s->n) s->n = malloc(btm_node_size());
    CHECK(btm_init(s->n, &c) == 0);
    btm_peer p; btm_self(s->n, &p); s->id = p.id;
}
static void reset(int count) {
    for (int i = 0; i < MAXN; i++) { for (int k = 0; k < 80; k++) { free(N[i].r[k].buf); free(N[i].r[k].map); } free(N[i].n); memset(&N[i], 0, sizeof N[i]); }
    memset(W, 0, sizeof W); tap = NULL; hook = NULL; memset(closing, 0, sizeof closing);
    for (int i = 0; i < count; i++) { N[i].idx = i; h_rand(0, N[i].seed, 32); boot(i); }
}
static int slot(int node) {
    for (int s = 0; s < BTM_MAX_LINKS; s++) {
        int used = 0;
        for (int w = 0; w < MAXL; w++) if (W[w].on && ((W[w].a == node && W[w].la == s && !W[w].gone[0]) || (W[w].b == node && W[w].lb == s && !W[w].gone[1]))) used = 1;
        if (!used) return s;
    }
    return -1;
}
static int join(int a, int b, int mtu, int phys, int loss) {
    int w = 0; while (W[w].on) w++;
    memset(&W[w], 0, sizeof W[w]);
    int la = slot(a), lb = slot(b);
    CHECK(la >= 0 && lb >= 0);
    W[w].a = a; W[w].la = la; W[w].b = b; W[w].lb = lb; W[w].phys = phys; W[w].loss = loss; W[w].on = 1;
    CHECK(btm_link_up(N[a].n, la, 1, mtu) == 0 && btm_link_up(N[b].n, lb, 0, mtu) == 0);
    return w;
}
static void lose(int w, int end) { /* only one end notices that the link is gone */
    W[w].gone[end] = 1; W[w].cnt[0] = W[w].cnt[1] = 0;
    btm_link_down(N[end ? W[w].b : W[w].a].n, end ? W[w].lb : W[w].la);
}
static void cut(int w) {
    W[w].on = 0;
    if (!W[w].gone[0]) btm_link_down(N[W[w].a].n, W[w].la);
    if (!W[w].gone[1]) btm_link_down(N[W[w].b].n, W[w].lb);
}

static int asleep = -1; /* this node does not run, and what is sent to it is lost */
static int dozer = -1; static uint32_t doze_at; /* this one stops after 3 s, and every frame for it wakes it, like an app in the background of iOS */
static int resting(int i) { return i == asleep || (i == dozer && (int32_t)(T - doze_at) >= 0); }
static void step(void) { /* 1 ms */
    T++;
    for (int i = 0; i < MAXN; i++) if (N[i].n && T % 10 == 0 && !resting(i)) btm_tick(N[i].n);
    for (int i = 0; i < MAXL; i++) if (closing[i].at && (int32_t)(T - closing[i].at) >= 0) {
        closing[i].at = 0;
        for (int w = 0; w < MAXL; w++) if (W[w].on && ((W[w].a == closing[i].node && W[w].la == closing[i].link && !W[w].gone[0]) || (W[w].b == closing[i].node && W[w].lb == closing[i].link && !W[w].gone[1]))) cut(w);
    }
    for (int w = 0; w < MAXL; w++) if (W[w].on) for (int d = 0; d < 2; d++) {
        wire *x = &W[w];
        if (x->gone[d]) continue;
        int from = d ? x->b : x->a, to = d ? x->a : x->b, lf = d ? x->lb : x->la, lt = d ? x->la : x->lb;
        if (T % 15 == 0 && !resting(from) && !(x->stall[d] && (int32_t)(x->stall[d] - T) > 0)) for (int k = 0; k < 4 && x->cnt[d] < FLIGHT; k++) { /* connection event */
            uint8_t f[BTM_FRAME_MAX];
            int len = (int)btm_link_next(N[from].n, lf, f);
            if (!len) break;
            if (len > x->phys) len = x->phys; /* stacks that silently truncate */
            if (x->gone[!d] || x->deaf[d] || to == asleep) continue;
            if ((int)(rnd() % 1000) < x->loss) continue;
            if (tap && tap(from, to, f, &len)) continue;
            int p = (x->head[d] + x->cnt[d]++) % FLIGHT;
            x->q[d][p].at = T + 12; x->q[d][p].len = len; memcpy(x->q[d][p].d, f, (size_t)len);
        }
        while (x->on && x->cnt[d] && (int32_t)(T - x->q[d][x->head[d]].at) >= 0) {
            int p = x->head[d]; x->head[d] = (p + 1) % FLIGHT; x->cnt[d]--;
            uint8_t *copy = malloc((size_t)x->q[d][p].len); /* exact-size heap copy so ASan sees overreads */
            memcpy(copy, x->q[d][p].d, (size_t)x->q[d][p].len);
            if (to == dozer && resting(to)) doze_at = T + 3000;
            btm_link_rx(N[to].n, lt, copy, (size_t)x->q[d][p].len);
            free(copy);
        }
    }
}
static void run(uint32_t ms) { while (ms--) step(); }
#define UNTIL(cond, ms) do { uint32_t e_ = T + (ms); while (!(cond) && T != e_) step(); CHECK(cond); } while (0)
static int text(int a, int b, const char *s) {
    return btm_send(N[a].n, &N[b].id, BTM_TEXT, "text/plain", "", (const uint8_t *)s, strlen(s), 0, NULL);
}
static uint8_t *blob(size_t n) { uint8_t *b = malloc(n); for (size_t i = 0; i < n; i++) b[i] = (uint8_t)rnd(); return b; }

/* ---- Tests ---- */
static void t_two_nodes(void) {
    reset(2); join(0, 1, 512, 512, 0);
    CHECK(text(0, 1, "hello") == 0);
    UNTIL(N[0].delivered == 1, 3000);
    CHECK(N[1].msgs == 1 && N[1].last_len == 5 && !memcmp(N[1].last, "hello", 5) && !strcmp(N[1].last_mime, "text/plain"));
    CHECK(!memcmp(&N[1].last_peer, &N[0].id, 16) && N[0].up == 1 && N[1].up == 1);
    N[1].auto_reply = 1; /* sending from inside the event callback */
    text(0, 1, "ping");
    UNTIL(N[0].msgs == 1 && N[1].delivered == 1, 3000);
    CHECK(btm_send(N[0].n, &N[1].id, BTM_TEXT, NULL, NULL, NULL, 0, 0, NULL) == 0); /* empty message */
    UNTIL(N[0].delivered == 3, 3000);
    CHECK(btm_datagram(N[0].n, &N[1].id, (const uint8_t *)"dg", 2, 0) == 0);
    UNTIL(N[1].dgrams == 1 && N[1].last_len == 2, 1000);
    CHECK(text(0, 0, "self") == BTM_ERR_ARG);
}
static void t_simultaneous(void) {
    for (int r = 0; r < 20; r++) {
        reset(2); join(0, 1, 182, 182, r * 10);
        text(0, 1, "a"); text(1, 0, "b");
        UNTIL(N[0].delivered == 1 && N[1].delivered == 1 && N[0].msgs == 1 && N[1].msgs == 1, 30000);
    }
}
static void t_mtu_probe(void) {
    int phys[] = {512, 300, 182, 100, 20};
    for (int i = 0; i < 5; i++) { /* mtu 0 = the platform does not tell us */
        reset(2); join(0, 1, 0, phys[i], 0);
        uint8_t *b = blob(20000); N[0].src = b;
        CHECK(btm_send(N[0].n, &N[1].id, BTM_FILE, "a/b", "f.bin", NULL, 20000, 0, NULL) == 0);
        UNTIL(N[0].delivered == 1, 120000);
        CHECK(N[1].received == 1 && !memcmp(N[1].rx, b, 20000));
        free(b);
    }
}
static void t_line_lossy(void) {
    reset(6);
    for (int i = 0; i < 5; i++) join(i, i + 1, 512, 512, 30);
    UNTIL(N[0].up == 5 && N[5].up == 5, 200000);
    btm_peer p; CHECK(btm_peer_get(N[0].n, &N[5].id, &p) == 0 && p.hops == 4 && !strcmp(p.name, "node-5"));
    uint8_t *b = blob(100001);
    CHECK(btm_send(N[0].n, &N[5].id, BTM_IMAGE, "image/jpeg", "p.jpg", b, 100001, 0, NULL) == 0);
    uint32_t t = T;
    UNTIL(N[0].delivered == 1, 600000);
    CHECK(N[5].received == 1 && !memcmp(N[5].rx, b, 100001));
    for (int i = 1; i < 5; i++) CHECK(!N[i].offers && !N[i].msgs);
    btm_stats s; btm_get_stats(N[0].n, &s);
    printf("    5 hops, 3%% loss per hop: 100 KB in %.1f s, %u retransmits\n", (T - t) / 1000.0, s.retransmits);
    free(b);
}
static void t_throughput(void) {
    reset(2); join(0, 1, 512, 512, 0);
    uint8_t *b = blob(1000000);
    CHECK(btm_send(N[0].n, &N[1].id, BTM_VIDEO, "video/mp4", "v.mp4", b, 1000000, 0, NULL) == 0);
    uint32_t t = T;
    UNTIL(N[0].delivered == 1, 100000);
    CHECK(!memcmp(N[1].rx, b, 1000000));
    double eff = 1000000.0 / (T - t) / (4 * 512 / 15.0);
    printf("    1 MB direct: %.0f%% of the raw link rate\n", eff * 100);
    CHECK(eff > 0.75);
    free(b);
}
static void t_text_during_bulk(void) {
    reset(2); join(0, 1, 512, 512, 0);
    uint8_t *b = blob(1000000);
    btm_send(N[0].n, &N[1].id, BTM_VIDEO, "", "", b, 1000000, 0, NULL);
    run(2000);
    uint32_t t = T; text(0, 1, "quick");
    UNTIL(N[1].msgs == 1, 300);
    printf("    text latency during a video transfer: %u ms\n", T - t);
    UNTIL(N[0].delivered == 2, 60000);
    free(b);
}
static void t_offline_then_online(void) {
    reset(2);
    text(0, 1, "later"); run(30000); CHECK(!N[0].failed);
    join(0, 1, 182, 182, 0);
    UNTIL(N[0].delivered == 1, 3000);
}
static void t_timeout(void) {
    reset(2); CHECK(btm_send(N[0].n, &N[1].id, BTM_TEXT, "", "", (const uint8_t *)"x", 1, 5000, NULL) == 0);
    run(4900); CHECK(!N[0].failed); run(300);
    CHECK(N[0].failed == 1 && N[0].last_reason == BTM_REASON_TIMEOUT);
}
static void t_reboot(void) {
    reset(2); int w = join(0, 1, 512, 512, 0); text(0, 1, "1"); UNTIL(N[0].delivered == 1, 3000);
    cut(w); boot(1); join(0, 1, 512, 512, 0); run(1500);
    text(0, 1, "2"); UNTIL(N[0].delivered == 2, 15000); CHECK(N[1].msgs == 2);
    /* Reboot in the middle of a transfer: it starts over by itself. */
    uint8_t *b = blob(300000);
    btm_send(N[0].n, &N[1].id, BTM_FILE, "", "", b, 300000, 0, NULL); run(1000);
    cut(1 == 1 ? 0 : w); boot(1); N[1].received = 0; run(2000); join(0, 1, 512, 512, 0);
    UNTIL(N[0].delivered == 3, 60000); CHECK(N[1].received == 1 && !memcmp(N[1].rx, b, 300000));
    free(b);
}
static void t_link_flap(void) {
    reset(2); int w = join(0, 1, 512, 512, 10);
    uint8_t *b = blob(400000);
    btm_send(N[0].n, &N[1].id, BTM_FILE, "", "", b, 400000, 0, NULL);
    for (int i = 0; i < 6; i++) { run(900); cut(w); run(1500); w = join(i % 2, !(i % 2), 512, 512, 10); }
    UNTIL(N[0].delivered == 1, 60000);
    CHECK(N[1].offers == 1 && N[1].received == 1 && !memcmp(N[1].rx, b, 400000)); /* resumed, not restarted */
    free(b);
}
static void t_failover(void) { /* ring 0-1-2 and 0-3-4-2: cut the short path mid-transfer */
    reset(5); int w = join(0, 1, 512, 512, 0); join(1, 2, 512, 512, 0);
    join(0, 3, 512, 512, 0); join(3, 4, 512, 512, 0); join(4, 2, 512, 512, 0);
    UNTIL(N[0].up == 4 && N[2].up == 4, 20000);
    uint8_t *b = blob(300000);
    btm_send(N[0].n, &N[2].id, BTM_FILE, "", "", b, 300000, 0, NULL); run(1500); CHECK(!N[0].delivered);
    cut(w);
    UNTIL(N[0].delivered == 1, 60000); CHECK(!memcmp(N[2].rx, b, 300000)); CHECK(N[2].offers == 1);
    free(b);
}
static void t_accept_reject_cancel(void) {
    ACCEPT = 1000; reset(2); join(0, 1, 512, 512, 0); ACCEPT = 1u << 30;
    uint8_t *b = blob(50000); uint32_t x;
    btm_send(N[0].n, &N[1].id, BTM_FILE, "", "a", b, 50000, 0, &x);
    UNTIL(N[1].offers == 1, 3000); run(200000); CHECK(!N[0].failed && !N[1].failed && !N[1].rx_got); /* waits for the user */
    CHECK(btm_accept(N[1].n, &N[0].id, x) == 0); UNTIL(N[0].delivered == 1, 20000); CHECK(!memcmp(N[1].rx, b, 50000));
    btm_send(N[0].n, &N[1].id, BTM_FILE, "", "b", b, 50000, 0, &x);
    UNTIL(N[1].offers == 2, 3000); CHECK(btm_reject(N[1].n, &N[0].id, x) == 0);
    UNTIL(N[0].failed == 1 && N[0].last_reason == BTM_REASON_REJECTED, 3000);
    btm_send(N[0].n, &N[1].id, BTM_FILE, "", "c", b, 50000, 0, &x);
    UNTIL(N[1].offers == 3, 3000); btm_accept(N[1].n, &N[0].id, x); run(100);
    CHECK(btm_cancel(N[0].n, &N[1].id, x, 1) == 0);
    UNTIL(N[1].failed == 1 && N[1].last_reason == BTM_REASON_CANCELLED, 3000);
    free(b);
}
static void t_read_failure(void) {
    reset(2); join(0, 1, 512, 512, 0);
    btm_send(N[0].n, &N[1].id, BTM_FILE, "", "", NULL, 5000, 0, NULL); /* N[0].src is NULL */
    UNTIL(N[0].failed == 1 && N[0].last_reason == BTM_REASON_READ, 5000);
}
static void t_many_transfers(void) { /* more than the receiver has slots for: the rest wait */
    reset(3); join(0, 2, 512, 512, 5); join(1, 2, 512, 512, 5);
    uint8_t *b = blob(3000); int sent = 0;
    for (int i = 0; i < BTM_MAX_TX; i++) for (int a = 0; a < 2; a++)
        if (!btm_send(N[a].n, &N[2].id, BTM_FILE, "", "", b, i % 2 ? 3000 : 30, 0, NULL)) sent++;
    CHECK(btm_send(N[0].n, &N[2].id, BTM_FILE, "", "", b, 3000, 0, NULL) == BTM_ERR_FULL);
    ACCEPT = 1u << 30;
    UNTIL(N[0].delivered + N[1].delivered == sent, 200000);
    CHECK(!N[0].failed && !N[1].failed);
    free(b);
}
static int full_mesh_pubs(int n) { int c = 0; for (int i = 0; i < n; i++) c += N[i].pubs; return c; }
static void t_pubsub_mesh(void) {
    reset(12);
    for (int i = 1; i < 12; i++) join(i, (int)(rnd() % (unsigned)i), 182, 182, 0); /* random tree */
    for (int i = 0; i < 5; i++) { int a = (int)(rnd() % 12), b = (int)(rnd() % 12); if (a != b && slot(a) >= 0 && slot(b) >= 0) join(a, b, 182, 182, 0); } /* and cycles */
    for (int i = 0; i < 12; i++) UNTIL(N[i].up >= 11, 200000);
    for (int i = 1; i < 12; i++) CHECK(btm_subscribe(N[i].n, i % 2 ? "home/*/temp" : "home/**") == 0);
    CHECK(btm_publish(N[0].n, "home/kitchen/temp", (const uint8_t *)"21.5", 4, NULL) == 0);
    run(3000); CHECK(full_mesh_pubs(12) == 11); /* everyone, exactly once, despite cycles */
    CHECK(N[7].last_len == 4 && !strcmp(N[7].last_topic, "home/kitchen/temp") && !memcmp(&N[7].last_peer, &N[0].id, 16));
    btm_publish(N[0].n, "home/door", NULL, 0, NULL); run(3000); CHECK(full_mesh_pubs(12) == 16);
    btm_unsubscribe(N[2].n, "home/**"); btm_publish(N[0].n, "home/door", NULL, 0, NULL); run(3000); CHECK(full_mesh_pubs(12) == 20);
    uint8_t key[32]; h_rand(0, key, 32);
    btm_add_channel(N[3].n, key); btm_add_channel(N[4].n, key);
    btm_publish(N[0].n, "home/x/temp", (const uint8_t *)"secret", 6, key); run(3000);
    CHECK(full_mesh_pubs(12) == 22 && N[3].last_len == 6 && !memcmp(N[4].last, "secret", 6));
    CHECK(btm_publish(N[0].n, "", NULL, 0, NULL) == BTM_ERR_ARG);
    uint8_t big[BTM_PUBLISH_MAX + 1] = {0}; char topic[64]; memset(topic, 'a', 63); topic[63] = 0;
    CHECK(btm_publish(N[0].n, topic, big, BTM_PUBLISH_MAX, key) == 0 && btm_publish(N[0].n, topic, big, BTM_PUBLISH_MAX + 1, NULL) == BTM_ERR_TOO_BIG);
}
static void t_topics(void) {
    struct { const char *p, *t; int m; } c[] = {
        {"a/b", "a/b", 1}, {"a/b", "a/c", 0}, {"a/*", "a/b", 1}, {"a/*", "a/b/c", 0}, {"a/*", "a", 0}, {"**", "a/b/c", 1},
        {"a/**", "a", 1}, {"a/**", "a/b/c", 1}, {"**/c", "a/b/c", 1}, {"**/c", "c", 1}, {"**/c", "a/b", 0}, {"a/**/d", "a/d", 1},
        {"a/**/d", "a/b/c/d", 1}, {"a/**/d", "a/b/c", 0}, {"*", "a", 1}, {"*", "a/b", 0}, {"ab", "a", 0}, {"a", "ab", 0}, {"*/*", "a/b", 1}};
    for (size_t i = 0; i < sizeof c / sizeof *c; i++) CHECK(btm_topic_match(c[i].p, c[i].t) == c[i].m);
}

/* ---- Attacks ---- */
static int leaked;
static int tap_sniff(int f, int t, uint8_t *d, int *l) {
    (void)f; (void)t;
    for (int i = 0; i + 12 <= *l; i++) if (!memcmp(d + i, "TOP-SECRET-1", 12)) leaked++;
    return 0;
}
static void t_relay_cannot_read(void) {
    reset(3); join(0, 1, 512, 512, 0); join(1, 2, 512, 512, 0); tap = tap_sniff; leaked = 0;
    UNTIL(N[0].up == 2, 20000);
    char big[3000]; for (int i = 0; i < 250; i++) memcpy(big + i * 12, "TOP-SECRET-1", 12);
    text(0, 2, "TOP-SECRET-1"); btm_send(N[0].n, &N[2].id, BTM_FILE, "", "TOP-SECRET-1", (uint8_t *)big, 3000, 0, NULL);
    UNTIL(N[0].delivered == 2, 20000); CHECK(!leaked && N[2].msgs == 1);
    btm_publish(N[0].n, "x", (const uint8_t *)"TOP-SECRET-1", 12, NULL); run(500); CHECK(leaked); /* the sniffer does work */
}
static int flips;
static int tap_flip(int f, int t, uint8_t *d, int *l) {
    (void)f; (void)t;
    if (rnd() % 10 == 0) { d[rnd() % (unsigned)*l] ^= (uint8_t)(1 << rnd() % 8); flips++; }
    return 0;
}
static void t_corruption(void) { /* 10% of frames damaged: slower, never wrong */
    reset(3); join(0, 1, 512, 512, 0); join(1, 2, 512, 512, 0); tap = tap_flip;
    uint8_t *b = blob(60000); btm_send(N[0].n, &N[2].id, BTM_FILE, "", "", b, 60000, 600000, NULL);
    UNTIL(N[0].delivered == 1, 600000); CHECK(flips > 20 && !memcmp(N[2].rx, b, 60000));
    free(b);
}
static struct { int from, len; uint8_t d[BTM_FRAME_MAX]; } cap[4000];
static int ncap;
static int tap_record(int f, int t, uint8_t *d, int *l) {
    (void)t; if (ncap < 4000) { cap[ncap].from = f; cap[ncap].len = *l; memcpy(cap[ncap++].d, d, (size_t)*l); }
    return 0;
}
static void t_replay(void) {
    reset(2); join(0, 1, 512, 512, 0); tap = tap_record; ncap = 0;
    btm_subscribe(N[1].n, "**");
    text(0, 1, "pay 10"); btm_datagram(N[0].n, &N[1].id, (const uint8_t *)"d", 1, 0); UNTIL(N[0].delivered == 1, 3000);
    btm_datagram(N[0].n, &N[1].id, (const uint8_t *)"d", 1, 0); run(500); tap = NULL;
    int m = N[1].msgs, d = N[1].dgrams; CHECK(m == 1 && d == 1);
    for (int r = 0; r < 60; r++) { /* also push everything out of the duplicate cache in between */
        for (int i = 0; i < ncap; i++) if (cap[i].from == 0) btm_link_rx(N[1].n, 0, cap[i].d, (size_t)cap[i].len);
        for (int k = 0; k < 100; k++) { uint8_t j[60]; h_rand(0, j, 60); j[0] = 0xC0; j[1] = 0x26; btm_link_rx(N[1].n, 0, j, 60); }
    }
    CHECK(N[1].msgs == m && N[1].dgrams == d);
    text(0, 1, "still works"); UNTIL(N[0].delivered == 2, 20000);
}
static btm_id forged_id; static int forge_mode;
static int tap_forge(int f, int t, uint8_t *d, int *l) { /* rewrite announcements from node 0 */
    (void)t; if (f == 0 && *l > 100 && (d[0] & 0xC0) == 0xC0 && d[1] == 0x21) {
        if (forge_mode == 0) memcpy(d + 1 + 6, forged_id.b, 16);      /* claim another ID */
        if (forge_mode == 1) d[1 + 54] ^= 1;                           /* swap the encryption key */
        if (forge_mode == 2) d[1 + 89] ^= 1;                           /* change the name */
    }
    return 0;
}
static void t_impersonation(void) {
    for (forge_mode = 0; forge_mode < 3; forge_mode++) {
        reset(3); forged_id = N[2].id; tap = tap_forge; join(0, 1, 512, 512, 0); run(5000);
        CHECK(N[1].up == 0 && N[0].up == 1);
    }
}
static void t_dedupe_links(void) {
    for (int r = 0; r < 4; r++) {
        reset(2); int a = join(0, 1, 512, 512, 0); run(r * 40); int b = join(1, 0, 512, 512, 0);
        UNTIL(N[0].closes + N[1].closes == 1, 2000); run(500); CHECK(N[0].closes + N[1].closes == 1);
        int closer = N[0].closes ? 0 : 1; /* the central with the higher ID closes its own link */
        CHECK(memcmp(&N[closer].id, &N[!closer].id, 16) > 0);
        text(0, 1, "x"); run(50); cut(closer == 0 ? a : b);
        UNTIL(N[0].delivered == 1, 3000); CHECK(!N[0].down && !N[1].down);
        cut(closer == 0 ? b : a); UNTIL(N[0].down == 1 && N[1].down == 1, 12000);
    }
}
static void t_dialer_keeps_its_own_link(void) { /* whatever the IDs are */
    for (int r = 0; r < 6; r++) {
        reset(1); CAPS = BTM_CAP_RELAY | BTM_CAP_DIALS; h_rand(0, N[1].seed, 32); boot(1); CAPS = BTM_CAP_RELAY;
        if (r % 2) { join(0, 1, 512, 512, 0); run(400); join(1, 0, 512, 512, 0); } else { join(1, 0, 512, 512, 0); run(400); join(0, 1, 512, 512, 0); }
        UNTIL(N[0].closes == 1, 2000); run(1000); CHECK(N[0].closes == 1 && N[1].closes == 0);
        text(0, 1, "x"); UNTIL(N[0].delivered == 1, 3000);
    }
}
static void t_network_map(void) { /* 0-1-2-3 plus 1-4: node 0 can draw all of it */
    reset(5); join(0, 1, 512, 512, 0); join(1, 2, 512, 512, 0); int w = join(2, 3, 512, 512, 0);
    run(15000); btm_id a[8]; int c;
    CHECK(btm_neighbors(N[0].n, NULL, a, 8) == 1 && !memcmp(a, &N[1].id, 16));
    c = btm_neighbors(N[0].n, &N[2].id, a, 8); CHECK(c == 2 && ((!memcmp(&a[0], &N[1].id, 16) && !memcmp(&a[1], &N[3].id, 16)) || (!memcmp(&a[1], &N[1].id, 16) && !memcmp(&a[0], &N[3].id, 16))));
    c = btm_neighbors(N[0].n, &N[1].id, a, 8); CHECK(c == 2); CHECK(btm_neighbors(N[0].n, &N[4].id, a, 8) == 0);
    cut(w); run(15000); CHECK(btm_neighbors(N[0].n, &N[2].id, a, 8) == 1 && !memcmp(a, &N[1].id, 16));
}
static void t_leaf_does_not_relay(void) {
    reset(1); CAPS = 0; h_rand(0, N[1].seed, 32); boot(1); CAPS = BTM_CAP_RELAY; h_rand(0, N[2].seed, 32); boot(2);
    join(0, 1, 512, 512, 0); join(1, 2, 512, 512, 0); run(40000); CHECK(N[0].up == 1 && N[2].up == 1 && N[1].up == 2);
}
static void t_rekey(void) {
    reset(2); join(0, 1, 512, 512, 0); text(0, 1, "a"); UNTIL(N[0].delivered == 1, 3000);
    for (int i = 0; i < 7 * 120; i++) { T += 30000 - 100; run(100); }
    CHECK(N[0].sessions >= 2 && N[1].sessions >= 2); text(1, 0, "b"); UNTIL(N[1].delivered == 1, 5000);
}
static void t_small_peer_table(void) { /* more peers than slots must degrade, not break */
    reset(MAXN);
    for (int i = 1; i < MAXN; i++) { int j = i - 1; join(i, j, 512, 512, 0); }
    run(60000); text(0, 1, "x"); UNTIL(N[0].delivered == 1, 5000);
}
static void t_fuzz(void) {
    reset(2); join(0, 1, 512, 512, 0); ncap = 0; tap = tap_record;
    btm_subscribe(N[1].n, "**"); text(0, 1, "x"); uint8_t *b = blob(5000);
    btm_send(N[0].n, &N[1].id, BTM_FILE, "m", "n", b, 5000, 0, NULL); btm_publish(N[0].n, "t", b, 50, NULL);
    UNTIL(N[0].delivered == 2, 5000); tap = NULL;
    for (int i = 0; i < 150000; i++) {
        uint8_t f[BTM_FRAME_MAX]; int len;
        if (i % 3 == 0) { len = 1 + (int)(rnd() % BTM_FRAME_MAX); h_rand(0, f, (size_t)len); if (rnd() % 2 && len > 2) f[0] = 0xC0, f[1] = (uint8_t)(0x20 | rnd() % 16); }
        else { int c = (int)(rnd() % (unsigned)ncap); len = cap[c].len; memcpy(f, cap[c].d, (size_t)len);
               for (int k = 0; k < 3; k++) f[rnd() % (unsigned)len] = (uint8_t)rnd(); if (rnd() % 4 == 0) len = 1 + (int)(rnd() % (unsigned)len); }
        uint8_t *h = malloc((size_t)len); memcpy(h, f, (size_t)len);
        btm_link_rx(N[rnd() % 2].n, 0, h, (size_t)len); free(h);
        if (i % 64 == 0) step();
    }
    run(35000); text(0, 1, "alive"); int d = N[0].delivered; UNTIL(N[0].delivered == d + 1, 30000); free(b);
}
static uint8_t FUZZ_PT[600];
/* An authenticated but hostile peer: run garbage through a real session by using the public API only
 * for setup, then corrupting plaintext before encryption is not possible from outside, so this is
 * covered by datagrams of every size plus odd names. */
static void t_odd_inputs(void) {
    reset(2); join(0, 1, 0, 512, 0); text(0, 1, "x"); UNTIL(N[0].delivered == 1, 5000);
    for (int l = 0; l <= BTM_DATAGRAM_MAX; l += 55) { CHECK(btm_datagram(N[0].n, &N[1].id, FUZZ_PT, (size_t)l, 0) == 0); run(100); CHECK((int)N[1].last_len == l); }
    CHECK(btm_datagram(N[0].n, &N[1].id, FUZZ_PT, BTM_DATAGRAM_MAX + 1, 0) == BTM_ERR_TOO_BIG);
    char longname[200]; for (int i = 0; i < 66; i++) memcpy(longname + i * 3, "\xe2\x82\xac", 3); longname[198] = 0; /* euro signs */
    btm_send(N[0].n, &N[1].id, BTM_TEXT, "m", longname, FUZZ_PT, 3, 0, NULL); UNTIL(N[1].msgs == 2, 3000);
    CHECK(strlen(N[1].last_name) == 63); btm_set_name(N[0].n, longname);
    for (uint32_t s = 300; s < 520; s++) { /* around the inline/chunked boundary */
        int d = N[0].delivered; btm_send(N[0].n, &N[1].id, BTM_DATA, "", "", FUZZ_PT, s, 0, NULL); UNTIL(N[0].delivered == d + 1, 3000);
    }
    btm_id id; char hx[33]; btm_id_hex(&N[0].id, hx); CHECK(btm_id_parse(hx, &id) == 0 && !memcmp(&id, &N[0].id, 16));
    CHECK(btm_id_parse("zz", &id) == BTM_ERR_ARG); btm_id_from_seed(N[0].seed, &id); CHECK(!memcmp(&id, &N[0].id, 16));
}

#define RUN(t) do { T = T0 = start; printf("  %s\n", #t); fflush(stdout); t(); } while (0)
int main(void) {
    uint32_t starts[] = {1000, 0xffffffffu - 4000}; /* the second run crosses the clock wrap */
    printf("node size: %zu bytes\n", btm_node_size());
    for (int s = 0; s < 2; s++) {
        uint32_t start = starts[s];
        printf("clock starts at %u\n", start);
        RUN(t_two_nodes); RUN(t_simultaneous); RUN(t_mtu_probe); RUN(t_text_during_bulk); RUN(t_offline_then_online);
        RUN(t_timeout); RUN(t_reboot); RUN(t_link_flap); RUN(t_accept_reject_cancel); RUN(t_read_failure);
        RUN(t_many_transfers); RUN(t_topics); RUN(t_replay); RUN(t_impersonation); RUN(t_dedupe_links); RUN(t_rekey);
        RUN(t_odd_inputs); RUN(t_fuzz); RUN(t_relay_cannot_read); RUN(t_corruption); RUN(t_small_peer_table);
        RUN(t_leaf_does_not_relay); RUN(t_dialer_keeps_its_own_link);
#ifndef BTM_SMALL
        RUN(t_network_map);
#endif
       
#ifndef BTM_SMALL
        RUN(t_throughput); RUN(t_line_lossy); RUN(t_failover); RUN(t_pubsub_mesh);
#endif
    }
    reset(0);
    puts("mesh: all tests pass");
    return 0;
}
