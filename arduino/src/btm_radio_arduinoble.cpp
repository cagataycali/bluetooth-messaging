/* Bluetooth through the ArduinoBLE library, as a peripheral: phones and computers find the board and connect to it.
 * The central role is left out on purpose. In ArduinoBLE, connecting and discovering services wait for seconds and use
 * the heap, and messages on the other connections would have to wait for it. */
#if !defined(ARDUINO_ARCH_ESP32)
#include "btm_port.h"
#include <ArduinoBLE.h>
#include <local/BLELocalCharacteristic.h>
#include <utility/ATT.h>
#include <utility/HCI.h>

/* ArduinoBLE sends a notification to every connected device at once, but each neighbour needs its own frames. Sending
 * to one device takes three things that the library keeps private. An explicit template instantiation may name private
 * members, which makes this legal C++, checked by the compiler. Tested with ArduinoBLE 1.4.1 and 2.1.0. */
template <typename Tag, typename Tag::type member> struct Open { friend typename Tag::type open(Tag) { return member; } };
struct PendingPackets { typedef uint8_t HCIClass::*type; friend type open(PendingPackets); };
struct AddressType { typedef uint8_t BLEDevice::*type; friend type open(AddressType); };
struct Address { typedef uint8_t (BLEDevice::*type)[6]; friend type open(Address); };
struct ValueHandle { typedef uint16_t (BLELocalCharacteristic::*type)() const; friend type open(ValueHandle); };
struct Local { typedef BLELocalCharacteristic *(BLECharacteristic::*type)(); friend type open(Local); };
template struct Open<PendingPackets, &HCIClass::_pendingPkt>;
template struct Open<AddressType, &BLEDevice::_addressType>;
template struct Open<Address, &BLEDevice::_address>;
template struct Open<ValueHandle, &BLELocalCharacteristic::valueHandle>;
template struct Open<Local, &BLECharacteristic::local>;

namespace btm_radio {

enum { NO_HANDLE = 0xffff, ATT_NOTIFY = 0x1b };
enum { FREE, SILENT, UP, GONE }; /* SILENT: connected, but has not sent anything yet. GONE: the core does not know yet */
enum { KEEP, CLOSE, SPARE };     /* what the core wants */
static struct { uint8_t state, wish; uint16_t handle; uint32_t since; } conns[BTM_MAX_LINKS];

static BLEService service(BTM_SERVICE_UUID);
static BLECharacteristic rx(BTM_RX_UUID, BLEWrite | BLEWriteWithoutResponse, BTM_RADIO_FRAME);
static BLECharacteristic tx(BTM_TX_UUID, BLENotify, 1); /* never holds a value: see flush() */

static uint8_t packets_max = 1;                 /* buffers of the Bluetooth controller */
static uint16_t tx_handle, surplus = NO_HANDLE; /* surplus: a connection that we have no room for */
static bool visible_wanted, settling, full;
static uint32_t visible_at, settled_at, progress_at, closed_at;
static uint8_t pending_before;
static bool nudged;

static uint8_t &pending() { return HCI.*open(PendingPackets()); }
static uint16_t handle_of(const BLEDevice &d) { return ATT.connectionHandle(d.*open(AddressType()), d.*open(Address())); }
static uint8_t state_of(int i) { return __atomic_load_n(&conns[i].state, __ATOMIC_ACQUIRE); }
static void set_state(int i, uint8_t s) { __atomic_store_n(&conns[i].state, s, __ATOMIC_RELEASE); }

/* ---- Called by ArduinoBLE while it works on received data ---- No Bluetooth commands are allowed in here. */

static void on_connect(BLEDevice d) {
    uint16_t handle = handle_of(d);
    visible_wanted = true; /* connecting ends advertising; step() resumes it if there is room for more */
    visible_at = millis();
    for (int i = 0; i < BTM_MAX_LINKS; i++)
        if (state_of(i) == FREE) {
            conns[i].handle = handle;
            conns[i].since = millis();
            set_state(i, SILENT);
            return;
        }
    surplus = handle;
}

static void on_disconnect(BLEDevice d) {
    uint16_t handle = handle_of(d);
    bool others = false;
    for (int i = 0; i < BTM_MAX_LINKS; i++) {
        uint8_t s = state_of(i);
        if (s != SILENT && s != UP) continue;
        if (conns[i].handle != handle) {
            others = true;
            continue;
        }
        if (s == UP) btm_buffers.inbox.push((uint8_t)(BTM_REC_DOWN | i), NULL, 0);
        set_state(i, s == UP ? GONE : FREE);
    }
    visible_wanted = true;
    visible_at = millis();
    /* The controller forgets what it had not sent to this device, but ArduinoBLE goes on waiting for it, in the end
     * forever. With no other connection nothing can be pending. Otherwise give the others time to finish. */
    if (!others) pending() = 0;
    else if (pending() >= packets_max) pending() = (uint8_t)(packets_max - 1);
    if (!settling) settled_at = millis() + 1000; /* once: if somebody comes and goes all the time, the others still get their turn */
    settling = others;
}

/* A device writes only after it has subscribed to our notifications, so its first frame marks a usable link. (The
 * subscription itself is no use: ArduinoBLE reports it for the first device only.) */
static void on_write(BLEDevice d, BLECharacteristic) {
    uint16_t handle = handle_of(d);
    for (int i = 0; i < BTM_MAX_LINKS; i++) {
        if (conns[i].handle != handle) continue;
        if (state_of(i) == SILENT) {
            int mtu = ATT.mtu(handle) - 3;
            if (mtu <= BTM_FRAME_MIN) mtu = 0; /* perhaps not agreed yet: let the core find out */
            uint8_t b[2] = {(uint8_t)mtu, (uint8_t)(mtu >> 8)};
            btm_buffers.inbox.push((uint8_t)(BTM_REC_UP | i), b, 2);
            set_state(i, UP);
        }
        if (state_of(i) == UP) btm_buffers.inbox.push((uint8_t)(BTM_REC_FRAME | i), rx.value(), (uint16_t)rx.valueLength(), BTM_INBOX_KEEP);
        return;
    }
}

/* ---- Work ---- */

const char *begin() {
    if (!BLE.begin()) return "Bluetooth does not start.";
    uint16_t size;
    if (HCI.readLeBufferSize(size, packets_max) || !packets_max) return "The Bluetooth controller does not answer.";
    if (size > BTM_RADIO_FRAME + 3 + 4) ATT.setMaxMtu(BTM_RADIO_FRAME + 3); /* ArduinoBLE cannot handle longer packets */
    BLE.setPairable(false); /* not needed, and answering requests for it takes a lot of stack */
    service.addCharacteristic(rx);
    service.addCharacteristic(tx);
    BLE.addService(service);
    tx_handle = ((tx.*open(Local()))()->*open(ValueHandle()))();
    rx.setEventHandler(BLEWritten, on_write);
    BLE.setEventHandler(BLEConnected, on_connect);
    BLE.setEventHandler(BLEDisconnected, on_disconnect);
    return NULL;
}

const char *advertise(const char *short_id) {
    BLE.setDeviceName(short_id);
    if (!BLE.setAdvertisedService(service) || !BLE.setLocalName(short_id) || !BLE.advertise())
        return "The board cannot make itself visible over Bluetooth.";
    return NULL;
}

bool ready() { return btm_buffers.outbox.room() >= BTM_RADIO_FRAME; }
void send(int link, const uint8_t *frame, size_t len) { /* longer frames are the core's attempts to find the limit */
    btm_buffers.outbox.push((uint8_t)link, frame, (uint16_t)(len > BTM_RADIO_FRAME ? BTM_RADIO_FRAME : len));
}
void released(int link) {
    __atomic_store_n(&conns[link].wish, KEEP, __ATOMIC_RELAXED); /* before the number can belong to another device */
    set_state(link, FREE);
}
void close(int link) { __atomic_store_n(&conns[link].wish, CLOSE, __ATOMIC_RELAXED); }
void spare(int link) { __atomic_store_n(&conns[link].wish, SPARE, __ATOMIC_RELAXED); }

__attribute__((noinline)) static void flush() { /* noinline: its buffer must not take stack during BLE.poll() */
    if (settling) {
        if (pending() && (int32_t)(millis() - settled_at) < 0) return;
        settling = false;
        pending() = 0;
    }
    /* Reports of sent packets can get lost. So after 1.5 s without any, send one frame in spite of it, using the spare
     * buffer, and after 10 s take it that all buffers are free. */
    uint32_t waited = millis() - progress_at;
    if (waited > 10000) pending() = 0;
    if (pending() < pending_before || !pending()) {
        progress_at = millis();
        nudged = false;
    } else if (waited > 1500 && !nudged) {
        nudged = true;
        pending()--;
    }

    uint8_t pdu[3 + BTM_RADIO_FRAME], link;
    int len;
    while ((len = btm_buffers.outbox.peek(&link, pdu + 3)) >= 0) {
        if (state_of(link) == UP) {
            /* Keep one buffer free for ArduinoBLE's own answers, so that it does not have to wait either. */
            if (pending() >= (packets_max > 1 ? packets_max - 1 : 1)) break;
            int limit = ATT.mtu(conns[link].handle) - 3;
            if (len > limit) len = limit;
            pdu[0] = ATT_NOTIFY;
            pdu[1] = (uint8_t)tx_handle;
            pdu[2] = (uint8_t)(tx_handle >> 8);
            HCI.sendAclPkt(conns[link].handle, ATT_CID, (uint8_t)(len + 3), pdu);
        }
        btm_buffers.outbox.drop();
    }
    pending_before = pending();
}

void step(uint32_t wait_ms) {
    BLE.poll(wait_ms);
    flush();
    int used = 0;
    for (int i = 0; i < BTM_MAX_LINKS; i++) {
        uint8_t s = state_of(i);
        if (s == FREE) continue;
        used++;
        uint32_t age = millis() - conns[i].since;
        uint8_t wish = __atomic_load_n(&conns[i].wish, __ATOMIC_RELAXED);
        /* SILENT for long: not one of us. It may take some seconds until on_disconnect() is called. */
        if ((s == SILENT && age > 30000) || (s == UP && (wish == CLOSE || (wish == SPARE && full && age > 60000)))) {
            if (millis() - closed_at < 5000) continue;
            closed_at = millis();
            HCI.disconnect(conns[i].handle);
        }
    }
    full = used == BTM_MAX_LINKS;
    if (surplus != NO_HANDLE) {
        uint16_t h = surplus;
        surplus = NO_HANDLE;
        HCI.disconnect(h);
    }
    if (visible_wanted && used < BTM_MAX_LINKS && (int32_t)(millis() - visible_at) >= 0) {
        visible_wanted = !BLE.advertise();
        visible_at = millis() + 5000;
    }
}
}
#endif
