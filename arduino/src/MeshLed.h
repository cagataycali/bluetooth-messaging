/* setBuiltinLed(on) for the boards on which LED_BUILTIN is not simply an output that lights up when high. */
#ifndef MESH_LED_H
#define MESH_LED_H
#include <Arduino.h>

#if defined(ARDUINO_NICLA)
/* Nicla Sense ME and Voice: the LED has its own chip, an IS31FL3194 on the internal I2C bus. Arduino's Nicla_System can
 * drive it, but takes 2 KB of memory with its Wire objects and a thread. That is more than a sketch has left here. */
#include <mbed.h>
inline void setBuiltinLed(bool on) {
    static int8_t shown = -1;
    if (shown == on) return;
    static mbed::I2C bus(I2C_SDA1, I2C_SCL1);
    auto set = [](uint8_t reg, uint8_t value) {
        const char b[2] = {(char)reg, (char)value};
        bus.write(0x53 << 1, b, 2);
    };
    if (shown < 0) {
        set(0x4F, 0xC5); /* reset */
        set(0x01, 0x01); /* switch on, steady current */
        set(0x02, 0x07); /* use all three outputs */
        set(0x03, 0x00); /* at most 10 mA */
        set(0x04, 0x00);
    }
    shown = on;
    set(0x21, on ? 3 : 0);  /* green, dim */
    set(0x40, 0xC5);        /* show it */
}
#else
inline void setBuiltinLed(bool on) {
    pinMode(LED_BUILTIN, OUTPUT);
#if defined(ARDUINO_NICLA_VISION) || defined(ARDUINO_PORTENTA_H7_M7) || defined(ARDUINO_GIGA) /* lit when low */
    digitalWrite(LED_BUILTIN, on ? LOW : HIGH);
#else
    digitalWrite(LED_BUILTIN, on ? HIGH : LOW);
#endif
}
#endif
#endif
