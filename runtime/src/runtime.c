/* prremote runtime — serial protocol core (platform-neutral).
 *
 * Receives .mrb bytecode over the console and runs it on mruby/c:
 *   READY <version>  emitted when idle, waiting for a command
 *   RITE ...         run a .mrb one-shot
 *   DPLY META ...    save a .mrb to persistent storage (auto-runs on boot)
 *   ERSE             erase the stored script
 *   QURY             report the stored script's timestamp and filenames
 *   0x03 (Ctrl+C)    restart the READY loop; while running, raise Interrupt
 *                    in the script, then release its pins and reboot
 *
 * All board-specific behavior (console, storage, reset) lives behind
 * prr_platform.h. */

#include <mrubyc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "prr_platform.h"
#include "hw_wrap.h"
#ifdef HAS_WIFI
#include "cyw43_wrap.h"
#include "time_wrap.h"
#endif
#ifdef HAS_SOCKET
#include "socket_wrap.h"
#endif
#ifdef HAS_UDP_SOCKET
#include "socket_wrap_udp.h"
#endif
#ifdef HAS_LCD
#include "lcd_wrap.h"
#endif
#ifdef MRBC_USE_HAL_RP2040
#include "hardware/structs/clocks.h"
#endif

#ifndef MRB_BUFFER_SIZE_KB
#define MRB_BUFFER_SIZE_KB 32
#endif
#define MRB_BUFFER_SIZE (MRB_BUFFER_SIZE_KB * 1024)
#define HEAP_SIZE       (96 * 1024)

/* Heap-allocated in prr_main: as static arrays they would live in .bss,
 * which on the ESP32 shares a ~180 KB DRAM segment with the WiFi stack's
 * static data — together they exhaust it and the FreeRTOS main task can no
 * longer start (boot loop in esp_startup_start_app). The malloc heap spans
 * DRAM regions .bss cannot use, so allocating at startup always fits. */
static uint8_t *mrb_buffer;
static uint8_t *memory_pool;

void runtime_define_methods(void);

/* ── recv helpers ────────────────────────────────────────────────────────── */

/* Per-byte receive timeout. The host streams a payload continuously (256-byte
 * chunks a few ms apart), so a multi-second gap means bytes were lost in
 * transit; aborting then lets the runtime fall back to READY and recover on the
 * next command instead of blocking in getchar() forever. */
#ifndef RECV_TIMEOUT_MS
#define RECV_TIMEOUT_MS 2000
#endif

/* Receives exactly n bytes. Returns false if a byte fails to arrive within
 * RECV_TIMEOUT_MS (a dropped byte), so callers can return to the READY loop. */
static bool recv_exact(uint8_t *buf, uint32_t n)
{
  for (uint32_t i = 0; i < n; i++) {
    int c = prr_getchar_timeout(RECV_TIMEOUT_MS);
    if (c == PRR_NO_CHAR) return false;
    buf[i] = (uint8_t)c;
  }
  return true;
}

/* Receives a full .mrb into buf after the "RITE" magic has been detected.
 * Returns true and sets *out_size on success; prints ERROR and returns false
 * if the size field is out of range. */
static bool recv_mrb(uint8_t *buf, uint32_t buf_size, uint32_t *out_size)
{
  uint8_t header[20];
  memcpy(header, "RITE", 4);
  if (!recv_exact(header + 4, 16)) {
    printf("ERROR recv\n");
    prr_flush();
    return false;
  }

  uint32_t total = ((uint32_t)header[8]  << 24) | ((uint32_t)header[9]  << 16)
                 | ((uint32_t)header[10] <<  8) |  (uint32_t)header[11];

  if (total < 20 || total > buf_size) {
    printf("ERROR size\n");
    prr_flush();
    return false;
  }

  memcpy(buf, header, 20);
  if (!recv_exact(buf + 20, total - 20)) {
    printf("ERROR recv\n");
    prr_flush();
    return false;
  }
  *out_size = total;
  return true;
}

/* ── Ctrl+C: Interrupt, SystemExit, sleep ───────────────────────────────── */

/* Ctrl+C while a script runs raises Interrupt in it, as Ctrl+C does in CRuby,
 * so `ensure` and `rescue Interrupt` get to stop a motor or close a socket:
 *
 *   begin
 *     motor.write(1)
 *     sleep
 *   ensure
 *     motor.write(0)
 *   end
 *
 * The exception is injected the way mruby/c's own Task#raise does it: set
 * vm->exception and flag_preemption = 2, which the VM checks after every
 * instruction, and wake the task if it sleeps in the scheduler. Once the
 * script has finished — or after INTERRUPT_GRACE_TICKS, or at a second
 * Ctrl+C, if it swallows Interrupt or hangs in a C call — every pin it drove
 * is released (prr_hw_release) and the board reboots as before. */

#define INTERRUPT_GRACE_TICKS 10  /* x ~100 ms monitor period */

static mrbc_class   *s_class_interrupt;
static mrbc_class   *s_class_system_exit;
static mrbc_value    s_interrupt_exc;     /* see prepare_interrupt() */
static mrbc_tcb     *volatile s_user_task;
static volatile int  s_interrupt_ticks = -1;  /* -1: no Ctrl+C seen */

static bool interrupt_requested(void) { return s_interrupt_ticks >= 0; }

static void define_exception_classes(void)
{
  /* Same hierarchy as CRuby: neither is a StandardError, so a bare
   * `rescue => e` does not swallow Ctrl+C or exit. */
  mrbc_class *signal = mrbc_define_class(NULL, "SignalException", MRBC_CLASS(Exception));
  s_class_interrupt   = mrbc_define_class(NULL, "Interrupt", signal);
  s_class_system_exit = mrbc_define_class(NULL, "SystemExit", MRBC_CLASS(Exception));
}

/* Allocated in the user task's VM before it starts (the monitor context must
 * not allocate). The reference held here keeps it alive however often it is
 * raised; it is freed with the rest of that VM's objects when the task ends,
 * after which inject_interrupt() no longer touches it. */
static void prepare_interrupt(mrbc_tcb *user_task)
{
  s_interrupt_exc   = mrbc_exception_new(&user_task->vm, s_class_interrupt, "Interrupt", 9);
  s_interrupt_ticks = -1;
  s_user_task       = user_task;
}

/* Runs in the monitor context (see prr_platform.h). */
static void inject_interrupt(void)
{
  void mrbc_wakeup_task(mrbc_tcb *tcb);  /* rrt0.c; not in its header */
  mrbc_tcb *tcb = s_user_task;
  if (tcb == NULL) return;

  mrbc_hal_disable_irq();
  bool alive = tcb->state != TASKSTATE_DORMANT;
  /* An exception already in flight is left alone; if the script rescues it
   * and carries on, the grace period still ends it. */
  if (alive && !mrbc_israised(&tcb->vm)) {
    mrbc_incref(&s_interrupt_exc);
    tcb->vm.exception       = s_interrupt_exc;
    tcb->vm.flag_preemption = 2;
  }
  mrbc_hal_enable_irq();

  /* Sleeping in the scheduler (Task, sleep_ms): run now to take the raise. */
  if (alive) mrbc_wakeup_task(tcb);
}

void prr_monitor_tick(bool ctrl_c)
{
  if (!interrupt_requested()) {
    if (!ctrl_c) return;
    s_interrupt_ticks = 0;
    inject_interrupt();
    return;
  }
  if (ctrl_c || ++s_interrupt_ticks >= INTERRUPT_GRACE_TICKS) {
    prr_hw_release();
    prr_reboot();
  }
}

/* sleep(seconds) / sleep — Integer or Float seconds; no argument sleeps until
 * interrupted. Sleeps in short slices so Ctrl+C raises Interrupt promptly
 * instead of after the whole duration. Only an exception pending in this VM
 * cuts it short: in `ensure` the exception has been taken off the VM, so a
 * cleanup sleep (ramping a motor down) still sleeps its full time. */
#define SLEEP_SLICE_MS 10

static void c_sleep(mrbc_vm *vm, mrbc_value v[], int argc)
{
  bool     forever = (argc == 0);
  uint32_t ms      = 0;
  if (!forever) {
    if (mrbc_type(v[1]) == MRBC_TT_FLOAT) {
      ms = (uint32_t)(mrbc_float(v[1]) * 1000.0);
    } else if (mrbc_type(v[1]) == MRBC_TT_INTEGER) {
      ms = (uint32_t)(mrbc_integer(v[1]) * 1000);
    } else {
      mrbc_raise(vm, MRBC_CLASS(TypeError), "sleep: Integer or Float expected");
      return;
    }
  }

  do {
    uint32_t slice = (forever || ms > SLEEP_SLICE_MS) ? SLEEP_SLICE_MS : ms;
    prr_sleep_ms(slice);
    if (!forever) ms -= slice;
  } while ((forever || ms > 0) && !mrbc_israised(vm));
}

/* exit — raises SystemExit, as CRuby does, so `ensure` blocks run on the way
 * out; uncaught, it ends the task quietly (see prr_uncaught_exception). */
static void c_exit(mrbc_vm *vm, mrbc_value v[], int argc)
{
  mrbc_raise(vm, s_class_system_exit, "exit");
}

/* Called by mruby/c instead of printing when a task ends with an uncaught
 * exception (MRBC_ABORT_BY_EXCEPTION, set in mrbc_hooks.h). */
void prr_uncaught_exception(struct VM *vm)
{
  if (vm->exception.exception->cls != s_class_system_exit) {
    mrbc_print_vm_exception(vm);
  }
  mrbc_decref(&vm->exception);
}

static void define_runtime_methods(void)
{
  define_exception_classes();
  mrbc_define_method(0, mrbc_class_object, "sleep", c_sleep);
  mrbc_define_method(0, mrbc_class_object, "exit",  c_exit);
}

/* ── execute whatever is in mrb_buffer ──────────────────────────────────── */

/* Wrap tasks get a higher priority (lower number) than the user script
 * (MRBC_TASK_DEFAULT_PRIORITY = 128) so all their class definitions complete
 * before the user code runs. With equal priorities the scheduler round-robins
 * on timeslice expiry and the user script can observe a half-defined class
 * (e.g. GPIO#initialize present but GPIO#write missing yet). */
static bool create_wrap_task(const void *bytecode, const char *name)
{
  mrbc_tcb *tcb = mrbc_create_task(bytecode, NULL);
  if (tcb == NULL) {
    printf("ERROR %s\n", name);
    prr_flush();
    return false;
  }
  mrbc_change_priority(tcb, 1);
  return true;
}

/* PRREMOTE_VERSION / PRREMOTE_BOARD: the runtime version and board name (as
 * in the READY banner), for scripts that want to show or branch on them.
 * Allocated with vm = NULL so they belong to no VM and survive until the next
 * mrbc_cleanup(); redefined on every exec. */
static void define_string_const(const char *name, const char *value)
{
  mrbc_value v = mrbc_string_new_cstr(NULL, value);
  mrbc_set_const(mrbc_symbol(mrbc_symbol_new(NULL, name)), &v);
}

static void define_version_const(void)
{
  define_string_const("PRREMOTE_VERSION", RUNTIME_VERSION);
  define_string_const("PRREMOTE_BOARD", prr_board_get());
}

/* Board names are identifiers the host maps to library files:
 * lowercase letters, digits and '_' only. */
static bool valid_board_name(const char *name, int len)
{
  for (int i = 0; i < len; i++) {
    char c = name[i];
    if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_')) return false;
  }
  return true;
}

static void exec_mrb(void)
{
  mrbc_cleanup();
  mrbc_init(memory_pool, HEAP_SIZE);
#ifdef MRBC_USE_HAL_RP2040
  /* mruby/c's RP2040 HAL (mrbc_hal_init, run by the first mrbc_init) leaves
   * only the timer, USB and UART0 clocked while the CPU sleeps. PWM, ADC,
   * PIO, SPI etc. then stop during sleep(), so a dimmed LED flickers and a
   * servo loses its pulses. Restore the reset values: keep every clock on. */
  clocks_hw->sleep_en0 = CLOCKS_SLEEP_EN0_RESET;
  clocks_hw->sleep_en1 = CLOCKS_SLEEP_EN1_RESET;
#endif
  runtime_define_methods();
  define_runtime_methods();
  define_version_const();

  if (!create_wrap_task(hw_wrap, "hw_wrap")) return;
#ifdef HAS_WIFI
  if (!create_wrap_task(cyw43_wrap, "cyw43_wrap")) return;
  if (!create_wrap_task(time_wrap, "time_wrap")) return;
#endif
#ifdef HAS_SOCKET
  if (!create_wrap_task(socket_wrap, "socket_wrap")) return;
#endif
#ifdef HAS_UDP_SOCKET
  if (!create_wrap_task(socket_wrap_udp, "socket_wrap_udp")) return;
#endif
#ifdef HAS_LCD
  if (!create_wrap_task(lcd_wrap, "lcd_wrap")) return;
#endif
  mrbc_tcb *user_task = mrbc_create_task(mrb_buffer, NULL);
  if (user_task == NULL) {
    printf("ERROR exec\n");
    prr_flush();
    return;
  }

  printf("RUNNING\n");
  prr_flush();

  prepare_interrupt(user_task);
  prr_reset_monitor_start();
  mrbc_run();
  prr_reset_monitor_stop();
  s_user_task       = NULL;

  /* Ctrl+C: the script has run its ensure blocks and ended. */
  if (interrupt_requested()) {
    prr_flush();
    prr_hw_release();
    prr_reboot();
  }

  printf("DONE\n");
  prr_flush();
}

int prr_main(void)
{
  mrb_buffer  = malloc(MRB_BUFFER_SIZE);
  memory_pool = malloc(HEAP_SIZE);
  if (mrb_buffer == NULL || memory_pool == NULL) {
    while (1) {
      printf("ERROR out of memory\n");
      prr_flush();
      prr_sleep_ms(1000);
    }
  }

  /* On boot: run deployed script only on clean boot, not after a Ctrl+C reset.
   * Run before waiting for the host so the script works standalone. */
  if (prr_storage_has_script() && !prr_was_soft_reset()) {
    uint32_t size = prr_storage_script_size();
    if (size > 0 && size <= MRB_BUFFER_SIZE &&
        prr_storage_load(mrb_buffer, size)) {
      exec_mrb();
    }
  }

  while (!prr_host_connected()) prr_sleep_ms(10);

  while (1) {
    /* Extra fields follow the version after a space; hosts parse the version
     * as the first token, so older gems keep working. */
    printf("READY prremote-runtime/" RUNTIME_VERSION " board=%s\n", prr_board_get());
    prr_flush();

    /* Scan a 4-byte sliding window for:
     *   "RITE" — run .mrb now (one-shot)
     *   "DPLY" — save .mrb to storage (deploy), then loop back to READY
     *   "BORD" — record the board name (1-byte length + name; 0 = clear)
     * 0x03 (Ctrl+C) while idle restarts the loop. */
    uint8_t win[4] = {0};
    bool restart = false;
    for (;;) {
      win[0] = win[1]; win[1] = win[2]; win[2] = win[3];
      win[3] = (uint8_t)prr_getchar();

      if (win[3] == 0x03) { restart = true; break; }

      if (memcmp(win, "RITE", 4) == 0) break;  /* proceed to run */

      if (memcmp(win, "DPLY", 4) == 0) {
        /* Expect META packet: "META" + 1-byte name_len + name_bytes
         * + 4-byte big-endian Unix timestamp. */
        uint8_t win2[4] = {0};
        for (;;) {
          win2[0] = win2[1]; win2[1] = win2[2]; win2[2] = win2[3];
          win2[3] = (uint8_t)prr_getchar();
          if (memcmp(win2, "META", 4) == 0) break;
        }
        uint8_t name_len_byte = (uint8_t)prr_getchar();
        if (name_len_byte > 240) name_len_byte = 240;
        uint8_t names_buf[241] = {0};
        uint8_t ts_bytes[4];
        if ((name_len_byte > 0 && !recv_exact(names_buf, name_len_byte)) ||
            !recv_exact(ts_bytes, 4)) {
          printf("ERROR recv\n");
          prr_flush();
          restart = true;
          break;
        }
        uint32_t ts = ((uint32_t)ts_bytes[0] << 24) | ((uint32_t)ts_bytes[1] << 16)
                    | ((uint32_t)ts_bytes[2] <<  8) |  (uint32_t)ts_bytes[3];

        /* The .mrb data follows; scan for its "RITE" magic. */
        uint8_t win3[4] = {0};
        for (;;) {
          win3[0] = win3[1]; win3[1] = win3[2]; win3[2] = win3[3];
          win3[3] = (uint8_t)prr_getchar();
          if (memcmp(win3, "RITE", 4) == 0) break;
        }

        uint32_t size = 0;
        if (recv_mrb(mrb_buffer, MRB_BUFFER_SIZE, &size)) {
          prr_storage_save(mrb_buffer, size, ts, names_buf, name_len_byte);
          printf("DEPLOYED\n");
          prr_flush();
        }
        restart = true;
        break;
      }

      if (memcmp(win, "BORD", 4) == 0) {
        int  len = prr_getchar_timeout(2000);
        char name[PRR_BOARD_NAME_MAX] = {0};
        if (len < 0 || len >= PRR_BOARD_NAME_MAX ||
            (len > 0 && !recv_exact((uint8_t *)name, len)) ||
            !valid_board_name(name, len) || !prr_board_set(name)) {
          printf("ERROR board\n");
        } else {
          printf("BOARD %s\n", prr_board_get());
        }
        prr_flush();
        restart = true;
        break;
      }

      if (memcmp(win, "ERSE", 4) == 0) {
        prr_storage_erase();
        printf("ERASED\n");
        prr_flush();
        restart = true;
        break;
      }

      if (memcmp(win, "QURY", 4) == 0) {
        uint8_t header[PRR_STORAGE_HEADER_SIZE];
        if (prr_storage_read_header(header)) {
          uint32_t ts = ((uint32_t)header[8]  << 24) | ((uint32_t)header[9]  << 16)
                      | ((uint32_t)header[10] <<  8) |  (uint32_t)header[11];
          header[PRR_STORAGE_HEADER_SIZE - 1] = '\0';
          const char *names = (const char *)(header + 12);
          printf("DEPLOYED %u %s\n", (unsigned)ts,
                 *names ? names : "(unknown)");
        } else {
          printf("NONE\n");
        }
        prr_flush();
        restart = true;
        break;
      }
    }
    if (restart) continue;

    uint32_t size = 0;
    if (!recv_mrb(mrb_buffer, MRB_BUFFER_SIZE, &size)) continue;

    exec_mrb();
  }

  return 0;
}
