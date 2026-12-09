// the messages waiting to go to the board, a ring buffer of bytes
// each message is type, length, data
#pragma once
#include <stdint.h>

// add one message, false if there is no room (it is dropped)
bool queue_add(uint8_t type, const uint8_t *data, int length);

// true if nothing is waiting
bool queue_empty();

// move whole messages from the front into out, at most max bytes, gives back how many bytes
int queue_take(uint8_t *out, int max);
