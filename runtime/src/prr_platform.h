/* Platform abstraction for the prremote runtime.
 *
 * runtime.c implements the serial protocol (READY / RITE / DPLY / ERSE / QURY)
 * on top of this interface. Each target provides an implementation:
 *   - platform_pico.c  (pico-sdk: USB CDC stdio, XIP flash, watchdog reset)
 *   - esp32/main/platform_esp32.c (ESP-IDF: UART0 console, esp_partition)
 *   - esp32c6/main/platform_esp32c6.c (ESP-IDF: USB Serial/JTAG console)
 */

#ifndef PRR_PLATFORM_H_
#define PRR_PLATFORM_H_

#include <stdbool.h>
#include <stdint.h>

#define PRR_NO_CHAR (-1)

/* The storage header occupies this many bytes; the .mrb payload follows.
 * Header layout:
 *   [0-3]    : "PRRD" magic
 *   [4-7]    : .mrb size (big-endian uint32)
 *   [8-11]   : Unix timestamp (big-endian uint32)
 *   [12-251] : null-terminated deployed filenames string (max 240 bytes)
 *   [252-255]: unused */
#define PRR_STORAGE_HEADER_SIZE 256

/* ── console ─────────────────────────────────────────────────────────────── */
void prr_console_init(void);
/* pico: USB CDC connected; esp32: always true (UART bridge, not detectable) */
bool prr_host_connected(void);
/* Blocking read of one byte. */
int  prr_getchar(void);
/* Reads one byte, waiting at most `ms` milliseconds; returns the byte (0-255)
 * or PRR_NO_CHAR if it did not arrive in time. Used by the payload-receive
 * path so a dropped byte on a lossy transport (e.g. the ESP32-C6 USB
 * Serial/JTAG) aborts the transfer and returns to READY, instead of blocking
 * in getchar() forever and wedging the device until a physical reset. */
int  prr_getchar_timeout(uint32_t ms);
void prr_flush(void);

/* ── persistent script storage ───────────────────────────────────────────── */
bool     prr_storage_has_script(void);
uint32_t prr_storage_script_size(void);
/* Copies the raw header into out; returns false if no script is stored. */
bool     prr_storage_read_header(uint8_t out[PRR_STORAGE_HEADER_SIZE]);
/* Copies `size` bytes of .mrb payload (which starts right after the header)
 * into buf; returns false on read failure. */
bool     prr_storage_load(uint8_t *buf, uint32_t size);
void     prr_storage_save(const uint8_t *data, uint32_t size,
                          uint32_t ts, const uint8_t *names, uint8_t name_len);
void     prr_storage_erase(void);

/* ── reset handling ──────────────────────────────────────────────────────── */
/* True when the board rebooted because of a Ctrl+C-triggered reset; the
 * deployed script must not auto-run in that case. */
bool prr_was_soft_reset(void);
/* Watches the console for 0x03 while a script is running: every ~100 ms the
 * platform calls prr_monitor_tick() (runtime.c), passing whether a 0x03 has
 * arrived since the last call. Runs outside the VM's thread of execution (a
 * timer IRQ on the Pico, the esp_timer task on ESP-IDF). */
void prr_reset_monitor_start(void);
void prr_reset_monitor_stop(void);
void prr_monitor_tick(bool ctrl_c);
/* Reboots the board so that prr_was_soft_reset() is true afterwards. Never
 * returns. Callable from the script's thread and from the monitor context. */
void prr_reboot(void);

/* ── hardware release ────────────────────────────────────────────────────── */
/* Puts every output pin the script configured (GPIO outputs, PWM channels)
 * back to high impedance, so a motor or heater driven by the script stops
 * even though an ESP32 software restart keeps GPIO and LEDC state.
 * Implemented next to the bindings (bindings.c / bindings_esp32.c /
 * bindings_esp32c6.c); callable from the monitor context. */
void prr_hw_release(void);

void prr_sleep_ms(uint32_t ms);

/* ── board identity ──────────────────────────────────────────────────────── */
/* One runtime image can serve several boards (the esp32 image runs on both
 * the M5GO and the M5StickC PLUS), so the host records which board it
 * installed to and the runtime reports it in the READY banner, letting the
 * host pick board-specific Ruby libraries. PRR_BOARD_NAME_MAX includes NUL. */
#define PRR_BOARD_NAME_MAX 32
/* Recorded board name, or the build's default (PRR_DEFAULT_BOARD). */
const char *prr_board_get(void);
/* Records `name` ("" clears back to the default). Returns false if the name
 * is not accepted or the platform cannot store one. */
bool prr_board_set(const char *name);

/* Protocol entry point implemented by runtime.c; called from platform main
 * after prr_console_init(). */
int prr_main(void);

#endif /* PRR_PLATFORM_H_ */
