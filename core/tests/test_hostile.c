/* An authenticated peer that sends arbitrary plaintext through a real session. White box: includes btm.c. */
/* Usage: hostile [rounds] */
#include "../src/btm.c"
#define main mesh_main
#include "test_mesh.c"
#undef main
static void evil(btm_node *a, const btm_id *to, size_t len, int q) { session_t *s = session_find(a, to); if (s) seal_send(a, s, len, q); }
int main(int argc, char **argv) {
    int rounds = argc > 1 ? atoi(argv[1]) : 60000; T = T0 = 1000;
    reset(3); join(0, 1, 512, 512, 0); join(1, 2, 512, 512, 0); btm_subscribe(N[1].n, "**"); btm_subscribe(N[2].n, "**"); run(8000);
    for (int bit = 32; bit <= 128; bit *= 2) { /* flags of later versions: passed on unchanged, and shown only if we understand the content */
        btm_node *a = N[0].n; uint8_t *p = a->out; uint32_t before = N[1].n->stats.forwarded; int one = N[1].pubs, two = N[2].pubs;
        header(a, p, P_PUBLISH, NULL); p[HDR_B] = (uint8_t)(PUB_KEYS | bit); memcpy(p + 23, a->ed_pk, 32); memcpy(p + 55, a->dh_pk, 32); p[87] = 1; p[88] = 't'; p[89] = 'z';
        crypto_ed25519_sign(p + 90, a->ed_sk, p, 90); p[1] = 30; cast(a, NULL, p, 90 + SIG, -1, 0); run(1000);
        CHECK(N[1].n->stats.forwarded > before && N[1].pubs == one + (bit == 32) && N[2].pubs == two + (bit == 32));
    }
    reset(2); join(0, 1, 512, 512, 0); btm_subscribe(N[1].n, "**"); text(0, 1, "x"); text(1, 0, "y"); run(2000);
    { /* DATA that everybody passes on (P_WIDE) can be read by its receiver, and the mark cannot be added or removed on the way */
        for (int mark = 0; mark < 2; mark++) for (int change = 0; change < 2; change++) {
            btm_node *a = N[0].n; session_t *s = session_find(a, &N[1].id); uint8_t *p = a->out; uint32_t ctr = s->ntx++; int before = N[1].dgrams;
            header(a, p, P_DATA | (mark ? P_WIDE : 0), &s->peer); put32(p + HDR_U, s->tag); put32(p + HDR_U + 4, ctr);
            p[HDR_S] = D_DATAGRAM; p[HDR_S + 1] = 'x'; btm_aead_seal(s->ktx, ctr, p, HDR_S, p + HDR_S, p + HDR_S + 2, p + HDR_S, 2);
            p[1] = 30; if (change) p[0] ^= P_WIDE;
            enqueue(a, 0, p, HDR_S + 2 + MAC, CTRL); run(200); CHECK(N[1].dgrams == before + !change);
        }
    }
    uint8_t *big = blob(60000); int sent = 0;
    for (int i = 0; i < rounds; i++) {
        btm_node *a = N[0].n; uint8_t *b = a->out + HDR_S; size_t len = 1 + rnd() % PLAIN_MAX;
        if (i % 500 == 0) { btm_send(N[1].n, &N[0].id, BTM_FILE, "m", "n", big, 1 + rnd() % 60000, 20000, NULL); btm_send(N[0].n, &N[1].id, BTM_FILE, "m", "n", big, 1 + rnd() % 60000, 20000, NULL); }
        for (size_t k = 0; k < len; k++) b[k] = (uint8_t)rnd();
        b[0] = (uint8_t)(1 + rnd() % 6);
        /* Aim at transfers that really exist in half of the cases. */
        uint32_t x = rnd() % 8; int j = (int)(rnd() % BTM_MAX_TX);
        if (rnd() % 2 && N[1].n->tx[j].used) x = N[1].n->tx[j].id; else if (rnd() % 2 && N[1].n->rx[j % BTM_MAX_RX].used) x = N[1].n->rx[j % BTM_MAX_RX].id;
        if (len >= 5) put32(b + 1, x);
        if (b[0] == D_CHUNK && len >= 9) { put32(b + 5, rnd() % 200); if (rnd() % 2) len = 449; }
        if (b[0] == D_ACK && len >= 19) { b[5] = (uint8_t)(rnd() % 3); if (rnd() % 8) b[5] = 1; b[6] = (uint8_t)(rnd() % 3 ? 64 : rnd()); put32(b + 7, rnd() % 70); if (rnd() % 2) put64(b + 11, rnd() | (uint64_t)rnd() << 32); else put64(b + 11, 0); }
        if (b[0] == D_CANCEL && len >= 7) { b[5] = (uint8_t)(rnd() % 8); b[6] &= 1; if (rnd() % 16) b[0] = D_DATAGRAM; }
        if (b[0] == D_OFFER && len >= 19) { put64(b + 7, rnd() % 2 ? rnd() % 100000 : rnd() | (uint64_t)rnd() << 32); put16(b + 15, rnd() % 2 ? 440 : rnd()); b[17] = (uint8_t)(rnd() % 42); b[18] = (uint8_t)(rnd() % 66); b[6] = (uint8_t)(rnd() % 4 == 0); }
        evil(a, &N[1].id, len, rnd() % 2); sent++;
        for (;;) { uint8_t f[BTM_FRAME_MAX]; size_t l = btm_link_next(a, 0, f); if (!l) break; uint8_t *c = malloc(l); memcpy(c, f, l); btm_link_rx(N[1].n, 0, c, l); free(c); }
        if (i % 16 == 0) step();
    }
    run(130000); int d = N[0].delivered; text(0, 1, "alive"); UNTIL(N[0].delivered > d, 60000);
    btm_stats s; btm_get_stats(N[1].n, &s);
    printf("hostile: %d plaintexts, %u packets reached the victim, offers %d chunks-bytes %llu failed %d, still alive\n", sent, s.rx_packets, N[1].offers, (unsigned long long)N[1].rx_got, N[1].failed);
    free(big); reset(0); return 0;
}
