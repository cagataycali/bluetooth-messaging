/* A real board build (BTM_SMALL) next to real phone builds, as two libraries in one process.
 * mixed BIG.so SMALL.so PEOPLE
 * board 0 - phone 1 - phones 2, 3 ... in a chain. The last phone, "new", joins when phone 1 knows PEOPLE others. */
#include "btm.h"
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef struct {
    size_t (*size)(void); int (*init)(btm_node *, const btm_config *); void (*self)(const btm_node *, btm_peer *);
    int (*up)(btm_node *, int, int, int); void (*rx)(btm_node *, int, const uint8_t *, size_t); size_t (*next)(btm_node *, int, uint8_t *);
    uint32_t (*tick)(btm_node *); int (*publish)(btm_node *, const char *, const uint8_t *, size_t, const uint8_t *); int (*subscribe)(btm_node *, const char *);
    int (*get)(const btm_node *, const btm_id *, btm_peer *); int (*peers)(const btm_node *, btm_peer *, int);
    int (*send)(btm_node *, const btm_id *, btm_kind, const char *, const char *, const uint8_t *, uint64_t, uint32_t, uint32_t *);
} lib;
static lib load(const char *f) {
    void *h = dlopen(f, RTLD_NOW | RTLD_LOCAL); if (!h) { puts(dlerror()); exit(1); } lib l;
#define S(a, b) if (!(*(void **)&l.a = dlsym(h, "btm_" b))) { puts("no " b); exit(1); }
    S(size, "node_size") S(init, "init") S(self, "self") S(up, "link_up") S(rx, "link_rx") S(next, "link_next") S(tick, "tick") S(publish, "publish") S(subscribe, "subscribe") S(get, "peer_get") S(peers, "peers") S(send, "send")
    return l;
}
#define MAX 64
static uint32_t T = 1000; static uint64_t seed = 7;
static struct { lib *l; btm_node *n; btm_id id; int pubs, texts; struct { int to, link; } w[12]; } N[MAX];
static uint32_t now(void *u) { (void)u; return T; }
static void rnd(void *u, uint8_t *b, size_t len) { (void)u; while (len--) { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; *b++ = (uint8_t)(seed >> 24); } }
static void ev(void *u, const btm_event *e) { int i = (int)(size_t)u; if (e->type == BTM_EV_PUBLISH) N[i].pubs++; if (e->type == BTM_EV_MESSAGE) N[i].texts++; }
static void make(int i, lib *l) {
    char name[8]; snprintf(name, 8, "n%d", i); btm_config c; memset(&c, 0, sizeof c); c.host.user = (void *)(size_t)i; c.host.now = now; c.host.random = rnd; c.host.on_event = ev; c.name = name; c.caps = BTM_CAP_RELAY; c.unix_time = 1765000000u + T / 1000; rnd(0, c.seed, 32);
    N[i].l = l; N[i].n = calloc(1, l->size()); if (l->init(N[i].n, &c)) exit(2); btm_peer p; l->self(N[i].n, &p); N[i].id = p.id; for (int k = 0; k < 12; k++) N[i].w[k].to = -1;
}
static void join(int a, int b) { int x = 0, y = 0; while (N[a].w[x].to >= 0) x++; while (N[b].w[y].to >= 0) y++; N[a].w[x].to = b; N[a].w[x].link = y; N[b].w[y].to = a; N[b].w[y].link = x; N[a].l->up(N[a].n, x, 1, 512); N[b].l->up(N[b].n, y, 0, 512); }
static int used; static void run(uint32_t ms) { for (uint32_t e = T + ms; T < e; T += 10) for (int i = 0; i < used; i++) { N[i].l->tick(N[i].n); for (int k = 0; k < 12; k++) if (N[i].w[k].to >= 0) { uint8_t f[BTM_FRAME_MAX]; size_t n = N[i].l->next(N[i].n, k, f); if (n) { int j = N[i].w[k].to; N[j].l->rx(N[j].n, N[i].w[k].link, f, n); } } } }
int main(int c, char **v) {
    lib big = load(v[1]), small = load(v[2]); int people = c > 3 ? atoi(v[3]) : 30; btm_peer p;
    make(0, &small); for (int i = 1; i <= people; i++) make(i, &big); used = people + 1; join(0, 1); for (int i = 2; i <= people; i++) join(i, i <= 9 ? 1 : i - 8);
    N[0].l->subscribe(N[0].n, "**"); run(90000); int nw = used; make(nw, &big); used++; join(nw, 1); run(5000); int known = 0;
    for (int i = 0; i < 20; i++) { big.publish(N[nw].n, "t", (const uint8_t *)"x", 1, NULL); run(15000); known += small.get(N[0].n, &N[nw].id, &p) == 0; }
    int r = small.send(N[0].n, &N[nw].id, BTM_TEXT, "text/plain", "", (const uint8_t *)"x", 1, 0, NULL); run(120000);
    printf("%d phones, then a new one: the board got %d of 20 publications of the new phone, knew it in %d of 20 checks, text board -> new phone (%d): %s\n", people, N[0].pubs, known, r, N[nw].texts ? "arrived" : "did not arrive"); return N[0].pubs != 20 || !N[nw].texts; /* it has room for 8 people only, so it need not know them all */
}
