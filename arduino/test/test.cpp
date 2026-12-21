/* The library as it runs on a board, with simulated phones around it. The core, the wrapper and the ArduinoBLE transport
 * are the real ones; ArduinoBLE, the radio and time are simulated (shim/). */
#include "../src/BluetoothMessaging.h"
#include "../src/btm_port.h"
#include "air.h"
#include "phone.h"
#include <string>

#define CHECK(c) do { if (!(c)) { printf("FAIL %s:%d: %s (t=%u)\n", __func__, __LINE__, #c, sim_time); exit(1); } } while (0)
#define UNTIL(c, ms) do { \
    bool ok_; \
    for (uint32_t end_ = sim_time + (ms); !(ok_ = (c)) && sim_time != end_;) step(); \
    if (!ok_) { printf("FAIL %s:%d: waited for %s (t=%u)\n", __func__, __LINE__, #c, sim_time); exit(1); } \
} while (0)

static const uint32_t START = 0xffffffff - 20000; /* the clock wraps around during the test, as it does after 49 days */
uint32_t sim_time = START;
static uint32_t unix_time() { return 1800000000 + (sim_time - START) / 1000; }

/* ---- The board ---- */
static BtmBuffers buffers;
BtmBuffers &btm_buffers = buffers;
namespace btm_platform {
const char *prepare_memory() { return NULL; }
void random(uint8_t *b, size_t len) { while (len--) *b++ = (uint8_t)rand(); }
const char *load_seed(uint8_t *seed) { memset(seed, 200, BTM_SEED_LEN); return NULL; }
void start_radio_thread() {} /* step() below takes its place */
}
extern "C" btm_node *btm_the_node(void);
static BluetoothMessaging mesh;
static struct {
    int messages, publications, datagrams, positions, up, down, delivered, failed, urgent, version, passed_on;
    std::string text, name, topic;
    btm_id from;
    bool encrypted, reply, refuse;
    uint32_t time;
    double latitude;
} board;

/* ---- The phones ---- */
enum { PHONES = 5 };
static phone phones[PHONES];
static int connection[PHONES]; /* -1: not connected */
static phone &ada = phones[0];

static void step() { /* one millisecond */
    sim_time++;
    for (int i = 0; i < PHONES; i++) {
        phone *p = &phones[i];
        int c = connection[i];
        if (!p->node) continue;
        if (sim_time % 10 == 0) phone_tick(p);
        if (c < 0) continue;
        if (p->close) air_disconnect(c);
        if (!air_connected(c)) { /* the board or the phone ended it */
            phone_link(p, 0, -1);
            connection[i] = -1;
            continue;
        }
        uint8_t f[BTM_FRAME_MAX];
        if (sim_time % 15 == 0) {
            for (size_t n = 0, len; n < 4 && (len = phone_next(p, 0, f)); n++) air_write(c, f, len);
            for (int len; (len = air_read(c, f));) phone_receive(p, 0, f, (size_t)len);
        }
    }
    if (sim_time % 15 == 7) air_event();
    btm_radio::step(0);
    mesh.poll();
}
static void run(uint32_t ms) { while (ms--) step(); }
static void leave(int i) {
    if (connection[i] < 0) return;
    air_disconnect(connection[i]);
    phone_link(&phones[i], 0, -1);
    connection[i] = -1;
}
static void join(int i, int mtu = 517) {
    UNTIL(air_visible(), 6000);
    connection[i] = air_connect(mtu);
    CHECK(connection[i] >= 0);
    phones[i].close = 0;
    phone_link(&phones[i], 0, air_payload(connection[i]));
}
static bool same(const btm_id &a, const btm_id &b) { return !memcmp(&a, &b, sizeof a); }
static void fresh(int count) { /* everybody leaves, and count new phones connect */
    static uint8_t number;
    static const char *names[PHONES] = {"Ada", "Ben", "Cleo", "Dan", "Eve"};
    for (int i = 0; i < PHONES; i++) {
        leave(i);
        if (phones[i].node) phone_stop(&phones[i]);
    }
    run(125000); /* until the board gives up messages for those who left: they take up its few places for messages */
    CHECK(mesh.connections() == 0 && mesh.status() == MESH_ALONE);
    board = {};
    for (int i = 0; i < count; i++) {
        phone_start(&phones[i], names[i], ++number, unix_time());
        join(i);
        UNTIL(phone_hops(&phones[i], &mesh.id()) == 0, 3000);
    }
    UNTIL(mesh.connections() == count, 3000);
    CHECK(mesh.status() == MESH_CONNECTED || !count);
}

/* ---- Tests ---- */
static void start() {
    for (int &c : connection) c = -1;
    phone_clock = &sim_time;
    CHECK(mesh.status() == MESH_STOPPED && !mesh.led() && mesh.send(btm_id(), "x") == BTM_ERR_ARG);
    mesh.onMessage([](const MeshMessage &m) {
        board.messages++;
        board.text = m.text;
        board.name = m.name;
        board.from = m.from;
        CHECK(strlen(m.text) == m.length);
        if (board.reply) CHECK(mesh.send(m.from, "pong") == BTM_OK); /* sending from inside a callback */
        if (board.refuse) mesh.refuse();
    });
    mesh.onPassedOn([](int devices) { board.passed_on = devices; });
    mesh.onPublication([](const MeshPublication &p) {
        board.publications++;
        board.text = p.text;
        board.topic = p.topic;
        board.from = p.from;
        board.encrypted = p.encrypted;
        board.urgent += p.urgent;
        board.time = p.time;
    });
    mesh.onSent([](const btm_id &, uint32_t, bool ok) { (ok ? board.delivered : board.failed)++; });
    mesh.onPeer([](const btm_id &, const char *, bool up) { (up ? board.up : board.down)++; });
    mesh.onDatagram([](const btm_id &, const uint8_t *, size_t) { board.datagrams++; });
    mesh.onPosition([](const btm_id &, const btm_position &p) { board.positions++; board.latitude = p.lat; });
    mesh.onOtherVersion([](int v) { board.version = v; });
    CHECK(mesh.begin("Kitchen sensor") && mesh.error() == NULL && mesh.status() == MESH_ALONE);
    CHECK(air_visible() && std::string(air_name()) == std::string(mesh.idText()).substr(0, 8));
    BluetoothMessaging second;
    CHECK(!second.begin("Second") && second.error() && second.status() == MESH_FAILED);
}
static void text() {
    fresh(1);
    CHECK(phone_text(&ada, &mesh.id(), "hello board") == BTM_OK);
    UNTIL(ada.delivered == 1, 3000);
    CHECK(board.messages == 1 && board.text == "hello board" && board.name == "Ada" && same(board.from, ada.id) && board.up == 1);
    CHECK(mesh.send(ada.id, "hello Ada") == BTM_OK);
    UNTIL(board.delivered == 1, 3000);
    CHECK(ada.messages == 1 && !strcmp(ada.text, "hello Ada") && same(ada.from, mesh.id()));
    board.reply = true;
    CHECK(phone_text(&ada, &mesh.id(), "ping") == BTM_OK);
    UNTIL(ada.messages == 2 && !strcmp(ada.text, "pong") && board.delivered == 2, 3000);
}
static void limits() {
    fresh(1);
    static uint8_t data[5000];
    memset(data, 'a', sizeof data);
    CHECK(mesh.send(ada.id, data, BTM_SEND_MAX + 1, BTM_DATA, "") == BTM_ERR_TOO_BIG);
    for (int i = 0; i < BTM_MAX_TX; i++) CHECK(mesh.send(ada.id, data, BTM_SEND_MAX, BTM_TEXT, "text/plain") == BTM_OK);
    CHECK(mesh.send(ada.id, "one too many") == BTM_ERR_FULL);
    UNTIL(board.delivered == BTM_MAX_TX && ada.messages + ada.files == BTM_MAX_TX, 5000);
    CHECK(phone_send(&ada, &mesh.id(), data, 400) == BTM_OK); /* the longest that fits one packet */
    UNTIL(board.messages == 1 && board.text.size() == 400, 3000);
#if BTM_LONG_MAX
    CHECK(phone_send(&ada, &mesh.id(), data, BTM_LONG_MAX) == BTM_OK);
    UNTIL(board.messages == 2 && board.text == std::string(BTM_LONG_MAX, 'a'), 5000);
#endif
    int before = board.messages;
    CHECK(phone_send(&ada, &mesh.id(), data, sizeof data) == BTM_OK);
    UNTIL(ada.failed == 1 && ada.reason == BTM_REASON_REJECTED, 5000);
    CHECK(phone_text(&ada, &mesh.id(), "still there?") == BTM_OK);
    UNTIL(board.messages == before + 1 && board.text == "still there?", 3000);
}
static void refused() { /* the sender learns that the board could not keep a message */
    fresh(1);
    board.refuse = true;
    CHECK(phone_text(&ada, &mesh.id(), "no room") == BTM_OK);
    UNTIL(ada.failed == 1, 3000);
    CHECK(board.messages == 1 && ada.delivered == 0 && ada.reason == BTM_REASON_REJECTED);
#if BTM_LONG_MAX
    static uint8_t data[900];
    memset(data, 'b', sizeof data);
    CHECK(phone_send(&ada, &mesh.id(), data, sizeof data) == BTM_OK);
    UNTIL(ada.failed == 2, 3000);
    CHECK(board.messages == 2 && ada.delivered == 0);
    board.refuse = false;
    /* Two at the same time, although there is one buffer: the second one waits. */
    CHECK(phone_send(&ada, &mesh.id(), data, sizeof data) == BTM_OK && phone_send(&ada, &mesh.id(), data, 800) == BTM_OK);
    UNTIL(ada.delivered == 2, 10000);
    CHECK(board.messages == 4 && ada.failed == 2);
#endif
    board.refuse = false;
    CHECK(phone_text(&ada, &mesh.id(), "again") == BTM_OK);
    UNTIL(board.text == "again", 3000);
}
static void publication() {
    static const uint8_t key[BTM_KEY_LEN] = {1, 2, 3}, other[BTM_KEY_LEN] = {4};
    fresh(1);
    CHECK(phone_listen(&ada, "sensors/*/temperature", NULL) == BTM_OK && phone_listen(&ada, "home/**", key) == BTM_OK);
    CHECK(mesh.publish("sensors/kitchen/temperature", "21.5") == 1 && mesh.publish("sensors/kitchen/light", "3") == 1);
    UNTIL(ada.publications == 1, 3000);
    CHECK(!strcmp(ada.text, "21.5") && !strcmp(ada.topic, "sensors/kitchen/temperature") && same(ada.from, mesh.id()) && !ada.encrypted && !ada.time);
    CHECK(mesh.publish("home/door", "open", other) == 1 && mesh.publish("home/door", "closed", key) == 1);
    UNTIL(ada.publications == 2, 3000);
    CHECK(!strcmp(ada.text, "closed") && ada.encrypted);
    CHECK(mesh.subscribe("chat/public") == BTM_OK && mesh.addChannel(key) == BTM_OK);
    CHECK(phone_publish(&ada, "chat/public", "hi all", NULL, 0) == 1);
    UNTIL(board.publications == 1, 3000);
    CHECK(board.text == "hi all" && board.topic == "chat/public" && !board.encrypted && same(board.from, ada.id) && !board.urgent);
    CHECK(unix_time() - board.time < 3);
    CHECK(phone_publish(&ada, "chat/public", "secret", key, 0) == 1);
    UNTIL(board.publications == 2 && board.encrypted && board.text == "secret", 3000);
    CHECK(phone_publish(&ada, "chat/public", "help", NULL, 1) == 1);
    UNTIL(board.publications == 3 && board.urgent == 1 && board.text == "help", 3000);
    CHECK(phone_listen(&ada, "chat/public", NULL) == BTM_OK && mesh.sayToEveryone("help too", true) == 1);
    UNTIL(ada.urgent == 1 && !strcmp(ada.text, "help too"), 3000);
    CHECK(mesh.publish("chat/public", (const uint8_t *)std::string(BTM_PUBLISH_MAX, 'x').data(), BTM_PUBLISH_MAX) == 1);
    CHECK(mesh.publish("chat/public", std::string(BTM_PUBLISH_MAX + 1, 'x').c_str()) == BTM_ERR_TOO_BIG);
    UNTIL(strlen(ada.text) == BTM_PUBLISH_MAX, 3000);
    CHECK(mesh.unsubscribe("chat/public") == BTM_OK && phone_publish(&ada, "chat/public", "unheard", NULL, 0) == 1);
    run(1000);
    CHECK(board.publications == 3);
    leave(0);
    run(100);
    CHECK(mesh.sayToEveryone("nobody here") == 0);
}
static void late_publication() { /* a phone that connected a moment ago gets what was published before it has shown who it is */
    fresh(0);
    phone_start(&ada, "Ada", 77, unix_time());
    CHECK(phone_listen(&ada, "chat/public", NULL) == BTM_OK);
    join(0);
    btm_link_info link;
    UNTIL(btm_link_get(btm_the_node(), 0, &link) == BTM_OK, 1000);
    CHECK(mesh.connections() == 0 && mesh.sayToEveryone("early") == 0 && !board.passed_on);
    UNTIL(board.passed_on == 1, 3000);
    run(3000);
    CHECK(ada.publications == 1 && !strcmp(ada.text, "early") && board.passed_on == 1);
}
static void position() {
    fresh(1);
    UNTIL(mesh.sendPosition(ada.id, 48.8584, 2.2945, 5) == BTM_OK, 3000); /* the first call only starts the encryption */
    UNTIL(ada.positions == 1, 1000);
    CHECK(fabs(ada.position.lat - 48.8584) < 1e-5 && fabs(ada.position.lon - 2.2945) < 1e-5);
    uint8_t d[BTM_POSITION_LEN];
    btm_position_encode(&ada.position, d);
    CHECK(phone_datagram(&ada, &mesh.id(), d, sizeof d) == BTM_OK && phone_datagram(&ada, &mesh.id(), d, 3) == BTM_OK);
    UNTIL(board.positions == 1 && board.datagrams == 1 && fabs(board.latitude - 48.8584) < 1e-5, 1000);
}
static void silence() { /* a device that connects but is not one of us does not keep the place */
    fresh(0);
    UNTIL(air_visible(), 6000);
    int c = air_connect(517);
    CHECK(c >= 0);
    run(29000);
    CHECK(air_connected(c) && mesh.connections() == 0);
    run(5000);
    CHECK(!air_connected(c));
    /* One that says something once and is never heard again: the core asks for the link to be closed. */
    UNTIL(air_visible(), 6000);
    c = air_connect(517);
    air_write(c, (const uint8_t *)"\x20\x01\x00", 3);
    run(50000);
    CHECK(air_connected(c));
    run(20000);
    CHECK(!air_connected(c));
    fresh(1);
}
static void other_version() { /* a neighbour with library 0.1 keeps its link, but not the last place for more than a minute */
    fresh(BTM_MAX_LINKS - 1);
    UNTIL(air_visible(), 6000);
    int c = air_connect(517);
    uint8_t f[101] = {0x80, 1 << 4 | 1};
    air_write(c, f, 101); /* an announcement of 150 bytes in two frames */
    uint8_t last[51] = {0x40 | 1};
    air_write(c, last, 51);
    UNTIL(board.version == 1, 1000);
    run(55000);
    CHECK(air_connected(c) && board.version == 1);
    run(10000);
    CHECK(!air_connected(c));
    UNTIL(air_visible(), 6000);
}
static void later() { /* a message for somebody who is not there yet */
    fresh(1);
    leave(0);
    UNTIL(mesh.status() == MESH_ALONE, 1000);
    CHECK(mesh.send(ada.id, "welcome back") == BTM_OK);
    run(20000);
    CHECK(ada.messages == 0);
    join(0);
    UNTIL(ada.messages == 1 && board.delivered == 1, 20000);
    leave(0);
    CHECK(mesh.send(ada.id, "never read") == BTM_OK);
    UNTIL(board.failed == 1, 125000);
}
static void comings_and_goings() { /* the limits of the controller's buffers survive any number of lost connections */
    fresh(1);
    air_stall(connection[0], true);
    for (int i = 0; i < 10; i++) { mesh.publish("load/test", "x"); run(100); }
    leave(0);
    join(0);
    CHECK(mesh.send(ada.id, "quickly") == BTM_OK);
    UNTIL(!strcmp(ada.text, "quickly"), 3000);
    for (int i = 0; i < 60; i++) {
        for (int k = 0; k < 2; k++) mesh.publish("load/test", "0123456789012345678901234567890123456789");
        mesh.send(ada.id, "are you there?");
        run((uint32_t)(i * 7 % 40));
        leave(0);
        run(50);
        join(0, i % 3 ? 517 : 23); /* 23: a device that never agrees on longer packets */
        UNTIL(mesh.connections() == 1, 10000);
    }
    run(15000);
    int before = ada.messages;
    CHECK(mesh.send(ada.id, "last") == BTM_OK);
    UNTIL(ada.messages > before && !strcmp(ada.text, "last"), 10000);
}
#if BTM_MAX_LINKS > 1
static void unstable_neighbour() { /* somebody whose connection breaks every 0.7 seconds does not silence the board */
    fresh(2);
    for (int i = 0; i < 25; i++) {
        if (i == 20) CHECK(mesh.send(ada.id, "still here") == BTM_OK);
        run(450);
        air_stall(connection[1], true); /* what the board sends to Ben from now on is lost with the connection */
        mesh.publish("load/test", "x");
        run(200);
        leave(1);
        run(50);
        join(1);
    }
    CHECK(ada.messages == 1 && ada.text == std::string("still here"));
}
#endif
static void lost_reports() { /* the board recovers when the controller's reports get lost */
    fresh(1);
    CHECK(mesh.send(ada.id, "hello") == BTM_OK);
    UNTIL(board.delivered == 1, 3000);
    run(500);
    air_unseen(true);
    for (int i = 0; i < 3; i++) { mesh.publish("load/test", "x"); run(50); }
    air_unseen(false); /* from now on reports arrive again, but all buffers seem to be in use */
    CHECK(mesh.send(ada.id, "hello again") == BTM_OK);
    run(1000);
    CHECK(ada.messages == 1);
    UNTIL(ada.messages == 2, 1500);
    run(11000);
    CHECK(mesh.send(ada.id, "and again") == BTM_OK);
    UNTIL(ada.messages == 3, 1000);
}
#if BTM_MAX_LINKS > 1
static void relay() {
    phone &ben = phones[1];
    fresh(2); /* both are connected to the board only */
    UNTIL(phone_hops(&ada, &ben.id) == 1 && phone_hops(&ben, &ada.id) == 1, 5000);
    uint32_t t = sim_time;
    CHECK(phone_text(&ada, &ben.id, "hi Ben") == BTM_OK);
    UNTIL(ben.messages == 1 && ada.delivered == 1, 5000);
    CHECK(!strcmp(ben.text, "hi Ben") && same(ben.from, ada.id));
    printf("  text over the board and its confirmation: %u ms simulated\n", sim_time - t);
    CHECK(phone_text(&ben, &ada.id, "hi Ada") == BTM_OK && phone_listen(&ben, "chat/public", NULL) == BTM_OK);
    UNTIL(ada.messages == 1 && ben.delivered == 1 && !strcmp(ada.text, "hi Ada"), 5000);
    CHECK(phone_publish(&ada, "chat/public", "hello everyone", NULL, 0) == 1);
    UNTIL(ben.publications == 1 && !strcmp(ben.text, "hello everyone") && same(ben.from, ada.id), 3000);
    CHECK(board.messages == 0 && board.publications == 0); /* passed on, not shown to the sketch */

    static uint8_t file[30000];
    for (size_t i = 0; i < sizeof file; i++) file[i] = (uint8_t)(i * 31 >> 3);
    t = sim_time;
    CHECK(phone_send(&ada, &ben.id, file, sizeof file) == BTM_OK);
    run(100);
    CHECK(phone_text(&ben, &mesh.id(), "and you, board?") == BTM_OK); /* the board answers while it passes on a file */
    UNTIL(board.messages == 1, 5000);
    UNTIL(ada.delivered == 2, 120000);
    CHECK(ben.files == 1 && ben.file_got == sizeof file && !memcmp(ben.file, file, sizeof file));
    btm_stats s;
    mesh.stats(&s);
    printf("  30 KB over the board: %u ms simulated, %u packets forwarded so far\n", sim_time - t, s.forwarded);
    CHECK(s.forwarded > 60);

    /* One neighbour takes nothing any more and then vanishes: the other one is served again. */
    air_stall(connection[1], true);
    for (int i = 0; i < 10; i++) { mesh.publish("load/test", "x"); run(100); }
    leave(1);
    run(1500);
    int before = ada.messages;
    CHECK(mesh.send(ada.id, "Ben is gone") == BTM_OK);
    UNTIL(ada.messages == before + 1, 1500);
    join(1);
    UNTIL(phone_hops(&ada, &ben.id) == 1, 40000);
    CHECK(phone_text(&ada, &ben.id, "welcome back") == BTM_OK);
    UNTIL(!strcmp(ben.text, "welcome back"), 10000);
}
#endif
static void full() {
    int n = BTM_MAX_LINKS < PHONES ? BTM_MAX_LINKS : PHONES;
    fresh(n);
    run(10000);
    CHECK(!air_visible() && mesh.connections() == n); /* no room: not visible, so phones do not try in vain */
    btm_peer all[PHONES];
    CHECK(mesh.peers(all, PHONES) == n);
    leave(0);
    UNTIL(air_visible(), 6000);
    join(0);
    UNTIL(mesh.connections() == n, 10000);
}

int main() {
    printf("board with %d connection%s, frames of %d bytes\n", BTM_MAX_LINKS, BTM_MAX_LINKS > 1 ? "s" : "", BTM_RADIO_FRAME);
#define TEST(t) do { uint32_t t0 = sim_time; t(); printf("ok %s (%u s simulated)\n", #t, (sim_time - t0) / 1000); } while (0)
    TEST(start);
    TEST(text);
    TEST(limits);
    TEST(refused);
    TEST(publication);
    TEST(late_publication);
    TEST(position);
    TEST(silence);
    TEST(other_version);
    TEST(later);
    TEST(comings_and_goings);
    TEST(lost_reports);
#if BTM_MAX_LINKS > 1
    TEST(relay);
    TEST(unstable_neighbour);
#endif
    TEST(full);
    for (phone &p : phones) if (p.node) phone_stop(&p);
}
