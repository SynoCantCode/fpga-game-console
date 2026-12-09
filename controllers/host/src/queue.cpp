// the messages waiting to go to the board, a ring buffer of bytes
#include "queue.h"

const int QUEUE_BYTES = 4096;
static uint8_t bytes[QUEUE_BYTES];
// the next byte to write, and the oldest byte not taken yet
static int write_at = 0;
static int read_at = 0;

// how many bytes are waiting
static int used() {
    return (write_at - read_at + QUEUE_BYTES) % QUEUE_BYTES;
}

// the byte k places after the oldest one
static uint8_t peek(int k) {
    return bytes[(read_at + k) % QUEUE_BYTES];
}

bool queue_add(uint8_t type, const uint8_t *data, int length) {
    // one byte always stays empty so full and empty look different
    if (used() + 2 + length > QUEUE_BYTES - 1) return false;
    bytes[write_at] = type;
    write_at = (write_at + 1) % QUEUE_BYTES;
    bytes[write_at] = length;
    write_at = (write_at + 1) % QUEUE_BYTES;
    for (int i = 0; i < length; i++) {
        bytes[write_at] = data[i];
        write_at = (write_at + 1) % QUEUE_BYTES;
    }
    return true;
}

bool queue_empty() {
    return used() == 0;
}

int queue_take(uint8_t *out, int max) {
    int taken = 0;
    // whole messages only, never half of one
    while (taken + 2 <= used()) {
        int size = 2 + peek(taken + 1);
        if (taken + size > max) break;
        for (int i = 0; i < size; i++) out[taken + i] = peek(taken + i);
        taken += size;
    }
    read_at = (read_at + taken) % QUEUE_BYTES;
    return taken;
}
