// the C6's side of the link to the board: the SPI slave and the ATTN wire
// only moves bytes, what they mean is in the protocol (docs/controllers/link.md)
#pragma once
#include <stdint.h>

// the most bytes one swap can carry, the board's buffer is 512
const int LINK_MAX_BYTES = 512;

// set up the SPI slave on the PMOD pins and the ATTN pin (low)
void link_start();

// hand the SPI driver count bytes to send at the board's next swap
// count must be exactly what the board will clock (8 for a header, the bigger N for a body)
void link_load(const uint8_t *bytes, int count);

// true once the board has clocked the loaded swap
// copies what the board sent into in and how many bytes into count
bool link_swap_done(uint8_t *in, int *count);

// one short ATTN pulse, the board sees the rise
void link_pulse_attn();
