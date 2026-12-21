/*
 * Help button: one press sends "Help needed" to a chosen person and to everyone nearby.
 *
 * The message to the person is encrypted and confirmed. Until the confirmation arrives the button keeps trying, also
 * when the person is out of range for a while. The public room has no confirmations: the text goes there once, as soon
 * as a device in range takes it. It is marked as urgent, so it overtakes everything else on its way. The others pass
 * on three urgent messages at once and then one every 20 seconds, so pressing faster does not help.
 *
 * Set PERSON to the ID of the person. The board lists everybody in reach on the serial monitor. Anybody can choose any
 * name, so compare the ID with the one in the person's app ("Your code" on the iPhone).
 *
 * Wiring: push button between pin 2 and GND. Optional buzzer between pin 3 and GND: it beeps on confirmation.
 * LED: fast blinking = sending, steady for 10 seconds = the person's phone has the message, otherwise the state of the
 * connection.
 */
#include <BluetoothMessaging.h>
#include <MeshLed.h>

const char PERSON[] = "00000000000000000000000000000000"; // 32 digits, no spaces
const int BUTTON = 2, BUZZER = 3;

BluetoothMessaging mesh;
btm_id person;
bool tellPerson, tellEveryone;
uint32_t transfer; // the message on its way, 0 if none
unsigned long confirmedAt, askedAt;

void sent(const btm_id &, uint32_t number, bool delivered) {
  if (number != transfer) return;
  transfer = 0;
  if (!delivered) return; // loop() sends it again
  tellPerson = false;
  confirmedAt = millis();
  tone(BUZZER, 2000, 300);
  Serial.println("Delivered");
}

void passedOn(int devices) { // how many devices in range have the text for everyone by now
  if (devices <= 0) return;
  tellEveryone = false;
  Serial.print("Devices in range that pass it on: ");
  Serial.println(devices);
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
  pinMode(BUTTON, INPUT_PULLUP);
  if (btm_id_parse(PERSON, &person) != BTM_OK) Serial.println("PERSON must have 32 digits from 0 to 9 and a to f.");
  mesh.onSent(sent);
  mesh.onPassedOn(passedOn);
  mesh.onPeer(seen);
  if (!mesh.begin("Help button")) Serial.println(mesh.error());
}

void loop() {
  mesh.poll();

  static bool wasDown;
  static unsigned long changedAt;
  bool down = digitalRead(BUTTON) == LOW;
  if (down != wasDown && millis() - changedAt > 30) { // contacts bounce for a few milliseconds
    wasDown = down;
    changedAt = millis();
    if (down) {
      tellPerson = tellEveryone = true;
      confirmedAt = askedAt = 0;
      Serial.println("Pressed");
    }
  }

  if (tellPerson && !transfer && mesh.send(person, "Help needed", &transfer) != BTM_OK) transfer = 0;
  if (tellEveryone && mesh.connections() && (!askedAt || millis() - askedAt > 60000)) {
    askedAt = millis(); // if nobody takes it now, somebody still can within a minute: see passedOn()
    passedOn(mesh.sayToEveryone("Help needed", true));
  }

  bool light = mesh.led();
  if (tellPerson) light = millis() % 250 < 125;
  else if (confirmedAt && millis() - confirmedAt < 10000) light = true;
  setBuiltinLed(light);
}
