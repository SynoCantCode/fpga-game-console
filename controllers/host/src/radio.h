// the console's radio: ESP-NOW to the controllers (docs/controllers/architecture.md)
#pragma once
#include <stdint.h>

// the biggest radio packet ESP-NOW v2 carries
const int RADIO_MAX_BYTES = 1470;

// one packet that arrived
struct RadioPacket {
    uint8_t from_mac[6];
    int length;
    uint8_t bytes[RADIO_MAX_BYTES];
};

// turn on the radio for ESP-NOW on our channel and start listening, false if something failed
bool radio_start();

// the oldest packet that arrived and was not taken yet, false if none
bool radio_take(RadioPacket *packet);

// how many packets arrived in all, and how many were lost because the mailbox was full
uint32_t radio_received();
uint32_t radio_lost();

// answer one controller directly: "you're player N" (unicast to its MAC, the radio confirms and retries)
bool radio_send_welcome(const uint8_t *mac, uint8_t controller, uint8_t player);
