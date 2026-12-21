/* Live stream packets and the jitter buffer. */
#include "../include/btm.h"
#include <string.h>

#define TYPE_STREAM 2
#define SLOTS BTM_JITTER_SLOTS

int btm_stream_encode(const btm_stream_packet *p, uint8_t *o) {
    if (p->len > BTM_STREAM_MAX) return BTM_ERR_TOO_BIG;
    o[0] = TYPE_STREAM;
    o[1] = p->codec;
    o[2] = p->flags;
    o[3] = 0;
    o[4] = (uint8_t)p->stream;
    o[5] = (uint8_t)(p->stream >> 8);
    o[6] = (uint8_t)p->seq;
    o[7] = (uint8_t)(p->seq >> 8);
    if (p->len) memcpy(o + BTM_STREAM_HEADER, p->data, p->len);
    return (int)(BTM_STREAM_HEADER + p->len);
}

int btm_stream_decode(const uint8_t *d, size_t len, btm_stream_packet *o) {
    memset(o, 0, sizeof *o);
    if (!d || len < BTM_STREAM_HEADER || len > BTM_STREAM_HEADER + BTM_STREAM_MAX || d[0] != TYPE_STREAM) return BTM_ERR_ARG;
    o->codec = d[1];
    o->flags = d[2];
    o->stream = (uint16_t)(d[4] | d[5] << 8);
    o->seq = (uint16_t)(d[6] | d[7] << 8);
    o->data = d + BTM_STREAM_HEADER;
    o->len = (uint32_t)(len - BTM_STREAM_HEADER);
    return BTM_OK;
}

void btm_jitter_init(btm_jitter *j, int depth) {
    memset(j, 0, sizeof *j);
    j->depth = (uint8_t)(depth < 1 ? 1 : depth > SLOTS / 2 ? SLOTS / 2 : depth);
}

static int held(const btm_jitter *j) {
    int c = 0;
    for (int i = 0; i < SLOTS; i++) c += j->have[i];
    return c;
}

void btm_jitter_push(btm_jitter *j, const btm_stream_packet *p) {
    if (p->len > BTM_STREAM_MAX) return;
    if (!j->started) {
        j->started = 1;
        j->next = j->highest = p->seq;
    }
    int16_t ahead = (int16_t)(p->seq - j->next);
    if (ahead < 0) {
        /* Before playing starts an earlier packet may still arrive and moves the start back. Afterwards
         * what comes too late is dropped, also while the buffer is refilling. */
        if (j->started > 1 || (int16_t)(j->highest - p->seq) >= SLOTS) return;
        j->next = p->seq;
        ahead = 0;
    }
    if (ahead >= SLOTS) { /* far ahead, e.g. after an outage: jump to the present */
        memset(j->have, 0, sizeof j->have);
        j->next = j->highest = p->seq;
        j->playing = 0;
    }
    int i = p->seq % SLOTS;
    if (j->have[i]) return;
    j->have[i] = 1;
    j->flags[i] = p->flags;
    j->len[i] = (uint16_t)p->len;
    if (p->len) memcpy(j->data[i], p->data, p->len);
    if ((int16_t)(p->seq - j->highest) > 0) j->highest = p->seq;
    if (p->flags & BTM_STREAM_END) j->ended = 1;
}

int btm_jitter_pop(btm_jitter *j, uint8_t *out, uint8_t *flags) {
    int n = held(j);
    if (flags) *flags = 0;
    if (!n) {
        if (j->ended) return BTM_JITTER_DONE;
        j->playing = 0; /* ran dry: collect again, so that a slower path gets a longer buffer */
        return BTM_JITTER_WAIT;
    }
    if (!j->playing) {
        if (n < j->depth && !j->ended) return BTM_JITTER_WAIT;
        j->playing = 1;
        j->started = 2;
        while (!j->have[j->next % SLOTS]) j->next++; /* silence was played already, so do not conceal as well */
    }
    int i = j->next % SLOTS;
    j->next++;
    if (!j->have[i]) return BTM_JITTER_LOST;
    j->have[i] = 0;
    if (flags) *flags = j->flags[i];
    if (j->len[i]) memcpy(out, j->data[i], j->len[i]);
    return j->len[i];
}
