// the link's format, the same on both sides (docs/controllers/link.md)
// header: magic, version, N low, N high, count, ack, session, check
#pragma once
#include <stdint.h>

const uint8_t LINK_MAGIC = 0xC6;
// 2: every body ends with a CRC-16 of its messages
const uint8_t LINK_VERSION = 2;
const int HEADER_BYTES = 8;
// the CRC-16 at the end of a body
const int CRC_BYTES = 2;

// where each field is in a header
const int MAGIC_AT = 0;
const int VERSION_AT = 1;
const int LENGTH_LOW_AT = 2;
const int LENGTH_HIGH_AT = 3;
const int COUNT_AT = 4;
const int ACK_AT = 5;
// a random number picked at power on: a new one tells the other side we restarted
const int SESSION_AT = 6;
const int CHECK_AT = 7;

// message types: one list for the link and the radio, it lives in radio_protocol.h
#include "radio_protocol.h"

// bytes 0 to 6 added together, the low 8 bits
inline uint8_t header_check(const uint8_t *h) {
    uint8_t sum = 0;
    for (int i = 0; i < CHECK_AT; i++) sum += h[i];
    return sum;
}

// fill in a header: n body bytes, our body's count, the last count we received from the other side
inline void make_header(uint8_t *h, int n, uint8_t count, uint8_t ack, uint8_t session) {
    h[MAGIC_AT] = LINK_MAGIC;
    h[VERSION_AT] = LINK_VERSION;
    h[LENGTH_LOW_AT] = n & 0xFF;
    h[LENGTH_HIGH_AT] = (n >> 8) & 0xFF;
    h[COUNT_AT] = count;
    h[ACK_AT] = ack;
    h[SESSION_AT] = session;
    h[CHECK_AT] = header_check(h);
}

// CRC-16 (CCITT: polynomial 0x1021, start 0xFFFF) of count bytes
// catches every single flipped bit and almost every bigger error
inline uint16_t crc16(const uint8_t *bytes, int count) {
    uint16_t crc = 0xFFFF;
    for (int i = 0; i < count; i++) {
        crc ^= (uint16_t)bytes[i] << 8;
        for (int bit = 0; bit < 8; bit++) {
            if (crc & 0x8000) crc = (crc << 1) ^ 0x1021;
            else crc = crc << 1;
        }
    }
    return crc;
}

// true if magic, version and check are right and the length fits a swap
inline bool header_ok(const uint8_t *h) {
    int n = h[LENGTH_LOW_AT] | (h[LENGTH_HIGH_AT] << 8);
    return h[MAGIC_AT] == LINK_MAGIC && h[VERSION_AT] == LINK_VERSION && h[CHECK_AT] == header_check(h) && n <= 512;
}

// how many body bytes the header says
inline int header_length(const uint8_t *h) {
    return h[LENGTH_LOW_AT] | (h[LENGTH_HIGH_AT] << 8);
}
