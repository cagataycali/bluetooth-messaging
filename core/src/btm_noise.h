/* Noise_XX_25519_ChaChaPoly_BLAKE2b (noiseprotocol.org, revision 34).
 * Verified against the cacophony test vectors in core/tests/test_noise.c. */
#ifndef BTM_NOISE_H
#define BTM_NOISE_H
#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint8_t ck[64], h[64], k[32];
    uint8_t s_sk[32], s_pk[32];   /* our static key */
    uint8_t e_sk[32], e_pk[32];   /* our ephemeral key */
    uint8_t rs[32], re[32];       /* remote static and ephemeral */
    uint8_t n, has_k, initiator, step;
} btm_noise;

/* e_sk must be fresh randomness for every handshake. */
void btm_noise_init(btm_noise *s, int initiator, const uint8_t *prologue, size_t prologue_len,
                    const uint8_t s_sk[32], const uint8_t s_pk[32], const uint8_t e_sk[32]);

/* Write the next handshake message. Returns its length, or -1 if it is not our turn.
 * out needs room for payload_len + 96 bytes. */
int btm_noise_write(btm_noise *s, uint8_t *out, const uint8_t *payload, size_t payload_len);

/* Read the next handshake message. Returns the payload length or -1. The state
 * is unchanged on failure, so a forged message cannot break a handshake. */
int btm_noise_read(btm_noise *s, const uint8_t *msg, size_t len, uint8_t *payload);

/* After the third message: k1 is initiator->responder, k2 is responder->initiator. */
void btm_noise_split(btm_noise *s, uint8_t k1[32], uint8_t k2[32]);

/* ChaCha20-Poly1305 with the Noise nonce layout. In-place use is fine. */
void btm_aead_seal(const uint8_t k[32], uint64_t n, const uint8_t *ad, size_t ad_len,
                   uint8_t *ct, uint8_t mac[16], const uint8_t *pt, size_t len);
int btm_aead_open(const uint8_t k[32], uint64_t n, const uint8_t *ad, size_t ad_len,
                  uint8_t *pt, const uint8_t mac[16], const uint8_t *ct, size_t len);
#endif
