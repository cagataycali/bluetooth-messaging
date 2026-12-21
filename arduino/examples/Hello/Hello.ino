/*
 * Hello: the sketch to start with. The board joins the mesh, prints who is in reach and what they write, and answers.
 *
 * Wiring: none. Open the serial monitor at 115200 baud.
 * The built-in LED: steady = connected, a short flash every two seconds = nobody in range, fast blinking = the board
 * did not start, and the serial monitor says why.
 */
#include <BluetoothMessaging.h>
#include <MeshLed.h>

BluetoothMessaging mesh;

void seen(const btm_id &id, const char *name, bool reachable) {
  char digits[33];
  btm_id_hex(&id, digits);
  Serial.print(reachable ? "In reach: " : "Gone: ");
  Serial.print(digits);
  Serial.print("  ");
  Serial.println(name);
}

void message(const MeshMessage &m) { // private: only this board can read it
  Serial.print(m.name);
  Serial.print(" wrote: ");
  Serial.println(m.text);
  mesh.send(m.from, "The board got your message.");
}

void publication(const MeshPublication &p) { // from the room that the apps call "Everyone nearby"
  Serial.print(p.name);
  Serial.print(" to everyone: ");
  Serial.println(p.text);
}

void sent(const btm_id &, uint32_t, bool delivered) {
  Serial.println(delivered ? "The answer has arrived." : "The answer did not arrive.");
}

void setup() {
  Serial.begin(115200);
  while (!Serial && millis() < 5000) {} // some boards need a moment until the serial monitor can listen
  mesh.onPeer(seen);
  mesh.onMessage(message);
  mesh.onPublication(publication);
  mesh.onSent(sent);
  if (!mesh.begin("My board")) {
    Serial.print("Did not start: ");
    Serial.println(mesh.error());
    return;
  }
  mesh.subscribe("chat/public");
  Serial.print("Ready. My ID: ");
  Serial.println(mesh.idText());
}

void loop() {
  mesh.poll(); // often, and no long delay(): use mesh.wait(ms) instead
  setBuiltinLed(mesh.led());
}
