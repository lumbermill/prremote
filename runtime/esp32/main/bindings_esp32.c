/* ESP32 implementations of the C primitives used by hw_wrap.rb.
 * Same method names and signatures as the Pico versions in src/bindings.c;
 * see that file for the canonical semantics. */

#include <string.h>
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "esp_timer.h"
#include "esp_log.h"
#include "driver/gpio.h"
#include "driver/ledc.h"
#include "driver/i2c_master.h"
#include "driver/spi_master.h"
#include "driver/rmt_tx.h"
#include "esp_adc/adc_oneshot.h"
#include <mrubyc.h>
#include "prr_platform.h"

/* ------------------------------------------------------------------ */
/* uptime_ms — milliseconds since boot (wraps ~49 days)               */
/* ------------------------------------------------------------------ */

static void c_uptime_ms(mrbc_vm *vm, mrbc_value v[], int argc)
{
  SET_INT_RETURN((mrbc_int_t)(esp_timer_get_time() / 1000));
}

/* ------------------------------------------------------------------ */
/* Raw GPIO bindings                                                   */
/* Note: GPIO 34-39 are input-only on ESP32 and have no pull resistors */
/* ------------------------------------------------------------------ */

static void c_gpio_init(mrbc_vm *vm, mrbc_value v[], int argc)
{
  gpio_reset_pin(GET_INT_ARG(1));
}

/* Pins the script set to output; prr_hw_release() floats them again. */
static uint64_t s_output_pins;

static void track_output(int pin)
{
  if (pin >= 0 && pin < GPIO_NUM_MAX) s_output_pins |= 1ULL << pin;
}

static void c_gpio_set_dir(mrbc_vm *vm, mrbc_value v[], int argc)
{
  int pin = GET_INT_ARG(1);
  if (GET_INT_ARG(2)) track_output(pin);
  gpio_set_direction(pin, GET_INT_ARG(2) ? GPIO_MODE_OUTPUT : GPIO_MODE_INPUT);
}

static void c_gpio_pull_up(mrbc_vm *vm, mrbc_value v[], int argc)
{
  gpio_set_pull_mode(GET_INT_ARG(1), GPIO_PULLUP_ONLY);
}

static void c_gpio_pull_down(mrbc_vm *vm, mrbc_value v[], int argc)
{
  gpio_set_pull_mode(GET_INT_ARG(1), GPIO_PULLDOWN_ONLY);
}

static void c_gpio_put(mrbc_vm *vm, mrbc_value v[], int argc)
{
  gpio_set_level(GET_INT_ARG(1), GET_INT_ARG(2));
}

static void c_gpio_get(mrbc_vm *vm, mrbc_value v[], int argc)
{
  SET_INT_RETURN(gpio_get_level(GET_INT_ARG(1)) ? 1 : 0);
}

/* ------------------------------------------------------------------ */
/* ADC bindings — ADC1 only (GPIO 32-39); ADC2 is reserved for WiFi    */
/* ------------------------------------------------------------------ */

static adc_oneshot_unit_handle_t s_adc1;

static bool adc_channel_for_pin(int pin, adc_channel_t *out)
{
  adc_unit_t unit;
  if (adc_oneshot_io_to_channel(pin, &unit, out) != ESP_OK) return false;
  return unit == ADC_UNIT_1;
}

static void c_adc_init(mrbc_vm *vm, mrbc_value v[], int argc)
{
  int pin = GET_INT_ARG(1);
  adc_channel_t ch;

  if (!adc_channel_for_pin(pin, &ch)) {
    mrbc_raise(vm, MRBC_CLASS(RuntimeError),
               "ADC requires GPIO 32-39 (ADC1) on ESP32");
    return;
  }
  if (s_adc1 == NULL) {
    adc_oneshot_unit_init_cfg_t cfg = { .unit_id = ADC_UNIT_1 };
    adc_oneshot_new_unit(&cfg, &s_adc1);
  }
  adc_oneshot_chan_cfg_t ccfg = {
    .atten    = ADC_ATTEN_DB_12,   /* full 0-3.3 V range */
    .bitwidth = ADC_BITWIDTH_12,   /* 0-4095, same scale as the Pico */
  };
  adc_oneshot_config_channel(s_adc1, ch, &ccfg);
}

/* _adc_read_pin(pin) → raw 12-bit sample */
static void c_adc_read_pin(mrbc_vm *vm, mrbc_value v[], int argc)
{
  adc_channel_t ch;
  int raw = 0;

  if (s_adc1 == NULL || !adc_channel_for_pin(GET_INT_ARG(1), &ch)) {
    mrbc_raise(vm, MRBC_CLASS(RuntimeError), "ADC not initialized");
    return;
  }
  adc_oneshot_read(s_adc1, ch, &raw);
  SET_INT_RETURN(raw);
}

/* RP2040-only primitives (used by the Temperature class). */
static void c_not_on_esp32(mrbc_vm *vm, mrbc_value v[], int argc)
{
  mrbc_raise(vm, MRBC_CLASS(RuntimeError), "not supported on ESP32");
}

/* GPIO.led: the M5GO / M5Stack Core gen1 has no single-color onboard LED
 * (it has an SK6812 RGB LED bar instead), so there is nothing to drive. */
static void c_led_unsupported(mrbc_vm *vm, mrbc_value v[], int argc)
{
  mrbc_raise(vm, MRBC_CLASS(RuntimeError), "no onboard LED on this board");
}

/* ------------------------------------------------------------------ */
/* PWM bindings — LEDC                                                 */
/* Up to 8 pins; pins are assigned LEDC channels in _pwm_gpio_init     */
/* order. Channels n and n+4 share a timer, i.e. at most 4 distinct    */
/* frequencies are available at once.                                  */
/* ------------------------------------------------------------------ */

#define PWM_SLOTS 8

static struct {
  int  pin;
  int  res_bits;
  bool used;
} s_pwm[PWM_SLOTS];

static int pwm_slot(int pin, bool alloc)
{
  for (int i = 0; i < PWM_SLOTS; i++) {
    if (s_pwm[i].used && s_pwm[i].pin == pin) return i;
  }
  if (!alloc) return -1;
  for (int i = 0; i < PWM_SLOTS; i++) {
    if (!s_pwm[i].used) {
      s_pwm[i].used = true;
      s_pwm[i].pin  = pin;
      return i;
    }
  }
  return -1;
}

static void c_pwm_gpio_init(mrbc_vm *vm, mrbc_value v[], int argc)
{
  if (pwm_slot(GET_INT_ARG(1), true) < 0) {
    mrbc_raise(vm, MRBC_CLASS(RuntimeError), "too many PWM pins (max 8)");
  }
}

static void c_pwm_set_freq(mrbc_vm *vm, mrbc_value v[], int argc)
{
  int pin  = GET_INT_ARG(1);
  int freq = GET_INT_ARG(2);
  int slot = pwm_slot(pin, false);
  if (slot < 0 || freq <= 0) return;

  /* Maximize duty resolution for the requested frequency (APB = 80 MHz). */
  int bits = 0;
  while (bits < 16 && ((uint32_t)freq << (bits + 1)) <= 80000000u) bits++;
  if (bits < 1) bits = 1;
  s_pwm[slot].res_bits = bits;

  ledc_timer_config_t tcfg = {
    .speed_mode      = LEDC_LOW_SPEED_MODE,
    .timer_num       = slot % LEDC_TIMER_MAX,
    .duty_resolution = bits,
    .freq_hz         = freq,
    .clk_cfg         = LEDC_AUTO_CLK,
  };
  ledc_timer_config(&tcfg);

  ledc_channel_config_t ccfg = {
    .gpio_num   = pin,
    .speed_mode = LEDC_LOW_SPEED_MODE,
    .channel    = slot,
    .timer_sel  = slot % LEDC_TIMER_MAX,
    .duty       = 0,
    .hpoint     = 0,
  };
  ledc_channel_config(&ccfg);
}

static void c_pwm_set_duty_u16(mrbc_vm *vm, mrbc_value v[], int argc)
{
  int pin  = GET_INT_ARG(1);
  int duty = GET_INT_ARG(2);
  int slot = pwm_slot(pin, false);
  if (slot < 0) return;

  /* Scale 0-65535 → 0-(2^bits - 1). */
  uint32_t scaled = ((uint32_t)duty) >> (16 - s_pwm[slot].res_bits);
  ledc_set_duty(LEDC_LOW_SPEED_MODE, slot, scaled);
  ledc_update_duty(LEDC_LOW_SPEED_MODE, slot);
}

/* ------------------------------------------------------------------ */
/* prr_hw_release — see prr_platform.h                                 */
/* Run before every Ctrl+C reboot: esp_restart() resets the CPU only,  */
/* so a pin left driving (a motor driver input, a heater MOSFET) would */
/* keep driving through the reboot. Each pin the script drove is put   */
/* back to high impedance — input and output disabled, no pulls — the  */
/* same as an unprogrammed chip, rather than to a level that is "off"  */
/* for one circuit and "on" for another.                               */
/* ------------------------------------------------------------------ */

static void release_pin(int pin)
{
  gpio_reset_pin(pin);  /* plain GPIO again, detached from LEDC/RMT */
  gpio_pullup_dis(pin); /* gpio_reset_pin enables the pull-up */
  gpio_pulldown_dis(pin);
  gpio_set_direction(pin, GPIO_MODE_DISABLE);
}

void prr_hw_release(void)
{
  for (int i = 0; i < PWM_SLOTS; i++) {
    if (!s_pwm[i].used) continue;
    /* res_bits is set once the channel is configured; ledc_stop on a
     * channel that never was logs an error on the console. */
    if (s_pwm[i].res_bits) ledc_stop(LEDC_LOW_SPEED_MODE, i, 0);
    release_pin(s_pwm[i].pin);
    s_pwm[i].used     = false;
    s_pwm[i].res_bits = 0;
  }
  for (int pin = 0; pin < GPIO_NUM_MAX; pin++) {
    if (s_output_pins & (1ULL << pin)) release_pin(pin);
  }
  s_output_pins = 0;
}

/* ------------------------------------------------------------------ */
/* I2C bindings — i2c_master driver                                    */
/* ------------------------------------------------------------------ */

#define I2C_DEFAULT_TIMEOUT_MS 500

/* Optional trailing timeout argument (ms) shared by _i2c_write/_i2c_read.
 * Missing or non-positive falls back to I2C_DEFAULT_TIMEOUT_MS. */
static int i2c_timeout_ms(mrbc_value v[], int argc, int idx)
{
  if (argc >= idx && v[idx].tt == MRBC_TT_INTEGER && mrbc_integer(v[idx]) > 0) {
    return (int)mrbc_integer(v[idx]);
  }
  return I2C_DEFAULT_TIMEOUT_MS;
}

static i2c_master_bus_handle_t s_i2c_bus[2];
static uint32_t                s_i2c_freq[2];
static i2c_master_dev_handle_t s_i2c_dev[2];
static uint8_t                 s_i2c_dev_addr[2];

/* The i2c_master driver cannot hold the bus between separate write and
 * read calls, so a write with nostop=1 is buffered here and merged into
 * the next _i2c_read as one transmit+receive (repeated-start) transaction.
 * A nostop write that is never followed by a read is silently dropped —
 * hw_wrap.rb's I2C#read is the only caller of nostop, so this never
 * happens in practice. */
static uint8_t s_i2c_pending[2][64];
static int     s_i2c_pending_len[2];
static uint8_t s_i2c_pending_addr[2];

static i2c_master_dev_handle_t i2c_dev(int unit, uint8_t addr)
{
  if (s_i2c_dev[unit] != NULL && s_i2c_dev_addr[unit] == addr) {
    return s_i2c_dev[unit];
  }
  if (s_i2c_dev[unit] != NULL) {
    i2c_master_bus_rm_device(s_i2c_dev[unit]);
    s_i2c_dev[unit] = NULL;
  }
  i2c_device_config_t cfg = {
    .dev_addr_length = I2C_ADDR_BIT_LEN_7,
    .device_address  = addr,
    .scl_speed_hz    = s_i2c_freq[unit],
  };
  if (i2c_master_bus_add_device(s_i2c_bus[unit], &cfg, &s_i2c_dev[unit]) != ESP_OK) {
    return NULL;
  }
  s_i2c_dev_addr[unit] = addr;
  return s_i2c_dev[unit];
}

static void c_i2c_init(mrbc_vm *vm, mrbc_value v[], int argc)
{
  int      unit_num = GET_INT_ARG(1) ? 1 : 0;
  uint32_t freq     = (uint32_t)GET_INT_ARG(2);
  int      sda      = GET_INT_ARG(3);
  int      scl      = GET_INT_ARG(4);

  /* M5Stack internal bus / common ESP32 wiring. */
  if (sda < 0) sda = 21;
  if (scl < 0) scl = 22;

  /* The driver logs an error on every NACK, which would flood the console
   * during I2C#scan; probing for absent devices is expected here. */
  esp_log_level_set("i2c.master", ESP_LOG_NONE);

  if (s_i2c_dev[unit_num] != NULL) {
    i2c_master_bus_rm_device(s_i2c_dev[unit_num]);
    s_i2c_dev[unit_num] = NULL;
  }
  if (s_i2c_bus[unit_num] != NULL) {
    i2c_del_master_bus(s_i2c_bus[unit_num]);
    s_i2c_bus[unit_num] = NULL;
  }

  i2c_master_bus_config_t cfg = {
    .i2c_port          = unit_num,
    .sda_io_num        = sda,
    .scl_io_num        = scl,
    .clk_source        = I2C_CLK_SRC_DEFAULT,
    .glitch_ignore_cnt = 7,
    .flags.enable_internal_pullup = true,
  };
  if (i2c_new_master_bus(&cfg, &s_i2c_bus[unit_num]) != ESP_OK) {
    mrbc_raise(vm, MRBC_CLASS(RuntimeError), "i2c init failed");
    return;
  }
  /* A device left mid-transfer (e.g. by a reset during a read) survives the
   * board's own reboot and keeps SDA low. i2c_master_bus_reset runs the
   * I2C bus-clear sequence (up to 9 SCL pulses, then STOP). */
  if (gpio_get_level(sda) == 0) {
    i2c_master_bus_reset(s_i2c_bus[unit_num]);
  }
  s_i2c_freq[unit_num]        = freq;
  s_i2c_pending_len[unit_num] = 0;
  SET_INT_RETURN(unit_num);
}

/* _i2c_write(unit_num, addr, data_array, nostop_int[, timeout_ms]) */
static void c_i2c_write(mrbc_vm *vm, mrbc_value v[], int argc)
{
  int     unit_num = GET_INT_ARG(1) ? 1 : 0;
  uint8_t addr     = (uint8_t)GET_INT_ARG(2);
  bool    nostop   = GET_INT_ARG(4) != 0;

  uint8_t buf[64];
  int n = 0;
  if (v[3].tt == MRBC_TT_ARRAY) {
    mrbc_array *ary = v[3].array;
    n = ary->n_stored < 64 ? (int)ary->n_stored : 64;
    for (int i = 0; i < n; i++) buf[i] = (uint8_t)mrbc_integer(ary->data[i]);
  }

  if (nostop) {
    memcpy(s_i2c_pending[unit_num], buf, n);
    s_i2c_pending_len[unit_num]  = n;
    s_i2c_pending_addr[unit_num] = addr;
    SET_INT_RETURN(n);
    return;
  }

  i2c_master_dev_handle_t dev = i2c_dev(unit_num, addr);
  if (dev == NULL ||
      i2c_master_transmit(dev, buf, n, i2c_timeout_ms(v, argc, 5)) != ESP_OK) {
    SET_INT_RETURN(-1);
    return;
  }
  SET_INT_RETURN(n);
}

/* _i2c_read(unit_num, addr, len[, timeout_ms]) → String or nil */
static void c_i2c_read(mrbc_vm *vm, mrbc_value v[], int argc)
{
  int     unit_num = GET_INT_ARG(1) ? 1 : 0;
  uint8_t addr     = (uint8_t)GET_INT_ARG(2);
  int     len      = GET_INT_ARG(3);
  if (len > 256) len = 256;

  uint8_t buf[256];
  int timeout_ms = i2c_timeout_ms(v, argc, 4);
  esp_err_t err;
  i2c_master_dev_handle_t dev = i2c_dev(unit_num, addr);
  if (dev == NULL) { SET_NIL_RETURN(); return; }

  if (s_i2c_pending_len[unit_num] > 0 && s_i2c_pending_addr[unit_num] == addr) {
    err = i2c_master_transmit_receive(dev,
                                      s_i2c_pending[unit_num],
                                      s_i2c_pending_len[unit_num],
                                      buf, len, timeout_ms);
    s_i2c_pending_len[unit_num] = 0;
  } else {
    err = i2c_master_receive(dev, buf, len, timeout_ms);
  }

  if (err != ESP_OK) { SET_NIL_RETURN(); return; }
  mrbc_value s = mrbc_string_new(vm, buf, len);
  SET_RETURN(s);
}

/* _i2c_probe(unit_num, addr[, timeout_ms]) → true if the address ACKs.
 * i2c_master_probe sends the address with a write bit and no data, so
 * write-only parts such as ST7032 LCDs are never asked to drive the bus. */
static void c_i2c_probe(mrbc_vm *vm, mrbc_value v[], int argc)
{
  int     unit_num = GET_INT_ARG(1) ? 1 : 0;
  uint8_t addr     = (uint8_t)GET_INT_ARG(2);
  if (s_i2c_bus[unit_num] == NULL) { SET_FALSE_RETURN(); return; }

  esp_err_t err = i2c_master_probe(s_i2c_bus[unit_num], addr,
                                   i2c_timeout_ms(v, argc, 3));
  /* A timeout means the bus is stuck rather than the address being empty;
   * clear it so the rest of the scan can still run. */
  if (err == ESP_ERR_TIMEOUT) i2c_master_bus_reset(s_i2c_bus[unit_num]);
  SET_BOOL_RETURN(err == ESP_OK);
}

/* ------------------------------------------------------------------ */
/* SPI bindings — spi_master driver                                    */
/* unit 0 → SPI2_HOST (HSPI), unit 1 → SPI3_HOST (VSPI). Any pins work */
/* through the GPIO matrix. CS is driven from Ruby as a plain GPIO.    */
/* ------------------------------------------------------------------ */

static spi_device_handle_t s_spi_dev[2];

static spi_host_device_t spi_host(int n) { return n == 0 ? SPI2_HOST : SPI3_HOST; }

#ifdef HAS_LCD
void prr_lcd_release_spi(void);   /* lcd_ili9342c.c */
#endif

/* Called by the LCD driver so it can take its host (SPI3 on classic ESP32)
 * over from the SPI class (see the ownership note in lcd_ili9342c.c). */
void prr_spi_release_host(spi_host_device_t host)
{
  int unit = (host == SPI2_HOST) ? 0 : 1;
  if (s_spi_dev[unit] == NULL) return;
  spi_bus_remove_device(s_spi_dev[unit]);
  spi_bus_free(host);
  s_spi_dev[unit] = NULL;
}

/* _spi_init(unit_num, freq, sck, cipo, copi, mode) → unit_num */
static void c_spi_init(mrbc_vm *vm, mrbc_value v[], int argc)
{
  int unit_num = GET_INT_ARG(1) ? 1 : 0;
  int freq     = GET_INT_ARG(2);
  int sck      = GET_INT_ARG(3);
  int cipo     = GET_INT_ARG(4);
  int copi     = GET_INT_ARG(5);
  int mode     = GET_INT_ARG(6);

  /* VSPI default wiring, common on ESP32 dev boards and M5Stack. */
  if (sck  < 0) sck  = 18;
  if (copi < 0) copi = 23;

  if (s_spi_dev[unit_num] != NULL) {
    spi_bus_remove_device(s_spi_dev[unit_num]);
    spi_bus_free(spi_host(unit_num));
    s_spi_dev[unit_num] = NULL;
  }
#ifdef HAS_LCD
  /* SPI3 (unit 1) is shared with the LCD driver; a previous script's
   * LCD.new may still hold it (runs don't reset the chip). */
  if (unit_num == 1) prr_lcd_release_spi();
#endif

  spi_bus_config_t bus = {
    .sclk_io_num   = sck,
    .mosi_io_num   = copi,
    .miso_io_num   = cipo,   /* -1 = unused */
    .quadwp_io_num = -1,
    .quadhd_io_num = -1,
  };
  if (spi_bus_initialize(spi_host(unit_num), &bus, SPI_DMA_CH_AUTO) != ESP_OK) {
    mrbc_raise(vm, MRBC_CLASS(RuntimeError), "spi init failed");
    return;
  }

  spi_device_interface_config_t dev = {
    .clock_speed_hz = freq,
    .mode           = mode & 0x03,
    .spics_io_num   = -1,
    .queue_size     = 1,
  };
  if (spi_bus_add_device(spi_host(unit_num), &dev, &s_spi_dev[unit_num]) != ESP_OK) {
    spi_bus_free(spi_host(unit_num));
    mrbc_raise(vm, MRBC_CLASS(RuntimeError), "spi init failed");
    return;
  }
  SET_INT_RETURN(unit_num);
}

static int spi_xfer(int unit_num, const uint8_t *tx, uint8_t *rx, int n)
{
  spi_transaction_t t = {
    .length    = (size_t)n * 8,
    .tx_buffer = tx,
    .rx_buffer = rx,
  };
  if (s_spi_dev[unit_num] == NULL) return -1;
  return spi_device_polling_transmit(s_spi_dev[unit_num], &t) == ESP_OK ? n : -1;
}

/* _spi_write(unit_num, data_array) → bytes written */
static void c_spi_write(mrbc_vm *vm, mrbc_value v[], int argc)
{
  int unit_num = GET_INT_ARG(1) ? 1 : 0;

  uint8_t buf[64];
  int n = 0;
  if (v[2].tt == MRBC_TT_ARRAY) {
    mrbc_array *ary = v[2].array;
    n = ary->n_stored < 64 ? (int)ary->n_stored : 64;
    for (int i = 0; i < n; i++) buf[i] = (uint8_t)mrbc_integer(ary->data[i]);
  }
  SET_INT_RETURN(spi_xfer(unit_num, buf, NULL, n));
}

/* _spi_read(unit_num, len, repeated_tx_byte) → String or nil */
static void c_spi_read(mrbc_vm *vm, mrbc_value v[], int argc)
{
  int     unit_num    = GET_INT_ARG(1) ? 1 : 0;
  int     len         = GET_INT_ARG(2);
  uint8_t repeated_tx = (uint8_t)GET_INT_ARG(3);
  if (len > 256) len = 256;

  uint8_t tx[256], rx[256];
  memset(tx, repeated_tx, len);
  if (spi_xfer(unit_num, tx, rx, len) < 0) { SET_NIL_RETURN(); return; }
  mrbc_value s = mrbc_string_new(vm, rx, len);
  SET_RETURN(s);
}

/* _spi_transfer(unit_num, data_array) → String or nil */
static void c_spi_transfer(mrbc_vm *vm, mrbc_value v[], int argc)
{
  int unit_num = GET_INT_ARG(1) ? 1 : 0;

  uint8_t tx[64], rx[64];
  int n = 0;
  if (v[2].tt == MRBC_TT_ARRAY) {
    mrbc_array *ary = v[2].array;
    n = ary->n_stored < 64 ? (int)ary->n_stored : 64;
    for (int i = 0; i < n; i++) tx[i] = (uint8_t)mrbc_integer(ary->data[i]);
  }
  if (spi_xfer(unit_num, tx, rx, n) < 0) { SET_NIL_RETURN(); return; }
  mrbc_value s = mrbc_string_new(vm, rx, n);
  SET_RETURN(s);
}

/* ------------------------------------------------------------------ */
/* IR transmit bindings — RMT                                          */
/* One RMT TX channel with a modulated carrier (e.g. 38 kHz), fed raw  */
/* mark/space durations in microseconds. Protocol encoding (NEC, ...)  */
/* lives in hw_wrap.rb; the C side only replays the pulse train.       */
/* ------------------------------------------------------------------ */

#define IR_MAX_DURATIONS 512

static rmt_channel_handle_t s_ir_chan;
static rmt_encoder_handle_t s_ir_enc;
static rmt_symbol_word_t    s_ir_symbols[IR_MAX_DURATIONS / 2];

static void ir_release(void)
{
  if (s_ir_chan != NULL) {
    rmt_disable(s_ir_chan);
    rmt_del_channel(s_ir_chan);
    s_ir_chan = NULL;
  }
}

/* _ir_init(pin, carrier_hz, duty_percent) */
static void c_ir_init(mrbc_vm *vm, mrbc_value v[], int argc)
{
  int pin     = GET_INT_ARG(1);
  int carrier = GET_INT_ARG(2);
  int duty    = GET_INT_ARG(3);

  /* Runs don't reset the chip, so a previous script's channel may still be
   * alive; rebuild it so a new pin/carrier always takes effect. */
  ir_release();

  rmt_tx_channel_config_t ccfg = {
    .gpio_num          = pin,
    .clk_src           = RMT_CLK_SRC_DEFAULT,
    .resolution_hz     = 1000000,   /* 1 tick = 1 us */
    .mem_block_symbols = 64,
    .trans_queue_depth = 1,
  };
  if (rmt_new_tx_channel(&ccfg, &s_ir_chan) != ESP_OK) {
    s_ir_chan = NULL;
    mrbc_raise(vm, MRBC_CLASS(RuntimeError), "IR init failed (rmt channel)");
    return;
  }
  if (carrier > 0) {
    rmt_carrier_config_t car = {
      .frequency_hz = (uint32_t)carrier,
      .duty_cycle   = (duty > 0 && duty < 100 ? duty : 33) / 100.0f,
    };
    rmt_apply_carrier(s_ir_chan, &car);
  }
  if (s_ir_enc == NULL) {
    rmt_copy_encoder_config_t ecfg = {};
    rmt_new_copy_encoder(&ecfg, &s_ir_enc);
  }
  rmt_enable(s_ir_chan);
}

/* _ir_send(durations_array) → number of durations sent
 * Durations alternate mark (carrier on) / space (off), starting with a
 * mark, in microseconds (each 1..32767). */
static void c_ir_send(mrbc_vm *vm, mrbc_value v[], int argc)
{
  if (s_ir_chan == NULL) {
    mrbc_raise(vm, MRBC_CLASS(RuntimeError), "IR not initialized");
    return;
  }
  if (v[1].tt != MRBC_TT_ARRAY) {
    mrbc_raise(vm, MRBC_CLASS(ArgumentError), "durations must be an Array");
    return;
  }
  mrbc_array *ary = v[1].array;
  int n = (int)ary->n_stored;
  if (n == 0) { SET_INT_RETURN(0); return; }
  if (n > IR_MAX_DURATIONS) {
    mrbc_raise(vm, MRBC_CLASS(ArgumentError), "too many durations (max 512)");
    return;
  }

  int nsym = (n + 1) / 2;
  for (int i = 0; i < nsym; i++) {
    int mark  = mrbc_integer(ary->data[2 * i]);
    int space = (2 * i + 1 < n) ? mrbc_integer(ary->data[2 * i + 1]) : 0;
    if (mark < 1 || mark > 32767 || space < 0 || space > 32767) {
      mrbc_raise(vm, MRBC_CLASS(ArgumentError), "duration out of range (1..32767 us)");
      return;
    }
    s_ir_symbols[i].level0    = 1;
    s_ir_symbols[i].duration0 = mark;
    s_ir_symbols[i].level1    = 0;
    s_ir_symbols[i].duration1 = space;
  }

  rmt_transmit_config_t tcfg = { .loop_count = 0 };
  if (rmt_transmit(s_ir_chan, s_ir_enc, s_ir_symbols,
                   nsym * sizeof(rmt_symbol_word_t), &tcfg) != ESP_OK ||
      rmt_tx_wait_all_done(s_ir_chan, 1000) != ESP_OK) {
    mrbc_raise(vm, MRBC_CLASS(RuntimeError), "IR send failed");
    return;
  }
  SET_INT_RETURN(n);
}

/* ------------------------------------------------------------------ */
/* Register all methods — called after every mrbc_init()              */
/* ------------------------------------------------------------------ */

#ifdef HAS_WIFI
void register_wifi_methods(void);
#endif
#ifdef HAS_LCD
void register_lcd_methods(void);
#endif
#ifdef HAS_SOCKET
void mrbc_socket_init(mrbc_vm *vm);
#endif

void runtime_define_methods(void)
{
  mrbc_define_method(0, mrbc_class_object, "uptime_ms",       c_uptime_ms);
  mrbc_define_method(0, mrbc_class_object, "_gpio_init",      c_gpio_init);
  mrbc_define_method(0, mrbc_class_object, "_gpio_set_dir",   c_gpio_set_dir);
  mrbc_define_method(0, mrbc_class_object, "_gpio_pull_up",   c_gpio_pull_up);
  mrbc_define_method(0, mrbc_class_object, "_gpio_pull_down", c_gpio_pull_down);
  mrbc_define_method(0, mrbc_class_object, "_gpio_put",       c_gpio_put);
  mrbc_define_method(0, mrbc_class_object, "_gpio_get",       c_gpio_get);
  mrbc_define_method(0, mrbc_class_object, "_led_init",        c_led_unsupported);
  mrbc_define_method(0, mrbc_class_object, "_led_put",         c_led_unsupported);
  mrbc_define_method(0, mrbc_class_object, "_led_get",         c_led_unsupported);
  mrbc_define_method(0, mrbc_class_object, "_adc_init",         c_adc_init);
  mrbc_define_method(0, mrbc_class_object, "_adc_read_pin",     c_adc_read_pin);
  mrbc_define_method(0, mrbc_class_object, "_adc_select_input", c_not_on_esp32);
  mrbc_define_method(0, mrbc_class_object, "_adc_read",         c_not_on_esp32);
  mrbc_define_method(0, mrbc_class_object, "_adc_temp_enable",  c_not_on_esp32);
  mrbc_define_method(0, mrbc_class_object, "_pwm_gpio_init",    c_pwm_gpio_init);
  mrbc_define_method(0, mrbc_class_object, "_pwm_set_freq",     c_pwm_set_freq);
  mrbc_define_method(0, mrbc_class_object, "_pwm_set_duty_u16", c_pwm_set_duty_u16);
  mrbc_define_method(0, mrbc_class_object, "_i2c_init",         c_i2c_init);
  mrbc_define_method(0, mrbc_class_object, "_i2c_write",        c_i2c_write);
  mrbc_define_method(0, mrbc_class_object, "_i2c_read",         c_i2c_read);
  mrbc_define_method(0, mrbc_class_object, "_i2c_probe",        c_i2c_probe);
  mrbc_define_method(0, mrbc_class_object, "_spi_init",         c_spi_init);
  mrbc_define_method(0, mrbc_class_object, "_spi_write",        c_spi_write);
  mrbc_define_method(0, mrbc_class_object, "_spi_read",         c_spi_read);
  mrbc_define_method(0, mrbc_class_object, "_spi_transfer",     c_spi_transfer);
  mrbc_define_method(0, mrbc_class_object, "_ir_init",          c_ir_init);
  mrbc_define_method(0, mrbc_class_object, "_ir_send",          c_ir_send);
#ifdef HAS_WIFI
  register_wifi_methods();
#endif
#ifdef HAS_LCD
  register_lcd_methods();
#endif
#ifdef HAS_SOCKET
  mrbc_socket_init(0);
#endif
}
