// the controller's firmware (docs/controllers/architecture.md)
#include <Arduino.h>
#include "buttons.h"
#include "stick.h"
#include "settings.h"
#include "radio.h"
#include "radio_protocol.h"

// what radio_start said
bool radio_ok = false;
// one packet taken from the radio's mailbox
RadioPacket packet;

// what settings_load found
Settings settings;
bool have_settings = false;

// what buttons_start said
bool expander_answered = false;
// the button byte we last printed
uint8_t last_buttons = 0xFF;

// print a byte as 8 binary digits
void print_binary(uint8_t value) {
    for (int bit = 7; bit >= 0; bit--) {
        Serial.print((value >> bit) & 1);
        if (bit == 5) Serial.print(' ');
    }
}

// runs once at power on
void setup() {
    // open the usb serial port so we can read what it says
    Serial.begin(115200);
    // never wait for the pc: if nothing reads the messages they are dropped, the controller never stalls
    Serial.setTxTimeoutMs(0);
    expander_answered = buttons_start();
    stick_start();
    have_settings = settings_load(&settings);
    radio_ok = radio_start();
    // the saved centre wins over the one just measured (the stick may be held while it starts)
    // a centre of 0 means "not set": keep the measured one
    if (have_settings && settings.center_x != 0 && settings.center_y != 0) {
        stick_set_center(settings.center_x, settings.center_y);
    }
    // never set up: flash.sh writes the settings (number, centre, the console's MAC)
    if (!have_settings) {
        Serial.print("settings: this controller is not set up yet, run flash.sh\r\n");
    }
}

// runs over and over forever
void loop() {
    // TEST for the settings template: show every field every 2 seconds
    static uint32_t last_settings = 0;
    if (millis() - last_settings >= 2000) {
        last_settings = millis();
        uint8_t *c = settings.console_mac;
        uint8_t *s = settings.self_mac;
        Serial.printf("settings: number %d, centre x %d y %d, console %02X:%02X:%02X:%02X:%02X:%02X%s, self copy %02X:%02X:%02X:%02X:%02X:%02X%s\r\n",
                      settings.number, settings.center_x, settings.center_y,
                      c[0], c[1], c[2], c[3], c[4], c[5], mac_is_unset(c) ? " (not set)" : "",
                      s[0], s[1], s[2], s[3], s[4], s[5], mac_is_unset(s) ? " (not set)" : "");
    }
    // TEST for radio_send_hello: say HELLO every 2 seconds
    static uint32_t last_hello = 0;
    if (millis() - last_hello >= 2000) {
        last_hello = millis();
        bool sent = radio_send_hello(settings.number);
        Serial.printf("HELLO from controller %d: %s\r\n", settings.number, sent ? "handed to the radio" : "REFUSED");
    }
    // TEST for WELCOME: a packet for us from the console? print what it says
    if (radio_take(&packet)) {
        uint8_t *p = packet.bytes;
        bool for_me = (p[3] >> 4) == settings.number;
        if (packet.length >= 7 && p[0] == RADIO_MAGIC && p[2] == ID_CONSOLE && for_me && p[4] == MSG_WELCOME) {
            Serial.printf("WELCOME: I'm player %d, the console is %02X:%02X:%02X:%02X:%02X:%02X\r\n", p[6],
                          packet.from_mac[0], packet.from_mac[1], packet.from_mac[2],
                          packet.from_mac[3], packet.from_mac[4], packet.from_mac[5]);
        }
    }
    // TEST for stick_read: print x and y whenever they change
    static int8_t last_x = 99, last_y = 99;
    int8_t x, y;
    stick_read(&x, &y);
    if (x != last_x || y != last_y) {
        last_x = x;
        last_y = y;
        Serial.printf("stick x %+4d  y %+4d\r\n", x, y);
    }
    // TEST for buttons_read: print the button byte whenever it changes (000 S H B R L)
    uint8_t buttons = buttons_read();
    if (buttons != last_buttons) {
        last_buttons = buttons;
        Serial.print("buttons ");
        print_binary(buttons);
        Serial.println();
    }
    delay(5);
}
