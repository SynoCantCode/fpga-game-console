// the console's C6: the link to the board (docs/controllers/link.md)
// keys typed on the usb serial become KEY messages, the board takes them in exchanges:
// swap 1 = the headers (8 bytes), swap 2 = the bodies (the bigger N), ATTN before each = "loaded"
#include <Arduino.h>
#include <stdarg.h>
#include "link.h"
#include "protocol.h"
#include "queue.h"
#include "radio.h"
#include "radio_protocol.h"

// which swap is loaded and waiting for the board's clock
enum State { HEADER_LOADED, BODY_LOADED };
State state = HEADER_LOADED;

// what we send: the header, and the body built from in_flight
uint8_t header_out[HEADER_BYTES];
uint8_t body_out[LINK_MAX_BYTES];
// what the board clocked to us in the last swap
uint8_t swap_in[LINK_MAX_BYTES];

// the messages sent to the board but not acked yet, kept so they can be sent again
uint8_t in_flight[LINK_MAX_BYTES];
int in_flight_bytes = 0;
// true once in_flight went out in a body, then the board's next ack decides
bool in_flight_sent = false;
// our body's count, 1 to 255 (0 = nothing sent yet)
uint8_t our_count = 0;

// what the header we loaded says, and what the board's header said
int announced = 0;
int body_bytes = 0;
int board_bytes = 0;
uint8_t board_count = 0;
// the last board body we kept, our ack
uint8_t last_board_count = 0;

// our session, 1 to 255, picked at power on: the board resets its "last body" when it changes
uint8_t session = 0;

// true after an ATTN pulse until the board clocks that swap
bool pulsed = false;
// when we last pulsed: a pulse the board missed is sent again after REPULSE_MS
uint32_t pulsed_at = 0;
const uint32_t REPULSE_MS = 5;

// what radio_start said
bool radio_ok = false;
// one packet taken from the radio's mailbox
RadioPacket packet;

// which player number each controller has (index = controller number 1-14, 0 = none)
// for now the C6 decides; later the kernel owns this table
uint8_t player_of[15] = { 0 };

// the lowest player number no controller has, 0 if all 14 are taken
uint8_t lowest_free_player() {
    for (uint8_t player = 1; player <= 14; player++) {
        bool taken = false;
        for (int c = 1; c <= 14; c++) {
            if (player_of[c] == player) taken = true;
        }
        if (!taken) return player;
    }
    return 0;
}

// counters for the status line
uint32_t keys_queued = 0, exchanges = 0, resends = 0, bad_headers = 0, dropped = 0, repulses = 0;

// print only if the usb has room, a full usb buffer must never stop the link
void say(const char *format, ...) {
    char line[128];
    va_list args;
    va_start(args, format);
    int length = vsnprintf(line, sizeof(line), format, args);
    va_end(args);
    if (Serial.availableForWrite() >= length) Serial.write((const uint8_t *)line, length);
}

// tell the board our next swap is loaded
void pulse() {
    link_pulse_attn();
    pulsed = true;
    pulsed_at = millis();
}

// the count after this one, skipping 0
uint8_t next_count(uint8_t count) {
    return count == 255 ? 1 : count + 1;
}

// load a fresh header: announce in_flight if it has not gone out yet, else nothing
void load_header() {
    if (in_flight_bytes == 0 && !queue_empty()) {
        in_flight_bytes = queue_take(in_flight, LINK_MAX_BYTES);
        in_flight_sent = false;
        our_count = next_count(our_count);
    }
    // our body = the messages + their CRC-16
    announced = (in_flight_bytes > 0 && !in_flight_sent) ? in_flight_bytes + CRC_BYTES : 0;
    make_header(header_out, announced, our_count, last_board_count, session);
    link_load(header_out, HEADER_BYTES);
    state = HEADER_LOADED;
}

// swap 1 happened: read the board's header, then load the body or a fresh header
void header_done(int count) {
    if (count != HEADER_BYTES || !header_ok(swap_in)) {
        bad_headers++;
        load_header();
        return;
    }
    board_bytes = header_length(swap_in);
    board_count = swap_in[COUNT_AT];
    // the board's ack: did our last body arrive?
    if (in_flight_sent) {
        if (swap_in[ACK_AT] == our_count) {
            in_flight_bytes = 0;
        } else {
            resends++;
        }
        in_flight_sent = false;
    }
    body_bytes = announced > board_bytes ? announced : board_bytes;
    if (body_bytes == 0) {
        exchanges++;
        load_header();
        return;
    }
    // our messages, their CRC-16, then zeros up to the bigger N
    memset(body_out, 0, body_bytes);
    if (announced > 0) {
        memcpy(body_out, in_flight, in_flight_bytes);
        uint16_t crc = crc16(in_flight, in_flight_bytes);
        body_out[in_flight_bytes] = crc >> 8;
        body_out[in_flight_bytes + 1] = crc & 0xFF;
#ifdef CORRUPT_EVERY
        // TEST BUILD ONLY: flip one bit in every CORRUPT_EVERY-th body, the board must catch it
        static int bodies = 0;
        if (++bodies % CORRUPT_EVERY == 0) body_out[0] ^= 0x04;
#endif
    }
    link_load(body_out, body_bytes);
    state = BODY_LOADED;
    pulse();
}

// swap 2 happened: our body went out (the ack will say if it arrived), keep the board's body
void body_done(int count) {
    exchanges++;
    if (announced > 0) in_flight_sent = true;
    if (count == body_bytes && board_bytes > 0 && board_count != last_board_count) {
        // nothing from the board yet, later: read its messages here
        last_board_count = board_count;
    }
    load_header();
}

// runs once at power on
void setup() {
    // a big usb receive buffer: a fast burst of typing must not overflow it before loop() reads it
    Serial.setRxBufferSize(4096);
    // open the usb serial port, COM8 on the pc
    Serial.begin(115200);
    // a random session, never 0
    session = 1 + (esp_random() % 255);
    link_start();
    load_header();
    radio_ok = radio_start();
}

// runs over and over forever
void loop() {
    // keys typed on the pc become KEY messages
    while (Serial.available() > 0) {
        uint8_t key = Serial.read();
        if (queue_add(MSG_KEY, &key, 1)) {
            keys_queued++;
        } else {
            dropped++;
        }
    }

    // the board clocked the loaded swap?
    int count = 0;
    if (link_swap_done(swap_in, &count)) {
        pulsed = false;
        if (state == HEADER_LOADED) {
            header_done(count);
        } else {
            body_done(count);
        }
    }

    // a header is loaded and there is something to send or an ack to collect: ask the board
    bool waiting = in_flight_bytes > 0 || !queue_empty();
    if (state == HEADER_LOADED && !pulsed && waiting) {
        pulse();
    }

    // the board missed our pulse (it was busy, or not started yet): pulse again
    if (pulsed && millis() - pulsed_at >= REPULSE_MS) {
        repulses++;
        pulse();
    }

    // TEST for the radio: print every packet that arrived (sender's MAC, then the bytes in binary)
    if (radio_take(&packet)) {
        say("radio from %02X:%02X:%02X:%02X:%02X:%02X, %d bytes:", packet.from_mac[0], packet.from_mac[1],
            packet.from_mac[2], packet.from_mac[3], packet.from_mac[4], packet.from_mac[5], packet.length);
        for (int i = 0; i < packet.length && i < 16; i++) {
            char bits[10];
            for (int b = 7; b >= 0; b--) bits[7 - b] = ((packet.bytes[i] >> b) & 1) ? '1' : '0';
            bits[8] = 0;
            say(" %.4s %.4s,", bits, bits + 4);
        }
        say("\r\n");
        // a HELLO? give that controller a player number (it keeps its old one) and send WELCOME
        uint8_t *b = packet.bytes;
        if (packet.length >= 6 && b[0] == RADIO_MAGIC && b[1] == RADIO_VERSION && b[3] == ID_CONSOLE && b[4] == MSG_HELLO) {
            uint8_t controller = b[2] >> 4;
            if (controller >= 1 && controller <= 14) {
                if (player_of[controller] == 0) player_of[controller] = lowest_free_player();
                bool sent = radio_send_welcome(packet.from_mac, controller, player_of[controller]);
                say("WELCOME controller %d as player %d: %s\r\n", controller, player_of[controller], sent ? "sent" : "FAILED");
            }
        }
    }

    // a status line every 2 seconds
    static uint32_t last_status = 0;
    if (millis() - last_status >= 2000) {
        last_status = millis();
        say("radio %s, packets %lu, lost %lu | keys %lu, exchanges %lu, resends %lu, bad headers %lu, dropped %lu, repulses %lu\r\n",
            radio_ok ? "on" : "FAILED", radio_received(), radio_lost(), keys_queued, exchanges, resends, bad_headers, dropped, repulses);
    }
}
