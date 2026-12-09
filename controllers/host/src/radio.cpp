// the console's radio: ESP-NOW to the controllers
#include <Arduino.h>
#include <WiFi.h>
#include <esp_now.h>
#include <esp_wifi.h>
#include <string.h>
#include "radio.h"
#include "radio_protocol.h"

// the channel the console and every controller use (2.4 GHz channel 1)
const uint8_t RADIO_CHANNEL = 1;

// the mailbox: packets wait here until loop() takes them (a ring of 8)
const int MAILBOX_SIZE = 8;
static RadioPacket mailbox[MAILBOX_SIZE];
static volatile int mail_write = 0;
static volatile int mail_read = 0;
static volatile uint32_t received = 0;
static volatile uint32_t lost = 0;

// the radio's own task calls this for every packet: only copy it, never print or wait here
static void on_receive(const esp_now_recv_info_t *info, const uint8_t *data, int length) {
    received++;
    int next = (mail_write + 1) % MAILBOX_SIZE;
    if (next == mail_read || length > RADIO_MAX_BYTES) {
        lost++;
        return;
    }
    memcpy(mailbox[mail_write].from_mac, info->src_addr, 6);
    mailbox[mail_write].length = length;
    memcpy(mailbox[mail_write].bytes, data, length);
    mail_write = next;
}

bool radio_start() {
    // station mode = just the radio, it never joins a WiFi network
    WiFi.mode(WIFI_STA);
    esp_wifi_set_channel(RADIO_CHANNEL, WIFI_SECOND_CHAN_NONE);
    if (esp_now_init() != ESP_OK) {
        return false;
    }
    // call on_receive for every packet that arrives
    return esp_now_register_recv_cb(on_receive) == ESP_OK;
}

bool radio_take(RadioPacket *packet) {
    if (mail_read == mail_write) {
        return false;
    }
    *packet = mailbox[mail_read];
    mail_read = (mail_read + 1) % MAILBOX_SIZE;
    return true;
}

uint32_t radio_received() { return received; }
uint32_t radio_lost() { return lost; }

// ESP-NOW only sends to partners it knows: add this MAC once
static bool add_partner(const uint8_t *mac) {
    if (esp_now_is_peer_exist(mac)) {
        return true;
    }
    esp_now_peer_info_t partner = {};
    memcpy(partner.peer_addr, mac, 6);
    partner.channel = RADIO_CHANNEL;
    partner.encrypt = false;
    return esp_now_add_peer(&partner) == ESP_OK;
}

bool radio_send_welcome(const uint8_t *mac, uint8_t controller, uint8_t player) {
    if (!add_partner(mac)) {
        return false;
    }
    // TO = the controller in the high 4 bits, its new player number in the low 4
    uint8_t to = (controller << 4) | player;
    uint8_t welcome[7] = { RADIO_MAGIC, RADIO_VERSION, ID_CONSOLE, to, MSG_WELCOME, 1, player };
    return esp_now_send(mac, welcome, sizeof(welcome)) == ESP_OK;
}
