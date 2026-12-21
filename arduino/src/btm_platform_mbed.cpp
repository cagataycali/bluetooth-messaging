/* Boards with Arduino's Mbed core: Nicla Sense ME, Nicla Voice, Nicla Vision, Nano 33 BLE and relatives. */
#if defined(ARDUINO_ARCH_MBED)
#include "btm_port.h"
#include <Arduino.h>
#include <FlashIAP.h>
#include <mbed.h>
#include <new>
#include <rtos.h>
#include <string.h>
#include <trng_api.h>

#if defined(ARDUINO_NICLA)
/* On the Nicla Sense ME and Nicla Voice malloc() can use 17 KB at best, and it grows in pages of 4096 bytes that end at
 * multiples of 4096. So it never reaches the last 3 KB below the stack for interrupts, and we take them for our buffers. */
extern "C" uint32_t __mbed_krbs_start; /* the end of the heap, from the linker script */
extern "C" caddr_t _sbrk(int);
#define SPARE ((uintptr_t)&__mbed_krbs_start & ~(uintptr_t)4095)
BtmBuffers &btm_buffers = *reinterpret_cast<BtmBuffers *>(SPARE);
#else
static BtmBuffers buffers;
BtmBuffers &btm_buffers = buffers;
#endif

namespace btm_platform {

const char *prepare_memory() {
#if defined(ARDUINO_NICLA)
    static bool done;
    if (done) return NULL; /* begin() is tried again after another error */
    if (SPARE + sizeof(BtmBuffers) > (uintptr_t)&__mbed_krbs_start || (uintptr_t)_sbrk(0) > SPARE)
        return "The memory of this board is laid out differently than expected.";
    new (&btm_buffers) BtmBuffers();
    /* The Bluetooth controller asks for 13000 bytes in one piece and halts the board if it does not get them. malloc()
     * would want four more pages for that, even with three quarters of a page left. So collect all pages beforehand. */
    void *volatile block = NULL; /* volatile, or the compiler may leave out the calls because nobody uses the block */
    for (size_t pages = 4 * 4096; pages && !block; pages -= 4096) block = malloc(pages - 32);
    free(block);
    block = malloc(13000 + 1900); /* what ArduinoBLE and the controller take together */
    if (!block) return "Too little memory is left for Bluetooth. Use fewer or smaller variables.";
    free(block);
    done = true;
#endif
    return NULL;
}

/* ---- Random numbers ---- */

void random(uint8_t *buf, size_t len) {
    static trng_t trng;
    static bool ready;
    if (!ready) trng_init(&trng);
    ready = true;
    while (len) {
        size_t got = 0;
        if (trng_get_bytes(&trng, buf, len, &got) || !got) {
            delay(1); /* never go on without real randomness */
            continue;
        }
        buf += got;
        len -= got;
    }
}

/* ---- The identity ----
 * One flash sector near the end holds: mark, seed, the seed's complement to recognise a write that was cut short.
 * Uploading a sketch leaves it alone unless the sketch is so large that it needs the space. */

enum { MARK = 8, RECORD = MARK + 2 * BTM_SEED_LEN, PADDED = 96 }; /* 96: a multiple of every supported write size */
static const uint8_t mark[MARK + 1] = "BTMSEED1";

static bool parse(const uint8_t *r, uint8_t seed[BTM_SEED_LEN]) {
    for (int i = 0; i < BTM_SEED_LEN; i++)
        if ((r[MARK + i] ^ r[MARK + BTM_SEED_LEN + i]) != 0xff) return false;
    if (memcmp(r, mark, MARK)) return false;
    memcpy(seed, r + MARK, BTM_SEED_LEN);
    return true;
}

static uint32_t seed_address(const mbed::FlashIAP &flash) {
    uint32_t end = flash.get_flash_start() + flash.get_flash_size();
#ifdef CM4_BINARY_START /* boards with a second processor can reserve the end of the flash for its program */
    if (CM4_BINARY_START > flash.get_flash_start() && CM4_BINARY_START < end) end = CM4_BINARY_START;
#endif
    uint32_t size = flash.get_sector_size(end - 1);
    /* Where sectors are small stay out of the last ones: Mbed's own storage and the bootloader use them. */
    return end - (size <= 8192 ? 4 : 1) * size;
}

static const char *load(mbed::FlashIAP &flash, uint8_t seed[BTM_SEED_LEN]) {
    uint8_t r[PADDED];
    uint32_t at = seed_address(flash);
    if (at < FLASHIAP_APP_ROM_END_ADDR) return "The sketch is so large that no flash is left for the identity.";
    if (flash.read(r, at, sizeof r)) return "The flash memory cannot be read.";
    if (parse(r, seed)) return NULL;
    bool empty = true;
    for (uint8_t b : r) empty = empty && b == flash.get_erase_value();
    if (!empty && memcmp(r, mark, MARK)) return "The flash sector for the identity holds data of another program.";

    memset(r, 0, sizeof r);
    memcpy(r, mark, MARK);
    random(r + MARK, BTM_SEED_LEN);
    for (int i = 0; i < BTM_SEED_LEN; i++) r[MARK + BTM_SEED_LEN + i] = (uint8_t)~r[MARK + i];
    bool ok = !flash.erase(at, flash.get_sector_size(at)) && !flash.program(r, at, sizeof r) &&
              !flash.read(r, at, sizeof r) && parse(r, seed);
    for (volatile uint8_t *p = r; p < r + sizeof r; p++) *p = 0;
    return ok ? NULL : "The identity cannot be written to flash.";
}

const char *load_seed(uint8_t seed[BTM_SEED_LEN]) {
    static_assert(RECORD <= PADDED, "");
    mbed::FlashIAP flash;
    if (flash.init()) return "The flash memory is not available.";
    const char *error = PADDED % flash.get_page_size() ? "The flash memory of this board is not supported." : load(flash, seed);
    flash.deinit();
    return error;
}

/* ---- The radio thread ---- */

/* The Bluetooth stack hands over received bytes through a buffer that holds a single full packet. While the core
 * calculates or the sketch waits for something, this thread keeps emptying it. */
static rtos::Thread radio_thread(osPriorityAboveNormal, sizeof(BtmBuffers::radio_stack), btm_buffers.radio_stack, "mesh radio");

static void radio_work() { for (;;) btm_radio::step(5); }
void start_radio_thread() { radio_thread.start(radio_work); }
}
#endif
