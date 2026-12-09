// the radio's format, the same on the controller and the console (docs/controllers/architecture.md)
// packet: magic, version, FROM, TO, then messages (type, length, data)
#pragma once
#include <stdint.h>

const uint8_t RADIO_MAGIC = 0xC6;
const uint8_t RADIO_VERSION = 1;

// ID bytes: high 4 bits = controller (0 none, 1-14, 15 all), low 4 bits = player (0 none, 1-14, 15 all)
const uint8_t ID_CONSOLE = 0x01;
const uint8_t ID_ALL_CONTROLLERS = 0xF0;
const uint8_t ID_ALL_PLAYERS = 0x0F;

// message types, one list for the radio and the link
const uint8_t MSG_KEY = 1;
const uint8_t MSG_RADIO_PACKET = 2;
const uint8_t MSG_HELLO = 3;
const uint8_t MSG_WELCOME = 4;
const uint8_t MSG_HEARTBEAT = 5;
const uint8_t MSG_INPUT = 6;
