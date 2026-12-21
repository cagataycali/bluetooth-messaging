/*
 * Relay: extends the network.
 *
 * Put it where two groups of people are just out of each other's range. It passes messages on and can read none of the
 * private ones. Needs a board that can hold two or more connections, such as the Nano 33 BLE or the Nicla Vision. The
 * Nicla Sense ME and Nicla Voice hold only one.
 *
 * Wiring: none, only power. The built-in LED shows the state: steady = connected, a short flash every two seconds =
 * nobody in range, fast blinking = it did not start.
 */
#include <BluetoothMessaging.h>
#include <MeshLed.h>

BluetoothMessaging mesh;

void setup() {
  Serial.begin(115200);
  if (!mesh.begin("Relay", BTM_CAP_RELAY)) Serial.println(mesh.error());
}

void loop() {
  mesh.poll();
  setBuiltinLed(mesh.led());

  static unsigned long last;
  if (millis() - last >= 10000) {
    last = millis();
    btm_stats s;
    mesh.stats(&s);
    Serial.print(mesh.connections());
    Serial.print(" connections, ");
    Serial.print(s.forwarded);
    Serial.println(" packets passed on");
  }
}
