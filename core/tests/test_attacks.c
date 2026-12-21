/* Attacks on what neighbours are trusted with: hops left, HAVE, clocks, tables, limits, and silence. Most were found
 * by somebody who tried to break core 0.2.0; each failed there (btm.c of 15 December 2026, 59c15a6b) and is
 * a test now. Uses the simulator and the helpers of test_safety.c. */
#define HELPERS_ONLY
#include "test_safety.c"
#include "monocypher/monocypher-ed25519.h"
#define SAY(...) do { printf("    "); printf(__VA_ARGS__); puts(""); fflush(stdout); } while (0)
static int wait_for(int *v, int want, uint32_t ms) { uint32_t s = T; while (*v < want && T - s < ms) step(); return *v >= want ? (int)(T - s) : -1; }
static int is_from(const uint8_t *d, int n) { return !memcmp(d + 7, N[n].id.b, 16); }
static int has(int n, int who, int *hops) { btm_peer p; int r = btm_peer_get(N[n].n, &N[who].id, &p) == 0; if (hops) *hops = r ? p.hops : -1; return r; }
static int attack;

/* An invented person, valid in every respect. */
typedef struct { uint8_t sk[64], ed[32], dh[32], id[16]; } person;
static person invent(void) {
    person x; uint8_t s[32]; h_rand(0, s, 32); crypto_ed25519_key_pair(x.sk, x.ed, s); h_rand(0, s, 32); crypto_x25519_public_key(x.dh, s);
    crypto_blake2b_ctx c; crypto_blake2b_init(&c, 16); crypto_blake2b_update(&c, (const uint8_t *)"btm-id-v1", 9); crypto_blake2b_update(&c, x.ed, 32); crypto_blake2b_update(&c, x.dh, 32); crypto_blake2b_final(&c, x.id);
    return x;
}
static size_t invented_pub(uint8_t *p, person *x, int flags, const char *topic, size_t data, uint32_t time) {
    size_t n = 22, t = strlen(topic); p[0] = 0x22; p[1] = 0; h_rand(0, p + 2, 4); memcpy(p + 6, x->id, 16); p[n++] = (uint8_t)flags;
    if (flags & 16) { memcpy(p + n, &time, 4); n += 4; }
    if (flags & 2) { memcpy(p + n, x->ed, 32); memcpy(p + n + 32, x->dh, 32); n += 64; }
    p[n++] = (uint8_t)t; memcpy(p + n, topic, t); n += t; h_rand(0, p + n, data); n += data;
    crypto_ed25519_sign(p + n, x->sk, p, n); p[1] = 30; return n + 64;
}
static size_t invented_ann(uint8_t *p, person *x, int hops, int interval) {
    size_t n = 89; memset(p, 0, 110); p[0] = 0x21; h_rand(0, p + 2, 4); memcpy(p + 6, x->id, 16); memcpy(p + 22, x->ed, 32); memcpy(p + 54, x->dh, 32); p[86] = 1; p[88] = 0;
    p[n++] = 0; p[n++] = 0; p[n++] = 30; p[n++] = (uint8_t)interval; h_rand(0, p + n, 4); n += 4;
    crypto_ed25519_sign(p + n, x->sk, p, n); p[1] = (uint8_t)(30 - hops); return n + 64;
}

/* 1: the first copy of an announcement decides. 1 passes it on with a false number of hops. 0-1-2-3 and 0-4-5-2 */
static int false_left;
static int tap_settled(int f, int t, uint8_t *d, int *l) { if (f == 1 && t == 2 && STARTS(d, l) && TYPE(d) == 1 && is_from(d, 0)) d[2] = (uint8_t)false_left; return 0; }
static void a_settled(int left) {
    reset(6); false_left = left; tap = left ? tap_settled : NULL;
    join(0, 1, 512, 512, 0); join(1, 2, 512, 512, 0); join(2, 3, 512, 512, 0); join(0, 4, 512, 512, 0); join(4, 5, 512, 512, 0); join(5, 2, 512, 512, 0);
    int b = 0, c = 0; for (int i = 0; i < 300; i++) { run(1000); if (i >= 60) { b += has(2, 0, 0); c += has(3, 0, 0); } }
    SAY("hops left of 0's announcement set to %d: in minutes 2 to 5 the neighbour 2 knew 0 for %d%% and 3 for %d%% of the time", left, b * 100 / 240, c * 100 / 240); CHECK(b >= 238 && c >= 238);
}

/* 2: 1 is on the fastest path and says HAVE, but never gives. 0-1-2 and 0-4-5-2 */
static int dropped;
static int tap_have(int f, int t, uint8_t *d, int *l) {
    if (f != 1 || t != 2 || !STARTS(d, l) || TYPE(d) != 2 || !is_from(d, 0)) return 0;
    dropped++; if (attack == 1) return 1;
    uint8_t h[12]; h[0] = 0x24; memcpy(h + 1, d + 7, 6); memcpy(h + 7, d + 3, 4); h[11] = 1; memcpy(d, h, 12); *l = 12; return 0;
}
static void a_have(int a) {
    reset(6); join(0, 1, 512, 512, 0); join(1, 2, 512, 512, 0); join(0, 4, 512, 512, 0); join(4, 5, 512, 512, 0); join(5, 2, 512, 512, 0); run(40000);
    btm_subscribe(N[2].n, "**"); for (int i = 0; i < 5; i++) { btm_publish(N[0].n, "t", (const uint8_t *)"x", 1, NULL); run(3000); } int before = N[2].pubs; attack = a; dropped = 0; tap = a ? tap_have : NULL;
    for (int i = 0; i < 20; i++) { btm_publish(N[0].n, "t", (const uint8_t *)"x", 1, NULL); run(3000); }
    SAY("%s: 2 got %d of 20 publications (%d dropped by 1)", a == 0 ? "honest" : a == 1 ? "1 drops them silently" : "1 drops them and says HAVE", N[2].pubs - before, dropped); CHECK(N[2].pubs - before == 20);
}

static int mute_2; static int tap_mute(int f, int t, uint8_t *d, int *l) { return mute_2 && f == 2 && t == 3 && STARTS(d, l) && TYPE(d) == 2; }
/* 3: a neighbour whose clock is ahead makes us forget the time. 0-2-1, attacker 3 at 0 and 1 */
static void a_clock(int a) {
    CLOCK = 1765000000; reset(4); join(0, 2, 512, 512, 0); join(2, 1, 512, 512, 0); btm_subscribe(N[1].n, "**"); hook = hook_key; run(5000); nrec = 0; tap = tap_from0;
    btm_publish(N[0].n, "gate/open", (const uint8_t *)"1", 1, NULL); run(40000); tap = NULL; int pubs = N[1].pubs; uint32_t t0 = pub_time;
    if (a) { CLOCK += 7200; boot(3); CLOCK -= 7200; join(3, 0, 512, 512, 0); } run(40000);
    btm_publish(N[0].n, "t", (const uint8_t *)"2", 1, NULL); run(2000); uint32_t t1 = pub_time; int before = N[1].pubs;
    CHECK(btm_link_up(N[1].n, LK, 0, 512) == 0); attacker_link(1); junk(1, LK); FARTHER = 1; playback(1, LK); FARTHER = 0; run(3000);
    SAY("attack=%d: time in publications of 0 before: %s, after: %s; old 'gate/open' delivered %d time(s)", a, t0 ? "yes" : "no", t1 ? "yes" : "no", pubs + N[1].pubs - before);
    CHECK(t0 && t1 && pubs + N[1].pubs - before == 1); CLOCK = 0;
}

/* 4: the proof of who is at the other end can be passed through. 0-1 are neighbours; 2 is a neighbour of both */
static uint8_t nonce1[8]; static int have1, passed;
static int tap_through(int f, int t, uint8_t *d, int *l) {
    if (f == 1 && t == 2 && d[0] == 0x23) { memcpy(nonce1, d + 1, 8); have1 = 1; }
    if (f == 2 && t == 0 && d[0] == 0x23 && have1) memcpy(d + 1, nonce1, 8);
    if (f == 0 && t == 2 && STARTS(d, l) && TYPE(d) == 1 && is_from(d, 0)) for (int i = 100; i + 8 < *l; i++) if (!memcmp(d + i, nonce1, 8)) {
        uint8_t c[BTM_FRAME_MAX]; memcpy(c, d, (size_t)*l); c[0] = 0xC0; c[2] = 30; btm_link_rx(N[1].n, 1, c, (size_t)*l); passed++; break; }
    if (f == 2 && t == 1 && STARTS(d, l) && TYPE(d) == 1 && is_from(d, 2)) return 1;
    if (f == 2 && t == 0 && STARTS(d, l) && TYPE(d) > 2 && is_from(d, 1)) return 1; /* and nothing from 1 reaches 0 */
    return 0;
}
static void a_through(int a) {
    reset(3); have1 = passed = 0; join(0, 1, 512, 512, 0); run(5000); tap = a ? tap_through : NULL; join(2, 1, 512, 512, 0); run(600); join(2, 0, 512, 512, 0); run(20000);
    btm_id p; int same = btm_link_peer(N[1].n, 1, &p) == 0 && !memcmp(&p, &N[0].id, 16); btm_link_info i0, i1; btm_link_get(N[1].n, 0, &i0); btm_link_get(N[1].n, 1, &i1);
    printf("    attack=%d: 1 believes that 0 is at the attacker's link: %s; the real link is %s; texts 1->0:", a, same ? "yes" : "no", i0.spare ? "spare" : "in use");
    for (int k = 0; k < 6; k++) { text(1, 0, "x"); int ms = wait_for(&N[1].delivered, k + 1, 60000); printf(" %d", ms); CHECK(ms >= 0 && ms < (k ? 200 : 6000)); run(5000); } puts(" ms");
}

/* 5: one speaker at a time, and nobody checks who. 0-1-2, attacker 3 at 1 */
static void a_live(int a) {
    reset(4); join(0, 1, 512, 512, 0); join(1, 2, 512, 512, 0); join(3, 1, 512, 512, 0); run(5000); btm_subscribe(N[2].n, "live/**"); btm_subscribe(N[1].n, "live/**"); btm_id r; h_rand(0, r.b, 16);
    uint8_t d[200] = {0}; int said = 0, junked = 0;
    for (uint32_t i = 0; i < 20000; i++) {
        if (a && i % 500 == 0) { uint8_t p[100]; hdr(p, 2, 30, &r, NULL); p[22] = 8; h_rand(0, p + 23, 70); inject(1, 1 + 1, p, 93); junked += 93; }
        if (i > 1000 && i % 60 == 0) said += btm_publish(N[0].n, "live/hall", d, 120, NULL) == 0; step();
    }
    SAY("attack=%d: 0 spoke %d packets, 1 heard %d, 2 (behind 1) heard %d; attacker sent %d bytes in 20 s, unsigned", a, said, N[1].pubs, N[2].pubs, junked); CHECK(N[2].pubs >= said - 5);
}

/* 6: invented people use up the allowance between honest relays. 0-1-2-3, attackers at 1 */
static int sos[4];
static int hook_sos(sim *s, const btm_event *e) { if (e->type == BTM_EV_PUBLISH && !memcmp(&e->peer, &N[0].id, 16)) sos[s->idx]++; return 0; }
static int every = 60, fill = 200;
static void a_crowd(int attackers, int urgent) {
    reset(6); join(0, 1, 512, 512, 0); join(1, 2, 512, 512, 0); join(2, 3, 512, 512, 0); if (attackers > 0) join(4, 1, 512, 512, 0); if (attackers > 1) join(5, 1, 512, 512, 0); run(5000);
    for (int i = 1; i < 4; i++) btm_subscribe(N[i].n, "help"); hook = hook_sos; memset(sos, 0, sizeof sos); int sent = 0; uint32_t bytes = 0;
    for (uint32_t i = 0; i < 110000; i++) {
        for (int k = 0; k < attackers; k++) if (i % (uint32_t)every == (uint32_t)(k * every / 2)) { uint8_t p[512]; person x = invent(); size_t n = invented_pub(p, &x, urgent ? 6 : 2, "x", (size_t)fill, 0); inject(1, 2 + k, p, n); bytes += (uint32_t)n; }
        if (i > 20000 && i % 30000 == 0) { btm_publish_flags(N[0].n, "help", (const uint8_t *)"x", 1, NULL, BTM_URGENT); sent++; } step();
    }
    run(3000); SAY("%d attackers sending %s at %.1f KB/s each: of %d calls for help 1, 2 and 3 connections away got %d, %d, %d", attackers, urgent ? "invented calls for help" : "ordinary publications", attackers ? bytes / 110e3 / attackers : 0, sent, sos[1], sos[2], sos[3]); CHECK(sos[1] == sent && sos[2] == sent && sos[3] == sent);
}

/* 7: invented people fill the table. 0-2-1, attacker 3 at 1 */
static void a_table(int a) {
    reset(4); join(2, 1, 512, 512, 0); join(3, 1, 512, 512, 0); run(5000); uint32_t bytes = 0;
    if (a) for (int i = 0; i < BTM_MAX_PEERS + 20; i++) { uint8_t p[512]; person x = invent(); size_t n = invented_ann(p, &x, 1, 255); inject(1, 1, p, n); bytes += (uint32_t)n; run(20); }
    int w = join(0, 2, 512, 512, 0); (void)w; int seen = 0; for (int i = 0; i < 300; i++) { run(1000); seen += has(1, 0, 0); }
    btm_peer *all = malloc(sizeof *all * BTM_MAX_PEERS); int n = btm_peers(N[1].n, all, BTM_MAX_PEERS); free(all);
    SAY("attack=%d (%u bytes): 1 listed %d people after 5 min; it knew the newcomer 0 (one device in between) for %d%% of that time", a, bytes, n, seen / 3);
    CHECK(seen >= 295); text(1, 0, "x"); int ms = wait_for(&N[1].delivered, 1, 120000); SAY("a text to 0: %d ms", ms); CHECK(ms >= 0 && ms < 5000);
}

/* 8: not an attack: a clock that was ahead and is right after a restart. 0-2-1 */
static void a_back(int ahead) {
    CLOCK = 1765000000; reset(3); CLOCK += (uint32_t)ahead; boot(0); CLOCK -= (uint32_t)ahead; int w = join(0, 2, 512, 512, 0); join(2, 1, 512, 512, 0); run(60000); int before = has(1, 0, 0); btm_subscribe(N[1].n, "**"); btm_publish(N[0].n, "t", (const uint8_t *)"1", 1, NULL); run(500); int p0 = N[1].pubs;
    cut(w); boot(0); join(0, 2, 512, 512, 0); btm_set_name(N[0].n, "again"); uint32_t t = T; int ok = -1, pok = -1;
    for (int i = 0; i < 7200 && (ok < 0 || pok < 0); i++) { run(1000); btm_peer p; if (ok < 0 && btm_peer_get(N[1].n, &N[0].id, &p) == 0 && !strcmp(p.name, "again")) ok = (int)((T - t) / 1000); if (i % 10 == 0) btm_publish(N[0].n, "t", (const uint8_t *)"2", 1, NULL); if (pok < 0 && N[1].pubs > p0) pok = (int)((T - t) / 1000); }
    SAY("clock was %d min ahead, then restarted with the right one: known before %d; new announcement accepted two connections away after %d s, publication after %d s (-1: not within 2 h)", ahead / 60, before, ok, pok); CHECK(ok >= 0 && ok <= 35 && pok >= 0 && pok <= 20); CLOCK = 0;
}

/* 9: flush the memory of departed authors, then play a publication back within four days */
static void a_flush(int a) {
    CLOCK = 1765000000; reset(2); nrec = 0; tap = tap_from0; int w = join(0, 1, 512, 512, 0); btm_subscribe(N[1].n, "gate/**"); run(2000); btm_publish(N[0].n, "gate/open", (const uint8_t *)"1", 1, NULL); run(4000); tap = NULL; cut(w); free(N[0].n); N[0].n = NULL; run(7200000);
    CHECK(btm_link_up(N[1].n, LK, 0, 512) == 0); attacker_link(1); uint32_t bytes = 0; int before = N[1].pubs;
    if (a) for (int i = 0; i < BTM_PAST + 5; i++) { uint8_t p[512]; person x = invent(); size_t n = invented_pub(p, &x, 2 | 16, "x", 1, CLOCK + T / 1000); inject(1, LK, p, n); bytes += (uint32_t)n; }
    junk(1, LK); playback(1, LK); run(1000); SAY("attack=%d (%u bytes first): two hours later 'gate/open' is delivered %d more time(s)", a, bytes, N[1].pubs - before); CHECK(N[1].pubs == before); CLOCK = 0;
}

/* 10: a device without a clock has restarted twice; recordings of the first run lock out the third. 0-2-1 */
static void a_runs(int a) {
    reset(3); int w = join(0, 2, 512, 512, 0); join(2, 1, 512, 512, 0); nrec = 0; tap = tap_from0; run(3000); for (int i = 0; i < 4; i++) { btm_set_name(N[0].n, "first"); run(31000); } tap = NULL;
    for (int r = 0; r < 2; r++) { cut(w); run(500); boot(0); btm_set_name(N[0].n, r ? "third" : "second"); w = join(0, 2, 512, 512, 0); run(20000); }
    CHECK(btm_link_up(N[1].n, LK, 0, 512) == 0); int right = 0, total = 0, next = 0;
    for (int i = 0; i < 600; i++) { if (a && i % 25 == 0 && nrec) { attacker_link(1); junk(1, LK); int one = next++ % nrec; uint8_t f[BTM_FRAME_MAX]; memcpy(f, rec[one].d, (size_t)rec[one].len); if (f[0] & 0x80 && rec[one].len > 40 && f[2] > 1) f[2]--; btm_link_rx(N[1].n, LK, f, (size_t)rec[one].len); }
        run(1000); btm_peer p; total++; right += btm_peer_get(N[1].n, &N[0].id, &p) == 0 && !strcmp(p.name, "third"); }
    SAY("attack=%d: 1 had the right entry for 0 during %d%% of ten minutes (%d recordings)", a, right * 100 / total, nrec); CHECK(right * 100 / total >= (a ? 75 : 100));
}

static int tap_hole(int f, int t, uint8_t *d, int *l) { (void)t; return f == 2 && *l > 22 && (d[0] & 0x80) && !is_from(d, 2) && TYPE(d) != 1; }
/* 11: a relay that promises the shortest way and passes on only announcements. 0-4-5-1, 0-2-1 with 2 hostile */
static int tap_sink(int f, int t, uint8_t *d, int *l) { (void)t; if (f != 2 || !STARTS(d, l) || is_from(d, 2)) return 0; if (TYPE(d) == 1) { if (d[2] < 29) d[2] = 29; return 0; } return TYPE(d) != 1; }
static int wide_on;
static void a_sink(int a, int lie, int warm) {
    static int (*how)(int, int, uint8_t *, int *); how = !a ? NULL : lie ? tap_sink : tap_hole; reset(6); for (int i = 0; i < 6; i++) btm_set_wide(N[i].n, wide_on); if (!warm) tap = how;
    join(0, 4, 512, 512, 0); join(4, 5, 512, 512, 0); join(5, 1, 512, 512, 0); join(0, 2, 512, 512, 0); join(2, 1, 512, 512, 0); run(40000);
    if (warm) { text(1, 0, "x"); text(0, 1, "x"); run(3000); tap = how; N[0].msgs = N[1].delivered = N[1].failed = 0; } else N[1].delivered = 0;
    int ms[6]; for (int k = 0; k < 6; k++) { text(1, 0, "x"); ms[k] = wait_for(&N[1].delivered, k + 1, 60000); run(k == 4 ? 300000 : 10000); }
    SAY("%s, %s: of 6 texts 1->0 %d arrived, %d were confirmed, %d failed", !a ? "honest" : lie ? "2 drops and lies about distance" : "2 only drops", warm ? "session existed before" : "no session yet", N[0].msgs, N[1].delivered, N[1].failed);
    SAY("  confirmed after %d %d %d %d %d ms, and five minutes later %d ms", ms[0], ms[1], ms[2], ms[3], ms[4], ms[5]);
    CHECK(N[0].msgs == 6 && N[1].delivered == 6 && !N[1].failed); for (int k = 0; k < 6; k++) CHECK(ms[k] < (k ? 3000 : 8000));
}
/* 12: questions about nobody keep out real ones. 0-1-2, 3 at 1 */
static int seeks; static int tap_seek(int f, int t, uint8_t *d, int *l) { if (f == 1 && t == 2 && *l == 39 && TYPE(d) == 7 && is_from(d, 0)) seeks++; return 0; }
static void a_seek(int a) {
    reset(4); join(0, 1, 512, 512, 0); join(1, 2, 512, 512, 0); join(3, 1, 512, 512, 0); run(5000); seeks = 0; tap = tap_seek; text(0, 2, "x"); run(1000); int asked = 0;
    for (int i = 0; i < 120000; i++) { if (a && i % 20 == 0) { uint8_t p[38]; btm_id r, q; h_rand(0, r.b, 16); h_rand(0, q.b, 16); hdr(p, 7, 30, &r, &q); inject(1, 2, p, 38); }
        if (i % 6000 == 0) { uint8_t p[38]; btm_id q; h_rand(0, q.b, 16); hdr(p, 7, 30, &N[0].id, &q); inject(1, 0, p, 38); asked++; } step(); }
    SAY("attack=%d: %d of %d questions by 0 were passed on", a, seeks, asked); CHECK(seeks >= asked - 1);
}
/* 14: no attack: HAVE does not say whom we need. 0-2-1; 1 and 2 know BTM_MAX_PEERS others who are as near as 0 */
static void a_full(int people) {
    reset(3); join(2, 1, 512, 512, 0); btm_link_up(N[2].n, LK, 0, 512); run(5000);
    for (int i = 0; i < people; i++) { uint8_t p[512]; person x = invent(); size_t n = invented_ann(p, &x, 0, 255); p[1] = 29; inject(2, LK, p, n); run(120); attacker_link(2); }
    btm_peer *all = malloc(sizeof *all * BTM_MAX_PEERS); int n = btm_peers(N[1].n, all, BTM_MAX_PEERS); free(all);
    join(0, 2, 512, 512, 0); text(1, 0, "x"); int ms = wait_for(&N[1].delivered, 1, 110000); SAY("1 knows %d people; text to one more, whose ID it has, two connections away: %d ms", n, ms); CHECK(ms >= 0 && ms < 5000);
}
/* 15: 2 is a small board (BTM_TREES 0): it ignores HAVE and never sends WANT or PRUNE. Author 0 joins when 1 already knows `people` others. 0-1-2 */
static int tap_small(int f, int t, uint8_t *d, int *l) { (void)l; return (t == 2 && d[0] == 0x24) || (f == 2 && (d[0] == 0x25 || d[0] == 0x26)); }
static void a_small(int people, int small) {
    reset(3); tap = small ? tap_small : NULL; join(1, 2, 512, 512, 0); btm_link_up(N[1].n, LK, 0, 512); run(3000);
    for (int i = 0; i < people; i++) { uint8_t p[512]; person x = invent(); size_t n = invented_ann(p, &x, 1, 255); inject(1, LK, p, n); run(120); attacker_link(1); }
    join(0, 1, 512, 512, 0); btm_subscribe(N[2].n, "**"); run(5000); int known = 0; for (int i = 0; i < 20; i++) { btm_publish(N[0].n, "t", (const uint8_t *)"x", 1, NULL); run(15000); known += has(2, 0, 0); }
    int d = N[2].delivered; text(2, 0, "x"); int ms = wait_for(&N[2].delivered, d + 1, 110000);
    SAY("%d others, %s: 2 got %d of 20 publications of 0 in 5 min, knew 0 in %d of 20 checks, text 2->0 after %d ms", people, small ? "2 without HAVE" : "2 with HAVE", N[2].pubs, known, ms); CHECK(N[2].pubs == 20 && known == 20 && ms >= 0 && ms < 5000);
}

/* HAVE for packets that do not exist, as many as fit in the memory. What others have must still be asked for. */
static void t_invented_have(void) {
    reset(5); join(0, 1, 512, 512, 0); join(1, 2, 512, 512, 0); join(0, 4, 512, 512, 0); join(4, 2, 512, 512, 0); run(40000); btm_subscribe(N[2].n, "**"); attack = 2; tap = tap_have; CHECK(!btm_link_up(N[2].n, LK, 0, 512));
    for (int i = 0; i < 20; i++) { for (int k = 0; k < 30; k++) { uint8_t h[1 + 40 * 11]; h_rand(0, h, sizeof h); h[0] = 0x24; for (int j = 0; j < 40; j++) h[11 + 11 * j] = 1; btm_link_rx(N[2].n, LK, h, sizeof h); } btm_publish(N[0].n, "t", (const uint8_t *)"x", 1, NULL); run(3000); }
    SAY("1200 invented HAVE before each publication: 2 got %d of 20", N[2].pubs); CHECK(N[2].pubs >= 19);
}
/* Frames of 20 bytes have room for one entry. A publication that is only offered must be offered there too. */
static void t_narrow_have(void) {
    reset(4); join(0, 1, 512, 512, 0); join(1, 3, 20, 20, 0); join(0, 2, 512, 512, 0); int w = join(2, 3, 512, 512, 0); run(60000); btm_subscribe(N[3].n, "**");
    for (int i = 0; i < 5; i++) { btm_publish(N[0].n, "t", (const uint8_t *)"x", 1, NULL); run(3000); } CHECK(N[3].pubs == 5);
    attack = 1; mute_2 = 1; tap = tap_mute; (void)w; for (int i = 0; i < 10; i++) { btm_publish(N[0].n, "t", (const uint8_t *)"x", 1, NULL); run(5000); }
    SAY("the fast neighbour is silent: 3 got %d of 10 over the narrow link", N[3].pubs - 5); CHECK(N[3].pubs == 15);
}
/* Who counts as reached by a publication? */
static int passed_to, passes; static uint32_t passed_id;
static int hook_passed(sim *s, const btm_event *e) { if (e->type == BTM_EV_PASSED && s->idx == 0) { passes++; passed_to = (int)e->offset; passed_id = e->xfer; } return 0; }
static int help(int n) { return btm_publish_flags(N[n].n, "help", (const uint8_t *)"x", 1, NULL, BTM_URGENT); }
static int tap_no_answer(int f, int t, uint8_t *d, int *l) { (void)d; (void)l; return mute_2 && f == 1 && t == 0; }
static void t_publish_counts_readers(void) {
    reset(4); hook = hook_passed; passes = 0; mute_2 = 0; CHECK(help(0) == 0);
    CHECK(!btm_link_up(N[0].n, LK, 0, 512)); CHECK(help(0) == 0); CHECK(btm_publish(N[0].n, "t", (const uint8_t *)"x", 1, NULL) == BTM_OK); /* nobody has answered there */
    uint8_t old[120]; h_rand(0, old, sizeof old); memset(old + 2, 0, 3); old[0] = 0xC0; old[1] = 0x11; btm_link_rx(N[0].n, LK, old, 119); old[0] = 0; /* an announcement of 0.1 */
    uint8_t a[260]; h_rand(0, a, sizeof a); a[0] = 0xC0; a[1] = 0x11; btm_link_rx(N[0].n, LK, a, 200); btm_link_info i; CHECK(!btm_link_get(N[0].n, LK, &i) && !i.known);
    CHECK(help(0) == 0); run(90000); CHECK(!passes);
    btm_subscribe(N[1].n, "**"); btm_subscribe(N[2].n, "**"); join(0, 1, 512, 512, 0); CHECK(help(0) == 0); uint32_t id = btm_publication(N[0].n); CHECK(!passes); run(2000);
    CHECK(passes == 1 && passed_to == 1 && passed_id == id && N[1].pubs == 1); /* as soon as it has shown itself, and once */
    CHECK(btm_publish_flags(N[0].n, "t", (const uint8_t *)"x", 1, NULL, 0) == 1); run(1000); CHECK(N[1].pubs == 2);
    join(0, 2, 512, 512, 0); run(3000); CHECK(help(0) == 2); run(60000); CHECK(passes == 1);
    tap = tap_no_answer; mute_2 = 1; run(120000); btm_link_info d; int dead = 0; for (int l = 0; l < BTM_MAX_LINKS; l++) if (!btm_link_get(N[0].n, l, &d) && d.doubt >= 10) dead++;
    SAY("1 has been silent for two minutes: %d dead link, %d of 2 counted", dead, help(0)); CHECK(help(0) == 1); int before = N[1].pubs; mute_2 = 0; run(30000); CHECK(passed_to == 2 && N[1].pubs > before);
}
/* The first introduction of 1 gets lost: what 0 publishes reaches 1 at once, is not counted, and is not shown twice later */
static int tap_shy(int f, int t, uint8_t *d, int *l) { (void)t; return f == 1 && T < 5000 && ((STARTS(d, l) && TYPE(d) == 1) || !(d[0] & 0xC0)); }
static void t_publication_does_not_wait_for_introductions(void) {
    reset(2); hook = hook_passed; passes = 0; btm_subscribe(N[1].n, "**"); tap = tap_shy; join(0, 1, 512, 512, 0);
    CHECK(btm_publish_flags(N[0].n, "t", (const uint8_t *)"x", 1, NULL, 0) == 0); run(500); CHECK(N[1].pubs == 1 && !passes); run(20000); CHECK(passes == 1 && passed_to == 1 && N[1].pubs == 1);
}
static void t_waiting_text_after_reconnect(void) { /* it had waited long, so its next try was far away */
    for (int far_ = 0; far_ < 2; far_++) { reset(4); int w = join(0, 1, 512, 512, 0); if (far_) join(1, 2, 512, 512, 0); int to = far_ ? 2 : 1; run(5000); text(0, to, "x"); run(2000); CHECK(N[0].delivered == 1);
        cut(w); text(0, to, "y"); run(5000); CHECK(N[0].delivered == 1 && !N[0].failed); join(0, 1, 512, 512, 0); int ms = wait_for(&N[0].delivered, 2, 60000); SAY("%s: confirmed %d ms after the link was there again", far_ ? "behind the neighbour" : "to the neighbour", ms); CHECK(ms >= 0 && ms < 2500); }
}
/* Whom does 0 show that it writes to somebody? 0 has the neighbours 1 to 4; 5 is behind 1, 2 and 3 and does not answer. */
static int saw[6], mute;
static int tap_saw(int f, int t, uint8_t *d, int *l) {
    if (!STARTS(d, l) || (TYPE(d) != 3 && TYPE(d) != 4 && TYPE(d) != 5)) return 0;
    if (f == 0) saw[t]++;
    return t == mute;
}
static int seen_by(void) { int k = 0; for (int i = 1; i < 6; i++) k += saw[i] > 0; return k; }
static void t_who_sees_the_addressee(int wide) {
    int first, second, later; reset(6); for (int i = 1; i < 5; i++) { join(0, i, 512, 512, 0); if (i < 4) join(i, 5, 512, 512, 0); } run(40000); btm_set_wide(N[0].n, wide);
    text(0, 5, "x"); CHECK(wait_for(&N[0].delivered, 1, 5000) >= 0); run(20000); tap = tap_saw; mute = 5; memset(saw, 0, sizeof saw);
    text(0, 5, "y"); run(1400); first = seen_by(); run(1400); second = seen_by(); run(60000); later = seen_by(); mute = -1; int ms = wait_for(&N[0].delivered, 2, 60000);
    SAY("behind others, wide=%d: the ID of 5 was shown to %d neighbour(s) at first, %d after one repetition, %d after a minute without an answer", wide, first, second, later);
    CHECK(first == 1 && second == (wide ? 4 : 2) && later == 4 && ms >= 0);
    reset(4); join(0, 1, 512, 512, 0); join(0, 2, 512, 512, 0); join(0, 3, 512, 512, 0); join(2, 1, 512, 512, 0); run(40000); btm_set_wide(N[0].n, wide);
    tap = tap_saw; mute = 1; memset(saw, 0, sizeof saw); text(0, 1, "x"); run(10000); SAY("a neighbour, wide=%d: shown to %d other(s) in ten seconds without an answer", wide, saw[2] + saw[3] ? (saw[2] > 0) + (saw[3] > 0) : 0);
    CHECK(saw[1] && (wide ? saw[2] && saw[3] : !saw[2] && !saw[3])); mute = -1; CHECK(wait_for(&N[0].delivered, 1, 60000) >= 0);
}
/* 0-1-5, and 2 to 4 lead nowhere: losses on the only way must not send 0 into the dead ends for good */
static int losing; static int tap_lose(int f, int t, uint8_t *d, int *l) { return f == 0 && t == 1 && STARTS(d, l) && (TYPE(d) == 4 || TYPE(d) == 5) && losing && losing--; }
static void t_losses_with_dead_ends(int wide) {
    reset(6); for (int i = 1; i < 5; i++) join(0, i, 512, 512, 0); join(1, 5, 512, 512, 0); run(40000); btm_set_wide(N[0].n, wide); text(0, 5, "x"); CHECK(wait_for(&N[0].delivered, 1, 5000) >= 0);
    tap = tap_lose; int worst = 0; for (int k = 0; k < 20; k++) { losing = 1; text(0, 5, "y"); int ms = wait_for(&N[0].delivered, k + 2, 60000); CHECK(ms >= 0); if (ms > worst) worst = ms; run(3000); }
    SAY("wide=%d: 20 texts whose first copy is lost, two connections away: the slowest took %d ms", wide, worst); CHECK(worst < 2500);
}
int main(int argc, char **argv) {
#define R(x) do { if (argc < 2 || strstr(#x, argv[1])) { T = T0 = 1000; printf("  %s\n", #x); fflush(stdout); attack = 0; x; } } while (0)
    R(t_publish_counts_readers()); R(t_waiting_text_after_reconnect()); R(t_publication_does_not_wait_for_introductions()); R(t_who_sees_the_addressee(0)); R(t_who_sees_the_addressee(1)); R(t_losses_with_dead_ends(0)); R(t_losses_with_dead_ends(1));
    R(a_settled(0)); R(a_settled(30)); R(a_settled(255)); R(a_settled(1)); R(a_clock(0)); R(a_clock(1)); R(a_live(0)); R(a_live(1)); R(a_back(0)); R(a_back(900)); R(a_back(3000)); R(a_back(86400)); R(a_seek(0)); R(a_seek(1));
#if BTM_TREES
    R(a_flush(0)); R(a_flush(1)); R(t_narrow_have()); R(t_invented_have()); R(a_have(0)); R(a_have(1)); R(a_have(2)); R(a_through(0)); R(a_through(1)); R(a_table(0)); R(a_table(1)); R(a_runs(0)); R(a_runs(1));
    R(a_sink(0, 0, 0)); R(a_sink(1, 0, 0)); R(a_sink(1, 1, 0)); R(a_sink(1, 0, 1)); R(a_sink(1, 1, 1)); wide_on = 1; R(a_sink(1, 0, 0)); R(a_sink(1, 1, 1)); wide_on = 0; R(a_full(100)); R(a_full(BTM_MAX_PEERS + 40)); R(a_small(5, 1)); R(a_small(30, 0)); R(a_small(30, 1));
    every = 10; fill = 0; R(a_crowd(1, 1)); R(a_crowd(2, 1)); R(a_crowd(2, 0));
#endif
    reset(0); puts("attacks: all tests pass"); return 0;
}
