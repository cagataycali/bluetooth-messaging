#include "btm_noise.h"
#include "monocypher/monocypher.h"
#include <string.h>

static const uint8_t PROTOCOL[] = "Noise_XX_25519_ChaChaPoly_BLAKE2b";

static void hash2(uint8_t out[64], const uint8_t *a, size_t alen, const uint8_t *b, size_t blen) {
    crypto_blake2b_ctx c;
    crypto_blake2b_init(&c, 64);
    crypto_blake2b_update(&c, a, alen);
    if (blen) crypto_blake2b_update(&c, b, blen);
    crypto_blake2b_final(&c, out);
}

/* HMAC-BLAKE2b as Noise requires (not BLAKE2b's own keyed mode). Keys are <= 64 bytes. */
static void hmac(uint8_t out[64], const uint8_t key[64], const uint8_t *a, size_t alen, uint8_t tail,
                 int has_tail) {
    uint8_t pad[128], inner[64];
    crypto_blake2b_ctx c;
    memset(pad, 0x36, sizeof pad);
    for (int i = 0; i < 64; i++) pad[i] ^= key[i];
    crypto_blake2b_init(&c, 64);
    crypto_blake2b_update(&c, pad, sizeof pad);
    if (alen) crypto_blake2b_update(&c, a, alen);
    if (has_tail) crypto_blake2b_update(&c, &tail, 1);
    crypto_blake2b_final(&c, inner);
    for (size_t i = 0; i < sizeof pad; i++) pad[i] ^= 0x36 ^ 0x5c;
    hash2(out, pad, sizeof pad, inner, sizeof inner);
    crypto_wipe(pad, sizeof pad);
    crypto_wipe(inner, sizeof inner);
}

static void hkdf2(const uint8_t ck[64], const uint8_t *ikm, size_t len, uint8_t o1[64], uint8_t o2[64]) {
    uint8_t temp[64];
    hmac(temp, ck, ikm, len, 0, 0);
    hmac(o1, temp, NULL, 0, 1, 1);
    hmac(o2, temp, o1, 64, 2, 1);
    crypto_wipe(temp, sizeof temp);
}

static void nonce96(uint8_t out[12], uint64_t n) {
    memset(out, 0, 4);
    for (int i = 0; i < 8; i++) out[4 + i] = (uint8_t)(n >> (8 * i));
}

void btm_aead_seal(const uint8_t k[32], uint64_t n, const uint8_t *ad, size_t ad_len, uint8_t *ct,
                   uint8_t mac[16], const uint8_t *pt, size_t len) {
    crypto_aead_ctx c;
    uint8_t nonce[12];
    nonce96(nonce, n);
    crypto_aead_init_ietf(&c, k, nonce);
    crypto_aead_write(&c, ct, mac, ad, ad_len, pt, len);
    crypto_wipe(&c, sizeof c);
}

int btm_aead_open(const uint8_t k[32], uint64_t n, const uint8_t *ad, size_t ad_len, uint8_t *pt,
                  const uint8_t mac[16], const uint8_t *ct, size_t len) {
    crypto_aead_ctx c;
    uint8_t nonce[12];
    nonce96(nonce, n);
    crypto_aead_init_ietf(&c, k, nonce);
    int r = crypto_aead_read(&c, pt, mac, ad, ad_len, ct, len);
    crypto_wipe(&c, sizeof c);
    return r;
}

static void mix_hash(btm_noise *s, const uint8_t *d, size_t len) { hash2(s->h, s->h, 64, d, len); }

static int mix_dh(btm_noise *s, const uint8_t sk[32], const uint8_t pk[32]) {
    static const uint8_t zero[32] = {0};
    uint8_t dh[32], tk[64], ck[64];
    crypto_x25519(dh, sk, pk);
    int ok = crypto_verify32(dh, zero) != 0; /* reject low-order points */
    hkdf2(s->ck, dh, 32, ck, tk);
    memcpy(s->ck, ck, 64);
    memcpy(s->k, tk, 32);
    s->has_k = 1;
    s->n = 0;
    crypto_wipe(dh, sizeof dh);
    crypto_wipe(tk, sizeof tk);
    crypto_wipe(ck, sizeof ck);
    return ok ? 0 : -1;
}

static size_t enc_hash(btm_noise *s, uint8_t *out, const uint8_t *pt, size_t len) {
    if (!s->has_k) {
        if (len) memmove(out, pt, len);
        mix_hash(s, out, len);
        return len;
    }
    btm_aead_seal(s->k, s->n++, s->h, 64, out, out + len, pt, len);
    mix_hash(s, out, len + 16);
    return len + 16;
}

static int dec_hash(btm_noise *s, uint8_t *out, const uint8_t *ct, size_t len) {
    if (!s->has_k) {
        if (len) memmove(out, ct, len);
        mix_hash(s, ct, len);
        return (int)len;
    }
    if (len < 16) return -1;
    uint8_t h[64];
    memcpy(h, s->h, 64);
    mix_hash(s, ct, len); /* before decrypting, so out may alias ct */
    if (btm_aead_open(s->k, s->n++, h, 64, out, ct + len - 16, ct, len - 16)) return -1;
    return (int)len - 16;
}

void btm_noise_init(btm_noise *s, int initiator, const uint8_t *prologue, size_t plen,
                    const uint8_t s_sk[32], const uint8_t s_pk[32], const uint8_t e_sk[32]) {
    memset(s, 0, sizeof *s);
    memcpy(s->h, PROTOCOL, sizeof PROTOCOL - 1);
    memcpy(s->ck, s->h, 64);
    mix_hash(s, prologue, plen);
    memcpy(s->s_sk, s_sk, 32);
    memcpy(s->s_pk, s_pk, 32);
    memcpy(s->e_sk, e_sk, 32);
    crypto_x25519_public_key(s->e_pk, e_sk);
    s->initiator = initiator ? 1 : 0;
}

int btm_noise_write(btm_noise *s, uint8_t *out, const uint8_t *payload, size_t plen) {
    uint8_t *p = out;
    if (s->step > 2 || (s->step % 2 == 0) != (s->initiator == 1)) return -1;
    if (s->step < 2) { /* e */
        memcpy(p, s->e_pk, 32);
        mix_hash(s, s->e_pk, 32);
        p += 32;
    }
    if (s->step == 1) { /* ee, s, es */
        if (mix_dh(s, s->e_sk, s->re)) return -1;
        p += enc_hash(s, p, s->s_pk, 32);
        if (mix_dh(s, s->s_sk, s->re)) return -1;
    } else if (s->step == 2) { /* s, se */
        p += enc_hash(s, p, s->s_pk, 32);
        if (mix_dh(s, s->s_sk, s->re)) return -1;
    }
    p += enc_hash(s, p, payload, plen);
    s->step++;
    return (int)(p - out);
}

static int read_inner(btm_noise *s, const uint8_t *m, size_t len, uint8_t *payload) {
    if (s->step > 2 || (s->step % 2 == 0) == (s->initiator == 1)) return -1;
    if (s->step < 2) {
        if (len < 32) return -1;
        memcpy(s->re, m, 32);
        mix_hash(s, m, 32);
        m += 32;
        len -= 32;
    }
    if (s->step > 0) {
        if (s->step == 1 && mix_dh(s, s->e_sk, s->re)) return -1;
        if (len < 48 || dec_hash(s, s->rs, m, 48) != 32) return -1;
        m += 48;
        len -= 48;
        if (mix_dh(s, s->e_sk, s->rs)) return -1;
    }
    int r = dec_hash(s, payload, m, len);
    if (r >= 0) s->step++;
    return r;
}

int btm_noise_read(btm_noise *s, const uint8_t *msg, size_t len, uint8_t *payload) {
    btm_noise t = *s;
    int r = read_inner(&t, msg, len, payload);
    if (r >= 0) *s = t;
    crypto_wipe(&t, sizeof t);
    return r;
}

void btm_noise_split(btm_noise *s, uint8_t k1[32], uint8_t k2[32]) {
    uint8_t a[64], b[64];
    hkdf2(s->ck, NULL, 0, a, b);
    memcpy(k1, a, 32);
    memcpy(k2, b, 32);
    crypto_wipe(a, sizeof a);
    crypto_wipe(b, sizeof b);
}
