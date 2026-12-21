#include "air.h"
#include <ArduinoBLE.h>
#include <deque>
#include <utility/ATT.h>
#include <utility/HCI.h>
#include <vector>

typedef std::vector<uint8_t> bytes;
enum { CONNECTIONS = 8, PACKETS = 4, TO_BOARD = 32 };
struct Link {
    bool used, gone, reported_gone, announced, stalled;
    int mtu;
    uint8_t address[6];
    std::deque<bytes> held, air, written; /* in the controller, at the device, on the way to the board */
    int handle(int i) const { return 0x40 + i; }
};
static Link links[CONNECTIONS];
static bool advertising, enabled, unseen;
static int completed;
static BLELocalCharacteristic *rx;
static uint16_t tx_handle;

BLELocalDevice BLE;
static ATTClass att;
static HCIClass hci;
ATTClass &ATT = att;
HCIClass &HCI = hci;
struct Controller {
    static uint8_t &pending() { return hci._pendingPkt; }
    static uint8_t &max() { return hci._maxPkt; }
};
static void stop(const char *why) { printf("FAIL shim: %s (t=%u)\n", why, sim_time); exit(1); }

/* ---- The library side ---- */
uint16_t ATTClass::connectionHandle(uint8_t, const uint8_t address[6]) const {
    for (int i = 0; i < CONNECTIONS; i++)
        if (links[i].used && !links[i].reported_gone && !memcmp(links[i].address, address, 6)) return (uint16_t)links[i].handle(i);
    return 0xffff;
}
uint16_t ATTClass::mtu(uint16_t handle) const {
    int i = handle - 0x40;
    if (i < 0 || i >= CONNECTIONS || !links[i].used) return 23;
    return (uint16_t)(links[i].mtu < max ? links[i].mtu : max);
}
int HCIClass::readLeBufferSize(uint16_t &size, uint8_t &packets) {
    size = 255;
    packets = _maxPkt = PACKETS;
    att.setMaxMtu(size - 9);
    return 0;
}
int HCIClass::sendAclPkt(uint16_t handle, uint8_t cid, uint8_t len, void *data) {
    if (_pendingPkt >= _maxPkt) stop("the real library would wait here, perhaps forever");
    int i = handle - 0x40;
    const uint8_t *d = (const uint8_t *)data;
    if (cid != ATT_CID || len < 4 || d[0] != 0x1b || (d[1] | d[2] << 8) != tx_handle) stop("not a notification of our characteristic");
    if (i < 0 || i >= CONNECTIONS || !links[i].used || links[i].reported_gone) stop("sent to a device that is not connected");
    if (len > att.mtu(handle)) stop("longer than the agreed limit");
    _pendingPkt++;
    if (!links[i].gone) links[i].held.push_back(bytes(d + 3, d + len));
    return 0;
}
int HCIClass::disconnect(uint16_t handle) { air_disconnect(handle - 0x40); return 0; }
void BLELocalDevice::addService(BLEService &s) {
    for (int i = 0; i < s.count; i++) s.chars[i]->handle = (uint16_t)(11 + 3 * i);
    rx = s.chars[0];
    tx_handle = s.chars[1]->handle;
}
int BLELocalDevice::advertise() { return advertising = enabled = true; }
void BLELocalDevice::poll(unsigned long) {
    if (completed) { /* handleNumCompPkts */
        uint8_t &p = Controller::pending();
        p = p > completed ? (uint8_t)(p - completed) : 0;
        completed = 0;
    }
    for (int i = 0; i < CONNECTIONS; i++) {
        Link &l = links[i];
        if (!l.used) continue;
        BLEDevice d(0, l.address);
        if (!l.announced) {
            l.announced = true;
            handlers[BLEConnected](d);
        }
        for (; !l.written.empty(); l.written.pop_front()) {
            const bytes &w = l.written.front();
            rx->length = (int)w.size() < rx->size ? (int)w.size() : rx->size;
            memcpy(rx->value, w.data(), (size_t)rx->length);
            rx->written(d, BLECharacteristic(rx));
        }
        if (l.gone) {
            handlers[BLEDisconnected](d); /* the count of pending packets stays as it was */
            l.reported_gone = true;
            l = Link();
            if (enabled) advertising = true;
        }
    }
}

/* ---- The air side ---- */
int air_connect(int mtu) {
    if (!advertising) return -1;
    for (int i = 0; i < CONNECTIONS; i++) {
        if (links[i].used) continue;
        static uint8_t serial;
        links[i] = Link();
        links[i].used = true;
        links[i].mtu = mtu;
        links[i].address[0] = ++serial;
        advertising = false; /* as a real controller does */
        return i;
    }
    return -1;
}
void air_disconnect(int c) {
    links[c].gone = true;
    links[c].held.clear();
}
bool air_connected(int c) { return links[c].used && !links[c].gone; }
int air_payload(int c) { return att.mtu((uint16_t)(0x40 + c)) - 3; }
bool air_visible() { return advertising; }
const char *air_name() { return BLE.name; }
void air_write(int c, const uint8_t *f, size_t len) {
    if (!air_connected(c) || links[c].written.size() >= TO_BOARD) return;
    if ((int)len > air_payload(c)) stop("the device wrote more than the limit");
    links[c].written.push_back(bytes(f, f + len));
}
int air_read(int c, uint8_t *f) {
    if (links[c].air.empty()) return 0;
    bytes b = links[c].air.front();
    links[c].air.pop_front();
    memcpy(f, b.data(), b.size());
    return (int)b.size();
}
void air_event() {
    for (Link &l : links) {
        if (!l.used || l.gone || l.stalled) continue;
        for (int n = 0; n < 4 && !l.held.empty(); n++) {
            l.air.push_back(l.held.front());
            l.held.pop_front();
            if (!unseen) completed++;
        }
    }
}
void air_stall(int c, bool on) { links[c].stalled = on; }
void air_unseen(bool on) { unseen = on; }
