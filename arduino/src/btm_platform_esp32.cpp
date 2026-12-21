/* ESP32 boards. NOT COMPILED AND NOT TESTED YET: written from the documentation of the ESP32 core for Arduino. */
#if defined(ARDUINO_ARCH_ESP32)
#include "btm_port.h"
#include <Arduino.h>
#include <Preferences.h>
#include <esp_random.h>

static BtmBuffers buffers;
BtmBuffers &btm_buffers = buffers;

namespace btm_platform {

const char *prepare_memory() { return NULL; }

/* True randomness only while Bluetooth or Wi-Fi is on, so begin() starts Bluetooth first. */
void random(uint8_t *buf, size_t len) { esp_fill_random(buf, len); }

const char *load_seed(uint8_t seed[BTM_SEED_LEN]) {
    Preferences flash; /* keeps its entries when a sketch is uploaded, and checks them with a checksum */
    if (!flash.begin("btm", false)) return "The flash memory is not available.";
    const char *error = NULL;
    if (!flash.isKey("seed")) {
        random(seed, BTM_SEED_LEN);
        if (flash.putBytes("seed", seed, BTM_SEED_LEN) != BTM_SEED_LEN) error = "The identity cannot be written to flash.";
    }
    if (!error && (flash.getBytesLength("seed") != BTM_SEED_LEN || flash.getBytes("seed", seed, BTM_SEED_LEN) != BTM_SEED_LEN))
        error = "The identity in flash cannot be read.";
    flash.end();
    return error;
}

static void radio_work(void *) { for (;;) btm_radio::step(5); }
void start_radio_thread() { xTaskCreate(radio_work, "mesh radio", 4096, NULL, 2, NULL); } /* loop() has priority 1 */
}
#endif
