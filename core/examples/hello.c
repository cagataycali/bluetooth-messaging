/* Two devices in one program: Ada writes to Ben. No Bluetooth. */
#include "btm.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct {
    const char *name;
    btm_node *node;
    int done;
} device;

static uint32_t ms; /* the time in this little world */

static uint32_t now(void *user) {
    (void)user;
    return ms;
}

static void random_bytes(void *user, uint8_t *buf, size_t len) {
    FILE *f = fopen("/dev/urandom", "rb");
    (void)user;
    if (!f || fread(buf, 1, len, f) != len) abort();
    fclose(f);
}

static void on_event(void *user, const btm_event *ev) {
    device *me = user;
    if (ev->type == BTM_EV_PEER_UP) {
        printf("%s sees %s\n", me->name, ev->name);
    } else if (ev->type == BTM_EV_MESSAGE) {
        printf("%s reads: %.*s\n", me->name, (int)ev->len,
               (const char *)ev->data);
    } else if (ev->type == BTM_EV_DELIVERED) {
        printf("%s knows that it has arrived\n", me->name);
        me->done = 1;
    }
}

static void start(device *d) {
    btm_config c;
    memset(&c, 0, sizeof c);
    c.host.user = d; /* comes back in every callback */
    c.host.now = now;
    c.host.random = random_bytes;
    c.host.on_event = on_event;
    random_bytes(NULL, c.seed, sizeof c.seed); /* store it! */
    c.name = d->name;
    c.caps = BTM_CAP_RELAY | BTM_CAP_MEDIA;
    c.unix_time = (uint32_t)time(NULL);
    d->node = malloc(btm_node_size());
    if (!d->node || btm_init(d->node, &c) != BTM_OK) abort();
}

/* This replaces Bluetooth: what a wants to send arrives at b. */
static void carry(device *a, device *b) {
    uint8_t frame[BTM_FRAME_MAX];
    size_t len;
    while ((len = btm_link_next(a->node, 0, frame)) > 0)
        btm_link_rx(b->node, 0, frame, len);
}

int main(void) {
    static const char text[] = "Hello Ben!";
    device ada = {"Ada", NULL, 0}, ben = {"Ben", NULL, 0};
    btm_peer to;

    start(&ada);
    start(&ben);
    btm_link_up(ada.node, 0, 1, 185); /* Ada has connected */
    btm_link_up(ben.node, 0, 0, 185);

    btm_self(ben.node, &to);
    btm_send(ada.node, &to.id, BTM_TEXT, "", "",
             (const uint8_t *)text, strlen(text), 0, NULL);

    for (; !ada.done && ms < 10000; ms += 10) {
        btm_tick(ada.node);
        btm_tick(ben.node);
        carry(&ada, &ben);
        carry(&ben, &ada);
    }
    btm_wipe(ada.node);
    btm_wipe(ben.node);
    free(ada.node);
    free(ben.node);
    return ada.done ? 0 : 1;
}
