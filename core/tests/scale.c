/* Simulation of large meshes with the bandwidth of real Bluetooth radios.
 *
 *   scale                                   a short version with assertions, part of "make test"
 *   scale TOPOLOGY NODES SECONDS [OPTIONS]  measure and print one line
 *
 * TOPOLOGY: line, grid, geo (random positions), crowds (two dense crowds joined by one link).
 * OPTIONS:  churn=N  every N seconds one node leaves and comes back 20 s later somewhere else
 *           texts=N  N texts per second between random pairs (default 1)
 *
 * "make measure" prints the numbers that docs/STATUS.md quotes. The random numbers start from
 * a fixed seed, so every run gives the same result.
 *
 * Every node gets its links at the start, announces itself, and after a minute people begin to write to
 * each other at random: one text per second in the whole network.
 *
 * The radio model is calibrated on measurements with phones: 15 KB/s on one link, about 10 KB/s
 * through one relay, because all links of a device share its radio. Each device can send and receive
 * 22 KB/s in total, each link 16.7 KB/s in each direction, and a frame takes 30 ms per hop.
 *
 * What it leaves out: the time to find each other and to connect, lost frames, radio interference
 * between links in the same room (300 phones in one hall share three advertising channels and 37 data
 * channels), phones that sleep or whose system stops the app, movement except with churn, and files and
 * voice. So it shows what the protocol asks of the radio, not what a real crowd will see. */
#include "../src/monocypher/monocypher-ed25519.h"
/* Hundreds of nodes check the same signatures: remember the results, but only here. */
static int sim_check(const uint8_t sig[64], const uint8_t pk[32], const uint8_t *m, size_t len);
#define crypto_ed25519_check sim_check
#include "../src/btm.c" /* white box: lets us look into the tables */
#undef crypto_ed25519_check
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

#define MAXN 400
#define MAXW (MAXN * 8)
#define FLIGHT 40
#define STEP 5            /* ms per simulation step */
#define INTERVAL 30       /* ms between connection events of a link */
#define LINK_EVENT 500    /* bytes per direction in one connection event: 16.7 KB/s */
#define RADIO 22          /* bytes per ms a device can send and receive in total */
#define MTU 244

static uint32_t T;
static uint64_t RS = 88172645463325252ull;
static uint32_t rnd(void) { RS ^= RS << 13; RS ^= RS >> 7; RS ^= RS << 17; return (uint32_t)(RS >> 16); }
static double frnd(void) { return rnd() / 4294967296.0; }
#define CHECK(c) do { if (!(c)) { printf("FAIL %s:%d: %s (t=%u)\n", __func__, __LINE__, #c, T); exit(1); } } while (0)

static int sim_check(const uint8_t sig[64], const uint8_t pk[32], const uint8_t *m, size_t len) {
    static struct { uint64_t key; int r; } memo[1 << 16];
    uint64_t h = 1469598103934665603ull;
    for (int i = 0; i < 64; i++) h = (h ^ sig[i]) * 1099511628211ull;
    for (int i = 0; i < 32; i++) h = (h ^ pk[i]) * 1099511628211ull;
    for (size_t i = 0; i < len; i++) h = (h ^ m[i]) * 1099511628211ull;
    size_t s = (h ^ h >> 32) & 0xffff;
    if (memo[s].key != h) { memo[s].r = crypto_ed25519_check(sig, pk, m, len); memo[s].key = h; }
    return memo[s].r;
}

enum { C_OTHER, C_ANN, C_PUB, C_HS, C_DATA, C_BULK, C_FRAME, CLASSES };
typedef struct {
    btm_node *n;
    btm_id id;
    uint8_t seed[32];
    int idx, on;
    double x, y;
    int budget;
    uint32_t tick_at, back_at;
    uint32_t announced;
    long casts, air, ups, downs, pubs, dgrams, got, failed;
    uint32_t jitter_max;
} node;
static node N[MAXN];
static int COUNT;
typedef struct {
    int on, a, la, b, lb, cls[2];
    uint32_t since;
    struct { uint32_t at; int len; uint8_t d[MTU]; } q[2][FLIGHT];
    int head[2], cnt[2];
    long bytes[CLASSES];
} wire;
static wire W[MAXW];
static int WN;
static long AIR[CLASSES]; /* total, also of links that are gone */

typedef struct { int from, to, reach; uint32_t sent, got, acked, xfer; } msg;
static msg M[20000];
static int MN;
static uint32_t lat_sum; static int lat_n;
static uint8_t FILEDATA[4000000];

static void h_rand(void *u, uint8_t *b, size_t n) { (void)u; while (n--) *b++ = (uint8_t)rnd(); }
static uint32_t h_now(void *u) { (void)u; return T; }
static uint32_t stream_got[MAXN], stream_lat[MAXN][4000];
static void h_ev(void *u, const btm_event *e) {
    node *s = u;
    if (e->type == BTM_EV_PEER_UP) s->ups++;
    else if (e->type == BTM_EV_PEER_DOWN) s->downs++;
    else if (e->type == BTM_EV_CHUNK) s->got += e->len;
    else if (e->type == BTM_EV_FAILED && e->outgoing) s->failed++;
    else if (e->type == BTM_EV_MESSAGE && e->len >= 8) {
        uint32_t i = get32(e->data);
        if (i < (uint32_t)MN && !M[i].got) M[i].got = T;
    } else if (e->type == BTM_EV_DELIVERED) {
        for (int i = MN - 1; i >= 0; i--) if (M[i].from == s->idx && M[i].xfer == e->xfer) { M[i].acked = T; break; }
    } else if ((e->type == BTM_EV_DATAGRAM || e->type == BTM_EV_PUBLISH) && e->len >= 8) {
        uint32_t k = stream_got[s->idx];
        if (k < 4000) { stream_lat[s->idx][k] = T - get32(e->data + 4); stream_got[s->idx]++; }
    }
}

static void boot(int i) {
    node *s = &N[i];
    btm_config c;
    memset(&c, 0, sizeof c);
    char nm[16];
    snprintf(nm, sizeof nm, "node-%d", i);
    c.host.user = s; c.host.random = h_rand; c.host.now = h_now; c.host.on_event = h_ev;
    memcpy(c.seed, s->seed, 32);
    c.name = nm; c.caps = BTM_CAP_RELAY | BTM_CAP_MEDIA; c.auto_accept = 1u << 30;
#ifdef BTM_TREES
    c.unix_time = 1800000000u + T / 1000;
#endif
    if (!s->n) s->n = malloc(btm_node_size());
    CHECK(btm_init(s->n, &c) == 0);
    s->on = 1;
    btm_peer p;
    btm_self(s->n, &p);
    s->id = p.id;
    s->idx = i;
    s->tick_at = T;
}
static int degree(int i) {
    int c = 0;
    for (int w = 0; w < WN; w++) c += W[w].on && (W[w].a == i || W[w].b == i);
    return c;
}
static int linked(int a, int b) {
    for (int w = 0; w < WN; w++) if (W[w].on && ((W[w].a == a && W[w].b == b) || (W[w].a == b && W[w].b == a))) return 1;
    return 0;
}
static int slot(int i) {
    for (int s = 0; s < BTM_MAX_LINKS; s++) if (!N[i].n->links[s].up) return s;
    return -1;
}
static int join(int a, int b) {
    int w = 0, la = slot(a), lb = slot(b);
    if (la < 0 || lb < 0 || linked(a, b)) return 0;
    while (w < WN && W[w].on) w++;
    CHECK(w < MAXW);
    if (w == WN) WN++;
    memset(&W[w], 0, offsetof(wire, q));
    memset(W[w].head, 0, sizeof W[w] - offsetof(wire, head));
    W[w].a = a; W[w].la = la; W[w].b = b; W[w].lb = lb; W[w].on = 1; W[w].since = T;
    CHECK(!btm_link_up(N[a].n, la, 1, MTU) && !btm_link_up(N[b].n, lb, 0, MTU));
    N[a].tick_at = N[b].tick_at = T;
    return 1;
}
static void cut(wire *x) {
    x->on = 0;
    btm_link_down(N[x->a].n, x->la);
    btm_link_down(N[x->b].n, x->lb);
    N[x->a].tick_at = N[x->b].tick_at = T;
}

static int one_frame(wire *x, int d) {
    node *from = &N[d ? x->b : x->a], *to = &N[d ? x->a : x->b];
    if (from->budget <= 0 || to->budget <= 0 || x->cnt[d] >= FLIGHT) return 0;
    uint8_t f[BTM_FRAME_MAX];
    int len = (int)btm_link_next(from->n, d ? x->lb : x->la, f), cls = C_FRAME;
    if (!len) return 0;
    CHECK(len <= MTU);
    if (!(f[0] & F_CTRL)) {
        if (f[0] & F_FIRST) {
            int t = f[1] & 15;
            x->cls[d] = t == P_ANNOUNCE ? C_ANN : t == P_PUBLISH ? C_PUB : t == P_HANDSHAKE ? C_HS : t == P_DATA ? C_DATA : t == P_BULK ? C_BULK : C_OTHER;
        }
        cls = x->cls[d];
    }
    int cost = len + 10;
    from->budget -= cost; to->budget -= cost;
    from->air += cost; to->air += cost;
    x->bytes[cls] += cost; AIR[cls] += cost;
    int p = (x->head[d] + x->cnt[d]++) % FLIGHT;
    x->q[d][p].at = T + 8; x->q[d][p].len = len;
    memcpy(x->q[d][p].d, f, (size_t)len);
    return cost;
}
static void step(void) {
    T += STEP;
    for (int i = 0; i < COUNT; i++) {
        node *s = &N[i];
        if (!s->on) continue;
        s->budget += RADIO * STEP;
        if (s->budget > RADIO * INTERVAL) s->budget = RADIO * INTERVAL;
        if (due(T, s->tick_at)) s->tick_at = T + btm_tick(s->n);
        if (s->n->last_announce != s->announced) s->casts++, s->announced = s->n->last_announce;
    }
    int turn = WN ? (int)(rnd() % (unsigned)WN) : 0;
    for (int k = 0; k < WN; k++) {
        wire *x = &W[(turn + k) % WN];
        if (!x->on) continue;
        for (int d = 0; d < 2; d++)
            while (x->on && x->cnt[d] && due(T, x->q[d][x->head[d]].at)) {
                int p = x->head[d], to = d ? x->a : x->b;
                x->head[d] = (p + 1) % FLIGHT; x->cnt[d]--;
                btm_link_rx(N[to].n, d ? x->la : x->lb, x->q[d][p].d, (size_t)x->q[d][p].len);
                N[to].tick_at = T;
            }
        if (((T + (uint32_t)(x - W) * STEP) % INTERVAL) == 0) {
            int left[2] = {LINK_EVENT, LINK_EVENT}, r;
            do {
                r = 0;
                for (int d = 0; d < 2; d++) if (left[d] > 0) { int c = one_frame(x, d); left[d] -= c; r += c; }
            } while (r);
        }
    }
}
static void run(uint32_t ms) { uint32_t end = T + ms; while (!due(T, end)) step(); }

/* ---- Topologies ---- */
static double RANGE;
static const char *TOPO;
static int near_geo(int a, int b) { double dx = N[a].x - N[b].x, dy = N[a].y - N[b].y; return dx * dx + dy * dy < RANGE * RANGE; }
static void geo_links(int i) { /* connect to up to 6 devices in range, like the real transports */
    for (int tries = 0, made = 0; tries < COUNT * 3 && made < 6; tries++) {
        int j = (int)(rnd() % (unsigned)COUNT);
        if (j != i && N[j].on && near_geo(i, j) && degree(j) < 8 && degree(i) < 8) made += join(i, j);
    }
}
static void build(const char *topo, int n) {
    for (int i = 0; i < MAXN; i++) { free(N[i].n); memset(&N[i], 0, sizeof N[i]); }
    WN = 0; MN = 0; COUNT = n; TOPO = topo; T = 1000;
    memset(AIR, 0, sizeof AIR); memset(stream_got, 0, sizeof stream_got);
    for (int i = 0; i < n; i++) { h_rand(0, N[i].seed, 32); N[i].x = frnd(); N[i].y = frnd(); boot(i); run(0); }
    int w = (int)ceil(sqrt(n));
    RANGE = sqrt(12.0 / (3.14159 * n)); /* about 12 devices in range */
    for (int i = 0; i < n; i++) { /* links come up during the first 5 seconds */
        if (i % (n / 20 + 1) == 0) run(250);
        if (!strcmp(topo, "line")) { if (i) join(i, i - 1); }
        else if (!strcmp(topo, "grid")) { if (i % w) join(i, i - 1); if (i >= w) join(i, i - w); }
        else if (!strcmp(topo, "geo")) geo_links(i);
        else { /* crowds: everybody hears everybody in the same half, 4 links each */
            int half = i >= n / 2, base = half ? n / 2 : 0, size = half ? n - n / 2 : n / 2;
            for (int k = 0, t = 0; k < 4 && t < 60 && i > base; t++) { int j = base + (int)(rnd() % (unsigned)(i - base)); if (degree(j) < 9) k += join(i, j); else if (size < 9) k++; }
            if (i == n / 2) CHECK(join(0, n / 2));
        }
    }
    if (!strcmp(topo, "geo")) /* stitch isolated groups together, so that everybody can be reached */
        for (;;) {
            static int g[MAXN]; memset(g, 0, sizeof g); g[0] = 1;
            for (int again = 1; again;) { again = 0; for (int k = 0; k < WN; k++) if (W[k].on && g[W[k].a] != g[W[k].b]) g[W[k].a] = g[W[k].b] = again = 1; }
            int ba = -1, bb = -1; double best = 9;
            for (int a = 0; a < n; a++) for (int b = 0; b < n; b++) if (g[a] && !g[b] && degree(a) < BTM_MAX_LINKS && degree(b) < BTM_MAX_LINKS) {
                double d = hypot(N[a].x - N[b].x, N[a].y - N[b].y); if (d < best) best = d, ba = a, bb = b; }
            if (ba < 0) break;
            join(ba, bb);
        }
}
static void leave(int i) {
    for (int w = 0; w < WN; w++) if (W[w].on && (W[w].a == i || W[w].b == i)) cut(&W[w]);
    N[i].on = 0;
}
static void come_back(int i) {
    boot(i);
    N[i].x = frnd(); N[i].y = frnd();
    if (!strcmp(TOPO, "geo")) geo_links(i);
    int half = i >= COUNT / 2, base = !strcmp(TOPO, "crowds") && half ? COUNT / 2 : 0, size = !strcmp(TOPO, "crowds") ? COUNT / 2 : COUNT;
    for (int t = 0; t < 400 && degree(i) < (strcmp(TOPO, "geo") ? 3 : 1); t++) { int j = base + (int)(rnd() % (unsigned)size); if (j != i && N[j].on && degree(j) < 8) join(i, j); }
}
static int DIST[MAXN];
static void bfs(int from) {
    static int q[MAXN];
    for (int i = 0; i < COUNT; i++) DIST[i] = -1;
    int h = 0, t = 0;
    q[t++] = from; DIST[from] = 0;
    while (h < t) {
        int a = q[h++];
        for (int w = 0; w < WN; w++) if (W[w].on && (W[w].a == a || W[w].b == a)) {
            int b = W[w].a == a ? W[w].b : W[w].a;
            if (DIST[b] < 0) DIST[b] = DIST[a] + 1, q[t++] = b;
        }
    }
}
/* Share of all pairs of present nodes that know each other, in percent. */
static double known(void) {
    long have = 0, want = 0;
    for (int i = 0; i < COUNT; i++) if (N[i].on) {
        for (int p = 0; p < BTM_MAX_PEERS; p++) have += N[i].n->peers[p].used;
        want += COUNT - 1;
    }
    return 100.0 * (double)have / (double)want;
}
/* How many hops longer than necessary the known distances are, on average. */
static double detour(void) {
    double sum = 0; long c = 0;
    for (int i = 0; i < COUNT; i += 7) if (N[i].on) {
        bfs(i);
        for (int j = 0; j < COUNT; j++) if (N[j].on && DIST[j] > 0) {
            peer_t *p = peer_find(N[i].n, &N[j].id);
            if (p) sum += p->hops + 1 - DIST[j], c++;
        }
    }
    return c ? sum / (double)c : 0;
}
static int cmp(const void *a, const void *b) { uint32_t x = *(const uint32_t *)a, y = *(const uint32_t *)b; return (x > y) - (x < y); }
static void send_text(int from, int to) {
    static uint8_t body[20000][60];
    CHECK(MN < 20000);
    put32(body[MN], (uint32_t)MN);
    bfs(from);
    M[MN] = (msg){from, to, DIST[to], T, 0, 0, 0};
    uint32_t x = 0;
    if (btm_send(N[from].n, &N[to].id, BTM_TEXT, "text/plain", "", body[MN], 60, 30000, &x)) return;
    M[MN++].xfer = x;
    N[from].tick_at = T;
}
static void pick_pair(int *a, int *b) {
    do { *a = (int)(rnd() % (unsigned)COUNT); *b = (int)(rnd() % (unsigned)COUNT); } while (*a == *b || !N[*a].on || !N[*b].on);
}
typedef struct { double delivered, p50, p95; int maxdist; } texts;
static texts text_result(int from) {
    static uint32_t l[20000];
    int n = 0, total = 0, far = 0;
    for (int i = from; i < MN; i++) { total++; if (M[i].reach > far) far = M[i].reach; if (M[i].got) l[n++] = M[i].got - M[i].sent; }
    qsort(l, (size_t)n, sizeof *l, cmp);
    return (texts){total ? 100.0 * n / total : 0, n ? l[n / 2] : 0, n ? l[n * 95 / 100] : 0, far};
}

static double last_known, last_texts, last_announce;
static void measure(int argc, char **argv) {
    int n = atoi(argv[2]), secs = atoi(argv[3]), churn = 0, rate = 1;
    for (int i = 4; i < argc; i++) { sscanf(argv[i], "churn=%d", &churn); sscanf(argv[i], "texts=%d", &rate); }
    CHECK(n > 1 && n <= MAXN);
    build(argv[1], n);
    uint32_t t0 = T, t90 = 0, t99 = 0;
    double best = 0;
    for (int s = 0; s < 60; s++) {
        long a0[CLASSES]; memcpy(a0, AIR, sizeof a0);
        run(1000);
        double k = known();
        if (getenv("TIMELINE") && s % 2 == 0) { printf("  %2d s known %5.1f%%  KB/s:", s + 1, k); for (int c = 0; c < CLASSES; c++) printf(" %s %.0f", (const char *[]){"other", "announce", "publish", "handshake", "data", "bulk", "gossip"}[c], (double)(AIR[c] - a0[c]) / 1000); puts(""); }
        if (k > best) best = k; if (k >= 90 && !t90) t90 = T; if (k >= 99 && !t99) t99 = T; }
    long ups0 = 0, drops0 = 0, ann0 = AIR[C_ANN] + AIR[C_FRAME], air0[MAXN];
    for (int i = 0; i < n; i++) { ups0 += N[i].ups + N[i].downs; drops0 += N[i].n->stats.dropped_queue; air0[i] = N[i].air; }
    long cast0 = 0, dup0 = 0, fr0 = AIR[C_FRAME];
    for (int i = 0; i < n; i++) { cast0 += N[i].casts; dup0 += N[i].n->stats.duplicates; }
    int first = MN, gone = -1;
    for (int s = 0; s < secs; s++) {
        if (churn && s % churn == 0) {
            do gone = (int)(rnd() % (unsigned)n); while (!N[gone].on);
            leave(gone); N[gone].back_at = T + 20000;
        }
        for (int i = 0; i < n; i++) if (!N[i].on && N[i].back_at && due(T, N[i].back_at)) come_back(i);
        for (int k = 0; k < rate; k++) { int a, b; pick_pair(&a, &b); send_text(a, b); run(1000u / (unsigned)rate); }
    }
    double k_end = known();
    long ann = AIR[C_ANN] + AIR[C_FRAME] - ann0, ups = -ups0, drops = -drops0, busiest = 0, all = 0;
    for (int i = 0; i < n; i++) { ups += N[i].ups + N[i].downs; drops += N[i].n->stats.dropped_queue; long a = N[i].air - air0[i]; all += a; if (a > busiest) busiest = a; }
    int links = 0;
    for (int w = 0; w < WN; w++) links += W[w].on;
    long casts = -cast0, dups = -dup0;
    for (int i = 0; i < n; i++) { casts += N[i].casts; dups += N[i].n->stats.duplicates; }
    if (getenv("VERBOSE")) printf("   %.1f announcements/s (from %.0f s), %.2f copies per node, gossip %.0f%% of the announcement bytes, detour %.2f hops\n", (double)casts / secs, N[0].n->announce_ms / 1000.0,
        (double)(dups + casts * (n - 1)) / (double)casts / n, 100.0 * (double)(AIR[C_FRAME] - fr0) / (double)ann, detour());
    run(30000);
    texts r = text_result(first);
    last_known = k_end; last_texts = r.delivered; last_announce = (double)ann / secs / links;
    printf("%-7s %4d links %4d churn %2d | known 90%% %5.1f s, 99%% %5.1f s, end %5.1f%% | announce %5.0f B/s/link, radio avg %4.1f%% max %5.1f%% | texts %5.1f%% (longest %d hops) p50 %5.0f p95 %5.0f ms | up/down events %.1f /node/min, drops %ld\n",
           argv[1], n, links, churn, t90 ? (t90 - t0) / 1000.0 : -1, t99 ? (t99 - t0) / 1000.0 : -1, k_end, (double)ann / secs / links,
           100.0 * (double)all / n / secs / (RADIO * 1000), 100.0 * (double)busiest / secs / (RADIO * 1000), r.delivered, r.maxdist, r.p50, r.p95,
           (double)ups / n / (secs / 60.0), drops);
}

/* A line of relays: does the model behave like the real radios? */
static void calibrate(void) {
    for (int n = 2; n <= 4; n++) {
        build("line", n);
        run(5000);
        uint32_t t = T;
        btm_send(N[0].n, &N[n - 1].id, BTM_FILE, "", "", FILEDATA, 300000, 0, NULL);
        N[0].tick_at = T;
        while (N[n - 1].got < 300000) step();
        double kb = 300.0 / ((T - t) / 1000.0);
        MN = 0; send_text(0, n - 1); while (!M[0].got) step();
        MN = 0; send_text(0, n - 1); while (!M[0].acked) step();
        printf("%d relay(s): file %.1f KB/s, text confirmed in %u ms\n", n - 2, kb, M[0].acked - M[0].sent);
    }
}

int main(int argc, char **argv) {
    (void)lat_sum; (void)lat_n;
    if (argc == 1) { /* 150 people in two crowds that know each other through one link; 100 in a grid, where some come and go */
        measure(4, (char *[]){argv[0], "crowds", "150", "60"}); CHECK(last_known >= 99 && last_texts >= 99 && last_announce < 600);
        measure(5, (char *[]){argv[0], "grid", "100", "60", "churn=20"}); CHECK(last_known >= 95 && last_texts >= 95);
        puts("scale: all tests pass");
    } else if (argc == 2) calibrate();
    else if (argc >= 4) measure(argc, argv);
    return 0;
}
