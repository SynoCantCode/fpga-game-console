// the controller's stick: two potentiometers read by the C6's ADC (docs/controllers/wiring.md)
#pragma once
#include <stdint.h>

// measure where the stick rests, that spot becomes 0 (don't touch the stick while it starts)
void stick_start();

// use a saved centre (from settings) instead of the one measured at start-up
void stick_set_center(int x, int y);

// the stick right now: x and y from -127 to +127, 0 = resting (x: + = right, y: + = up)
void stick_read(int8_t *x, int8_t *y);

// TEST: the resting spot stick_start measured, raw 0 - 4095
int stick_center_x();
int stick_center_y();
