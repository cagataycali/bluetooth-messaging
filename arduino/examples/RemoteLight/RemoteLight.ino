/*
 * Remote light: switches an LED on messages from one person, and from nobody else.
 *
 * Write "on", "off" or "blink" to the board in the app; it answers. The check uses the sender's ID. An ID belongs to a
 * secret key that only that person's phone has, so it cannot be copied the way a name can.
 *
 * Set OWNER to your ID. The board lists everybody in reach on the serial monitor. Anybody can choose any name, so
 * compare the ID with the one in your app ("Your code" on the iPhone).
 *
 * Wiring: LED with a 220 ohm resistor between pin 5 and GND. The built-in LED shows the connection.
 */
#include <BluetoothMessaging.h>
#include <MeshLed.h>

const char OWNER[] = "00000000000000000000000000000000"; // 32 digits, no spaces
const int LIGHT = 5;

BluetoothMessaging mesh;
btm_id owner;
enum { OFF, ON, BLINK } light = OFF;

void message(const MeshMessage &m) {
  if (memcmp(&m.from, &owner, sizeof owner) != 0) { // not from the owner: the sender sees that it was not accepted
    mesh.refuse();
    return;
  }
  if (strcasecmp(m.text, "on") == 0) light = ON;
  else if (strcasecmp(m.text, "off") == 0) light = OFF;
  else if (strcasecmp(m.text, "blink") == 0) light = BLINK;
  else {
    mesh.send(m.from, "I know on, off and blink.");
    return;
  }
  mesh.send(m.from, light == ON ? "The light is on." : light == OFF ? "The light is off." : "The light is blinking.");
}

void seen(const btm_id &id, const char *name, bool reachable) {
  if (!reachable) return;
  char digits[33];
  btm_id_hex(&id, digits);
  Serial.print(digits);
  Serial.print("  ");
  Serial.println(name);
}

void setup() {
  Serial.begin(115200);
  pinMode(LIGHT, OUTPUT);
  if (btm_id_parse(OWNER, &owner) != BTM_OK) Serial.println("OWNER must have 32 digits from 0 to 9 and a to f.");
  mesh.onMessage(message);
  mesh.onPeer(seen);
  if (!mesh.begin("Light")) Serial.println(mesh.error());
}

void loop() {
  mesh.poll();
  setBuiltinLed(mesh.led());
  digitalWrite(LIGHT, light == ON || (light == BLINK && millis() % 1000 < 500));
}
