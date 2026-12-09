// the controller's saved settings, in the flash's nvs partition
#include <Arduino.h>
#include <Preferences.h>
#include <string.h>
#include "settings.h"

// the nvs "drawer" all our settings sit in
const char *SETTINGS_SPACE = "controller";

bool settings_load(Settings *settings) {
    // start from the "not set" values: all 0
    memset(settings, 0, sizeof(Settings));
    Preferences saved;
    // true = read only
    saved.begin(SETTINGS_SPACE, true);
    settings->number = saved.getUChar("number", 0);
    settings->center_x = saved.getShort("center_x", 0);
    settings->center_y = saved.getShort("center_y", 0);
    saved.getBytes("console_mac", settings->console_mac, 6);
    saved.getBytes("self_mac", settings->self_mac, 6);
    saved.end();
    return settings->number != 0;
}

void settings_save(const Settings *settings) {
    Preferences saved;
    // false = read and write
    saved.begin(SETTINGS_SPACE, false);
    saved.putUChar("number", settings->number);
    saved.putShort("center_x", settings->center_x);
    saved.putShort("center_y", settings->center_y);
    saved.putBytes("console_mac", settings->console_mac, 6);
    saved.putBytes("self_mac", settings->self_mac, 6);
    saved.end();
}

bool mac_is_unset(const uint8_t *mac) {
    for (int i = 0; i < 6; i++) {
        if (mac[i] != 0) return false;
    }
    return true;
}
