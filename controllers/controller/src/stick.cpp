// the controller's stick: two potentiometers read by the C6's ADC (docs/controllers/wiring.md)
#include <Arduino.h>
#include "stick.h"

// the stick's two wires (it is mounted sideways: stick_read will turn them)
const int STICK_X_PIN = D0;
const int STICK_Y_PIN = D1;

// the resting spot, raw 0 - 4095
static int center_x = 2048;
static int center_y = 2048;

// how far each side reaches, raw: starts as a guess, widens as the stick goes further
static int low_x, high_x, low_y, high_y;

// it is mounted sideways: the X wire is really up/down, and a higher reading means up
const bool SWAP_AXES = true;
const bool FLIP_UP_DOWN = true;
const bool FLIP_LEFT_RIGHT = false;

// closer to 0 than this = 0, so a stick at rest never twitches
const int DEAD_ZONE = 8;

// one axis, many readings averaged: the ADC jitters a little each time
static int read_average(int pin, int count) {
    int total = 0;
    for (int i = 0; i < count; i++) {
        total += analogRead(pin);
    }
    return total / count;
}

void stick_start() {
    // the ADC gives 12-bit numbers: 0 (0 V) to 4095 (3.3 V)
    analogReadResolution(12);
    center_x = read_average(STICK_X_PIN, 64);
    center_y = read_average(STICK_Y_PIN, 64);
    // a guess for the edges until the stick shows the real ones
    low_x = center_x - 1200;
    high_x = center_x + 1200;
    low_y = center_y - 1200;
    high_y = center_y + 1200;
}

void stick_set_center(int x, int y) {
    center_x = x;
    center_y = y;
    // the edge guesses move with the centre
    low_x = center_x - 1200;
    high_x = center_x + 1200;
    low_y = center_y - 1200;
    high_y = center_y + 1200;
}

// one axis: raw -> -127 ... +127, each side of the centre scaled on its own
// (a cheap stick reaches further one way than the other)
static int scale_axis(int raw, int center, int *low, int *high) {
    // learn the edges: a reading further out than ever before becomes the new edge
    if (raw < *low) *low = raw;
    if (raw > *high) *high = raw;
    int value;
    if (raw < center) {
        value = -127 * (center - raw) / (center - *low);
    } else {
        value = 127 * (raw - center) / (*high - center);
    }
    if (value > -DEAD_ZONE && value < DEAD_ZONE) value = 0;
    return value;
}

void stick_read(int8_t *x, int8_t *y) {
    int raw_x = read_average(STICK_X_PIN, 4);
    int raw_y = read_average(STICK_Y_PIN, 4);
    int across = scale_axis(raw_x, center_x, &low_x, &high_x);
    int up = scale_axis(raw_y, center_y, &low_y, &high_y);
    // turn it the way the stick sits in the controller
    if (SWAP_AXES) {
        int swap = across;
        across = up;
        up = swap;
    }
    if (FLIP_UP_DOWN) up = -up;
    if (FLIP_LEFT_RIGHT) across = -across;
    *x = across;
    *y = up;
}

int stick_center_x() { return center_x; }
int stick_center_y() { return center_y; }
