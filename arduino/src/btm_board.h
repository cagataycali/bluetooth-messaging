/* Which boards can run this, and how much memory each gives to the core. Included by core/include/btm.h. */
#ifndef BTM_BOARD_H
#define BTM_BOARD_H

#if defined(BTM_HOST_TEST)
/* test/ chooses the sizes itself */
#elif defined(__AVR__)
#error "BluetoothMessaging and Bluetooth need about 30 KB of RAM. AVR boards such as the Uno, Nano and Mega have 2 to 8 KB and cannot run it. See README.md for boards that can."
#elif defined(TARGET_RP2040) || defined(ARDUINO_ARCH_RP2040)
#error "BluetoothMessaging: the RP2040 has no random number generator that is good enough for keys, so this board is not supported. See README.md."
#elif defined(ARDUINO_ARCH_ESP32)
#include <sdkconfig.h>
#if !defined(CONFIG_BT_ENABLED)
#error "BluetoothMessaging: this kind of ESP32 has no Bluetooth LE."
#endif
#elif !defined(ARDUINO_ARCH_MBED) || !defined(DEVICE_TRNG) || !defined(DEVICE_FLASH) || !defined(FEATURE_BLE)
#error "BluetoothMessaging needs Bluetooth LE, a hardware random number generator and flash memory that it knows how to use. This board is missing one of them or is not supported yet. See README.md."
#endif

#if defined(ARDUINO_NICLA)
/* Nicla Sense ME and Nicla Voice: 64 KB of RAM, of which the Bluetooth controller takes 13 KB from the heap when it
 * starts, and it is built for one connection. The bulk queue stays empty: with one connection there is nothing to pass
 * on, and every message that fits BTM_SEND_MAX goes out in a single packet through the other queue. */
#define BTM_MAX_LINKS 1
#define BTM_CTRL_QUEUE 720 /* the longest publication and our announcement */
#define BTM_BULK_QUEUE 16
#define BTM_MAX_HANDSHAKES 1
#define BTM_SEEN 32
#define BTM_INBOX 1024
#define BTM_OUTBOX 256
#define BTM_RADIO_FRAME 120 /* shorter frames: less stack, and the receive buffer of ArduinoBLE (256 bytes) holds two */
#define BTM_LONG_MAX 0
#define BTM_SEND_MAX 200
/* loop() has 3 KB of stack. Merging the core's functions into one large one would use several hundred bytes more. */
#if defined(__GNUC__) && !defined(__clang__) && !defined(__cplusplus)
#pragma GCC optimize("no-inline")
#endif
#elif defined(ARDUINO_ARCH_MBED) || defined(ARDUINO_ARCH_ESP32) || defined(BTM_HOST_LARGE_BOARD)
/* 256 KB of RAM and more: room for several connections and a larger neighbourhood. */
#if defined(ARDUINO_ARCH_ESP32)
#define BTM_MAX_LINKS 3 /* NimBLE-Arduino's default limit */
#else
#define BTM_MAX_LINKS 4
#endif
#define BTM_MAX_PEERS 32
#define BTM_MAX_SESSIONS 8
#define BTM_MAX_HANDSHAKES 3
#define BTM_MAX_TX 4
#define BTM_SEEN 512
#define BTM_PAST 32
#define BTM_DONE 32
#define BTM_MAX_NEAR 8
#define BTM_MAX_SUBS 8
#define BTM_CTRL_QUEUE 2200
#define BTM_BULK_QUEUE 4400
#define BTM_URGENT_QUEUE 1024 /* calls for help that the board passes on overtake the rest */
#define BTM_INBOX 8192
#define BTM_OUTBOX 2048
#define BTM_LONG_MAX 2000
#else
#define BTM_DONE 32
#define BTM_INBOX 2048
#define BTM_OUTBOX 1024
#define BTM_LONG_MAX 1000
#endif

#define BTM_MAX_RX 1 /* messages received in pieces at the same time: the sketch has one buffer for them */

/* Longest frame. 244 is what fits a single radio packet, so that ArduinoBLE never has to join pieces. */
#ifndef BTM_RADIO_FRAME
#if defined(ARDUINO_ARCH_ESP32)
#define BTM_RADIO_FRAME 512
#else
#define BTM_RADIO_FRAME 244
#endif
#endif
/* BTM_INBOX and BTM_OUTBOX: bytes waiting between the Bluetooth stack and the core, powers of two.
 * BTM_LONG_MAX: longest message that can be received in pieces. One that fits a single packet, about 400 bytes, always
 * can. BTM_SEND_MAX: longest message that can be sent. */
#ifndef BTM_SEND_MAX
#define BTM_SEND_MAX 400
#endif
#endif
