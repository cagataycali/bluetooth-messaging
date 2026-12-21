/* Hostile neighbours, recordings, lost confirmations, dead links and full queues. Each test here was
 * first seen to fail. Uses the simulator of test_mesh.c and only the public interface. */
#define main mesh_main
#include "test_mesh.c"
#undef main
#include "btm_noise.h"
#include "monocypher/monocypher.h"

#define TYPE(d) ((d)[1] & 15)   /* of a frame that starts a packet */
#define STARTS(d, l) (*(l) > 40 && ((d)[0] & 0x80))
static void inject(int node, int link, const uint8_t *pkt, size_t len) { /* one packet in one frame */
    uint8_t *f = malloc(len + 1); f[0] = 0xC0; memcpy(f + 1, pkt, len); btm_link_rx(N[node].n, link, f, len + 1); free(f);
}
static uint32_t pid = 77;
static size_t hdr(uint8_t *p, int type, int left, const btm_id *src, const btm_id *dst) {
    p[0] = (uint8_t)(0x20 | type); p[1] = (uint8_t)left; memcpy(p + 2, &pid, 4); pid++;
    memcpy(p + 6, src->b, 16); if (dst) memcpy(p + 22, dst->b, 16);
    return dst ? 38 : 22;
}
static void junk(int node, int link) { /* empty the memory of seen packets */
    for (int k = 0; k < BTM_SEEN + 8; k++) { uint8_t j[60]; h_rand(0, j, 60); j[0] = 0xC0; j[1] = 0x24; btm_link_rx(N[node].n, link, j, 60); }
}

/* ---- Who is at the other end? ---- */
static int tap_pose(int f, int t, uint8_t *d, int *l) { /* 2 hides itself from 1 and says it is 0 */
    if (f != 2 || t != 1 || !STARTS(d, l)) return 0;
    if (TYPE(d) == 1 && !memcmp(d + 7, N[2].id.b, 16)) return 1;
    if (TYPE(d) == 1 && !memcmp(d + 7, N[0].id.b, 16)) d[2] = 30; /* as if it had not travelled at all */
    return 0;
}
static int tap_pose2(int f, int t, uint8_t *d, int *l) { /* and drops what it should pass on to 0 */
    if (f == 2 && t == 0 && STARTS(d, l) && TYPE(d) != 1 && !memcmp(d + 7, N[1].id.b, 16)) return 1;
    return tap_pose(f, t, d, l);
}
static void t_pose_as_neighbour(void) {
    reset(3); tap = tap_pose2;
    join(2, 1, 512, 512, 0); run(50); join(0, 1, 512, 512, 0); run(50); join(0, 2, 512, 512, 0); run(3000);
    btm_id p; CHECK(btm_link_peer(N[1].n, 0, &p) == BTM_ERR_NOT_FOUND || memcmp(&p, &N[0].id, 16));
    CHECK(btm_link_peer(N[1].n, 1, &p) == 0 && !memcmp(&p, &N[0].id, 16));
    text(1, 0, "x"); UNTIL(N[1].delivered == 1, 3000);
}
static int bad_hops;
static int hook_hops(sim *s, const btm_event *e) {
    if ((e->type == BTM_EV_PEER_UP || e->type == BTM_EV_PEER_UPDATE) && T - T0 > 2000 && e->hops) { bad_hops++; printf("    %d: hops %d\n", s->idx, e->hops); }
    return 0;
}
static void t_direct_means_zero_hops(void) { /* everybody connected to everybody: never anything but 0 */
    reset(3); join(0, 1, 512, 512, 0); int w = join(1, 2, 512, 512, 0); join(2, 0, 512, 512, 0); run(2000); bad_hops = 0; hook = hook_hops;
    for (int k = 0; k < 40; k++) {
        btm_set_name(N[k % 3].n, k % 2 ? "a" : "b"); run(3100);
        for (int a = 0; a < 3; a++) for (int b = 0; b < 3; b++) if (a != b) { btm_peer p; CHECK(btm_peer_get(N[a].n, &N[b].id, &p) == 0 && p.hops == 0); }
    }
    CHECK(!bad_hops); hook = NULL; cut(w); btm_peer p; CHECK(btm_peer_get(N[1].n, &N[2].id, &p) == 0 && p.hops == 1);
}

/* ---- Recordings ---- */
static int nrec; static struct { int len; uint8_t d[BTM_FRAME_MAX]; } rec[400];
static int tap_from0(int f, int t, uint8_t *d, int *l) { (void)t; if (f == 0 && nrec < 400) { rec[nrec].len = *l; memcpy(rec[nrec++].d, d, (size_t)*l); } return 0; }
static int FARTHER; /* pretend that recordings have travelled one hop: that field is not signed */
static void playback(int node, int link) {
    for (int i = 0; i < nrec; i++) { uint8_t f[BTM_FRAME_MAX]; memcpy(f, rec[i].d, (size_t)rec[i].len); if (FARTHER && (f[0] & 0x80) && rec[i].len > 40 && f[2] > 1) f[2]--; btm_link_rx(N[node].n, link, f, (size_t)rec[i].len); }
}
#define LK (BTM_MAX_LINKS - 1)
static int route_bytes;
static void attacker_link(int node) { uint8_t f[BTM_FRAME_MAX]; int l; while ((l = (int)btm_link_next(N[node].n, LK, f))) route_bytes += l; }
static void replay_case(int restart) {
    /* Node 0 was there and is gone. A stranger plays back what it sent, to one who knew it and one who did not. */
    reset(3); nrec = 0; tap = tap_from0; int w = join(0, 1, 512, 512, 0); btm_subscribe(N[1].n, "**"); btm_subscribe(N[2].n, "**"); run(2000);
    btm_publish(N[0].n, "gate/open", (const uint8_t *)"1", 1, NULL); btm_set_name(N[0].n, "old name"); run(4000); tap = NULL;
    CHECK(N[1].pubs == 1); cut(w); free(N[0].n); N[0].n = NULL; run(CLOCK ? 4000000 : 200000); CHECK(N[1].down == 1);
    if (restart) { boot(1); btm_subscribe(N[1].n, "**"); N[1].pubs = 1; }
    int up = N[1].up;
    for (int node = 1; node < 3; node++) CHECK(btm_link_up(N[node].n, LK, 0, 512) == 0);
    for (int r = 0; r < 5; r++) {
        for (int node = 1; node < 3; node++) { attacker_link(node); junk(node, LK); playback(node, LK); }
        run(60000);
    }
    btm_peer p; CHECK(btm_peer_get(N[1].n, &N[0].id, &p) == BTM_ERR_NOT_FOUND && N[1].up == up);
    CHECK(btm_peer_get(N[2].n, &N[0].id, &p) == BTM_ERR_NOT_FOUND && !N[2].up);
    if (!restart) CHECK(N[1].pubs == 1);
}
static void t_recordings_of_the_departed(void) {
    CLOCK = 0; replay_case(0); replay_case(1); CLOCK = 1765000000; replay_case(0); replay_case(1);
    FARTHER = 1; replay_case(0); replay_case(1); FARTHER = 0; CLOCK = 0; /* without clocks this one works for a few minutes */
}
static void t_recordings_do_not_redirect(void) { /* node 1 restarts; 0 is reachable through 2; the stranger wants its messages */
    for (CLOCK = 0; ; CLOCK = 1765000000) {
        reset(3); nrec = 0; tap = tap_from0; int w = join(0, 1, 512, 512, 0); run(3000); tap = NULL; cut(w); free(N[1].n); N[1].n = NULL;
        btm_set_name(N[0].n, "new name"); join(0, 2, 512, 512, 0); run(20000); boot(1); join(2, 1, 512, 512, 0); run(3000); junk(1, 0);
        CHECK(btm_link_up(N[1].n, LK, 0, 512) == 0); attacker_link(1); playback(1, LK); route_bytes = 0;
        btm_peer p; CHECK(btm_peer_get(N[1].n, &N[0].id, &p) == 0 && !strcmp(p.name, "new name") && p.hops == 1);
        text(1, 0, "x"); UNTIL(N[1].delivered == 1, 3000);
        if (CLOCK) break;
    }
    CLOCK = 0;
}
static void t_restart_is_not_a_recording(void) { /* with and without a clock, near and far, changing between them */
    for (int r = 0; r < 4; r++) {
        CLOCK = r & 1 ? 1765000000 : 0;
        reset(3); join(0, 1, 512, 512, 0); int w = join(1, 2, 512, 512, 0); UNTIL(N[0].up == 2, 10000);
        text(0, 2, "a"); UNTIL(N[0].delivered == 1, 5000); cut(w);
        if (r & 2) run(200000); else run(300);
        if (r == 3) CLOCK = 0;
        N[2].pubs = 0; boot(2); btm_subscribe(N[0].n, "**"); join(1, 2, 512, 512, 0); run(8000);
        btm_publish(N[2].n, "t", (const uint8_t *)"1", 1, NULL); text(0, 2, "b"); UNTIL(N[0].delivered == 2 && N[0].pubs == 1, 8000);
    }
    CLOCK = 0;
}
static void t_wrong_clock(void) { /* 0 thinks it is months ago: it must still be reachable over relays */
    reset(3); CLOCK = 1765000000; boot(1); boot(2); CLOCK = 1755000000; boot(0); CLOCK = 0;
    join(0, 1, 512, 512, 0); join(1, 2, 512, 512, 0); btm_subscribe(N[2].n, "**"); UNTIL(N[0].up == 2 && N[2].up == 2, 15000);
    text(2, 0, "x"); UNTIL(N[2].delivered == 1, 5000); btm_publish(N[0].n, "t", (const uint8_t *)"1", 1, NULL); UNTIL(N[2].pubs == 1, 2000);
}

/* ---- Stopping others ---- */
static int tap_short(int f, int t, uint8_t *d, int *l) { (void)t; if (f == 1 && STARTS(d, l) && TYPE(d) != 1 && TYPE(d) != 3) d[2] = 1; return 0; }
static void t_short_lived_copies(void) { /* 1 is first, but its copies end at 2. 0-4-2 is honest */
    reset(5); join(0, 1, 512, 512, 0); join(1, 2, 512, 512, 0); join(2, 3, 512, 512, 0); run(3000); int w = join(0, 4, 512, 512, 0); join(4, 2, 512, 512, 0); (void)w;
    run(40000); btm_subscribe(N[3].n, "**"); tap = tap_short;
    for (int i = 0; i < 20; i++) { uint8_t b = (uint8_t)i; btm_publish(N[0].n, "t", &b, 1, NULL); run(1200); }
    run(1000); if (N[3].pubs < 19) printf("    %d of 20\n", N[3].pubs); CHECK(N[3].pubs >= 18);
}
static void forged_msg1(void) {
    uint8_t p[75]; size_t n = hdr(p, 3, 30, &N[1].id, &N[0].id); p[n] = 1; h_rand(0, p + n + 1, 36); inject(0, 1, p, 75);
}
static void t_forged_message_1(void) {
    for (int flood = 0; flood < 2; flood++) {
        reset(3); join(0, 1, 512, 512, 0); join(0, 2, 512, 512, 0); run(3000); forged_msg1(); run(20); text(0, 1, "x");
        uint32_t t = T; while (N[0].delivered < 1 && T - t < 20000) { step(); if (flood && T % 50 == 0) forged_msg1(); }
        CHECK(N[0].delivered == 1 && T - t < 4000);
    }
}
static int tap_msg2(int f, int t, uint8_t *d, int *l) { /* a stranger answers first, with its own key */
    if (f != 0 || t != 1 || *l < 76 || TYPE(d) != 3 || d[1 + 38] != 1) return 0;
    uint8_t sk[32], pk[32], e[32], pro[41], pl[128], out[38 + 5 + 128]; h_rand(0, sk, 32); h_rand(0, e, 32); crypto_x25519_public_key(pk, sk);
    memcpy(pro, "btm-hs-v1", 9); memcpy(pro + 9, N[0].id.b, 16); memcpy(pro + 25, N[1].id.b, 16);
    btm_noise ns; btm_noise_init(&ns, 0, pro, 41, sk, pk, e); btm_noise_read(&ns, d + 1 + 43, 32, pl);
    size_t n = hdr(out, 3, 30, &N[1].id, &N[0].id); out[n] = 2; memcpy(out + n + 1, d + 1 + 39, 4);
    int w = btm_noise_write(&ns, out + n + 5, pk, 32); inject(0, 1, out, n + 5 + (size_t)w);
    return 0;
}
static void t_forged_message_2(void) {
    reset(3); join(0, 1, 512, 512, 0); join(0, 2, 512, 512, 0); run(3000); tap = tap_msg2;
    text(0, 1, "x"); UNTIL(N[0].delivered == 1, 1000); btm_stats s; btm_get_stats(N[0].n, &s); CHECK(s.handshakes == 1);
}
static void t_reset_flood(void) { /* 1 has restarted and lost its session with 0, while 2 sends junk */
    for (int as0 = 0; as0 < 2; as0++) {
        reset(3); join(0, 1, 512, 512, 0); join(2, 1, 512, 512, 0); text(0, 1, "1"); UNTIL(N[0].delivered == 1, 5000);
        for (int w = 0; w < 2; w++) cut(w);
        boot(1); join(0, 1, 512, 512, 0); join(2, 1, 512, 512, 0); run(1500); text(0, 1, "2"); uint32_t s = T;
        while (N[0].delivered < 2 && T - s < 20000) {
            step(); if (T % 20) continue;
            uint8_t p[63]; btm_id r; h_rand(0, r.b, 16); hdr(p, 4, 1, as0 ? &N[0].id : &r, &N[1].id); h_rand(0, p + 38, 25); inject(1, 1, p, 63);
        }
        CHECK(N[0].delivered == 2 && T - s < 8000);
    }
}
static void t_receive_slots(void) { /* a stranger that offers much cannot keep others out, and waiting ends in time */
    ACCEPT = 1000; reset(3); ACCEPT = 1u << 30; join(0, 1, 512, 512, 0); join(2, 1, 512, 512, 0); run(2000); uint8_t *b = blob(5000); int held = 0;
    for (int i = 0; i < BTM_MAX_TX; i++) held += !btm_send(N[0].n, &N[1].id, BTM_FILE, "", "", b, 5000, 0, NULL);
    run(5000); CHECK(N[1].offers == (BTM_MAX_RX + 3) / 4);
    btm_send(N[2].n, &N[1].id, BTM_TEXT, "", "", b, 900, 20000, NULL); UNTIL(N[2].delivered == 1, 8000);
    run(130000); CHECK(N[0].failed == held - (BTM_MAX_RX + 3) / 4); /* refused as busy: they fail when their time is up */
    free(b);
}

/* ---- What was accepted must not get lost ---- */
static void t_full_queue_is_reported(void) {
    reset(2); CHECK(btm_publish(N[0].n, "t", NULL, 0, NULL) == BTM_OK); /* nobody there: not an error, but: */
    CHECK(btm_publish_flags(N[0].n, "t", NULL, 0, NULL, BTM_URGENT) == 0);
    join(0, 1, 512, 512, 0); btm_subscribe(N[1].n, "**"); text(0, 1, "x"); UNTIL(N[0].delivered == 1, 5000);
    uint8_t d[320] = {0}; int ok = 0, full = 0;
    for (int i = 0; i < 50; i++) { int r = btm_publish(N[0].n, "t", d, 320, NULL); ok += r == BTM_OK; full += r == BTM_ERR_FULL; }
    run(5000); CHECK(ok && full && ok + full == 50 && N[1].pubs == ok); ok = full = 0;
    for (int i = 0; i < 50; i++) { int r = btm_datagram(N[0].n, &N[1].id, d, 320, 0); ok += r == BTM_OK; full += r == BTM_ERR_FULL; }
    run(5000); CHECK(ok && full && ok + full == 50 && N[1].dgrams == ok);
}
static int refuse_at, refused, seen_msgs;
static int hook_refuse(sim *s, const btm_event *e) { /* node 1 cannot store it */
    if (s->idx != 1) return 0;
    if (e->type == BTM_EV_MESSAGE) seen_msgs++;
    if (refuse_at == (int)e->type && (e->type != BTM_EV_CHUNK || e->offset >= 880)) {
        refused++;
        if (e->type == BTM_EV_MESSAGE) CHECK(btm_reject(s->n, &e->peer, e->xfer) == BTM_OK);
        else CHECK(btm_cancel(s->n, &e->peer, e->xfer, 0) == BTM_OK);
        CHECK(btm_reject(s->n, &e->peer, e->xfer) == BTM_ERR_NOT_FOUND);
        for (int i = 0; i < 80; i++) if (s->r[i].xfer == e->xfer) s->r[i].used = 0;
        return 1;
    }
    return 0;
}
static int tap_back(int f, int t, uint8_t *d, int *l) { (void)d; (void)l; return f == 1 && t == 0; }
static void t_refused_is_not_delivered(void) {
    int at[] = {BTM_EV_MESSAGE, BTM_EV_CHUNK, BTM_EV_RECEIVED};
    for (int lost = 0; lost < 2; lost++) for (int k = 0; k < 3; k++) {
        reset(2); join(0, 1, 512, 512, 0); uint8_t *b = blob(1200); text(0, 1, "warm"); UNTIL(N[0].delivered == 1, 5000);
        hook = hook_refuse; refuse_at = at[k]; refused = seen_msgs = 0;
        btm_send(N[0].n, &N[1].id, BTM_IMAGE, "", "", b, k ? 1200 : 100, 0, NULL);
        if (lost) { while (!refused) { if (refuse_at == BTM_EV_MESSAGE || N[1].rx_got > 800) tap = tap_back; step(); } run(1000); tap = NULL; } /* the refusal itself does not arrive */
        UNTIL(N[0].failed == 1, 20000); run(20000);
        CHECK(N[0].delivered == 1 && N[0].failed == 1 && refused == 1 && N[1].received == 0);
        CHECK(N[0].last_reason == (k ? BTM_REASON_CANCELLED : BTM_REASON_REJECTED) || lost);
        hook = NULL; btm_send(N[0].n, &N[1].id, BTM_IMAGE, "", "", b, 1200, 0, NULL); UNTIL(N[0].delivered == 2, 5000); CHECK(!memcmp(N[1].rx, b, 1200));
        free(b);
    }
}
static void t_lost_confirmation(void) { /* the confirmation is lost, then others write more than the table holds */
    reset(3); join(0, 1, 512, 512, 0); join(2, 1, 512, 512, 0); text(0, 1, "warm"); text(2, 1, "warm"); UNTIL(N[0].delivered == 1 && N[2].delivered == 1, 5000);
    int before = N[1].msgs; tap = tap_back; text(0, 1, "pay 10"); run(1000); CHECK(N[0].delivered == 1);
    for (int i = 0; i < BTM_DONE + 5; i++) { text(2, 1, "y"); UNTIL(N[2].delivered == i + 2, 3000); }
    tap = NULL; UNTIL(N[0].delivered == 2, 60000); CHECK(N[1].msgs - before == 1 + BTM_DONE + 5);
    /* 60 messages of its own in between, also across a new session */
    tap = tap_back; text(0, 1, "pay 20"); run(1000); tap = NULL; int m = N[1].msgs;
    for (int i = 0; i < 2; i++) btm_datagram(N[0].n, &N[1].id, (const uint8_t *)"d", 1, 0);
    UNTIL(N[0].delivered == 3, 60000); CHECK(N[1].msgs == m);
}

/* ---- Publications ---- */
static const uint8_t *seen_key; static uint8_t key_copy[32]; static uint32_t pub_time; static int pub_urgent;
static int hook_key(sim *s, const btm_event *e) { (void)s; if (e->type == BTM_EV_PUBLISH) { seen_key = e->channel_key; if (seen_key) memcpy(key_copy, seen_key, 32); pub_time = e->time; pub_urgent = e->urgent; CHECK(!!seen_key == e->encrypted); } return 0; }
static void t_channel_key(void) {
    CLOCK = 1765000000; reset(2); join(0, 1, 512, 512, 0); run(1000); btm_subscribe(N[1].n, "**"); uint8_t k[2][32]; h_rand(0, k[0], 64); hook = hook_key;
    btm_add_channel(N[1].n, k[0]); btm_add_channel(N[1].n, k[1]);
    for (int i = 0; i < 2; i++) { btm_publish(N[0].n, "t", (const uint8_t *)"x", 1, k[i]); UNTIL(N[1].pubs == i + 1, 1000); CHECK(seen_key && !memcmp(key_copy, k[i], 32)); }
    btm_publish(N[0].n, "t", (const uint8_t *)"x", 1, NULL); UNTIL(N[1].pubs == 3, 1000); CHECK(!seen_key && pub_time - CLOCK < 10 && !pub_urgent);
    CHECK(btm_remove_channel(N[1].n, k[0]) == 0 && btm_remove_channel(N[1].n, k[0]) == BTM_ERR_NOT_FOUND);
    btm_publish(N[0].n, "t", (const uint8_t *)"x", 1, k[0]); run(1000); CHECK(N[1].pubs == 3); CLOCK = 0;
}
static int tap_hide(int f, int t, uint8_t *d, int *l) { (void)t; return f == 1 && STARTS(d, l) && TYPE(d) == 1 && !memcmp(d + 7, N[0].id.b, 16); }
static int tap_hide_bad(int f, int t, uint8_t *d, int *l) { if (tap_hide(f, t, d, l)) return 1; if (f == 1 && STARTS(d, l) && TYPE(d) == 2) d[60] ^= 1; return 0; }
static void t_unknown_author(void) { /* 2 has never heard of 0 */
    uint8_t d[BTM_URGENT_MAX] = {0}; char topic[BTM_TOPIC_MAX + 1]; memset(topic, 'a', BTM_TOPIC_MAX); topic[BTM_TOPIC_MAX] = 0;
    reset(3); tap = tap_hide; join(0, 1, 512, 512, 0); join(1, 2, 512, 512, 0); run(5000); btm_peer p; btm_subscribe(N[2].n, "**"); btm_subscribe(N[1].n, "**");
    CHECK(btm_peer_get(N[2].n, &N[0].id, &p) == BTM_ERR_NOT_FOUND);
    btm_publish(N[0].n, "live/t", d, 1, NULL); run(1000); CHECK(N[1].pubs == 1 && N[2].pubs == 0); /* voice comes without keys */
    CHECK(btm_publish(N[0].n, "t", d, 1, NULL) == BTM_OK); UNTIL(N[2].pubs == 1, 1000); CHECK(!memcmp(&N[2].last_peer, &N[0].id, 16));
    CHECK(btm_publish_flags(N[0].n, topic, d, BTM_URGENT_MAX, NULL, BTM_URGENT) == 1);
    CHECK(btm_publish_flags(N[0].n, topic, d, BTM_PUBLISH_MAX, NULL, BTM_URGENT) == BTM_ERR_TOO_BIG && btm_publish_flags(N[0].n, "t", d, 1, NULL, 64) == BTM_ERR_ARG);
    run(1000); tap = tap_hide_bad; for (int i = 0; i < 5; i++) { btm_publish_flags(N[0].n, "t", d, 1, NULL, BTM_WITH_KEYS); run(1000); } CHECK(N[2].pubs == 2 && N[1].pubs == 8);
}
static int got_from[MAXN]; static uint32_t urgent_at;
static int hook_count(sim *s, const btm_event *e) { if (e->type == BTM_EV_PUBLISH && s->idx == 2) { for (int i = 0; i < MAXN; i++) got_from[i] += N[i].n && !memcmp(&N[i].id, &e->peer, 16); if (e->urgent && !urgent_at) urgent_at = T; } return 0; }
static void t_nobody_fills_the_mesh(void) { /* 0 publishes as fast as it can; 3 says something now and then; both through relay 1 */
    reset(4); join(0, 1, 512, 512, 0); join(3, 1, 512, 512, 0); join(1, 2, 512, 512, 0); run(5000); btm_subscribe(N[2].n, "**"); hook = hook_count; memset(got_from, 0, sizeof got_from);
    uint8_t d[200] = {0}; int said = 0;
    for (int i = 0; i < 60000; i++) { if (i % 20 == 0) btm_publish(N[0].n, "spam", d, 200, NULL); if (i % 3000 == 0) said += btm_publish(N[3].n, "word", d, 100, NULL) == 0; step(); }
    run(2000); CHECK(got_from[3] == said && got_from[0] > 20 && got_from[0] < 500);
}
static void t_urgent_overtakes(void) { /* the relay's queue towards 2 is full of other things */
    reset(4); join(0, 1, 512, 512, 0); join(3, 1, 512, 512, 0); int w = join(1, 2, 512, 512, 0); run(5000); btm_subscribe(N[2].n, "**"); hook = hook_count; urgent_at = 0;
    W[w].stall[0] = T + 1500; uint8_t d[300] = {0}; for (int i = 0; i < 40; i++) { btm_publish(N[1].n, "filler", d, 300, NULL); if (i % 10 == 0) run(10); }
    CHECK(btm_publish_flags(N[0].n, "sos", d, 100, NULL, BTM_URGENT) == 1); run(1000); uint32_t t = W[w].stall[0]; UNTIL(urgent_at, 3000);
#if BTM_URGENT_QUEUE
    CHECK(urgent_at - t < 60);
#else
    (void)t;
#endif
    /* three at once, after that they are ordinary: nobody gets a lane of its own */
    run(60000); memset(got_from, 0, sizeof got_from); for (int i = 0; i < 2000; i++) { btm_publish_flags(N[0].n, "sos", d, 100, NULL, BTM_URGENT); run(20); } run(2000); CHECK(got_from[0] >= 3 && got_from[0] < (BTM_URGENT_QUEUE ? 250 : 900));
}

/* ---- Two links to the same peer ---- */
static void t_back_on_a_new_link(void) { /* the central comes back before the other end has noticed */
    for (int r = 0; r < 6; r++) { /* dead in both directions; from or to the old link's central only; the other end dials or not */
        AUTOCLOSE = r >= 3; reset(2); int w = join(0, 1, 512, 512, 0); text(0, 1, "a"); text(1, 0, "a"); UNTIL(N[0].delivered == 1 && N[1].delivered == 1, 3000); run(5000);
        if (r % 3 == 0) lose(w, 0); else W[w].deaf[r % 3 - 1] = 1;
        run(200); join(0, 1, 512, 512, 0); run(1000); text(1, 0, "b"); text(0, 1, "b"); UNTIL(N[0].delivered == 2 && N[1].delivered == 2, 2000);
        CHECK(!N[0].down && !N[1].down); btm_publish(N[1].n, "t", NULL, 0, NULL); btm_subscribe(N[0].n, "**"); btm_publish(N[1].n, "t", NULL, 0, NULL); UNTIL(N[0].pubs, 1000);
        if (W[w].on) cut(w); run(20000); CHECK(!N[0].down && !N[1].down); text(1, 0, "c"); UNTIL(N[1].delivered == 3, 3000);
    }
    AUTOCLOSE = 0;
}
static void t_other_side_dials_after_loss(void) { /* 0 had dialled, lost the link; now 1 dials, but still believes in the old one */
    for (int r = 0; r < 8; r++) {
        AUTOCLOSE = r & 1; reset(2); int w = join(0, 1, 512, 512, 0); run(5000); if (r & 2) lose(w, 0); else W[w].deaf[r >> 2] = 1;
        run(200); int v = join(1, 0, 512, 512, 0); run(4000); text(1, 0, "b"); text(0, 1, "b"); UNTIL(N[0].delivered == 1 && N[1].delivered == 1, 12000);
        btm_subscribe(N[0].n, "**"); btm_subscribe(N[1].n, "**"); btm_publish(N[1].n, "t", NULL, 0, NULL); btm_publish(N[0].n, "t", NULL, 0, NULL); UNTIL(N[0].pubs == 1 && N[1].pubs == 1, 1000);
        CHECK(W[v].on); CHECK(!N[0].down && !N[1].down);
    }
    AUTOCLOSE = 0;
}
static void t_two_live_links_from_one_side(void) {
    for (int r = 0; r < 4; r++) {
        AUTOCLOSE = r & 1; reset(2); int w = join(0, 1, 512, 512, 0); run(r & 2 ? 5000 : 0); int v = join(0, 1, 512, 512, 0); (void)v; run(5000);
        CHECK(N[0].closes == 1 && N[1].closes == 0); if (AUTOCLOSE && (r & 2)) CHECK(!W[w].on);
        text(1, 0, "b"); text(0, 1, "b"); UNTIL(N[0].delivered == 1 && N[1].delivered == 1, 3000); run(20000); CHECK(!N[0].down && !N[1].down && N[0].closes == 1);
    }
    AUTOCLOSE = 0;
}
static uint32_t hold; static int hold_end; /* the proof for the second link (its slot is 1) arrives late at one end */
static int tap_late(int f, int t, uint8_t *d, int *l) { (void)f; (void)l; return t == hold_end && (int32_t)(hold - T) > 0 && *l > 120 && (d[0] & 0x80) && TYPE(d) == 1; }
static void t_ends_decide_at_different_times(void) {
    for (int r = 0; r < 16; r++) { /* who hears late; who dialled second; does the loser close; does the kept one die in one direction */
        AUTOCLOSE = (r >> 2) & 1; reset(2); int w = join(0, 1, 512, 512, 0); run(3000); hold = T + 2500; hold_end = r & 1; tap = tap_late;
        int v = r & 2 ? join(0, 1, 512, 512, 0) : join(1, 0, 512, 512, 0); run(7000); tap = NULL;
        if (W[v].on && W[w].on) { if (r & 8) W[w].deaf[r & 1] = 1; } /* they kept both: now one fails */
        run(10000); text(0, 1, "a"); text(1, 0, "a");
        if (getenv("DUMP")) { for (int i = 0; i < 30000 && !(N[0].delivered && N[1].delivered); i++) step(); btm_id p; printf("r %d after %u: w %d v %d; delivered %d %d; links 0: %d %d, 1: %d %d; closes %d %d\n", r, T, W[w].on, W[v].on, N[0].delivered, N[1].delivered, btm_link_peer(N[0].n, 0, &p), btm_link_peer(N[0].n, 1, &p), btm_link_peer(N[1].n, 0, &p), btm_link_peer(N[1].n, 1, &p), N[0].closes, N[1].closes); }
        UNTIL(N[0].delivered == 1 && N[1].delivered == 1, 15000);
        CHECK(W[v].on || W[w].on); CHECK(!N[0].down && !N[1].down);
        CHECK(N[0].closes + N[1].closes <= 2);
    }
    AUTOCLOSE = 0;
}
static void t_recording_does_not_take_a_link(void) { /* somebody plays back all of 0 to 1 on a new link while 0 is connected */
    reset(3); nrec = 0; tap = tap_from0; join(0, 1, 512, 512, 0); run(40000); tap = NULL; text(1, 0, "a"); UNTIL(N[1].delivered == 1, 2000);
    CHECK(btm_link_up(N[1].n, LK, 0, 512) == 0); attacker_link(1); for (int r = 0; r < 5; r++) { junk(1, LK); playback(1, LK); attacker_link(1); run(3000); }
    btm_id p; CHECK(btm_link_peer(N[1].n, LK, &p) == BTM_ERR_NOT_FOUND && btm_link_peer(N[1].n, 0, &p) == 0 && !N[1].closes); text(1, 0, "b"); UNTIL(N[1].delivered == 2, 500);
}
static void t_file_survives_a_new_link(void) { /* 0-1-2, and 1 gets a second link to 2 while the first is dead */
    for (int r = 0; r < 3; r++) {
        reset(3); join(0, 1, 512, 512, 0); int w = join(2, 1, 512, 512, 0); UNTIL(N[0].up == 2, 10000); uint8_t *b = blob(200000);
        btm_send(N[0].n, &N[2].id, BTM_FILE, "", "", b, 200000, 0, NULL); UNTIL(N[2].rx_got > 50000, 60000);
        if (r) W[w].deaf[r - 1] = 1; else lose(w, 0);
        run(300); join(2, 1, 512, 512, 0); UNTIL(N[0].delivered == 1, 20000); CHECK(!memcmp(N[2].rx, b, 200000)); free(b);
    }
}

static int wide_copies;
static int tap_wide(int f, int t, uint8_t *d, int *l) { /* 0 and 3 mark their handshakes, and the first message of one does not get past 1 */
    if (!STARTS(d, l)) return 0;
    if ((f == 0 || f == 3) && TYPE(d) == 3) d[1] |= 8;
    if (TYPE(d) == 11) { wide_copies++; if (f == 0 && t == 1 && d[39] == 1) return 1; }
    return 0;
}
static void t_for_one_but_passed_on_by_all(void) { /* 0-1-3 is the short way, 0-2-4-3 the long one; 5 hangs on 2 */
    reset(6); join(0, 1, 512, 512, 0); join(1, 3, 512, 512, 0); join(0, 2, 512, 512, 0); join(2, 4, 512, 512, 0); join(4, 3, 512, 512, 0); join(2, 5, 512, 512, 0);
    UNTIL(N[0].up == 5 && N[3].up == 5, 60000); tap = tap_wide; wide_copies = 0;
    text(0, 3, "x"); /* only handshakes are marked */ UNTIL(N[0].sessions && N[3].sessions, 6000); /* although the usual way is blocked */
    run(5000); CHECK(wide_copies >= 9 && wide_copies < 60); /* every link a few times, and no circles */
    uint8_t p[200]; h_rand(0, p, sizeof p); size_t h = hdr(p, 11, 30, &N[1].id, &N[5].id); (void)h; /* as fast as the link allows: a limit */
    int w0 = wide_copies; for (int i = 0; i < 800; i++) { memcpy(p + 2, &pid, 4); pid++; inject(2, 0, p, sizeof p); run(10); }
    CHECK(wide_copies - w0 > 100 && wide_copies - w0 < 1000);
    btm_stats was, is; btm_get_stats(N[2].n, &was); for (int t = 8; t < 16; t++) if (t != 11 && t != 12 && t != 14) { p[0] = (uint8_t)(0x20 | t); inject(2, 0, p, sizeof p); }
    btm_get_stats(N[2].n, &is); CHECK(is.dropped_invalid == was.dropped_invalid + 5);
}
static int stray[2]; /* copies of packets to nobody: those of the attacker, those of somebody else */
static int tap_stray(int f, int t, uint8_t *d, int *l) { (void)t; if (f == 1 && STARTS(d, l) && TYPE(d) == 4 && d[23] == 0xEE) stray[d[24]]++; return 0; }
static void t_packets_to_nobody(void) { /* 0 fills the air; what comes to 1 from 2 must still be passed on to 3 and 4 */
    reset(5); for (int i = 0; i < 5; i++) if (i != 1) join(1, i, 512, 512, 0);
    UNTIL(N[1].up == 4, 30000); run(3000); tap = tap_stray; stray[0] = stray[1] = 0;
    uint8_t p[300]; btm_id nobody; memset(&nobody, 0xEE, sizeof nobody);
    for (int i = 0; i < 1500; i++) { /* 12 KB/s for half a minute */
        h_rand(0, p, sizeof p); int other = i % 100 == 50; nobody.b[1] = (uint8_t)other;
        hdr(p, 4, 30, &N[other ? 2 : 0].id, &nobody); inject(1, other ? 1 : 0, p, sizeof p); run(25);
    }
    run(2000); printf("    to nobody: %d copies of the flood, %d of 15 other packets\n", stray[0], stray[1]);
    CHECK(stray[1] == 45); CHECK(stray[0] < 1500 + 300); /* one each, and few more */
}
static int versions;
static int count_versions(sim *s, const btm_event *e) { (void)s; if (e->type == BTM_EV_LINK_VERSION) { versions++; CHECK(e->version == 1 && e->link == 0); } return 0; }
static void t_neighbour_of_another_version(void) { /* it announces itself, but we do not understand each other: leave it alone */
    reset(1); hook = count_versions; versions = 0; btm_link_up(N[0].n, 0, 1, 512); int frames = 0;
    for (int i = 0; i < 600; i++) {
        uint8_t f[BTM_FRAME_MAX], a[200]; run(1000); while (btm_link_next(N[0].n, 0, f)) frames += i > 10;
        if (i % 30 == 1) { h_rand(0, a, sizeof a); a[0] = 0x11; inject(0, 0, a, sizeof a); }
    }
    CHECK(versions == 1 && !N[0].closes && !N[0].up && frames < 25);
    uint8_t h[9] = {0x23, 1}; btm_link_rx(N[0].n, 0, h, 9); int asks = 0; /* now it has been updated, on the same link */
    for (int i = 0; i < 10; i++) { uint8_t f[BTM_FRAME_MAX]; run(1000); while (btm_link_next(N[0].n, 0, f)) asks += f[0] == 0x23; }
    CHECK(asks);
}
static void t_way_around_a_stalled_link(void) { /* 0-1-2 and 0-3-4-2: the stack of 1 takes nothing for 2 any more, but still receives */
    for (int r = 0; r < 2; r++) {
        reset(5); join(0, 1, 512, 512, 0); int w = join(1, 2, 512, 512, 0); join(0, 3, 512, 512, 0); join(3, 4, 512, 512, 0); join(4, 2, 512, 512, 0); UNTIL(N[0].up == 4 && N[2].up == 4, 40000);
        uint8_t *f = blob(300000); int from = r ? 1 : 0; btm_subscribe(N[2].n, "**"); btm_send(N[from].n, &N[2].id, BTM_FILE, "", "", f, 300000, 0, NULL); UNTIL(N[2].rx_got > 50000, 60000);
        W[w].stall[0] = T + 400000; uint32_t t = T; run(15000); text(from, 2, "x"); btm_publish(N[from].n, "t", NULL, 0, NULL);
        UNTIL(N[2].msgs == 1 && N[2].pubs == 1, 10000); UNTIL(N[from].delivered == 2, 60000); CHECK(!memcmp(N[2].rx, f, 300000) && !N[2].down);
        printf("    around a stalled link: the file after %u ms\n", T - t); if (T - t < 40000) run(40000); CHECK(N[1].closes); free(f);
    }
}
static void t_dead_link_is_given_up(void) { /* the only link dies without anybody being told */
    for (int r = 0; r < 4; r++) {
        AUTOCLOSE = r & 1; reset(3); int w = join(0, 1, 512, 512, 0); join(1, 2, 512, 512, 0); run(5000); if (r & 2) W[w].deaf[1] = 1; else { W[w].deaf[0] = 1; }
        btm_link_info i; CHECK(btm_link_get(N[0].n, 0, &i) == 0 && i.known && i.initiator && !i.spare && !i.doubt && i.mtu == 512 && !memcmp(&i.peer, &N[1].id, 16)); CHECK(btm_link_get(N[0].n, 1, &i) == BTM_ERR_NOT_FOUND);
        run(300000); CHECK(N[0].closes >= 1);
        if (AUTOCLOSE) CHECK(!W[w].on && N[0].down == 2 && N[1].down == 1); /* whoever dials connects again now */
        else { btm_link_get(N[r & 2 ? 0 : 1].n, 0, &i); CHECK(i.doubt == 10 && N[r & 2 ? 0 : 1].down); }
        if (AUTOCLOSE) join(0, 1, 512, 512, 0); else W[w].deaf[0] = W[w].deaf[1] = 0;
        run(BTM_TREES ? 15000 : 45000); text(0, 2, "x"); UNTIL(N[0].delivered == 1, 10000); /* without trees only the next announcement tells */
    }
    AUTOCLOSE = 0; reset(1); btm_link_up(N[0].n, 0, 1, 512);
    for (int i = 0; i < 65; i++) { uint8_t f[BTM_FRAME_MAX]; run(1000); while (btm_link_next(N[0].n, 0, f)) {} if (i == 50) CHECK(!N[0].closes); } CHECK(N[0].closes == 1);
}

/* ---- A slow relay ---- */
static void t_relay_stalls(void) { /* for a while the relay's radio takes nothing, or only little, in one direction */
    for (int r = 0; r < 6; r++) {
        reset(3); int a = join(0, 1, 512, 512, 0), b = join(1, 2, 512, 512, 0); UNTIL(N[0].up == 2, 10000); uint8_t *f = blob(200000); btm_subscribe(N[2].n, "**");
        btm_send(N[0].n, &N[2].id, BTM_FILE, "", "", f, 200000, 0, NULL); UNTIL(N[2].rx_got > 20000, 60000);
        wire *x = &W[r < 4 ? b : a]; int d = r & 1; uint32_t end = T + (r < 2 ? 10000 : 30000); btm_stats s0, s1; btm_get_stats(N[0].n, &s0); int pubs = N[2].pubs;
        while (T != end) { if (r >= 4 && T % 200 == 0) x->stall[d] = 0; else if (T % 200 == 1) x->stall[d] = T + 199; step(); }
        x->stall[d] = 0; btm_get_stats(N[0].n, &s1); CHECK(s1.retransmits - s0.retransmits < 400); /* it does not fill a relay that stands still */
        text(0, 2, "after"); btm_publish(N[0].n, "t", NULL, 0, NULL); text(2, 0, "back"); uint32_t t = T;
        UNTIL(N[2].msgs == 1 && N[2].pubs > pubs && N[0].msgs == 1, 10000); uint32_t t2 = T; UNTIL(N[0].delivered == 2, 60000); CHECK(!memcmp(N[2].rx, f, 200000));
        printf("    stall %d: small things after %u ms, the file after %u ms, %u chunks repeated\n", r, t2 - t, T - t, s1.retransmits - s0.retransmits);
        run(60000); CHECK(!N[0].down && !N[1].down && !N[2].down); free(f);
    }
}

/* ---- A phone that sleeps ---- */
static void nap(int i, uint32_t ms) { /* in steps of 100 ms, or 12 hours take minutes */
    while (T % 30) step();
    asleep = i;
    for (uint32_t k = 0; k < ms / 100; k++) { T += 99; step(); }
    asleep = -1;
}
static void t_sleep(void) {
    uint32_t naps[] = {20000, 80000, 600000, 12 * 3600 * 1000};
    for (int k = 0; k < 4; k++) for (int busy = 0; busy < 3; busy++) { /* 1: the phone receives, 2: it sends */
        reset(3); join(0, 1, 185, 185, 0); join(1, 2, 185, 185, 0);
        UNTIL(N[0].up == 2 && N[2].up == 2, 20000);
        size_t size = 100000; uint8_t *data = blob(size);
        int from = busy == 1 ? 2 : 0, to = 2 - from;
        N[from].src = data;
        if (busy) { CHECK(btm_send(N[from].n, &N[to].id, BTM_FILE, "", "f", NULL, size, 0, NULL) == 0); UNTIL(N[to].rx_got > size / 5, 20000); }
        else run(20000);
        nap(0, naps[k]);
        int lost = N[0].down, failed = N[0].failed; uint32_t woke = T;
        btm_stats s0, s1; btm_get_stats(N[0].n, &s0);
        run(1000); btm_get_stats(N[0].n, &s1);
        int lost1 = N[0].down - lost, failed1 = N[0].failed - failed;
        uint32_t e = T + 60000; while (N[2].down > N[2].up - 2 && T != e) step(); /* until 2 knows the phone again */
        uint32_t back = T - woke;
        e = T + 200000; while (busy && !N[to].received && !(N[0].failed && N[2].failed) && T != e) step();
        CHECK(!busy || N[to].received || (N[0].failed && N[2].failed));
        run(130000); /* nothing is left over, and a message still gets through */
        int m = N[2].msgs; CHECK(text(0, 2, "awake") == 0); UNTIL(N[2].msgs == m + 1, 20000);
        free(data); N[from].src = NULL;
        CHECK(!lost1 && !failed1 && back <= 1000);
        CHECK(!busy || naps[k] > 80000 || N[to].received);
    }
    /* A phone in a pocket: the others keep it, and it gives up whoever is gone. */
    reset(3); join(0, 1, 185, 185, 0); int w = join(1, 2, 185, 185, 0);
    UNTIL(N[0].up == 2 && N[2].up == 2, 20000);
    dozer = 0; doze_at = T;
    run(1800000);
    CHECK(!N[2].down && !N[0].down);
    cut(w); uint32_t gone = T; int d0 = N[0].down;
    while (N[0].down == d0 && T - gone < 900000) step();
    printf("    a peer that is gone is dropped after %u s\n", (T - gone) / 1000);
    CHECK(N[0].down == d0 + 1);
    dozer = -1;
}

#ifndef NO_MAIN
#ifndef HELPERS_ONLY /* test_attacks.c has its own */
int main(int argc, char **argv) {
    uint32_t starts[] = {1000, 0, 0x7fffff00u, 0x90000000u, 0xffffffffu - 4000}; /* 25 and 28 days of uptime, and the clock wraps */
#undef RUN
#define RUN(t) do { if (argc > 1 && !strstr(#t, argv[1])) break; T = T0 = start; printf("  %s\n", #t); fflush(stdout); t(); } while (0)
    for (int s = 0; s < 5; s++) {
        uint32_t start = starts[s];
        printf("clock starts at %u\n", start);
        RUN(t_pose_as_neighbour); RUN(t_direct_means_zero_hops);
        RUN(t_recordings_of_the_departed); RUN(t_recordings_do_not_redirect); RUN(t_restart_is_not_a_recording); RUN(t_wrong_clock);
        RUN(t_short_lived_copies); RUN(t_forged_message_1); RUN(t_forged_message_2); RUN(t_reset_flood); RUN(t_receive_slots);
        RUN(t_full_queue_is_reported); RUN(t_refused_is_not_delivered); RUN(t_lost_confirmation);
        RUN(t_channel_key); RUN(t_unknown_author); RUN(t_nobody_fills_the_mesh); RUN(t_urgent_overtakes);
        RUN(t_back_on_a_new_link); RUN(t_other_side_dials_after_loss); RUN(t_two_live_links_from_one_side); RUN(t_ends_decide_at_different_times);
        RUN(t_neighbour_of_another_version); RUN(t_packets_to_nobody); RUN(t_for_one_but_passed_on_by_all); RUN(t_recording_does_not_take_a_link); RUN(t_file_survives_a_new_link); RUN(t_dead_link_is_given_up); RUN(t_way_around_a_stalled_link); RUN(t_relay_stalls); RUN(t_sleep);
    }
    reset(0);
    puts("safety: all tests pass");
    return 0;
}
#endif
#endif
