/*
 * BluetoothMessaging - encrypted messages between nearby devices over a Bluetooth LE mesh.
 *
 *     BluetoothMessaging mesh;
 *     void setup() { mesh.begin("Kitchen sensor"); }
 *     void loop()  { mesh.poll(); }
 *
 * Phones, computers and boards pass messages on for each other, so two devices can talk without being in range of one
 * another. Bluetooth belongs to this library while it runs: do not use ArduinoBLE or NimBLE in the same sketch.
 * There can be one BluetoothMessaging object.
 *
 * The Nicla Sense ME and Nicla Voice give loop() only 3 KB of stack, and poll(), publish() and begin() need up to 2.3 KB
 * of it for cryptography. Call them directly from setup() and loop(), and make large arrays global or static.
 */
#ifndef BLUETOOTH_MESSAGING_H
#define BLUETOOTH_MESSAGING_H
#include <Arduino.h>
#include "core/include/btm.h"

enum MeshStatus { MESH_STOPPED, MESH_FAILED, MESH_ALONE, MESH_CONNECTED };

/* Everything these structures point to is valid only until your function returns: copy what you want to keep. */
struct MeshMessage {
    btm_id from;      /* proven: nobody can send under the ID of another device */
    const char *name; /* what the sender calls itself: anybody can choose any name */
    const char *text; /* always ends with a zero byte, also when the data is not text */
    size_t length;
    btm_kind kind;    /* BTM_TEXT for text typed by people */
    const char *mime;
};
struct MeshPublication {
    btm_id from;
    const char *name, *topic, *text;
    size_t length;
    bool encrypted;   /* came through a channel whose key we have */
    bool urgent;      /* sent as a call for help */
    uint32_t time;    /* when it was sent, in seconds since 1970 by the sender's clock, or 0 if it has none */
};

class BluetoothMessaging {
public:
    /* Returns false if the board cannot take part; error() then says why. The identity is made on the first start and
     * kept in flash. Without BTM_CAP_RELAY the board passes nothing on for others, which saves energy.
     * unix_time: the seconds since 1970 right now if the board knows them, e.g. from GPS. They go into publications.
     * Without them others cannot tell how old those are. */
    bool begin(const char *name, uint16_t capabilities = BTM_CAP_RELAY | BTM_CAP_SENSOR, uint32_t unix_time = 0);
    const char *error() const { return _error; }

    /* Call this often, at least every 50 ms while messages flow. All your functions are called from inside it. */
    void poll();
    /* Like delay(), but the mesh goes on. */
    void wait(uint32_t ms);

    /* ---- Sending ---- A negative result is an error from btm_result. */

    /* An encrypted message to one device, repeated until it is confirmed, for up to two minutes. The device does not
     * have to be reachable yet. At most BTM_SEND_MAX bytes. transfer receives the number that onSent refers to. */
    int send(const btm_id &to, const char *text, uint32_t *transfer = NULL);
    int send(const btm_id &to, const uint8_t *data, size_t length, btm_kind kind, const char *mime, uint32_t *transfer = NULL);
    /* To everybody reachable right now, signed but readable by all, not confirmed. Returns how many devices in range
     * took it; those pass it on. With 0 it may still go out within a minute, if somebody has just connected: onPassedOn
     * tells. So do not repeat it at once. At most BTM_PUBLISH_MAX bytes. With a channel key only devices that have the
     * same key can read it.
     * urgent is for calls for help, at most BTM_URGENT_MAX bytes: they overtake everything else on their way. The others
     * pass on three at once and then one every 20 seconds. */
    int publish(const char *topic, const char *text, const uint8_t *channel_key = NULL, bool urgent = false);
    int publish(const char *topic, const uint8_t *data, size_t length, const uint8_t *channel_key = NULL, bool urgent = false);
    /* To the public room, "Everyone nearby" in the apps. */
    int sayToEveryone(const char *text, bool urgent = false) { return publish("chat/public", text, NULL, urgent); }
    /* One small encrypted packet that is not repeated. BTM_ERR_NO_SESSION: encryption is being set up, try again soon. */
    int datagram(const btm_id &to, const uint8_t *data, size_t length);
    /* Tell one person where this board is; the apps show it on their compass. Repeat it every few seconds. */
    int sendPosition(const btm_id &to, double latitude, double longitude, float accuracy_m);

    /* ---- Receiving ---- */
    /* The sender sees "Delivered" after your function has returned. Without such a function messages are refused. */
    void onMessage(void (*f)(const MeshMessage &message)) { _message = f; }
    /* Call it inside that function if you could not keep the message: the sender is told that it did not arrive. */
    void refuse() { _refused = true; }
    void onPublication(void (*f)(const MeshPublication &publication)) { _publication = f; }
    /* The fate of a message from send(): confirmed by the recipient, or given up. */
    void onSent(void (*f)(const btm_id &to, uint32_t transfer, bool delivered)) { _sent = f; }
    /* One more device in range has taken your newest publication. It was not ready when you sent it. devices: how many
     * have it by now. */
    void onPassedOn(void (*f)(int devices)) { _passed_on = f; }
    void onPeer(void (*f)(const btm_id &peer, const char *name, bool reachable)) { _peer = f; }
    void onDatagram(void (*f)(const btm_id &from, const uint8_t *data, size_t length)) { _datagram = f; }
    void onPosition(void (*f)(const btm_id &from, const btm_position &position)) { _position = f; }
    /* A neighbour speaks another version of the protocol (1: library 0.1, 2: library 0.2), so that the two do not
     * understand each other. One of them needs an update. */
    void onOtherVersion(void (*f)(int version)) { _other_version = f; }
    /* "*" stands for one level of a topic, "**" for any number: "sensors/ * /temperature" without the spaces. */
    int subscribe(const char *pattern);
    int unsubscribe(const char *pattern);
    int addChannel(const uint8_t key[BTM_KEY_LEN]);

    /* ---- About the network ---- */
    const btm_id &id() const { return _id; }
    const char *idText() const { return _id_text; } /* 32 hex digits; the apps' QR code is "btm:" and these digits */
    MeshStatus status() const;
    /* Whether a status LED should be lit now: steady = connected to somebody, a short flash every two seconds = nobody
     * in range, fast blinking = begin() failed. */
    bool led() const;
    int connections() const;                 /* direct Bluetooth connections */
    int peers(btm_peer *out, int max) const; /* everybody reachable; returns how many were written */
    bool peer(const btm_id &id, btm_peer *out) const;
    void stats(btm_stats *out) const;

private:
    static void handle(void *self, const btm_event *e);
    void event(const btm_event &e);
    bool deliver(const btm_event &e, const char *text, size_t length);
    void work();
    const char *copy(const uint8_t *data, size_t length);

    const char *_error = NULL;
    bool _running = false, _inside = false; /* inside: one of the sketch's functions is being called */
    btm_id _id = {};
    char _id_text[33] = "", _short_id[9] = "";
    uint32_t _ticked = 0, _wait = 0; /* when the core's timers ran, and how long they can wait */
    bool _refused = false;
    uint8_t _long_data[BTM_LONG_MAX + 1]; /* the message that comes in pieces: BTM_MAX_RX allows one at a time */
    uint8_t _buffer[BTM_FRAME_MAX + 1]; /* a frame to send, or text for one of the sketch's functions */

    void (*_message)(const MeshMessage &) = NULL;
    void (*_publication)(const MeshPublication &) = NULL;
    void (*_sent)(const btm_id &, uint32_t, bool) = NULL;
    void (*_passed_on)(int) = NULL;
    void (*_peer)(const btm_id &, const char *, bool) = NULL;
    void (*_datagram)(const btm_id &, const uint8_t *, size_t) = NULL;
    void (*_position)(const btm_id &, const btm_position &) = NULL;
    void (*_other_version)(int) = NULL;
};
#endif
