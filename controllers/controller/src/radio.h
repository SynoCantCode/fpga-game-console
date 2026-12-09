// the controller's radio: ESP-NOW to the console's C6 (docs/controllers/architecture.md)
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

// turn on the radio for ESP-NOW on our channel, false if something failed
bool radio_start();

// this chip's own MAC address (6 bytes), its permanent ID
void radio_my_mac(uint8_t *mac);

// say HELLO to the console: broadcast, from our controller number with no player yet
// gives back false if the radio refused it
bool radio_send_hello(uint8_t controller_number);

// the oldest packet that arrived and was not taken yet, false if none
bool radio_take(RadioPacket *packet);
