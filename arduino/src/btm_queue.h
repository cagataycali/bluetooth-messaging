/* Carries small records between two threads without a lock: exactly one thread pushes and one pops.
 * On ESP32 those threads can even run on different processor cores, hence the atomic operations. */
#ifndef BTM_QUEUE_H
#define BTM_QUEUE_H
#include <stdint.h>

template <uint16_t SIZE> class BtmQueue {
    static_assert(SIZE >= 256 && SIZE <= 32768 && (SIZE & (SIZE - 1)) == 0, "the size must be a power of two");

public:
    /* keep: bytes that must stay free afterwards. Returns false, storing nothing, if there is no room. */
    bool push(uint8_t tag, const uint8_t *data, uint16_t len, uint16_t keep = 0) {
        if (room() < len + keep) return false;
        uint16_t at = _tail;
        put(at++, tag);
        put(at++, (uint8_t)len);
        put(at++, (uint8_t)(len >> 8));
        while (len--) put(at++, *data++);
        __atomic_store_n(&_tail, at, __ATOMIC_RELEASE);
        return true;
    }
    /* Copies the oldest record and returns its length, or -1 if there is none. It stays until drop(). */
    int peek(uint8_t *tag, uint8_t *out) const {
        if (empty()) return -1;
        uint16_t at = _head;
        *tag = get(at++);
        uint16_t len = (uint16_t)(get(at) | get((uint16_t)(at + 1)) << 8);
        at = (uint16_t)(at + 2);
        for (uint16_t i = 0; i < len; i++) out[i] = get(at++);
        return len;
    }
    void drop() {
        uint16_t len = (uint16_t)(get((uint16_t)(_head + 1)) | get((uint16_t)(_head + 2)) << 8);
        __atomic_store_n(&_head, (uint16_t)(_head + 3 + len), __ATOMIC_RELEASE);
    }
    bool empty() const { return __atomic_load_n(&_tail, __ATOMIC_ACQUIRE) == __atomic_load_n(&_head, __ATOMIC_ACQUIRE); }
    /* Longest record that fits now. */
    int room() const {
        return SIZE - (uint16_t)(__atomic_load_n(&_tail, __ATOMIC_ACQUIRE) - __atomic_load_n(&_head, __ATOMIC_ACQUIRE)) - 3;
    }

private:
    void put(uint16_t at, uint8_t v) { _buf[at & (SIZE - 1)] = v; }
    uint8_t get(uint16_t at) const { return _buf[at & (SIZE - 1)]; }
    uint8_t _buf[SIZE];
    uint16_t _head = 0, _tail = 0; /* run freely and wrap */
};
#endif
