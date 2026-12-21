#include "../include/btm.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define CHECK(c) do { if (!(c)) { printf("FAIL %s:%d %s\n", __FILE__, __LINE__, #c); exit(1); } } while (0)
static void dir(double a, double b, double c, double d, double dist, double tol, double brg) {
    double m, g; btm_direction(a, b, c, d, &m, &g);
    CHECK(fabs(m - dist) <= tol); CHECK(brg < 0 || fabs(g - brg) < 0.5);
}
int main(void) {
    dir(40.7580, -73.9855, 40.7484, -73.9857, 1067, 5, 180.9);    /* Times Square to the Empire State Building */
    dir(41.0082, 28.9784, 39.9334, 32.8597, 349400, 1500, -1);    /* Istanbul to Ankara */
    dir(0, 0, 0, 1, 111195, 5, 90); dir(0, 0, 1, 0, 111195, 5, 0); dir(0, 0, 0, -1, 111195, 5, 270);
    dir(0, 179.9, 0, -179.9, 22239, 5, 90);                       /* across the date line */
    dir(10, 20, 10, 20, 0, 1e-6, -1); dir(0, 0, 0, 180, 20015115, 100, -1);
    double b1; btm_direction(0, 1e-18, 1, 0, NULL, &b1); CHECK(b1 >= 0 && b1 < 360); /* a hair west of north */
    double pts[][2] = {{40.7580123, -73.9855456}, {-33.8568, 151.2153}, {-90, -180}, {90, 180}, {0, 0}};
    for (int i = 0; i < 5; i++) {
        btm_position p = {1, 1, 0, pts[i][0], pts[i][1], 4.7f, 12, -67}, q; uint8_t b[BTM_POSITION_LEN];
        btm_position_encode(&p, b); CHECK(btm_position_decode(b, sizeof b, &q) == 0);
        CHECK(fabs(q.lat - p.lat) < 6e-8 && fabs(q.lon - p.lon) < 6e-8 && fabsf(q.accuracy_m - 4.7f) < 0.1f && q.age_s == 12 && q.rssi == -67 && !q.stop);
    }
    btm_position s = {0}, q; uint8_t b[BTM_POSITION_LEN]; s.stop = 1; btm_position_encode(&s, b);
    CHECK(!btm_position_decode(b, sizeof b, &q) && q.stop && !q.has_position && !q.has_signal);
    CHECK(btm_position_decode(b, 14, &q) == BTM_ERR_ARG); b[0] = 9; CHECK(btm_position_decode(b, 15, &q) == BTM_ERR_ARG);
    memset(b, 0x7f, sizeof b); b[0] = 1; b[1] = 1; CHECK(btm_position_decode(b, 15, &q) == BTM_ERR_ARG); /* latitude 213 */
    CHECK(btm_signal_distance(-59) == 1.0 && btm_signal_distance(-84) > 9.9 && btm_signal_distance(-40) < 0.2);
    puts("find: all tests pass"); return 0;
}
