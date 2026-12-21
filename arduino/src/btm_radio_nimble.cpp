/* Bluetooth on ESP32 through the NimBLE-Arduino library (version 2), as a peripheral.
 * NOT COMPILED FOR AN ESP32 AND NOT TESTED YET: written against the headers of NimBLE-Arduino 2.3.6.
 * NimBLE calls the functions of Events from a thread of its own; step() runs in ours and does the sending. */
#if defined(ARDUINO_ARCH_ESP32)
#include "btm_port.h"
#include <NimBLEDevice.h>

static_assert(BTM_MAX_LINKS <= CONFIG_BT_NIMBLE_MAX_CONNECTIONS, "NimBLE is set up for fewer connections than BTM_MAX_LINKS");

namespace btm_radio {

enum { FREE, SILENT, UP, GONE }; /* SILENT: connected, but has not sent anything yet. GONE: the core does not know yet */
enum { KEEP, CLOSE, SPARE };     /* what the core wants */
static struct { uint8_t state, wish; uint16_t handle; uint32_t since; } conns[BTM_MAX_LINKS];
static NimBLECharacteristic *tx;
static uint32_t visible_at, closed_at;
static bool full;

static uint8_t state_of(int i) { return __atomic_load_n(&conns[i].state, __ATOMIC_ACQUIRE); }
static void set_state(int i, uint8_t s) { __atomic_store_n(&conns[i].state, s, __ATOMIC_RELEASE); }

static struct Events : NimBLEServerCallbacks, NimBLECharacteristicCallbacks {
    void onConnect(NimBLEServer *server, NimBLEConnInfo &info) override {
        for (int i = 0; i < BTM_MAX_LINKS; i++)
            if (state_of(i) == FREE) {
                conns[i].handle = info.getConnHandle();
                conns[i].since = millis();
                set_state(i, SILENT);
                return;
            }
        server->disconnect(info.getConnHandle());
    }
    void onDisconnect(NimBLEServer *, NimBLEConnInfo &info, int) override {
        for (int i = 0; i < BTM_MAX_LINKS; i++) {
            uint8_t s = state_of(i);
            if ((s != SILENT && s != UP) || conns[i].handle != info.getConnHandle()) continue;
            if (s == UP) btm_buffers.inbox.push((uint8_t)(BTM_REC_DOWN | i), NULL, 0);
            set_state(i, s == UP ? GONE : FREE);
        }
    }
    /* A device writes only after it has subscribed to our notifications, so its first frame marks a usable link. */
    void onWrite(NimBLECharacteristic *rx, NimBLEConnInfo &info) override {
        for (int i = 0; i < BTM_MAX_LINKS; i++) {
            uint8_t s = state_of(i);
            if ((s != SILENT && s != UP) || conns[i].handle != info.getConnHandle()) continue;
            if (s == SILENT) {
                int mtu = info.getMTU() - 3;
                if (mtu <= BTM_FRAME_MIN) mtu = 0; /* perhaps not agreed yet: let the core find out */
                uint8_t b[2] = {(uint8_t)mtu, (uint8_t)(mtu >> 8)};
                btm_buffers.inbox.push((uint8_t)(BTM_REC_UP | i), b, 2);
                set_state(i, UP);
            }
            NimBLEAttValue value = rx->getValue();
            if (value.length() <= BTM_RADIO_FRAME)
                btm_buffers.inbox.push((uint8_t)(BTM_REC_FRAME | i), value.data(), value.length(), BTM_INBOX_KEEP);
            return;
        }
    }
} events;

const char *begin() {
    if (!NimBLEDevice::init("")) return "Bluetooth does not start.";
    NimBLEDevice::setMTU(BTM_RADIO_FRAME + 3);
    NimBLEServer *server = NimBLEDevice::createServer();
    server->setCallbacks(&events, false);
    server->advertiseOnDisconnect(false); /* step() does it */
    NimBLEService *service = server->createService(BTM_SERVICE_UUID);
    NimBLECharacteristic *rx = service->createCharacteristic(BTM_RX_UUID, NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_NR, BTM_RADIO_FRAME);
    tx = service->createCharacteristic(BTM_TX_UUID, NIMBLE_PROPERTY::NOTIFY, BTM_RADIO_FRAME);
    if (!rx || !tx) return "Bluetooth has too little memory.";
    rx->setCallbacks(&events);
    if (!service->start()) return "Bluetooth does not accept the mesh service.";
    server->start();
    return NULL;
}

const char *advertise(const char *short_id) {
    NimBLEAdvertising *a = NimBLEDevice::getAdvertising();
    NimBLEDevice::setDeviceName(short_id);
    a->enableScanResponse(true);
    if (!a->addServiceUUID(BTM_SERVICE_UUID) || !a->setName(short_id) || !a->start())
        return "The board cannot make itself visible over Bluetooth.";
    return NULL;
}

bool ready() { return btm_buffers.outbox.room() >= BTM_RADIO_FRAME; }
void send(int link, const uint8_t *frame, size_t len) {
    btm_buffers.outbox.push((uint8_t)link, frame, (uint16_t)(len > BTM_RADIO_FRAME ? BTM_RADIO_FRAME : len));
}
void released(int link) {
    __atomic_store_n(&conns[link].wish, KEEP, __ATOMIC_RELAXED); /* before the number can belong to another device */
    set_state(link, FREE);
}
void close(int link) { __atomic_store_n(&conns[link].wish, CLOSE, __ATOMIC_RELAXED); }
void spare(int link) { __atomic_store_n(&conns[link].wish, SPARE, __ATOMIC_RELAXED); }

void step(uint32_t wait_ms) {
    NimBLEServer *server = NimBLEDevice::getServer();
    static uint8_t frame[BTM_RADIO_FRAME];
    uint8_t link;
    int len;
    while ((len = btm_buffers.outbox.peek(&link, frame)) >= 0) {
        if (state_of(link) == UP) {
            int limit = server->getPeerMTU(conns[link].handle) - 3;
            if (limit > 0 && len > limit) len = limit;
            /* NimBLE has no free buffer: try again in the next round. If the device is gone, state_of() tells soon. */
            if (!tx->notify(frame, (size_t)len, conns[link].handle)) break;
        }
        btm_buffers.outbox.drop();
    }
    int used = 0;
    for (int i = 0; i < BTM_MAX_LINKS; i++) {
        uint8_t s = state_of(i);
        if (s == FREE) continue;
        used++;
        uint32_t age = millis() - conns[i].since;
        uint8_t wish = __atomic_load_n(&conns[i].wish, __ATOMIC_RELAXED);
        /* SILENT for long: not one of us. It may take some seconds until onDisconnect() is called. */
        if ((s == SILENT && age > 30000) || (s == UP && (wish == CLOSE || (wish == SPARE && full && age > 60000)))) {
            if (millis() - closed_at < 5000) continue;
            closed_at = millis();
            server->disconnect(conns[i].handle);
        }
    }
    full = used == BTM_MAX_LINKS;
    if (used < BTM_MAX_LINKS && (int32_t)(millis() - visible_at) >= 0) { /* connecting ends advertising */
        if (!NimBLEDevice::getAdvertising()->isAdvertising()) NimBLEDevice::startAdvertising();
        visible_at = millis() + 1000;
    }
    delay(btm_buffers.outbox.empty() ? wait_ms > 2 ? 2 : wait_ms : 1);
}
}
#endif
