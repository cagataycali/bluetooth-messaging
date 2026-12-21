#include "../include/btm.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define CHECK(c) do { if (!(c)) { printf("FAIL %s:%d %s\n", __func__, __LINE__, #c); exit(1); } } while (0)
static btm_jitter J; static uint8_t O[BTM_STREAM_MAX], F;
static void push(int seq, int flags) {
    uint8_t v[2] = {(uint8_t)seq, (uint8_t)(seq >> 8)};
    btm_stream_packet p = {BTM_CODEC_OPUS, (uint8_t)flags, 7, (uint16_t)seq, v, 2}; btm_jitter_push(&J, &p);
}
static int pop(void) { int r = btm_jitter_pop(&J, O, &F); return r == 2 ? O[0] | O[1] << 8 : r; }
static void format(void) {
    uint8_t d[BTM_STREAM_MAX], b[BTM_STREAM_HEADER + BTM_STREAM_MAX]; memset(d, 5, sizeof d);
    btm_stream_packet p = {BTM_CODEC_H264, BTM_STREAM_KEY | BTM_STREAM_MORE, 0xbeef, 0xfffe, d, BTM_STREAM_MAX}, q;
    int n = btm_stream_encode(&p, b); CHECK(n == 320 && n == BTM_PUBLISH_MAX);
    CHECK(!btm_stream_decode(b, (size_t)n, &q) && q.codec == 2 && q.flags == 12 && q.stream == 0xbeef && q.seq == 0xfffe && q.len == BTM_STREAM_MAX && !memcmp(q.data, d, q.len));
    p.len = BTM_STREAM_MAX + 1; CHECK(btm_stream_encode(&p, b) == BTM_ERR_TOO_BIG);
    CHECK(btm_stream_decode(b, 7, &q) == BTM_ERR_ARG); b[0] = 1; CHECK(btm_stream_decode(b, 20, &q) == BTM_ERR_ARG);
}
static void order(int base) { /* also across the 16-bit wrap */
    btm_jitter_init(&J, 3); CHECK(pop() == BTM_JITTER_WAIT);
    push(base + 1, 0); push(base, BTM_STREAM_START); CHECK(pop() == BTM_JITTER_WAIT); push(base + 2, 0);
    for (int i = 0; i < 3; i++) CHECK(pop() == ((base + i) & 0xffff));
    push(base + 4, 0); push(base + 4, 0); push(base + 5, 0); CHECK(pop() == BTM_JITTER_LOST);
    push(base + 3, 0); /* too late */ CHECK(pop() == ((base + 4) & 0xffff)); CHECK(pop() == ((base + 5) & 0xffff));
    CHECK(pop() == BTM_JITTER_WAIT); push(base + 6, 0); CHECK(pop() == BTM_JITTER_WAIT); /* refills after running dry */
    push(base + 7, BTM_STREAM_END); push(base + 7, BTM_STREAM_END);
    CHECK(pop() == ((base + 6) & 0xffff)); CHECK(pop() == ((base + 7) & 0xffff) && F == BTM_STREAM_END); CHECK(pop() == BTM_JITTER_DONE);
}
static void late(void) { /* after running dry, packets that come too late must not move the buffer back */
    btm_jitter_init(&J, 1); push(0, 0); push(1, 0); push(3, 0); push(4, 0);
    CHECK(pop() == 0 && pop() == 1 && pop() == BTM_JITTER_LOST && pop() == 3 && pop() == 4 && pop() == BTM_JITTER_WAIT);
    push(2, 0); CHECK(pop() == BTM_JITTER_WAIT); push(5, 0); CHECK(pop() == 5 && pop() == BTM_JITTER_WAIT);
    push(8, 0); CHECK(pop() == 8); /* 6 and 7 are gone, and silence was played already */
}
static void outage(void) {
    btm_jitter_init(&J, 2); push(0, 0); push(1, 0); CHECK(pop() == 0); push(500, 0); push(501, 0); CHECK(pop() == 500 && pop() == 501);
    btm_jitter_init(&J, 2); push(9, BTM_STREAM_END); CHECK(pop() == 9 && pop() == BTM_JITTER_DONE); /* one-packet stream */
}
static void fuzz(void) {
    srand(1); btm_jitter_init(&J, 3);
    for (int i = 0; i < 300000; i++) { if (rand() % 2) push(rand() % 3 ? i / 2 + rand() % 40 - 20 : rand(), rand() % 1000 ? 0 : 2); else { int r = pop(); CHECK(r >= -3); } }
}
int main(void) { format(); order(0); order(65533); order(32766); late(); outage(); fuzz(); puts("stream: all tests pass"); return 0; }
