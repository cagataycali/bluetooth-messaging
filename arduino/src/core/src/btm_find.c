/* Positions, distance and bearing for finding a peer. */
#include "../include/btm.h"
#include <math.h>
#include <string.h>

#define TYPE_POSITION 1
#define RAD 0.017453292519943295

static void put32(uint8_t *p, int32_t s) {
    uint32_t v = (uint32_t)s;
    for (int i = 0; i < 4; i++) p[i] = (uint8_t)(v >> (8 * i));
}
static int32_t get32(const uint8_t *p) {
    uint32_t v = (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
    return v > 0x7fffffffu ? (int32_t)(v - 0x80000000u) + INT32_MIN : (int32_t)v;
}

void btm_position_encode(const btm_position *p, uint8_t o[BTM_POSITION_LEN]) {
    memset(o, 0, BTM_POSITION_LEN);
    o[0] = TYPE_POSITION;
    if (p->stop) { o[1] = 4; return; }
    if (p->has_position && fabs(p->lat) <= 90 && fabs(p->lon) <= 180) {
        double acc = p->accuracy_m >= 0 ? p->accuracy_m * 10.0 : 65535;
        uint16_t a = (uint16_t)(acc > 65535 ? 65535 : acc);
        o[1] |= 1;
        put32(o + 2, (int32_t)floor(p->lat * 1e7 + 0.5));
        put32(o + 6, (int32_t)floor(p->lon * 1e7 + 0.5));
        o[10] = (uint8_t)a;
        o[11] = (uint8_t)(a >> 8);
        o[12] = (uint8_t)p->age_s;
        o[13] = (uint8_t)(p->age_s >> 8);
    }
    if (p->has_signal) {
        o[1] |= 2;
        o[14] = (uint8_t)p->rssi;
    }
}

int btm_position_decode(const uint8_t *d, size_t len, btm_position *o) {
    memset(o, 0, sizeof *o);
    if (!d || len < BTM_POSITION_LEN || d[0] != TYPE_POSITION) return BTM_ERR_ARG;
    o->stop = (d[1] & 4) != 0;
    if (d[1] & 1) {
        o->lat = get32(d + 2) / 1e7;
        o->lon = get32(d + 6) / 1e7;
        if (fabs(o->lat) > 90 || fabs(o->lon) > 180) return BTM_ERR_ARG;
        o->has_position = 1;
        o->accuracy_m = (float)(d[10] | d[11] << 8) / 10.0f;
        o->age_s = (uint16_t)(d[12] | d[13] << 8);
    }
    if (d[1] & 2) {
        o->has_signal = 1;
        o->rssi = (int8_t)(d[14] > 127 ? d[14] - 256 : d[14]);
    }
    return BTM_OK;
}

void btm_direction(double lat1, double lon1, double lat2, double lon2, double *dist, double *bearing) {
    double a1 = lat1 * RAD, a2 = lat2 * RAD, dl = (lon2 - lon1) * RAD;
    double s1 = sin((a2 - a1) / 2), s2 = sin(dl / 2), h = s1 * s1 + cos(a1) * cos(a2) * s2 * s2;
    if (dist) *dist = 2 * 6371008.8 * asin(h > 1 ? 1 : sqrt(h));
    if (bearing) {
        double b = atan2(sin(dl) * cos(a2), cos(a1) * sin(a2) - sin(a1) * cos(a2) * cos(dl)) / RAD;
        if (b < 0) b += 360;
        *bearing = b < 360 ? b : 0; /* a tiny negative angle rounds up to 360 */
    }
}

double btm_signal_distance(int rssi) { return pow(10.0, (-59 - rssi) / 25.0); } /* -59 dBm at 1 m, path loss 2.5 */
