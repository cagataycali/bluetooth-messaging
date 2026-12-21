#include "phone.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
uint32_t *phone_clock;

static void randomness(void *user, uint8_t *b, size_t len) { /* repeatable, so that a failure can be repeated */
    phone *p = user;
    while (len--) {
        p->random ^= p->random << 13;
        p->random ^= p->random >> 7;
        p->random ^= p->random << 17;
        *b++ = (uint8_t)(p->random >> 24);
    }
}
static uint32_t now(void *user) { (void)user; return *phone_clock; }
static void event(void *user, const btm_event *e) {
    phone *p = user;
    if (e->type == BTM_EV_MESSAGE || e->type == BTM_EV_PUBLISH || e->type == BTM_EV_DATAGRAM) {
        p->from = e->peer;
        snprintf(p->text, sizeof p->text, "%.*s", (int)e->len, (const char *)e->data);
    }
    switch (e->type) {
    case BTM_EV_PEER_UP: p->up++; break;
    case BTM_EV_PEER_DOWN: p->down++; break;
    case BTM_EV_MESSAGE: p->messages++; break;
    case BTM_EV_PUBLISH:
        p->publications++;
        p->encrypted = e->encrypted;
        p->urgent += e->urgent;
        p->time = e->time;
        snprintf(p->topic, sizeof p->topic, "%s", e->topic);
        break;
    case BTM_EV_DATAGRAM:
        p->datagrams++;
        if (btm_position_decode(e->data, e->len, &p->position) == BTM_OK) p->positions++;
        break;
    case BTM_EV_OFFER: p->offers++; p->file_size = (size_t)e->size; p->file_got = 0; break;
    case BTM_EV_CHUNK:
        if (e->offset + e->len > sizeof p->file) abort();
        memcpy(p->file + e->offset, e->data, e->len);
        p->file_got += e->len;
        break;
    case BTM_EV_RECEIVED: p->files += p->file_got == p->file_size; break;
    case BTM_EV_DELIVERED: p->delivered++; break;
    case BTM_EV_FAILED: p->failed++; p->reason = e->reason; break;
    case BTM_EV_LINK_CLOSE: p->close = 1; break;
    default: break;
    }
}
void phone_start(phone *p, const char *name, uint8_t number, uint32_t unix_time) {
    btm_config c;
    btm_peer self;
    memset(p, 0, sizeof *p);
    memset(&c, 0, sizeof c);
    p->random = 88172645463325252ull + number;
    p->node = malloc(btm_node_size());
    c.host.user = p;
    c.host.random = randomness;
    c.host.now = now;
    c.host.on_event = event;
    memset(c.seed, number, sizeof c.seed);
    c.name = name;
    c.caps = BTM_CAP_RELAY | BTM_CAP_MEDIA;
    c.auto_accept = sizeof p->file;
    c.unix_time = unix_time;
    if (!p->node || btm_init(p->node, &c)) abort();
    btm_self(p->node, &self);
    p->id = self.id;
}
void phone_stop(phone *p) { free(p->node); p->node = NULL; }
int phone_send(phone *p, const btm_id *to, const uint8_t *data, size_t len) {
    return btm_send(p->node, to, BTM_TEXT, "text/plain", "", data, len, 0, NULL);
}
int phone_text(phone *p, const btm_id *to, const char *text) { return phone_send(p, to, (const uint8_t *)text, strlen(text)); }
int phone_publish(phone *p, const char *topic, const char *text, const uint8_t *key, int urgent) {
    return btm_publish_flags(p->node, topic, (const uint8_t *)text, strlen(text), key, urgent ? BTM_URGENT : 0);
}
int phone_listen(phone *p, const char *pattern, const uint8_t *key) {
    int r = key ? btm_add_channel(p->node, key) : BTM_OK;
    return r ? r : btm_subscribe(p->node, pattern);
}
int phone_datagram(phone *p, const btm_id *to, const uint8_t *data, size_t len) { return btm_datagram(p->node, to, data, len, 0); }
int phone_hops(phone *p, const btm_id *to) {
    btm_peer peer;
    return btm_peer_get(p->node, to, &peer) == BTM_OK ? peer.hops : -1;
}
void phone_link(phone *p, int link, int mtu) {
    if (mtu < 0) btm_link_down(p->node, link);
    else if (btm_link_up(p->node, link, 1, mtu)) abort();
}
void phone_receive(phone *p, int link, const uint8_t *frame, size_t len) { btm_link_rx(p->node, link, frame, len); }
size_t phone_next(phone *p, int link, uint8_t *frame) { return btm_link_next(p->node, link, frame); }
void phone_tick(phone *p) { btm_tick(p->node); }
