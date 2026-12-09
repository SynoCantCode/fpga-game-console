// the C6's side of the link to the board: the SPI slave and the ATTN wire
#include <Arduino.h>
#include <string.h>
#include "driver/spi_slave.h"
#include "link.h"

// XIAO pins, wired to the board's PMOD 1 (docs/hardware/wiring/EXPANSION_PINS.md)
const int PIN_CS = 17;     // D7
const int PIN_SCLK = 19;   // D8
const int PIN_MISO = 20;   // D9
const int PIN_MOSI = 18;   // D10
const int PIN_ATTN = 2;    // D2

// the SPI hardware reads and writes these directly, so they must be word aligned
// static = only this file sees them
static WORD_ALIGNED_ATTR uint8_t to_board[LINK_MAX_BYTES];
static WORD_ALIGNED_ATTR uint8_t from_board[LINK_MAX_BYTES];

// the one swap handed to the driver, it must stay alive while the driver has it
static spi_slave_transaction_t swap;
static bool loaded = false;

void link_start() {
    pinMode(PIN_ATTN, OUTPUT);
    digitalWrite(PIN_ATTN, LOW);
    // CS idles high: the pull-up holds it there before the board drives it
    pinMode(PIN_CS, INPUT_PULLUP);

    spi_bus_config_t bus = {};
    bus.mosi_io_num = PIN_MOSI;
    bus.miso_io_num = PIN_MISO;
    bus.sclk_io_num = PIN_SCLK;
    bus.quadwp_io_num = -1;
    bus.quadhd_io_num = -1;

    // mode 0, the same as the board's spi_link.v
    spi_slave_interface_config_t slave = {};
    slave.mode = 0;
    slave.spics_io_num = PIN_CS;
    slave.queue_size = 1;

    spi_slave_initialize(SPI2_HOST, &bus, &slave, SPI_DMA_CH_AUTO);
}

void link_load(const uint8_t *bytes, int count) {
    memset(to_board, 0, LINK_MAX_BYTES);
    memcpy(to_board, bytes, count);
    swap = {};
    // exactly as many as the board will clock: with more, the leftover bytes stay in the SPI hardware
    // and go out first at the next swap (seen 12-08: about 2 in 1,000 swaps came back shifted)
    swap.length = count * 8;
    swap.tx_buffer = to_board;
    swap.rx_buffer = from_board;
    spi_slave_queue_trans(SPI2_HOST, &swap, portMAX_DELAY);
    loaded = true;
}

bool link_swap_done(uint8_t *in, int *count) {
    if (!loaded) {
        return false;
    }
    // look without waiting
    spi_slave_transaction_t *finished = nullptr;
    if (spi_slave_get_trans_result(SPI2_HOST, &finished, 0) != ESP_OK) {
        return false;
    }
    loaded = false;
    // trans_len = how many bits the board really clocked
    *count = swap.trans_len / 8;
    memcpy(in, from_board, *count);
    return true;
}

void link_pulse_attn() {
    digitalWrite(PIN_ATTN, HIGH);
    delayMicroseconds(5);
    digitalWrite(PIN_ATTN, LOW);
}
