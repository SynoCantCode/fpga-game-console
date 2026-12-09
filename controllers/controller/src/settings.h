// the controller's saved settings, in the flash's nvs partition (survives power-off and firmware uploads)
// a template every controller fills in at flashing, from controller_info.csv and host_info.csv
// only permanent things live here (docs/controllers/architecture.md, docs/controllers/system.md)
#pragma once
#include <stdint.h>

struct Settings {
    // the controller number, 1 - 14 (0 = not set up yet)
    uint8_t number;
    // where the stick rests, raw 0 - 4095 (0 = unknown: measure it at power-on)
    int16_t center_x;
    int16_t center_y;
    // the console's MAC (all 0 = unknown: say HELLO to everyone)
    uint8_t console_mac[6];
    // a copy of this chip's own MAC: if it differs from the real one, these settings belong to another controller
    uint8_t self_mac[6];
};

// read the saved settings into settings; anything not saved keeps its "not set" value (0)
// gives back false if the controller was never set up (no number)
bool settings_load(Settings *settings);

// write settings into nvs, they survive power-off and firmware uploads
void settings_save(const Settings *settings);

// true if all 6 bytes are 0 (a MAC that was never set)
bool mac_is_unset(const uint8_t *mac);
