/* A node as it runs on phones and computers, with the full-size tables of the core. It is built as a library of its own
 * with hidden names, because the core's capacities are fixed when it is compiled and the board uses other ones. */
#pragma once
#include "../../core/include/btm.h"
#ifdef __cplusplus
extern "C" {
#endif
#pragma GCC visibility push(default)
typedef struct {
    btm_node *node;
    btm_id id;
    int up, down, messages, publications, datagrams, positions, offers, delivered, failed, reason, urgent;
    btm_id from;                           /* of the latest message, publication or datagram */
    char text[BTM_PACKET_MAX + 1], topic[BTM_TOPIC_MAX + 1];
    int encrypted;
    btm_position position;
    uint32_t time;                         /* of the latest publication */
    int close;                             /* the core wants to end its only link */
    uint8_t file[40000];
    size_t file_size, file_got;
    int files;                             /* complete ones */
    uint64_t random;
} phone;
extern uint32_t *phone_clock;
void phone_start(phone *p, const char *name, uint8_t number, uint32_t unix_time);
void phone_stop(phone *p);
int phone_send(phone *p, const btm_id *to, const uint8_t *data, size_t len); /* data must stay in place */
int phone_text(phone *p, const btm_id *to, const char *text);
int phone_publish(phone *p, const char *topic, const char *text, const uint8_t *key, int urgent);
int phone_listen(phone *p, const char *pattern, const uint8_t *key);
int phone_datagram(phone *p, const btm_id *to, const uint8_t *data, size_t len);
int phone_hops(phone *p, const btm_id *to); /* devices in between, or -1 if not reachable */
void phone_link(phone *p, int link, int mtu); /* mtu -1: the link is gone */
void phone_receive(phone *p, int link, const uint8_t *frame, size_t len);
size_t phone_next(phone *p, int link, uint8_t *frame);
void phone_tick(phone *p);
#pragma GCC visibility pop
#ifdef __cplusplus
}
#endif
