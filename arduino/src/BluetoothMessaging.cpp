#include "BluetoothMessaging.h"
#include "btm_port.h"
#include <string.h>

extern "C" btm_node *btm_the_node(void); /* added to btm.c by sync.sh */

static BluetoothMessaging *owner; /* the object that runs the only node */

/* ---- Start ---- */

static_assert(BTM_MAX_RX == 1, "there is one buffer for messages that come in pieces");

bool BluetoothMessaging::begin(const char *name, uint16_t capabilities, uint32_t unix_time) {
    if (_running) return true;
    if (owner && owner != this) {
        _error = "There can be only one BluetoothMessaging object.";
        return false;
    }
    btm_config c = {};
    _error = btm_platform::prepare_memory();
    /* Bluetooth before the identity: the ESP32's generator is only random while the radio is on. */
    if (!_error) _error = btm_radio::begin();
    if (!_error) _error = btm_platform::load_seed(c.seed);
    if (_error) return false;
    owner = this;
    c.host.user = this;
    c.host.random = [](void *, uint8_t *buf, size_t len) { btm_platform::random(buf, len); };
    c.host.now = [](void *) { return (uint32_t)millis(); };
    c.host.on_event = handle;
    c.name = name;
    c.caps = capabilities;
    c.unix_time = unix_time;
    /* auto_accept stays 0: the message buffer is small, so event() decides about every long message. */
    int r = btm_init(btm_the_node(), &c);
    for (volatile uint8_t *p = c.seed; p < c.seed + sizeof c.seed; p++) *p = 0;
    if (r) {
        _error = "The core did not start.";
        return false;
    }
    btm_peer self;
    btm_self(btm_the_node(), &self);
    _id = self.id;
    btm_id_hex(&_id, _id_text);
    memcpy(_short_id, _id_text, 8);
    _error = btm_radio::advertise(_short_id);
    if (_error) return false;
    _running = true;
    btm_platform::start_radio_thread();
    return true;
}

/* ---- Work ---- */

void BluetoothMessaging::poll() {
    if (!_running || _inside) return;
    bool to_send = false;
    for (int l = 0; l < BTM_MAX_LINKS; l++) to_send |= btm_link_pending(btm_the_node(), l) != 0;
    if (btm_buffers.inbox.empty() && !(to_send && btm_radio::ready()) && millis() - _ticked < _wait) return;
    work();
}

void BluetoothMessaging::work() {
    btm_node *n = btm_the_node();
    uint8_t *in = btm_buffers.frame;
    uint8_t tag;
    int len;
    for (int i = 0; i < 16 && (len = btm_buffers.inbox.peek(&tag, in)) >= 0; i++) { /* bounded, so that loop() goes on */
        btm_buffers.inbox.drop();
        int link = tag & 15;
        switch (tag & 0xf0) {
        case BTM_REC_UP: btm_link_up(n, link, 0, in[0] | in[1] << 8); break;
        case BTM_REC_DOWN:
            btm_link_down(n, link);
            btm_radio::released(link);
            break;
        default: btm_link_rx(n, link, in, (size_t)len);
        }
    }
    _ticked = millis();
    _wait = btm_tick(n);
    for (bool more = true; more;) { /* one frame per link in turn, so that nobody starves */
        more = false;
        for (int l = 0; l < BTM_MAX_LINKS; l++) {
            if (!btm_radio::ready()) return;
            size_t size = btm_link_next(n, l, _buffer);
            if (!size) continue;
            btm_radio::send(l, _buffer, size);
            more = true;
        }
    }
}

void BluetoothMessaging::wait(uint32_t ms) {
    uint32_t start = millis();
    do {
        poll();
        delay(1);
    } while (millis() - start < ms);
}

/* ---- Events from the core ---- */

void BluetoothMessaging::handle(void *self, const btm_event *e) {
    BluetoothMessaging *m = static_cast<BluetoothMessaging *>(self);
    bool before = m->_inside;
    m->_inside = true;
    m->event(*e);
    m->_inside = before;
}

/* The core does not end data with a zero byte, but sketches expect text to end like that. */
const char *BluetoothMessaging::copy(const uint8_t *data, size_t length) {
    if (length > sizeof _buffer - 1) length = sizeof _buffer - 1;
    if (length) memcpy(_buffer, data, length);
    _buffer[length] = 0;
    return (const char *)_buffer;
}

/* Returns false if the sketch does not take the message. */
bool BluetoothMessaging::deliver(const btm_event &e, const char *text, size_t length) {
    btm_peer sender;
    sender.name[0] = 0;
    btm_peer_get(btm_the_node(), &e.peer, &sender);
    _refused = !_message;
    if (_message) _message(MeshMessage{e.peer, sender.name, text, length, (btm_kind)e.kind, e.mime});
    return !_refused;
}

void BluetoothMessaging::event(const btm_event &e) {
    btm_node *n = btm_the_node();
    switch (e.type) {
    case BTM_EV_PEER_UP: if (_peer) _peer(e.peer, e.name, true); break;
    case BTM_EV_PEER_DOWN: if (_peer) _peer(e.peer, "", false); break;
    case BTM_EV_MESSAGE: /* refusing inside the event tells the sender: it has not got "Delivered" yet */
        if (!deliver(e, copy(e.data, e.len), e.len)) btm_reject(n, &e.peer, e.xfer);
        break;
    case BTM_EV_OFFER: /* a message in pieces. While one is coming in, the core asks other senders to wait */
        if (_message && e.size <= BTM_LONG_MAX) btm_accept(n, &e.peer, e.xfer);
        else btm_reject(n, &e.peer, e.xfer);
        break;
    case BTM_EV_CHUNK:
        if (e.offset + e.len <= BTM_LONG_MAX) memcpy(_long_data + e.offset, e.data, e.len);
        else btm_cancel(n, &e.peer, e.xfer, 0);
        break;
    case BTM_EV_RECEIVED:
        _long_data[e.size] = 0;
        if (!deliver(e, (const char *)_long_data, (size_t)e.size)) btm_cancel(n, &e.peer, e.xfer, 0);
        break;
    case BTM_EV_FAILED:
        if (!e.outgoing) break;
        /* fall through */
    case BTM_EV_DELIVERED:
        for (BtmBuffers::Outgoing &o : btm_buffers.out) if (o.used && o.transfer == e.xfer) o.used = 0;
        if (_sent) _sent(e.peer, e.xfer, e.type == BTM_EV_DELIVERED);
        break;
    case BTM_EV_PUBLISH:
        if (_publication) _publication(MeshPublication{e.peer, e.name, e.topic, copy(e.data, e.len), e.len, e.encrypted != 0,
                                                    e.urgent != 0, e.time});
        break;
    case BTM_EV_PASSED: if (_passed_on && e.xfer == btm_publication(n)) _passed_on((int)e.offset); break;
    case BTM_EV_DATAGRAM: {
        btm_position p;
        if (btm_position_decode(e.data, e.len, &p) == BTM_OK) {
            if (_position) _position(e.peer, p);
        } else if (_datagram) _datagram(e.peer, e.data, e.len);
        break;
    }
    case BTM_EV_LINK_CLOSE: btm_radio::close(e.link); break;
    case BTM_EV_LINK_VERSION:
        btm_radio::spare(e.link);
        if (_other_version) _other_version(e.version);
        break;
    default: break;
    }
}

/* ---- Sending ---- */

int BluetoothMessaging::send(const btm_id &to, const char *text, uint32_t *transfer) {
    return send(to, (const uint8_t *)text, strlen(text), BTM_TEXT, "text/plain", transfer);
}
int BluetoothMessaging::send(const btm_id &to, const uint8_t *data, size_t length, btm_kind kind, const char *mime,
                             uint32_t *transfer) {
    if (!_running) return BTM_ERR_ARG;
    if (length > BTM_SEND_MAX) return BTM_ERR_TOO_BIG;
    BtmBuffers::Outgoing *o = NULL;
    for (BtmBuffers::Outgoing &i : btm_buffers.out) if (!i.used) o = &i;
    if (!o) return BTM_ERR_FULL;
    if (length) memcpy(o->data, data, length);
    int r = btm_send(btm_the_node(), &to, kind, mime, "", o->data, length, 0, &o->transfer);
    o->used = r == BTM_OK;
    if (transfer) *transfer = o->transfer;
    _wait = 0; /* send it at the next poll() */
    return r;
}
int BluetoothMessaging::publish(const char *topic, const char *text, const uint8_t *channel_key, bool urgent) {
    return publish(topic, (const uint8_t *)text, strlen(text), channel_key, urgent);
}
int BluetoothMessaging::publish(const char *topic, const uint8_t *data, size_t length, const uint8_t *channel_key, bool urgent) {
    if (!_running) return BTM_ERR_ARG;
    return btm_publish_flags(btm_the_node(), topic, data, length, channel_key, urgent ? BTM_URGENT : 0);
}
int BluetoothMessaging::datagram(const btm_id &to, const uint8_t *data, size_t length) {
    return _running ? btm_datagram(btm_the_node(), &to, data, length, 0) : BTM_ERR_ARG;
}
int BluetoothMessaging::sendPosition(const btm_id &to, double latitude, double longitude, float accuracy_m) {
    btm_position p = {};
    uint8_t data[BTM_POSITION_LEN];
    p.has_position = 1;
    p.lat = latitude;
    p.lon = longitude;
    p.accuracy_m = accuracy_m;
    btm_position_encode(&p, data);
    return datagram(to, data, sizeof data);
}
int BluetoothMessaging::subscribe(const char *pattern) { return _running ? btm_subscribe(btm_the_node(), pattern) : BTM_ERR_ARG; }
int BluetoothMessaging::unsubscribe(const char *pattern) { return _running ? btm_unsubscribe(btm_the_node(), pattern) : BTM_ERR_ARG; }
int BluetoothMessaging::addChannel(const uint8_t key[BTM_KEY_LEN]) { return _running ? btm_add_channel(btm_the_node(), key) : BTM_ERR_ARG; }

/* ---- About the network ---- */

int BluetoothMessaging::connections() const {
    btm_id near[BTM_MAX_LINKS];
    return _running ? btm_neighbors(btm_the_node(), NULL, near, BTM_MAX_LINKS) : 0;
}
MeshStatus BluetoothMessaging::status() const {
    if (!_running) return _error ? MESH_FAILED : MESH_STOPPED;
    return connections() ? MESH_CONNECTED : MESH_ALONE;
}
bool BluetoothMessaging::led() const {
    switch (status()) {
    case MESH_CONNECTED: return true;
    case MESH_ALONE: return millis() % 2000 < 60;
    case MESH_FAILED: return millis() % 200 < 100;
    default: return false;
    }
}
int BluetoothMessaging::peers(btm_peer *out, int max) const { return _running ? btm_peers(btm_the_node(), out, max) : 0; }
bool BluetoothMessaging::peer(const btm_id &id, btm_peer *out) const {
    return _running && btm_peer_get(btm_the_node(), &id, out) == BTM_OK;
}
void BluetoothMessaging::stats(btm_stats *out) const {
    memset(out, 0, sizeof *out);
    if (_running) btm_get_stats(btm_the_node(), out);
}
