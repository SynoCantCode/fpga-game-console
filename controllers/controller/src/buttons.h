// the controller's 5 buttons, on the PCF8575 expander (docs/controllers/wiring.md)
#pragma once
#include <stdint.h>

// start I2C and set every expander pin high, gives back false if the expander does not answer
bool buttons_start();

// our button byte: 000 S H B R L, 1 = pressed (bit 0 L, 1 R, 2 B, 3 H, 4 S)
uint8_t buttons_read();
