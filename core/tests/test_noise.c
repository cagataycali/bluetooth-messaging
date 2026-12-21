/* Noise_XX_25519_ChaChaPoly_BLAKE2b against the cacophony vectors. */
#include "../src/btm_noise.h"
#include "../src/monocypher/monocypher.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static size_t hex(uint8_t *o, const char *s) {
    size_t n = strlen(s) / 2;
    for (size_t i = 0; i < n; i++) { unsigned v; sscanf(s + 2 * i, "%2x", &v); o[i] = (uint8_t)v; }
    return n;
}
#define CHECK(c) do { if (!(c)) { printf("FAIL %s:%d %s\n", __FILE__, __LINE__, #c); exit(1); } } while (0)

static const char *V[6][2] = {
 {"4c756477696720766f6e204d69736573","ca35def5ae56cec33dc2036731ab14896bc4c75dbb07a61f879f8e3afa4c79444c756477696720766f6e204d69736573"},
 {"4d757272617920526f746862617264","95ebc60d2b1fa672c1f46a8aa265ef51bfe38e7ccb39ec5be34069f1448088430505b6745ce64a5f33f0e8e3b83f11ce8802bca507f4f2d8b564dbe277e1966116e132faa2dfd70b8b077b9f94b913df5056ae1319469b824a98d54bbaa82c325595587064f978c4b6d104f7596e6f"},
 {"462e20412e20486179656b","99579e1c1ee15e422a57ddd6b16d37087b17558e8369c18991b4b2ca3a824abf904cdcf5458b5431a75af034ca9e9b982de039eaaf156775e2d580cd4e5ebae89c3f8cb2594b556d8a8169"},
 {"4361726c204d656e676572","fc56eea290b3f3a21aac0c70cd5787b5ee99be37d2f4d751329b55"},
 {"4a65616e2d426170746973746520536179","bb31c9da10d5639a4cdb88a12f5c61de41bbc7df09bf75d94f8184fe4157f5c68f"},
 {"457567656e2042f6686d20766f6e2042617765726b","f6199cadb152fb27f82be0a0891ec76a33598ae92a46cab2fb5a8ed5bf48b7f267f8370af7"}};

int main(void) {
    uint8_t pro[32], is[32], ie[32], rs[32], re[32], isp[32], rsp[32], hh[64];
    size_t pl = hex(pro, "4a6f686e2047616c74");
    hex(is, "e61ef9919cde45dd5f82166404bd08e38bceb5dfdfded0a34c8df7ed542214d1");
    hex(ie, "893e28b9dc6ca8d611ab664754b8ceb7bac5117349a4439a6b0569da977c464a");
    hex(rs, "4a3acbfdb163dec651dfa3194dece676d437029c62a408b4c5ea9114246e4893");
    hex(re, "bbdb4cdbd309f1a1f2e1456967fe288cadd6f712d65dc7b7793d5e63da6b375b");
    hex(hh, "8cf47d7b3cb5804c0109d48e8bcdbee2cbb65687d8ea2c92994ca361fb86151ad93627b98936cbb32de56e8abb21def3925011ac3e35db9cbeea73ab9a4392c2");
    crypto_x25519_public_key(isp, is);
    crypto_x25519_public_key(rsp, rs);
    btm_noise a, b;
    btm_noise_init(&a, 1, pro, pl, is, isp, ie);
    btm_noise_init(&b, 0, pro, pl, rs, rsp, re);
    for (int i = 0; i < 3; i++) {
        uint8_t p[64], c[256], m[256], out[256];
        size_t pn = hex(p, V[i][0]), cn = hex(c, V[i][1]);
        btm_noise *w = i % 2 ? &b : &a, *r = i % 2 ? &a : &b;
        CHECK(btm_noise_write(w, m, p, pn) == (int)cn && !memcmp(m, c, cn));
        if (i) { /* forged message must be rejected and must not disturb the state */
            m[cn - 1] ^= 1; CHECK(btm_noise_read(r, m, cn, out) == -1); m[cn - 1] ^= 1;
        }
        CHECK(btm_noise_read(r, m, cn, out) == (int)pn && !memcmp(out, p, pn));
    }
    CHECK(!memcmp(a.h, hh, 64) && !memcmp(b.h, hh, 64));
    CHECK(!memcmp(a.rs, rsp, 32) && !memcmp(b.rs, isp, 32));
    uint8_t k[2][32], k2[2][32];
    btm_noise_split(&a, k[0], k[1]);
    btm_noise_split(&b, k2[0], k2[1]);
    CHECK(!memcmp(k, k2, 64));
    /* Transport messages alternate, starting with the responder (message 4 of the vector). */
    uint64_t n[2] = {0, 0};
    for (int i = 3; i < 6; i++) {
        uint8_t p[64], c[256], m[256], out[256];
        size_t pn = hex(p, V[i][0]), cn = hex(c, V[i][1]);
        int d = i % 2 ? 1 : 0;
        btm_aead_seal(k[d], n[d], NULL, 0, m, m + pn, p, pn);
        CHECK(pn + 16 == cn && !memcmp(m, c, cn));
        CHECK(btm_aead_open(k[d], n[d], NULL, 0, out, m + pn, m, pn) == 0 && !memcmp(out, p, pn));
        n[d]++;
    }
    puts("noise: all vectors pass");
    return 0;
}
