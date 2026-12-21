/* What the C compiler made of the structs that core.rs repeats by hand. Node::new compares them, so a change in
 * btm.h that core.rs does not follow stops the program at once instead of corrupting memory. */
#include "btm.h"

void btm_rs_layout(size_t out[16]) {
    out[0] = sizeof(btm_event);
    out[1] = offsetof(btm_event, size);
    out[2] = offsetof(btm_event, topic);
    out[3] = offsetof(btm_event, channel_key);
    out[4] = offsetof(btm_event, version);
    out[5] = sizeof(btm_config);
    out[6] = offsetof(btm_config, seed);
    out[7] = offsetof(btm_config, unix_time);
    out[8] = sizeof(btm_peer);
    out[9] = offsetof(btm_peer, age_ms);
    out[10] = sizeof(btm_stats);
    out[11] = sizeof(btm_position);
    out[12] = offsetof(btm_position, rssi);
    out[13] = BTM_MAX_LINKS;
    out[14] = BTM_MAX_PEERS;
    out[15] = BTM_EV_PASSED;
}
