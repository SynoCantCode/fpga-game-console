// the controller's 5 buttons, on the PCF8575 expander (docs/controllers/wiring.md)
#include <Arduino.h>
#include <Wire.h>
#include "buttons.h"

// the expander's I2C address, 0010 0000
const uint8_t EXPANDER_ADDRESS = 0x20;

bool buttons_start() {
    // I2C on the XIAO's SDA D4 and SCL D5
    Wire.begin();
    // all 16 pins high: a button pin must be high to be read (pressing pulls it to 0),
    // and P10 high keeps the screen out of reset
    Wire.beginTransmission(EXPANDER_ADDRESS);
    Wire.write(0xFF);
    Wire.write(0xFF);
    // 0 = the expander answered
    return Wire.endTransmission() == 0;
}

// where each of our buttons sits on the expander (P00-P07 = bits 0-7, P10-P17 = bits 8-15)
// our bit 0 L = P15, 1 R = P14, 2 B = P01, 3 H = P13, 4 S = P05
const int EXPANDER_BIT[5] = { 13, 12, 1, 11, 5 };

uint8_t buttons_read() {
    // read: the expander sends its 16 pins as 2 bytes, P00-P07 first
    if (Wire.requestFrom(EXPANDER_ADDRESS, (size_t)2) != 2) {
        // no answer: say nothing is pressed
        return 0;
    }
    uint16_t low = Wire.read();
    uint16_t high = Wire.read();
    uint16_t pins = low | (high << 8);
    uint8_t pressed = 0;
    for (int button = 0; button < 5; button++) {
        // the expander says 0 = pressed, our byte says 1 = pressed
        if ((pins & (1 << EXPANDER_BIT[button])) == 0) {
            pressed |= 1 << button;
        }
    }
    return pressed;
}
