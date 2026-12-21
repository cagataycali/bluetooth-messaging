/*
 * Sensor: publishes a temperature every 30 seconds on the topic sensors/<name>/temperature.
 *
 * Everybody in the mesh who subscribed to "sensors/ * /temperature" (without the spaces) receives it. The value is
 * signed, so nobody can change it on the way, and everybody can read it.
 *
 * Wiring: an analog temperature sensor of type TMP36.
 *   left pin (flat side towards you) -> 3.3 V       middle pin -> A0       right pin -> GND
 * Replace readTemperature() if your board has its own sensor.
 */
#include <BluetoothMessaging.h>
#include <MeshLed.h>

const char NAME[] = "kitchen"; // one level of the topic: no "/" and no "*"
const unsigned long EVERY_MS = 30000;

BluetoothMessaging mesh;
char topic[BTM_TOPIC_MAX + 1];

float readTemperature() {
  float volts = analogRead(A0) * 3.3f / 1023;
  return (volts - 0.5f) * 100; // TMP36: 0.5 V at 0 degrees, 10 mV per degree
}

void setup() {
  Serial.begin(115200);
  snprintf(topic, sizeof topic, "sensors/%s/temperature", NAME);
  if (!mesh.begin(NAME)) Serial.println(mesh.error());
}

void loop() {
  mesh.poll();
  setBuiltinLed(mesh.led());

  static unsigned long last;
  if (mesh.connections() && (!last || millis() - last >= EVERY_MS)) {
    last = millis();
    long tenths = lroundf(readTemperature() * 10); // printf cannot print float on every board
    char text[24];
    snprintf(text, sizeof text, "%s%ld.%ld", tenths < 0 ? "-" : "", labs(tenths) / 10, labs(tenths) % 10);
    mesh.publish(topic, text);
    Serial.println(text);
  }
}
