// the controller's radio: ESP-NOW to the console's C6
#include <Arduino.h>
#include <WiFi.h>
#include <esp_now.h>
#include <esp_wifi.h>
#include "radio.h"
#include "radio_protocol.h"

// the channel the console and every controller use (2.4 GHz channel 1)
const uint8_t RADIO_CHANNEL = 1;
// "everyone": a packet to this address reaches every radio on the channel
const uint8_t BROADCAST_MAC[6] = { 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF };

// the mailbox: packets wait here until loop() takes them (a ring of 8)
const int MAILBOX_SIZE = 8;
static RadioPacket mailbox[MAILBOX_SIZE];
static volatile int mail_write = 0;
static volatile int mail_read = 0;

// the radio's own task calls this for every packet: only copy it, never print or wait here
static void on_receive(const esp_now_recv_info_t *info, const uint8_t *data, int length) {
    int next = (mail_write + 1) % MAILBOX_SIZE;
    if (next == mail_read || length > RADIO_MAX_BYTES) {
        return;
    }
    memcpy(mailbox[mail_write].from_mac, info->src_addr, 6);
    mailbox[mail_write].length = length;
    memcpy(mailbox[mail_write].bytes, data, length);
    mail_write = next;
}

bool radio_take(RadioPacket *packet) {
    if (mail_read == mail_write) {
        return false;
    }
    *packet = mailbox[mail_read];
    mail_read = (mail_read + 1) % MAILBOX_SIZE;
    return true;
}

bool radio_start() {
    // station mode = just the radio, it never joins a WiFi network
    WiFi.mode(WIFI_STA);
    esp_wifi_set_channel(RADIO_CHANNEL, WIFI_SECOND_CHAN_NONE);
    if (esp_now_init() != ESP_OK) {
        return false;
    }
    // call on_receive for every packet that arrives
    esp_now_register_recv_cb(on_receive);
    // ESP-NOW only sends to partners it knows: add "everyone" for the first HELLO
    esp_now_peer_info_t everyone = {};
    memcpy(everyone.peer_addr, BROADCAST_MAC, 6);
    everyone.channel = RADIO_CHANNEL;
    everyone.encrypt = false;
    return esp_now_add_peer(&everyone) == ESP_OK;
}

void radio_my_mac(uint8_t *mac) {
    esp_wifi_get_mac(WIFI_IF_STA, mac);
}

bool radio_send_hello(uint8_t controller_number) {
    // our controller number in the high 4 bits, player 0 = none yet
    uint8_t from = controller_number << 4;
    uint8_t hello[6] = { RADIO_MAGIC, RADIO_VERSION, from, ID_CONSOLE, MSG_HELLO, 0 };
    // esp_now_send copies the bytes into the radio's own buffer, so hello can go away after this
    return esp_now_send(BROADCAST_MAC, hello, sizeof(hello)) == ESP_OK;
}
