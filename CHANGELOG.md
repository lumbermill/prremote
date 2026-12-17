# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Example (**Pico / Pico W**): `examples/pico/stepper_28byj48.rb` drives a 28BYJ-48 stepper through a ULN2003 board (IN1–IN4 on GPIO 2–5, half-step, 4076 steps per revolution: the gear teeth give 63.684:1, not the 64:1 and 4096 steps of the datasheets) with plain `GPIO` writes, four per step, and a small `Stepper` class in the script: `step(n)`, `rotate(degrees)`, which does not let rounding add up, and `off`, which the `ensure` calls on Ctrl+C. No multi-pin output class was added: at the 1 ms resolution of `sleep`, four `GPIO#write` calls per step take a small fraction of the step time. Run on hardware with a 28BYJ-48 and a ULN2003 board: the script ran through as written.
- Example (**XIAO ESP32C6**): `examples/xiao_c6/motor_drv8835.rb` drives two DC motors through a DRV8835 in IN/IN mode (AIN1/AIN2/BIN1/BIN2 on D0–D3, 20 kHz PWM), forward and reverse, and stops them in `ensure` on Ctrl+C. Speed uses drive/brake ("slow decay") PWM, one input held high and the other PWM'd, as the DRV8835 datasheet recommends: with drive/coast PWM, small motors only started near 100% duty. The header comments cover the battery wiring, why D7 (GPIO17, pulled up at boot as UART0 RX) must not drive a motor input, and why two motors starting together can just hum on a small pack. On a physical XIAO ESP32C6 with 3 x AA cells, both motors followed 30/60/100% in both directions, and Ctrl+C stopped them, which is the hardware check for the motor case of #11.

## [0.5.1] - 2026-12-14

### Changed

- **Ctrl+C now raises `Interrupt` in the running script** instead of rebooting the board on the spot, so `ensure` and `rescue Interrupt` run, as they do in CRuby (#11). Once the script has ended, the board reboots as before, so the host side is unchanged. If the script has not ended within about 1 s (it swallows `Interrupt`, e.g. with `rescue Exception`, or is stuck in a long C call), or a second Ctrl+C arrives, it is stopped anyway. The exception is injected the way mruby/c's own `Task#raise` does it, and a task sleeping in the scheduler (`sleep_ms`, `Task`) is woken to take it. `Interrupt < SignalException < Exception` is defined as in CRuby, so a bare `rescue => e` does not swallow Ctrl+C.
- `sleep` now wakes up within 10 ms when Ctrl+C arrives. Before, it blocked in C (`sleep_ms` / `vTaskDelay`) for the whole duration, so nothing could interrupt it. A `sleep` inside `ensure`, such as one that ramps a motor down, still sleeps its full time, as long as the script ends within the grace period. `sleep` with no argument now sleeps until interrupted (it used to return at once), and a non-numeric argument raises `TypeError`. `sleep` and `exit` moved from the three binding files to `runtime.c`, since they are the same on every board.
- `exit` now raises `SystemExit`, as in CRuby, so `ensure` blocks run on the way out. Before, it stopped the VM on the spot and skipped them. An uncaught `SystemExit` ends the script without printing anything, through a `MRBC_ABORT_BY_EXCEPTION` hook (`runtime/src/mrbc_hooks.h`, force-included into every C source, so the mruby/c submodule stays unpatched).
- The `x86_64-linux` `mrbc` has now been run on a real host: download, SHA256 check, cache and `prremote run` on WSL2 (Ubuntu 26.04.1, glibc 2.43) with a Pico W.

### Fixed

- ESP32 / ESP32-C6: after Ctrl+C, a pin the script drove kept driving through the reboot, so a motor or heater did not stop (#11). `esp_restart()` resets only the CPU and a few peripherals, not GPIO or LEDC. Before every Ctrl+C reboot, the runtime now runs the new `prr_hw_release()`, which stops each PWM channel the script configured and puts each pin it set as an output (`GPIO.new(…, GPIO::OUT)`, `GPIO.led`, `PWM`) back to high impedance (input and output off, no pulls). It does this whether or not the script cleans up itself. High impedance is the state of an unprogrammed chip, rather than a level that is "off" for one circuit and "on" for another. On the Pico, `prr_hw_release()` does nothing: the watchdog reboot already resets every peripheral.
- `install` for Pico boards under WSL: the 1200 bps touch puts the board into BOOTSEL, but the drive lands on a Windows drive letter that WSL does not mount, so `install` waited 10 seconds, told you to hold the BOOTSEL button (the board was already in BOOTSEL), and failed 60 seconds later. Under WSL it now prints the `mount -t drvfs` command and waits 60 seconds for the drive after the touch. After the copy it says to attach the board again with usbipd (the board reconnects, which ends the attach) or to keep `usbipd attach --auto-attach` running. README's WSL section now recommends `--auto-attach`. _Verified on Windows 11 + WSL2 (Ubuntu 26.04.1) with a Pico W: touch → mount → copy → `--auto-attach` brings `/dev/ttyACM0` back → `prremote run examples/pico/led.rb` blinks the LED._

_How the Ctrl+C changes (#11) were tested: all images build (Pico, Pico W, ESP32, ESP32-C6), and `rake check:esp32 check:esp32c6` passes. On the host, `runtime.c` ran on mruby/c's POSIX HAL with a simulated Ctrl+C. These cases behaved as described above: `ensure` after `sleep 10`, after `sleep` with no argument, after `sleep_ms` and after a busy loop; a `sleep 0.4` inside `ensure` sleeping its full time; `rescue Interrupt` (and a bare `rescue => e` not catching it); `rescue Exception` swallowing it until the forced stop after about 1 s, or right away on a second Ctrl+C; and `exit` running `ensure` without printing. On a physical XIAO ESP32C6, Ctrl+C during `run` stopped both scripts as described. In the first, `ensure` blinked the onboard LED 5 times (with `sleep 0.06` between blinks) and then turned it off. In the second, which has no `ensure`, the GPIO 15 output was released and the LED went off. The other boards have not been run on hardware yet._

## [0.5.0] - 2026-12-04

### Added

- `mrbc` is downloaded on first use: prremote fetches mruby 4.0.0's `mrbc` for the host (arm64 / x86_64 macOS, x86_64 / aarch64 Linux) from the `mrbc-X.Y.Z` GitHub release, checks its SHA256 (see the next entry), and caches it in `~/.prremote/mrbc/`, so `brew install mruby` or a source build is no longer needed. The mruby version is pinned in the new `MRUBY_VERSION` file, which CI reads too. An `mrbc-X.Y.Z` tag builds the four binaries (Linux ones in an Ubuntu 20.04 container for older glibc) and publishes them. `$MRBC` still overrides everything; offline or on other hosts the local `mrbc` is used as before. _Released as `mrbc-4.0.0`; download, cache and `prremote run` verified on macOS arm64 (M5StickC PLUS) and on a Raspberry Pi 5 with `aarch64-linux` (Pico W). The x86_64 macOS / Linux binaries are built and header-checked by CI but not yet run on a real host._
- Downloads are checked against SHA256 sums pinned in the gem: the new `SHA256SUMS` file at the gem root lists the runtime images of the gem's version and the `mrbc` binaries of `MRUBY_VERSION`. A runtime image or `mrbc` whose SHA256 differs is discarded with an error. The expected values come from the gem on rubygems.org rather than from the GitHub release, so a replaced release asset is caught even if the release's own checksum list was replaced too. Runtime images were not checked at all before. A runtime of another version (`install --version`) has no pin and is installed with a warning; files already in `~/.prremote/` are not re-checked, so self-built images from `rake cache` still work. `rake checksums:update` pins the published assets at release time, and building the gem (`rake gem`) now fails via `rake checksums:check` unless every asset is pinned. _Verified with real downloads of `prremote-picow-runtime-0.4.4.uf2` and `mrbc-4.0.0-arm64-darwin` into an empty home directory, and against the files a Raspberry Pi downloaded earlier._
- `PRREMOTE_OFFLINE=1` turns off every download. `install` then uses only the runtime image in `~/.prremote/runtime/` (or fails, pointing to `rake cache`), and mrbc comes from `$MRBC`, a cached download or a local `mrbc`. README has a new section, "Using prremote without downloads", on what is downloaded, how it is verified and how to build both binaries from source.
- `rake mrbc:check_rite`: checks that mrbc, the gem and `runtime/mrubyc` agree on the bytecode version; CI's mrbc job runs it.
- `rake check:<board>` (in `runtime/`) checks a built image: its READY banner must name the current `VERSION`, and every embedded `.mrb` (the Ruby wrappers compiled with `mrbc -B`) must carry the bytecode version `runtime/mrubyc` loads. UF2 payloads are reassembled in address order first, so a string split across two 512-byte blocks is still found. CI runs it right after each board's build, and `rake cache` / `rake release` run it for all boards, so an image that would report another version, or whose wrappers an incompatible mrbc compiled, is not published. _All five 0.4.4 images pass; checking them against version 0.5.0 or bytecode version 0300 fails as expected._
- Example (**M5StickC PLUS**): `examples/m5stickc_plus/lcd_shapes.rb` — the LCD shape primitives (`draw_line` in 16 directions, `draw_circle` / `draw_ellipse` outline and filled) on the landscape ST7789v2 panel, with notes on what to look for. _Compiles; not yet run on the board._
- Example (**Pico / Pico W**): `examples/pico/distance_gp2y0a21.rb` — reads a Sharp GP2Y0A21YK0F IR distance sensor (Vcc on VBUS, Vo straight into GP26 / ADC0, with a smoothing capacitor across 5V) and prints the voltage and the distance in cm, averaging 16 reads and interpolating linearly between ten points of the datasheet's voltage-vs-distance curve (10–80 cm); outside that range it says "too close" / "nothing in range". _The conversion was run on host mruby/c with stubbed ADC values; not yet run on a physical Pico with the sensor._
- Example (**M5StickC PLUS**): `examples/m5stickc_plus/env3_hat.rb` — reads the ENV III HAT (SHT30 temperature / humidity at 0x44 with CRC check, QMP6988 air pressure at 0x70 with the datasheet's floating-point compensation) on the HAT header's own I2C bus (`I2C.new(unit: 1, sda_pin: 0, scl_pin: 26)`, separate from the internal bus) and shows the three values on the LCD in landscape and on the console. Shows "ENV III not found" when the HAT does not answer. _Verified on a physical M5StickC PLUS with runtime 0.4.4: 29.1 C / 49.6 %RH / 1014.8 hPa, stable over 10 readings._
- Example (**M5StickC PLUS**): `examples/m5stickc_plus/logo_spin.rb` — shows the Ito Manufacturing logo (two overlapping orange squares, 120x120) in the middle of the landscape LCD from RGB565 run-length data (made with `examples/tools/img2rle.rb` from the two squares drawn as sharp rectangles; 186 runs, 744 bytes) and spins it like a coin around the vertical axis: button A for one turn, button B to keep spinning / stop facing front. Each frame squeezes the runs horizontally by cos(angle) with integer math (the runtime has no `Math`, so the 24 values are a table). To keep it fast the colored runs are unpacked once into a flat Array, and each frame wipes a row with one `fill_rect` before drawing only its colored runs (240 calls per frame for this logo); in mruby/c a Ruby method call costs about as much as a `fill_rect` (~0.34 ms), so the frame loop calls nothing else. _Run on a physical M5StickC PLUS with runtime 0.4.4 with an earlier 230x93 logo (225 calls per frame): one turn (24 frames) in 2.1 s, buttons A and B respond. Not yet re-run with the current logo._

### Changed

- mrbc compatibility is now checked by the bytecode version in the `.mrb` header — the only thing the runtime's mruby/c checks — instead of the `mrbc --version` major version. A local mrbc is accepted when it writes `RITE0400`, and a mismatch fails before upload with a message naming the mrbc used, rather than as `ERROR exec` from the device. `prremote version` shows where mrbc came from (`MRBC` / `cached` / `downloaded` / `local`).

## [0.4.4] - 2026-10-28

### Added

- `test/binding_parity_test.rb`: checks, without hardware, that every C binding the runtime's Ruby wrappers call (`_i2c_probe`, `_lcd_init`, …) is registered with `mrbc_define_method` in every build that compiles the wrapper — pico / picow / esp32 / esp32c6, each with its own binding sources — and that the build table matches the CMake files. A missing registration still builds and links and only fails on the board with `NoMethodError`, which is how 0.4.3's I2C change first shipped without `bindings_esp32c6.c`; replayed against that commit, the test fails on `_i2c_probe`.
- Example: `examples/pico/i2c_aqm0802a.rb` — drives an AQM0802A-RN-GBW character LCD (ST7032, 8x2, I2C 0x3E) on GP4 / GP5 with plain `I2C#write`: init sequence with an adjustable contrast, cursor positioning, and a seconds counter on the second line.

### Fixed

- Pico / Pico W / Pico 2: PWM output stalled while a script was in `sleep`, so an LED at half brightness flickered hard (visible at 50–1000 Hz; 20 kHz looked steady but dimmer) and a servo or motor driver would lose its pulses. mruby/c's RP2040 HAL (`mrbc_hal_init`, run by the first `mrbc_init`) sets `clocks_hw->sleep_en0 = 0` and `sleep_en1` to the timer, USB and UART0 only, so every other peripheral clock — PWM, ADC, PIO, SPI, I2C — stopped whenever the CPU waited in `sleep_ms`, and the PWM counter only advanced in the short moments the 1 ms tick woke it. A busy loop kept the CPU awake, which is why the output measured correctly from a polling loop. The runtime now restores the reset values of `sleep_en0` / `sleep_en1` right after `mrbc_init`. _Reproduced on a Pico W with an LED on GP18 at 1000 Hz, `duty_u16 = 32768`: flickers during `sleep 8`, steady during an 8 s `uptime_ms` loop. With the fix both stay steady, a potentiometer-driven RGB LED dims smoothly, an SG90 servo holds 0° / 90° / 180° without jitter, and a DC motor on a TB6612 runs forward at 70% and backward at 50%. Pico 2 shares the HAL and gets the same fix, but was not tested._

## [0.4.3] - 2026-10-27

### Added

- `prremote install -b pico` / `picow` / `pico2` no longer needs the BOOTSEL button when the board is already running the runtime: it opens the board's serial port at 1200 bps, which pico-sdk's USB stdio treats as a request to reboot into the boot ROM, and waits up to 10 s for the `RPI-RP2` / `RP2350` drive. If there is no Pico port (`--port` overrides the detection), or the drive does not appear — a fresh board, other firmware, a wedged runtime, or a WSL drive letter still waiting to be mounted — it falls back to the manual BOOTSEL instructions as before. A board already in BOOTSEL is used as-is. _Verified end to end on a Pico W on macOS (touch → `RPI-RP2` → copy → reboot in ~9 s, no button); Linux, WSL and Pico 2 not yet exercised._

- `I2C#scan` takes a block, yielded `(addr, found)` after each of the 112 probes (0x08–0x77), so a script can show progress instead of sitting silent until the whole scan returns; and a `timeout:` keyword (ms per address) to shorten the wait on a suspect bus. Absent devices NACK at once, so a healthy bus scans in well under a second — but a broken one (wrong pins, missing pull-ups, a line held low) waits out the timeout at every address, up to ~56 s at the default 500 ms. The `i2c_scan.rb` examples for pico / m5go / xiao_c6 now print progress and scan with `timeout: 20`.

### Fixed

- `install` treated an empty `/Volumes/RPI-RP2` left behind by macOS after the board rebooted as a live BOOTSEL drive, and would copy the UF2 into it. A volume now counts only while its `INFO_UF2.TXT` is present.
- `I2C#scan` jammed the bus on write-only parts such as the ST7032 character LCDs (AQM0802 / AQM1602, 0x3E): it probed each address with a 1-byte read, which those chips answer by holding SDA low. Every address after 0x3E then waited out the full timeout, and because the LCD stays stuck across a board reboot, the next scan timed out from 0x08 on — ~56 s for an empty result. `scan` now probes with an address-only write (START, address + W, ACK, STOP — no data, as `i2cdetect` does) through a new `_i2c_probe` binding: bit-banged on GPIO on Pico (the RP2040 / RP2350 I2C block cannot send a zero-length write), `i2c_master_probe` on ESP32 / ESP32-C6. _Reproduced and verified on a Pico W with an ST7032 LCD (0x3E) and a temperature sensor (0x48) on GP4 / GP5: both found in ~20 ms (~9 ms at 400 kHz), 50/50 identical repeated scans, and the same `I2C` instance still reads / writes afterwards. On a XIAO ESP32C6 with an ADT7410 on D4 / D5: `[0x48]` in ~18 ms (same at 400 kHz), 50/50 repeat scans, 20/20 scans interleaved with temperature reads on one instance, and the same result as the old read probe; the LCD jam was not reproduced there (no LCD attached). On an M5GO (classic ESP32) the internal bus gives `[0x10, 0x68, 0x75]` in ~24 ms — the same as the 0.4.1 read probe, IP5306 included — with 50/50 repeat scans, 20/20 scans interleaved with MPU6886 / IP5306 register reads, and the same result at 400 kHz._
- `I2C.new` now frees a bus left stuck by an interrupted transfer: when SDA reads low it clocks SCL up to 9 times until the device lets go, then sends a STOP (I2C bus clear) before handing the pins to the I2C block — bit-banged on Pico, `i2c_master_bus_reset` on ESP32 / ESP32-C6. Previously the only fix was power-cycling the device. _Verified on the same Pico W after jamming the LCD with a read. On ESP32 / ESP32-C6 the bus clear only runs when SDA is low, and no stuck bus was available there to trigger it._
- `I2C.new(timeout:)` was stored but never used: every write / read waited a hard-coded 500 ms on the Pico, ESP32 and ESP32-C6 runtimes. `_i2c_write` / `_i2c_read` now take an optional trailing timeout in ms (falling back to 500 when missing or non-positive) and `I2C#write` / `#read` pass `@timeout`; `I2C#timeout=` changes it after construction.

## [0.4.2] - 2026-10-16

### Fixed

- `prremote install -b pico2` was rejected as an unknown board even though the pico2 (RP2350) UF2 is built and published with every runtime release. `pico2` is now in `RuntimeManager::BOARDS` (fetching/caching `prremote-pico2-runtime-X.Y.Z.uf2`), and the install command waits for and copies to the RP2350 boot ROM's `RP2350` BOOTSEL drive instead of `RPI-RP2` (macOS `/Volumes`, Linux `/run/media` / `/media`, and WSL `/mnt/<letter>`, where `INFO_UF2.TXT` must read `Board-ID: RP2350`), with the prompt naming the right board and drive. Pico / Pico W behave exactly as before. Because the path has not been run on a physical Pico 2, `install -b pico2` prints a note asking for a report, and docs/SUPPORT.md marks its install as 🧪. README now lists the Pico 2. _Unit-tested only; not yet exercised on a physical Pico 2._
- `install` could not find the BOOTSEL volume on WSL, so flashing a Pico board timed out with `Timed out waiting for RPI-RP2 volume (60s)` even though the drive was mounted and visible. `Commands::Install#volume_paths` only looked at `/Volumes` (macOS) and the udisks2 mount points (`/run/media/$USER`, `/media/$USER`), neither of which exists there: WSL reaches the Windows drive letter through drvfs at `/mnt/<letter>`. The scan now also walks `/mnt/d`–`/mnt/z`, identifying the board by the `INFO_UF2.TXT` the bootloader exposes — and only when it reads `Board-ID: RPI-RP2`, since RP2350 and other UF2 bootloaders ship the same file — because a drive letter carries no volume name to match `RPI-RP2` against. The runtime download path was never affected — only the copy target was. _Verified on Windows 11 + WSL2 (Ubuntu 22.04) against an RP2040 in BOOTSEL mode, where the volume mounts as `D:`._
- `wait_for_unmount` now waits for `INFO_UF2.TXT` to disappear rather than for the directory itself to go away. Under WSL the `/mnt/<letter>` mount point outlives the drive it pointed at, so the directory check would have reported the board as still present for the full 30 s after a successful write.
- `prremote list` labelled every Linux port `unknown` when the USB device did not sit exactly three levels above the tty node in sysfs. `Detector#port_label` read `/sys/class/tty/<port>/device/../../../idVendor`, a fixed depth that does not hold across host shapes: a ttyUSB bridge adds a level the native-CDC ttyACM nodes do not, and under WSL the chain hangs off `vhci_hcd` rather than a PCI controller. The lookup now walks up from the tty's device node until it finds `idVendor`. _Reproduced with a Pico W attached to WSL through usbipd-win, where the vendor file sits one level above the interface and the board was reported as `(unknown)` despite `idVendor` reading `2e8a`._

### Added

- WSL2 is now documented as a supported host. The new **WSL** section in the README covers the usbipd-win attach WSL needs before any board appears as `/dev/ttyACM*`, and the `mount -t drvfs` step `install` needs before a Pico can be flashed from WSL.
- `prremote list` and ESP32 `install` now point at usbipd-win when they find no device and are running under WSL, where a missing attach — not a missing board — is the usual cause. `Detector.wsl?` detects this from `/proc/version`.

## [0.4.1] - 2026-09-29

### Added

- **Board libraries** (`lib/prremote/boards/`, `Prremote::Boards`): Ruby files for a board's built-in hardware that the CLI compiles in automatically when a script references one of their constants — `run` / `deploy` / `watch` / `eval` print `Adding board library: ...`; scripts that don't reference them pay nothing on the device. Kept in the gem rather than the runtime because one runtime image serves several boards (measured on the esp32 image: a board class costs ~1.3 KB heap and ~25 of the 500 symbol-table slots, of which 256 are already used — every board sharing the image would pay for every other board's classes). First libraries:
  - `M5StickCPlus` (`m5stickc_plus.rb`): AXP192 power-on in `new`; `lcd(rotation:)` presets pins / size / RGB MADCTL / RAM offset for all four rotations (fixes the one-line noise at the panel edge in rotations that mirror the 135-px axis, whose offset is 53 rather than 52); `button_a` / `button_b` (`pressed?`), `led` (`on` / `off`), `tone(hz, duration)`, `ir`, `rtc`, `i2c`.
  - `BM8563` (`bm8563.rb`): RTC driver converting to / from the runtime's `Time` (`time(offset:)`, `time=`, `valid?`).
- **Board identity**: `prremote install -b m5stickc_plus` flashes the esp32 image and records the board name on the device through a new `BORD` protocol command (stored in NVS on ESP-IDF builds, so it survives reflashing and deploy/undeploy; `-b esp32` clears it). The runtime reports it in the READY banner — `READY prremote-runtime/X.Y.Z board=NAME` — and as `PRREMOTE_BOARD`; Pico builds report their fixed build name. Older gems still parse the banner (the version is the first token). `prremote version` shows the board. Libraries are chosen from the script alone and compiled before connecting (keeping the READY-to-send gap as short as before — an open ESP32 port can reset the chip); after READY the reported board is checked: a board library for another board is refused with a clear error, while the plain `esp32` board and runtimes older than board names accept it. Installing a runtime that predates `BORD` just prints a warning.
- Example (**M5StickC PLUS**): `lcd_rotations.rb` — cycles all four `stick.lcd(rotation:)` presets with a 1-px border, to check that each rotation's RAM offset fills the panel exactly (no undrawn noise line on any edge). _Verified on a physical M5StickC PLUS: all four border lines visible in every rotation, no edge noise._
- Runtime (all boards): `PRREMOTE_VERSION` constant holding the runtime version string (the same value as the `READY prremote-runtime/X.Y.Z` banner), so scripts can display it. Defined in the platform-neutral `runtime.c` right after the per-board bindings on every exec.

### Changed

- Examples (**M5StickC PLUS**): `lcd_hello.rb`, `ntp_clock.rb`, `fablab.rb`, `ruby.rb`, `rtc.rb`, `rtc_sync.rb` and `adc.rb` now use `M5StickCPlus` instead of hand-written AXP192 writes, `LCD.new` pin/offset/MADCTL arguments and BCD register access (`rtc_sync.rb` is `rtc.time = t`). The GPIO / PWM / SPI / IR / IMU examples keep the raw pin-level API as the low-level reference.
- `Mrbc.compile` replaces the identical `compile` helpers in `Run` and `Deploy`; test fixtures in `ls_test.rb` now send a real newline after READY (they sent a literal `\n`, which only worked because the READY line wasn't read to its end).
- Example (**M5StickC PLUS**, `examples/m5stickc_plus/ruby.rb`): flipped 180° (`stick.lcd(rotation: 1)`; the comment says to use `rotation: 3` to flip back), adds a small `HH:MM` clock at the top center read from the RTC (`--:--` until `rtc_sync.rb` has set it; polled once a second, redrawn only when the minute changes), and shows `vX.Y.Z` from `PRREMOTE_VERSION` at the bottom right — silently omitted on runtimes older than 0.4.1.

## [0.4.0] - 2026-09-27

### Added

- Runtime (**esp32**): `IR` class for infrared transmit — `IR.new(pin, carrier: 38_000, duty: 33)`, `#send_nec(address, command)` (8-bit address + inverse, or 16-bit extended), `#send_nec_repeat`, `#send_raw(durations)` (mark/space microseconds). The C side (`_ir_init` / `_ir_send` in `bindings_esp32.c`) only replays a pulse train on an RMT TX channel with a hardware carrier, so timing is exact regardless of the VM; NEC encoding lives in `hw_wrap.rb`. pico/picow/pico2/esp32c6 define the primitives as stubs that raise `IR not supported on this board`. _Verified on a physical M5StickC PLUS (IR LED on GPIO9): NEC frames flash the LED as seen through a phone camera; not yet decoded by an IR receiver._
- Examples (**M5StickC PLUS**): `led.rb` (red LED, GPIO10 active-low), `pwm.rb` (red LED breathing), `buzzer.rb` (C-major scale on the passive buzzer, GPIO2), `adc.rb` (Grove G33 / ANGLE unit, enables Grove 5V via AXP192 EXTEN), `pin_check.rb` (header G0/G26/G36-G25 + Grove G32/G33 jumper self-test), `spi_loopback.rb` (SPI2 on G26/G32/G33 — the M5GO default SPI pins 18/23 are this board's LCD RST/DC), `rtc.rb` / `rtc_sync.rb` (BM8563 RTC at I2C `0x51`: read, and set from NTP — Ruby-only via `I2C`, no C changes), `ir_send.rb` (NEC frames from the IR LED on GPIO9). _All verified on a physical M5StickC PLUS: LED blink/breathing and the buzzer scale by eye/ear; `pin_check.rb` OK for every pair across both rounds; `spi_loopback.rb` echoes `[1, 2, 3, 165, 255]`; `adc.rb` tracks an ANGLE unit from 0 to 65520; `rtc_sync.rb` sets the RTC from NTP and `rtc.rb` then reads back the correct JST date/weekday (VL cleared), and still does after a full power-off with USB unplugged (no VL, within 1 s of the host clock). `deploy`/`undeploy` also confirmed (deployed `led.rb` auto-runs after a hardware reset)._
- Docs: `docs/SUPPORT.md` promotes the M5StickC PLUS to its own board column (every feature verified on hardware) with a new `IR 送信` row and a dedicated smoke checklist; `rake smoke[m5stickc_plus]` runs the version/eval/WiFi auto checks plus RTC output and the M5StickC-specific manual items.
- CI: `.github/workflows/ci.yml` now also builds **all five runtime images on every push/PR** in addition to the gem test matrix (ruby 3.4/4.0) + rubocop it already ran: pico/picow/pico2 with the ARM GNU toolchain action + pico-sdk submodule (toolchain, deps and picotool setup carried over from the retired one-off `build-pico2.yml`, which this supersedes — its trigger branch no longer exists), esp32/esp32c6 inside the `espressif/idf:v5.3.2` container matching the locally installed ESP-IDF. `mrbc` is built from source at pinned mruby 4.0.0 (the same version as the local brew/rbenv toolchain) and shared between jobs as an artifact, so wrapper bytecode no longer depends on whatever mruby a distro ships (a second `mrbc-idf` build inside the IDF container avoids a glibc mismatch there). Pushing a `runtime-X.Y.Z` tag additionally verifies the tag against `VERSION` and **publishes the GitHub release** with all board assets, taking the release notes from the matching CHANGELOG section (auto-generated notes as fallback) — idempotent, so a release that already exists (the `rake release` draft fallback) just gets its assets refreshed. Release steps in `.claude/CLAUDE.md` now go through the tag push; PLAN.md gains the follow-up plan for pull-based on-device smoke testing from an always-on Raspberry Pi.

### Changed

- README: lists the M5StickC PLUS under supported ESP32 boards, links `docs/SUPPORT.md` for per-board feature status, describes the esp32c6 hands-free (usb-reset) flashing instead of the old manual BOOT/RST instructions, and updates the runtime feature summary (sockets, `Time`, ST7789/ILI9341 LCDs, `IR`).
- Docs: TCPSocket / UDPSocket on the classic **esp32** build (shipped build-verified-only in 0.3.2) are now **verified on a physical M5GO and M5StickC PLUS** and marked ✅ in `docs/SUPPORT.md`: TCP reads the NIST daytime line from `time.nist.gov:13`, UDP gets a 48-byte SNTP reply from `pool.ntp.org:123` (correct JST), and `examples/m5go/socket_udp.rb` completes 5/5 round-trips against the CRuby echo server from its header comment. The same session re-checked the M5GO against this runtime (buttons A/B/C all register, `lcd_hello.rb` runs to completion, `IR.new` constructs).

### Fixed

- `rake smoke[BOARD]` with `PORT`/`BAUD` set: the `--port`/`--baud` options were placed before the subcommand (`prremote --port X run ...`), which Thor rejects with a usage message, so every auto check failed whenever a port was given explicitly. They now follow the subcommand.

## [0.3.2] - 2026-08-25

### Added

- Runtime: `UDPSocket` and `TCPSocket` on the classic **esp32** build (M5GO / M5Stack Core, M5StickC PLUS). Same wiring as the esp32c6 build from 0.3.0: `HAS_SOCKET` / `HAS_UDP_SOCKET` compile definitions, picoruby-socket's `ports/esp32` (lwIP BSD sockets) plus the vendored VM bindings (`src/tcp_socket_binding.c` / `udp_socket_binding.c` with the refcount fixes), the lwIP `port/include` prepend that keeps ESP-IDF's `lwipopts.h` from being shadowed by the pico one in `runtime/src`, and `MAX_VM_COUNT=8` for the two extra socket wrap tasks. The Ruby layers are shared unchanged (`src/socket_wrap.h` verbatim from picow, `src/socket_wrap_udp.h` compiled from picoruby-socket's `udp_socket.rb`). `.local` (mDNS) names resolve via `getaddrinfo` as on esp32c6. _Build-verified only so far (idf.py build + merge_bin succeed, and now built via CI too); not yet exercised on a physical M5GO._
- Example: `examples/m5go/socket_udp.rb` — M5GO UDPSocket round-trip, adapted from `examples/xiao_c6/socket_udp.rb`: connect (with `.local` mDNS resolution), send comma-separated values, poll for a reply with `recvfrom_nonblock`; ships the same minimal CRuby echo server in a comment.

## [0.3.1] - 2026-08-21

### Fixed

- Runtime install (**esp32**, `lib/prremote/esp_flasher.rb`): `install --board esp32` no longer fails with `could not sync with the ESP boot ROM` or hangs forever on `FLASH_BEGIN` on boards with in-package flash (ESP32-PICO-D4/V3, e.g. M5StickC / M5StickC PLUS). Two separate bugs, both found flashing a physical M5StickC PLUS:
  - `set_lines` toggled DTR and RTS via two separate `TIOCMBIS`/`TIOCMBIC` ioctls, sent to the USB-serial adapter as two separate control-line-state requests. On this board's CP2104 the gap between them was enough to glitch the boot ROM's auto-reset, so `sync!` needed several retries and sometimes exhausted all 8 — mirrors esptool's `ClassicReset` vs `UnixTightReset`. Now both lines are read (`TIOCMGET`) and written (`TIOCMSET`) together in one ioctl.
  - `SPI_ATTACH` was always sent with arg `0` ("use default HSPI pins"), which the classic-ESP32 ROM only honors for modules with flash wired externally. Modules with in-package flash (this board's ESP32-PICO-D4) route flash through pins burned into eFuse instead; sending `0` leaves flash un-attached and the ROM never responds to the following `FLASH_BEGIN` (no error — just silence, so a timeout is the only symptom, however long it's set to). `EspFlasher` now reads the eFuse SPI-pad registers and packs them into `SPI_ATTACH`'s arg when set (mirrors esptool's `attach_flash`/`get_chip_spi_pads`); boards with external flash (M5GO) read all-zero eFuses and get the same `0` as before, so behavior there is unchanged.
  - `EspFlasher.flash`'s default baud dropped from 230400 to 115200 (`ROM_BAUD`): the 230400 upgrade path made this board's serial link unreliable (commands after the upgrade stopped getting responses), and install-time flashing doesn't need the speed badly enough to trade away reliability for it.
  - _Verified on a physical M5StickC PLUS (ESP32-PICO-D4): `install --board esp32` completes, then `version` and `eval "puts 6*7"` both respond correctly._
- Example (**M5StickC PLUS**, `examples/m5stickc_plus/lcd_hello.rb`, `ntp_clock.rb`, `fablab.rb`): red/blue were swapped on this ST7789 panel — text drawn with `LCD::RED` rendered blue on physical hardware. The default MADCTL table's BGR bit (`0x08`) is tuned for the M5GO's ILI9342C; this panel wants plain RGB. All three now pass `madctl:` explicitly (`0x00` at rotation 0, `0xA0` at rotation 3 — the rotation-3 table entry `0xA8` minus the BGR bit) via the existing `LCD.new(madctl:)` override, no runtime change needed. _Verified on a physical M5StickC PLUS: red/green/blue test text and each script's actual colors (white/cyan/orange in `lcd_hello.rb`, the red `Auth failed` error screen in `ntp_clock.rb`, and the full color list including blue in `fablab.rb`) all render correctly._

### Added

- Runtime (**esp32**, `runtime/esp32/main/lcd_ili9342c.c` + `runtime/src/lcd_wrap.rb`): `LCD.new` gained `width:`/`height:`/`offset_x:`/`offset_y:` so the ILI9342C/ILI9341 driver also drives ST7789-class panels whose visible area is smaller than the controller's RAM window — e.g. the M5StickC/PLUS's 135x240 ST7789v2 sitting inside a 240x320 window at offset (52, 40). `_lcd_init` now takes the panel's own width/height and CASET/RASET offset instead of assuming the ILI9342C's fixed 320x240/0,0; `LCD#width`/`#height` report the actual (rotation-adjusted) resolution instead of the old fixed `WIDTH`/`HEIGHT` constants (kept as the M5GO-matching defaults). Existing callers are unaffected: omitting the new args keeps the previous 320x240/no-offset behavior exactly (M5GO, XIAO ESP32C6 built and pass rubocop/tests unchanged).
- Example: `examples/m5stickc_plus/lcd_hello.rb` — LCD hello world for the M5StickC PLUS. Unlike M5GO the backlight/panel power isn't a GPIO pin — the AXP192 PMIC (I2C `0x34`) needs its LDO2/LDO3 rails enabled first (reg `0x28` = `0xCC`, reg `0x12` OR `0x4D`), done here via the existing `I2C` class with no new C code. _Verified on a physical M5StickC PLUS: text and a fill bar render correctly, right-side-up, no offset/cropping._
- Example: `examples/m5stickc_plus/buttons.rb` — reads both buttons: GPIO37 (A, front) and GPIO39 (B, side, opposite the power button). Both input-only pins with an on-board external pull-up; pressed reads 0. Button B needed a second, more careful probing pass to confirm: GPIO35 (a candidate from the first pass) turned out to read a constant floating LOW unrelated to any button, and a single-pin retest without GPIO35 alongside it had bad luck with polling timing. Multi-pin probing with only-log-on-change caught GPIO39 toggling in step with the button — GPIO39 matches the M5Stack Arduino library's `Config.h` after all. _Both verified on a physical M5StickC PLUS._
- Example: `examples/m5stickc_plus/wifi.rb`, `examples/m5stickc_plus/ntp_clock.rb` — WiFi connect and SNTP-synced clock, identical API to the M5GO versions (WiFi/NTP are chip-level ESP32 features, not M5GO-specific); the clock's text layout is redone for the 135x240 panel instead of M5GO's 320x240. _Both verified on a physical M5StickC PLUS: WiFi connects and reports an IP, NTP sync produces the correct JST time, and the clock renders on-panel without clipping._
- Example: `examples/m5stickc_plus/imu.rb` — reads acceleration (g) and angular rate (deg/s) from the internal MPU6886 IMU over I2C (address `0x68`, shared bus with the AXP192). Init sequence and register map follow M5StickC-Plus's `MPU6886.cpp`, implemented entirely in Ruby via the existing `I2C` class (no new C code). Works around mrubyc's `Float` having no `#round(ndigits)` with a hand-rolled truncate helper. _Verified on a physical M5StickC PLUS: `WHO_AM_I` reads `0x19` as expected, and accelerometer output while stationary is ~1.0g on Z / ~0g on X/Y as physically expected._
- Example: `examples/m5stickc_plus/fablab.rb` — joke sample: "Fablab" filling the landscape-rotated screen, button A blinks the text to a new color and button B blinks the background instead (handy as a visual "which button did I just press?" check). First real-hardware exercise of the `LCD.new(rotation:)` odd-rotation path added alongside `width:`/`height:`/`offset_x:`/`offset_y:` above — `LCD#width`/`#height` correctly report 240x135 swapped. `rotation: 3` is what "90° clockwise" turned out to mean on this panel (`rotation: 1` read upside down) — determined empirically since the MADCTL table was tuned for the ILI9342C, not this ST7789. _Verified on a physical M5StickC PLUS: correct orientation, and both buttons reliably blink their respective color list._
- Example: `examples/m5stickc_plus/ruby.rb` — `fablab.rb` variant: "Ruby" with a small hand-drawn gem icon (flat-top faceted diamond, same shape idea as the M5GO `ntp_clock.rb` logo, halved) in front of the text, initial color red. Same button A/B color-blink behavior. _Verified on a physical M5StickC PLUS: icon and text render correctly-proportioned and centered, with the post-MADCTL-fix correct red._

## [0.3.0] - 2026-07-15

### Added

- Example: `examples/xiao_c6/pin_check.rb` — D-label ↔ GPIO mapping self-test for the XIAO ESP32C6. Jumper five physically adjacent edge-pad pairs (D0-D1, D2-D3, D4-D5, D7-D8, D9-D10; then D5-D6 in a second round) and each pair is driven HIGH/LOW from both sides while the other pin reads with a pull-down, proving both GPIO numbers sit on the jumpered pads. The expected mapping (D0=0, D1=1, D2=2, D3=21, D4=22, D5=23, D6=16, D7=17, D8=19, D9=20, D10=18) was desk-verified against the official Seeed wiki pinout; this script is the on-hardware confirmation.

- Runtime: `UDPSocket` and `TCPSocket` on the **esp32c6** build. The esp32c6 runtime now defines `HAS_SOCKET` / `HAS_UDP_SOCKET` and links picoruby-socket's `ports/esp32` (lwIP BSD sockets) plus the shared `src/mrubyc` VM bindings; `getaddrinfo` resolves plain hostnames and `.local` (mDNS) names (the sdkconfig already enables `CONFIG_LWIP_DNS_SUPPORT_MDNS_QUERIES`). The picow TCP layer is untouched: `src/socket_wrap.h` (BasicSocket + TCPSocket Ruby) is reused verbatim, and the UDPSocket Ruby layer is compiled into a separate `src/socket_wrap_udp.h` blob so the two builds never diverge. The two extra socket wrap tasks push esp32c6 past mruby/c's default 5-VM limit, so its `MAX_VM_COUNT` is raised to 8. _Both verified on a physical XIAO ESP32C6: UDPSocket (mDNS `.local` resolve → connect → send → recvfrom round-trip) and TCPSocket (connect → write → read_nonblock/gets round-trip) against echo servers._
- Example: `examples/xiao_c6/socket-udp.rb` — XIAO ESP32C6 UDPSocket round-trip: connect (with `.local` mDNS resolution), send comma-separated values, poll for a reply with `recvfrom_nonblock`. Notes the connected-UDP gotcha (the server must reply from the same port to the sender) and ships a minimal CRuby echo server to test against.
- Example: `examples/xiao_c6/spi_loopback.rb` — SPI self-test for the XIAO ESP32C6 using a single MOSI->MISO jumper (D10/GPIO18 <-> D9/GPIO20); `transfer` echoes the sent bytes. Exercises the SPI read path with no extra device (the LCD already proves the write path).
- Example: `examples/xiao_c6/pwm.rb` — breathes (fades in/out) the XIAO ESP32C6 onboard yellow LED (GPIO 15) via PWM. No external wiring needed; the active-low inversion is absorbed in the script so the ramped value matches perceived brightness. The C-layer PWM binding (LEDC, 6 channels) already existed; this adds the missing C6-specific copy-paste sample.
- Example: `examples/xiao_c6/i2c_adt7410.rb` — reads temperature from an ADT7410 I2C sensor on the XIAO ESP32C6's D4/D5 pins (GPIO22/23), ported from the existing `examples/pico/i2c_adt7410.rb` sample.
- Docs: `docs/SUPPORT.md` — board × feature support matrix (pico / picow / pico2 / esp32 / esp32c6) that doubles as a post-release manual verification checklist for physical devices.
- Development: `rake smoke[BOARD]` — semi-automated smoke test that runs the device over serial and asserts output for the checkable steps (version banner, `eval`, WiFi/IP), and prints the visual checks (LCD / LED / buttons) as a manual checklist. Configurable via `PORT` / `BAUD` / `SMOKE_WIFI` / `SMOKE_NTP` / `PRREMOTE`. Mirrors `docs/SUPPORT.md`.
- Runtime (ESP32/ESP32-C6): `LCD#draw_line`, `LCD#draw_circle`, `LCD#draw_ellipse` (with `fill:`) implemented in C (`lcd_ili9342c.c`), replacing the fill_rect-stacking approach user scripts had to do themselves. `draw_line` special-cases axis-aligned runs (one SPI transaction) and otherwise walks integer Bresenham; `draw_circle` uses the midpoint circle algorithm; `draw_ellipse` uses the two-region midpoint ellipse algorithm (Foley & van Dam) so it doesn't leave gaps near the major/minor axis tips the way a naive per-row `sqrt` scan does. Filled shapes are drawn as horizontal runs (`fill_rect` under the hood) instead of pixel-by-pixel, so they're one SPI transaction per row rather than per pixel. Verified via `idf.py build` on both esp32 and esp32c6 targets (no physical panel available for this change — visual verification pending real hardware).
- Example: `examples/m5go/lcd_shapes.rb` — exercises the new draw_line/draw_circle/draw_ellipse (outline and filled) on the M5GO's internal panel, no wiring needed.

### Fixed

- Development: `rake smoke[esp32c6]` (and `[picow]`) no longer hangs forever on the NTP-clock step. `ntp_clock.rb` loops printing the time indefinitely, but the smoke helper captured its output with `Open3.capture2e`, which blocks until the process exits — so the run froze right after the i2c-scan step with no way to finish. Eyeball steps can now carry a `timeout:`; the NTP step streams for `SMOKE_NTP_SECONDS` (default 25 s, enough to see WiFi connect + first sync + a few ticks), then the helper SIGINTs the `prremote run` process group so run.rb stops the device (`\x03`) and exits, and the trailing Ruby interrupt backtrace is stripped from the shown output. Also refreshed the esp32c6 i2c-scan step label (was still "NOTE pins GPIO6/7"; now "finds a device on D4/D5 (GPIO22/23)" to match the new default).
- Runtime (**esp32 / esp32c6**): `SPI.new` after running an LCD script no longer fails with `spi: spi_bus_initialize(800): SPI bus already initialized.` → `in '_spi_init': spi init failed (RuntimeError)` — and the reverse order (`LCD.new` after an SPI script) no longer fails either. The LCD driver and the SPI class share an SPI host (the C6's only host, SPI2; SPI3/VSPI on classic ESP32) but each only tracked its own bus ownership, and since `prremote run` never resets the chip, whichever class initialized the host first held it across all later runs. Ownership is now handed over instead: `_spi_init` evicts the LCD (new `prr_lcd_release_spi()` drops the panel IO and frees the bus) and `_lcd_init` symmetrically evicts the SPI class (new `prr_spi_release_host()`). The evicted side's methods become no-ops until re-initialized (LCD entry points already guarded on a NULL panel handle; SPI transfers already returned nil on a NULL device). Found by running `examples/xiao_c6/lcd_hello.rb` followed by `spi_loopback.rb` on a physical XIAO ESP32C6. _Fix verified on that board: after re-flashing, `lcd_hello.rb` → `spi_loopback.rb` runs back-to-back with no reset and prints `OK: loopback matched`. Classic ESP32 (SPI3/LCD sharing) builds but is not part of this session's hardware run._
- Runtime (**esp32c6**): `UDPSocket` no longer leaks memory on every successful `recvfrom_nonblock` (`Fatal error: Out of memory.` after ~200 receives) and no longer over-increfs the socket object on every method call (16-bit `ref_count` saturation → `assert failed: mrbc_decref value.h:566` after ~65k calls). Both bugs live in picoruby-socket's `src/mrubyc/udp_socket.c`: the returned `[data, addr_info]` structure got an extra `mrbc_incref` on every element (but `mrbc_array_set` takes ownership without increffing), and every method called `mrbc_incref(&v[0])` right before `SET_*_RETURN()` (which already releases the receiver's register reference exactly once). Since the submodule can't be modified, the UDP VM binding is now a vendored copy — `runtime/src/udp_socket_binding.c`, kept diffable against upstream — with only the refcount fixes applied; the lwIP layer (`ports/esp32/udp_socket.c`) still comes from the submodule unchanged. _Verified on a physical XIAO ESP32C6 against a UDP echo server: the original code OOMs at ~200 round-trips; the fixed build completed 617,850 round-trips with stable memory (9.4× past the 16-bit ref_count saturation limit, so neither bug can remain). That long run eventually hit an unrelated interrupt-WDT timeout under sustained max-rate traffic — tracked separately._ The TCP binding had the same receiver over-incref pattern — fixed in the next entry.
- Runtime (**picow / esp32c6**): `TCPSocket` no longer over-increfs the socket object on every method call — the same 16-bit `ref_count` saturation bug as the UDP entry above (`assert failed: mrbc_decref value.h:566` once a single socket accumulates ~65k method calls). picoruby-socket's `src/mrubyc/tcp_socket.c` calls `mrbc_incref(&v[0])` right before `SET_*_RETURN()` in 7 methods (`send`, `readpartial`, `read_nonblock`, `close`, `closed?`, `remote_host`, `remote_port`); `SET_*_RETURN()` already releases the receiver's register reference exactly once, so each call leaked +1. The TCP VM binding is now a vendored copy — `runtime/src/tcp_socket_binding.c`, kept diffable against upstream like its UDP sibling — with only those 7 increfs removed, wired into **both** the picow and esp32c6 builds (the lwIP ports `ports/rp2040/tcp_socket.c` / `ports/esp32/tcp_socket.c` still come from the submodule unchanged). The string-returning paths (`readpartial`, `read_nonblock`, `remote_host`) were audited for the UDP `recvfrom_nonblock`-style return-value over-incref and are correct upstream — unchanged. _Verified on a physical XIAO ESP32C6 against a TCP echo server: 70,000 `send` + `read_nonblock` round-trips on one socket (well past the 65,535-call saturation limit) with no assert and no misses; picow verified by a clean build._
- Example: `examples/xiao_c6/i2c_scan.rb` — fixed the pin numbers. The sample used `sda_pin: 6, scl_pin: 7` (the ESP32C6 chip's I2C default pins), but those GPIOs aren't broken out on the XIAO ESP32C6's edge pads. The board's silkscreened D4/D5 (I2C SDA/SCL) actually map to GPIO22/GPIO23. Now uses `sda_pin: 22, scl_pin: 23`, verified against a real I2C device on a physical XIAO ESP32C6.
- Runtime (**esp32c6**): PWM no longer breaks (LED stuck on, `E ledc: ledc_set_timer_div(...): timer clock conflict, already is 9 but attempt to 4`). All ESP32-C6 LEDC low-speed timers share **one** global clock source, but the PWM class and the LCD backlight chose different ones via `LEDC_AUTO_CLK`: the backlight (5 kHz/8-bit) resolved to XTAL (clock id 9) while PWM at 1 kHz/16-bit needs PLL_F80M (id 4). Because the firmware keeps LEDC state across `prremote run` invocations (a run never resets the chip), once an LCD example had run, every later PWM script hit `ledc_timer_config()` "timer clock conflict" — the timer kept its stale resolution while `res_bits` said otherwise, so `duty_u16=` wrote a saturated value. Both the PWM binding and the LCD backlight are now pinned to `PLL_F80M` (matching PWM's existing 80 MHz resolution budget) so the clock choice is always identical, and `_pwm_set_freq` now raises instead of silently continuing if the timer config fails. Classic ESP32 (no PLL_DIV clock, proven working on M5GO) is left on `LEDC_AUTO_CLK`.

### Changed

- Runtime (**esp32c6**): default I2C pins changed from SDA=GPIO6 / SCL=GPIO7 to SDA=GPIO22 / SCL=GPIO23 (the XIAO ESP32C6's silkscreened D4/D5). The old chip-level defaults are JTAG pins that aren't broken out on the XIAO's edge pads, so `I2C.new` without pin arguments could never work on the only supported C6 board; now it targets the same pins `i2c_scan.rb` already uses. _Verified on a re-flashed XIAO ESP32C6: `I2C.new` with no pin arguments (`eval 'puts I2C.new.scan.inspect'`) finds the sensor at 0x48, as does the explicit-pin `i2c_scan.rb`._ SPI defaults were already XIAO-based (SCK=GPIO19 / MOSI=GPIO18) and are unchanged.
- Docs: `docs/SUPPORT.md` still described the esp32c6 install as needing the manual hold-BOOT→press-RST dance; updated to the hands-free usb-reset flow (manual entry remains the documented fallback). Also refreshed the esp32c6 checklist: added `pin_check.rb`, and replaced the stale "default I2C pins GPIO6/7 unverified" note with the new 22/23 default.
- CLI: `install -b esp32c6` (and any USB-Serial/JTAG board routed through esptool) now flashes **hands-free** — no more manual BOOT/RST button dance. esptool is invoked with `--before usb-reset`, which drops the chip into the download ROM over USB, and `--after hard-reset`, which reboots straight into the freshly flashed firmware. If usb-reset doesn't take on some host/board, it falls back to the previous manual bootloader entry (`--before no-reset`), now with `--connect-attempts 0` (retry forever) so the manual case waits indefinitely instead of failing with "No serial data received" after esptool's default 7 attempts. _Verified hands-free end-to-end on a physical XIAO ESP32C6: `install -b esp32c6` flashed 0.2.1 with no buttons in ~4.7 s, and the board rebooted into the runtime (`prremote version` → `runtime: 0.2.1`)._
- Runtime (**breaking**): the WiFi API moved from `CYW43` to a chip-neutral `WiFi` module, and the sub-module nesting was flattened. `CYW43` was the part number of the Pico W's Infineon radio, but the same API also drives ESP32's built-in WiFi — so the chip name was misleading on every non-Pico-W board. There is no compatibility alias; user scripts must be updated:
  - `CYW43.init` → `WiFi.init`
  - `CYW43.initialized?` / `enable_sta_mode` / `disable_sta_mode` → `WiFi.*`
  - `CYW43::WiFi.connect` / `disconnect` / `link_status` → `WiFi.connect` / `disconnect` / `link_status`
  - `CYW43::WiFi.ipv4_address` / `ipv4_netmask` / `ipv4_gateway` → `WiFi.ipv4_*`
  - `CYW43::Auth::*` → `WiFi::Auth::*`
  - `CYW43::WiFi::ConnectError` / `ConnectTimeout` / `LINK_*` → `WiFi::ConnectError` / `ConnectTimeout` / `LINK_*`
  - `CYW43::GPIO` (Pico W onboard LED) → `GPIO.led` (see below). It is conceptually a GPIO, not WiFi.
  - The underlying C primitives (`_cyw43_*` / `_wifi_*`) and the `cyw43_wrap.rb` filename are unchanged — they are internal and never referenced by user scripts.

- Runtime: `GPIO.led` — board-neutral access to the onboard LED. `GPIO.led.write(1)` / `write(0)` turn it on/off the same way on every board; all hardware differences are absorbed in the C layer (new `_led_init` / `_led_put` / `_led_get` primitives):
  - Pico W / Pico 2 W: the LED hangs off the CYW43 wireless chip's GPIO0, so the chip is powered up automatically on first use (no network connection is made) — the user no longer calls `WiFi.init` to blink the LED.
  - Pico / Pico 2: `PICO_DEFAULT_LED_PIN` (GPIO 25).
  - XIAO ESP32C6: the active-low user LED on GPIO 15 — the inversion is hidden, so `write(1)` always means "on".
  - M5GO / M5Stack Core gen1: raises `RuntimeError` (no single-color onboard LED; it has an RGB LED bar instead).
  - New samples `examples/pico/led.rb` (whole Pico family) and `examples/xiao_c6/led.rb`. The Pico one replaces the now-merged `led_pico.rb` + `led_picow.rb`, which no longer need to be board-specific.

### Fixed

- Development: the `rake setup` pre-push hook scanned `test/samples` for non-placeholder WiFi credentials, but samples moved to `examples/` — the guard had been a no-op. It now scans `examples/`. Re-run `rake setup` to refresh the installed hook.
- Build: bumping `VERSION` now re-runs CMake automatically. The pico and ESP-IDF `CMakeLists.txt` read `VERSION` at configure time (to name the artifact and embed `RUNTIME_VERSION`), but a change to `VERSION` alone did not invalidate the CMake cache — so `rake cache` rebuilt with the stale value, producing an old-named `.uf2` and a stale READY banner unless the build dir was deleted by hand. `VERSION` is now registered via `CMAKE_CONFIGURE_DEPENDS`, so all boards reconfigure on a version bump.

## [0.2.1] - 2026-06-30

### Added

- CLI: `prremote install --verbose` / `-V` prints step-by-step flash diagnostics to aid debugging.

- CLI: `prremote install` now supports `esp32c6` as a board target (`-b esp32c6` / `--board esp32c6`). Running `prremote install` without `--board` prints the list of supported boards instead of defaulting to picow. ESP32-C6 is flashed via the `esptool` CLI (delegated because the ROM returns error 0x38 on FLASH_BEGIN regardless of parameters — the Seeed factory firmware sets flash block-protection bits that only esptool's RAM stub can clear). Install esptool with `brew install esptool` or `pip3 install esptool`.

- Runtime: `exit` method — stops the running script and returns the runtime to READY state (equivalent to the script finishing naturally; no reboot). Available on all platforms (Pico, ESP32, ESP32-C6). Optional argument accepted but ignored.

- Runtime: `esp32c6` build target — supports ESP32-C6 (RISC-V) boards such as the Seeed Studio XIAO ESP32C6. Console via USB Serial/JTAG (no UART-to-USB bridge); LEDC 6 channels; SPI2_HOST only; ADC on GPIO 0–6; default I2C SDA=6/SCL=7, SPI SCK=19/MOSI=18. `merge_bin` bootloader placed at `0x0` (RISC-V requirement, vs `0x1000` on Xtensa). Build: `rake build:esp32c6` (requires `./install.sh esp32c6` from ESP-IDF).

- Runtime (ESP32-C6): LCD support — the ESP32 ILI9342C/ILI9341 SPI driver (`lcd_ili9342c.c`) is now compiled into the ESP32-C6 build as well, shared verbatim with the classic ESP32 build (`LCD_HOST` switches to `SPI2_HOST` on C6, which has no SPI3). The `LCD` class (`fill`/`fill_rect`/`pixel`/`text`/`brightness=`) now works on XIAO ESP32C6.

- Runtime (ESP32): `LCD.new(invert:)` — selects INVON (`true`, default; M5Stack ILI9342C panels) vs INVOFF (`false`; standard ILI9341 panels such as MSP2807), so one driver serves both panel families.

- Runtime (ESP32): `LCD.new(madctl:)` — overrides the per-rotation MADCTL byte (memory access control). The built-in table is tuned for the ILI9342C (native landscape); portrait-native ILI9341 panels need the MV bit set for landscape. Verified on hardware: the MSP2807 ILI9341 on a XIAO ESP32C6 shows an upright, non-mirrored 320×240 landscape with `madctl: 0xE8` (and `0x28` for an upside-down 180° mount). `examples/xiao_c6/lcd_hello.rb` now passes `madctl: 0xE8`.

- Examples (XIAO ESP32C6): `examples/xiao_c6/` — five examples for the Seeed Studio XIAO ESP32C6: `gpio.rb` (onboard LED GPIO 15 active-low, button input on GPIO 2), `wifi.rb`, `i2c_scan.rb` (SDA=GPIO 6 / SCL=GPIO 7), `ntp_clock.rb` (NTP-synced JST clock printed to serial), `lcd_hello.rb` (ILI9341 2.8" SPI TFT / MSP2807: solid fill, rectangles, 8x8 text; SCK=GPIO 19 / MOSI=GPIO 18 / CS=GPIO 21 / DC=GPIO 1 / RST=GPIO 0 / BL=GPIO 16).

- Tool: `tools/img2rle.rb` — converts an image (JPEG, PNG, etc.) to RLE-encoded RGB565 Ruby source via ImageMagick; outputs a packed binary string constant (~4 bytes/segment) suitable for `fill_rect`-based playback on the device LCD. Run `ruby tools/img2rle.rb INPUT [OUTPUT] [options]`.

- Sample (ESP32 / M5GO): `rubykaigi27.rb` — RubyKaigi 2027 (2027-04-13) countdown; shows days relative to the event (negative = before, 0 = event day, positive = after) in large text (scale 6) on the M5GO LCD with a Ruby gem logo (top-left), "RubyKaigi 2027" title (top-right), and a gray timestamp footer; syncs date/time via NTP.
- Sample (ESP32 / M5GO): `savao.rb` — singing face animated on the M5GO LCD; ANGLE SENSOR (PORT B / GPIO36) controls speaker pitch (200–2000 Hz) and mouth opening simultaneously; BtnA mutes, BtnB inverts colors, BtnC exits.

### Changed

- Runtime (ESP32): `MRB_BUFFER_SIZE_KB` increased to 64 (was 32); made overridable via compile-time define so Pico builds retain 32 KB. Enables bytecode files with large embedded string constants (e.g. RLE image data ~45 KB).
- Runtime (ESP32): `MRBC_SUPPORT_OP_EXT` enabled; required for bytecode generated from files with many string literals.

- Runtime (ESP32): `LCD_MAX_SCALE` raised from 4 to 6 and `LCD_MAX_CHUNK` from 2048 to 4608 bytes, enabling `lcd.text(..., scale: 5)` and `scale: 6` (48×48 px per glyph).

- Samples (ESP32 / M5GO): five new samples for the M5Stack ecosystem.
  - `angle_meter.rb` — ANGLE SENSOR unit (PORT B / GPIO36) displayed as a real-time bar meter + percentage on the M5GO LCD.
  - `angle_theremin.rb` — ANGLE SENSOR knob controls the built-in speaker (GPIO25) pitch via PWM (200–2000 Hz); BtnA mutes, BtnC exits.
  - `motion_counter.rb` — MOTION SENSOR unit (PIR, PORT B / GPIO36) counts rising-edge events; large count on LCD, BtnA resets.
  - `whack_a_mole.rb` — Whack-a-Mole game: moles appear in left/center/right columns, press A/B/C to whack; 20 rounds, score on LCD.
  - `imu_level.rb` — Digital spirit level using the built-in MPU6886 IMU (I2C 0x68); a bubble moves with tilt, turns green when level.

- Sample (`ntp_clock.rb`): center date and time horizontally on the 320×240 LCD; add a Ruby gem logo (flat-top faceted diamond silhouette, red with white glint) in the bottom-right corner; move "JST (UTC+9)" label up and add "by prremote" footer.

- Examples: `examples/esp32/` renamed to `examples/m5go/`; `_m5go` suffix dropped from all filenames (folder name now conveys the board context).

### Fixed

- Runtime (ESP32-C6): scripts failed to run with `Not support such type (IREP_TT=...)` / `ERROR exec`. The console used ESP-IDF's default non-driver USB Serial/JTAG VFS, whose `getchar()` is non-blocking and returns EOF for bytes not yet arrived; `recv_exact` stored those as 0xFF, desyncing the binary `.mrb` stream. `prr_console_init()` now installs the interrupt-driven driver and calls `usb_serial_jtag_vfs_use_driver()` so reads block until each byte is available (as the classic ESP32 build does for UART). RX line-ending conversion is also disabled (`ESP_LINE_ENDINGS_LF`) so a CR byte in the bytecode is not turned into LF. Installing the driver additionally makes the in-script Ctrl+C reset detection (`usb_serial_jtag_read_bytes`) functional.

- CLI (ESP32-C6): even with blocking reads, the device then stalled (no `RUNNING`/`ERROR`) because the host wrote the whole `.mrb` in one burst, overflowing the USB Serial/JTAG 256-byte driver RX ring (the controller applies no USB backpressure, so the excess is dropped and `recv_exact` blocks forever). `run`/`deploy` now send the payload via `write_chunked` in ≤256-byte chunks with a 4 ms gap. The pacing is negligible on the baud-limited transports (Pico USB-CDC / ESP32 UART bridge), where a 256-byte chunk already takes ~22 ms to clock out at 115200 baud.

- Runtime (ESP32-C6): intermittent hard wedge — `run` occasionally timed out with `Timeout waiting for device to start execution`, and once wedged the device stopped answering anything (even `version`) until a physical reset. Under sustained back-to-back receives the USB Serial/JTAG still drops a byte every so often despite the host-side chunking; `recv_exact` then blocked in `getchar()` forever waiting for a byte that had already passed, and because that loop never inspects the stream, the `0x03` sent by `reset`/`version` could not break it out. Two-part fix: (1) the payload receive path now reads with a 2 s per-byte timeout (new `prr_getchar_timeout`, implemented on all platforms) — a dropped byte now aborts the transfer with `ERROR recv` and returns to READY, so the next `run` recovers without a physical reset; (2) the C6 USB Serial/JTAG RX ring is enlarged from 256 B to 4096 B to absorb drain-stall transients and make the drop far rarer in the first place.

## [0.2.0] - 2026-06-12

### Changed

- Samples reorganized by platform: `test/samples/pico/` (Pico / Pico W) and `test/samples/esp32/`.
- Runtime: platform abstraction layer (`prr_platform.h`) — the serial protocol core (`runtime.c`) is now platform-neutral; all pico-sdk specifics (USB CDC stdio, XIP flash storage, watchdog reset) moved to `platform_pico.c`. No behavior change; groundwork for ESP32 support.
- Runtime: `hw_wrap.rb` is now shared between the Pico and ESP32 builds. `I2C.new` / `SPI.new` accept `unit: 0` / `1` or `:I2C0` / `:SPI0` style symbols (`:RP2040_I2C0` etc. still work); the ADC pin→channel mapping moved to the C layer (`_adc_read_pin`).

### Added

- Runtime: `Integer#zero?` — returns `true` if the receiver is 0 (mruby/c does not include this by default).

- Runtime (ESP32): WiFi support — `CYW43::WiFi.connect/disconnect`, `ipv4_address/netmask/gateway`, `CYW43::WiFi::ConnectError/ConnectTimeout` — same API as Pico W. Implemented via ESP-IDF `esp_wifi` + FreeRTOS EventGroup; `cyw43_wrap.rb` is now shared between both platforms. `CYW43.init` initialises NVS, netif, and the WiFi driver (idempotent). `connect` retries transient disconnects until the timeout (matching Pico W's `cyw43_arch_wifi_connect_timeout_ms`) and maps `CYW43::Auth::*` to the ESP-IDF authmode threshold — use `WPA2_MIXED_PSK` for WPA/WPA2 mixed-mode APs, which a hard `WPA2` threshold rejects (disconnect reason 211).
- Runtime (ESP32): NTP / `Time` class — `_ntp_gettime` implemented with `esp_sntp` (ESP-IDF 5.x); `time_wrap.rb` is now shared with the Pico W build. `Time.new(offset: 9).sync(host)` works identically on both platforms.
- Samples: `test/samples/esp32/wifi.rb` — connect and print IP info. `test/samples/esp32/ntp_clock_m5go.rb` — NTP-synced JST clock on the M5GO LCD with hourly re-sync.
- Build: `HAS_CYW43` compile flag renamed to `HAS_WIFI`; socket layer now guarded by separate `HAS_SOCKET` flag. Pico W sets both; ESP32 sets `HAS_WIFI` only (TCP socket support is a future task).

- Runtime: ESP32 (classic) support — new ESP-IDF project under `runtime/esp32/` implementing the same serial protocol (READY/RITE/DPLY/ERSE/QURY) on the UART0 console. Deployed scripts are stored in a dedicated `prremote` flash partition, byte-compatible with the Pico layout. GPIO / ADC / PWM (LEDC) / I2C / SPI bindings via ESP-IDF drivers in `bindings_esp32.c`. Requires ESP-IDF v5.3 to build.
- Samples: `test/samples/esp32/` — `gpio.rb`, `i2c_scan_m5go.rb`, `buttons_m5go.rb` (M5GO / M5Stack Core)
- Runtime (ESP32): `LCD` class for ILI9342C SPI panels (M5GO / M5Stack Core gen1 pin defaults, all pins configurable). `fill` / `fill_rect` / `pixel` / `text` (built-in 8x8 font, scale 1-4) / `brightness=`. RGB565 colors via constants or `LCD.rgb(r, g, b)`. No framebuffer — pixels stream through 2 KB DMA buffers.
- Samples: `test/samples/esp32/lcd_hello.rb`, `test/samples/esp32/lcd_demo.rb` (color swatches + live counter, deployable)
- `install --board esp32` — flashes the ESP32 runtime (single merged `.bin` at 0x0) over the serial port with a **pure-Ruby implementation of the Espressif bootloader protocol** (`EspFlasher`): DTR/RTS auto-reset via ioctl, SLIP framing, ROM-loader FLASH_BEGIN/DATA, on-chip MD5 verification, 230400 baud transfer. No esptool / Python required (macOS/Linux). Reflashing the runtime preserves the deployed script (separate flash partition).
- `list` / port auto-detection now recognizes ESP32 USB-UART bridges (CP210x `10c4`, CH910x `1a86`) alongside the Raspberry Pi VID.
- `run` / `deploy` etc.: `wait_for_ready` re-sends Ctrl+C every second — ESP32 boards reset when the port opens (DTR/RTS auto-reset) and the initial Ctrl+C could be lost during boot. Harmless on Pico.
- `runtime/Rakefile`: `rake build:esp32` (ESP-IDF + esptool merge_bin), `rake build_all`; `rake cache` / `rake release` now cover esp32.

- Runtime (Pico W): `Time` class — SNTP-synced wall clock. `Time.new(offset: 9)` creates a JST clock; `.sync(host, interval: N, timeout: N)` fetches time via SNTP (UDP port 123, RFC 4330) with optional retry (`interval: nil` = single attempt, `timeout: nil` = no limit, `timeout: N` uses wall-clock via `uptime_ms`); `.sleep(n)` sleeps and advances the clock; `.epoch` returns seconds since Unix epoch (Integer); `t - epoch_int` / `t - other_time` returns elapsed seconds; `.year` / `.month` / `.day` / `.hour` / `.min` / `.sec` accessors; `.to_s` formats as `YYYY-MM-DDTHH:MM:SS±offset`.
- Runtime: `uptime_ms` — milliseconds since boot (`Kernel` method, wraps at ~49 days). Uses `time_us_64()` from pico-sdk.
- Runtime (Pico W): `ntp.c` — SNTP client over lwIP UDP raw API (`ntp_get_unix_time`). Exposed as `_ntp_gettime(host, timeout_ms)` Kernel method.
- Sample: `test/samples/pico/ntp_clock_picow.rb` — displays JST time with hourly NTP re-sync (rewritten to use `Time` class).
- Runtime: `Temperature` class for reading the RP2040 on-chip temperature sensor (ADC channel 4). `Temperature.new.celsius` / `.fahrenheit` — no external wiring needed.
- Sample: `test/samples/pico/temperature.rb` — on-chip temperature, 10 readings with 1-second interval.
- Sample: `test/samples/pico/i2c_adt7410.rb` (renamed from `i2c.rb`) — ADT7410 I2C temperature sensor; fixed byte extraction to use `String#bytes` for correct integer values.
- Sample: `test/samples/pico/i2c_scan.rb` — scan all I2C addresses and print responding ones.

### Fixed

- Samples / `Time`: embed `Time` in strings with an explicit `.to_s` — mruby/c's `OP_STRCAT` does not call a Ruby-defined `#to_s` (upstream `vm.c` TODO), so `"#{t}"` silently interpolated as an empty string. Samples updated; `Lint/RedundantStringCoercion` disabled in `.rubocop.yml` because the explicit call is required in device code.
- Runtime: wrapper tasks (`hw_wrap` etc.) now run at a higher mruby/c scheduler priority than the user script. Previously all tasks shared the default priority and round-robined on timeslice expiry, so the user script could start while a wrapper class was only half defined and fail with `NoMethodError` (e.g. `GPIO#initialize` present but `GPIO#write` missing). The window widens with each additional wrapper task, which is how the ESP32 WiFi work exposed it.
- Runtime: `mrb_buffer` (32 KB) and `memory_pool` (96 KB) are heap-allocated at startup instead of static arrays. As `.bss` data they shared the ESP32's ~180 KB static DRAM segment with the WiFi stack, exhausting it — the firmware boot-looped (`assert failed: esp_startup_start_app`) before printing `READY`. No functional change on Pico.

## [0.1.7] - 2026-06-06

### Added

- `run`, `deploy`: warn when the runtime firmware version is older than the gem and prompt the user to run `prremote install`.

### Fixed

- `run`, `deploy`: device disconnect during execution (e.g. ENXIO on macOS when the Pico resets unexpectedly) now shows a human-readable error instead of a bare errno name.
- `prremote run`: flush output line-by-line instead of waiting for 512-byte buffer, so `puts` results appear immediately during debugging.
- Runtime: `CYW43::WiFi.connect` no longer calls `disconnect` before connecting. If already connected the existing session is reused; call `disconnect` explicitly to force reconnection.

## [0.1.6] - 2026-06-05

### Changed

- Runtime: CYW43 WiFi methods moved into `CYW43::WiFi` sub-module to prepare for future Bluetooth support (`CYW43::BT`).
  - `CYW43.connect_timeout` → `CYW43::WiFi.connect`
  - `CYW43.disconnect` → `CYW43::WiFi.disconnect`
  - `CYW43.tcpip_link_status` → `CYW43::WiFi.link_status`
  - `CYW43.ipv4_address/netmask/gateway` → `CYW43::WiFi.ipv4_address/netmask/gateway`
  - `CYW43::ConnectTimeout` → `CYW43::WiFi::ConnectTimeout`
  - New: `CYW43::WiFi::ConnectError` raised on authentication failure (previously subsumed into `ConnectTimeout`)
  - New: `CYW43::WiFi::LINK_*` constants for link status codes
  - `CYW43::WiFi.connect` now calls `enable_sta_mode` internally; callers no longer need to call `CYW43.enable_sta_mode` before connecting
  - `CYW43.init`, `CYW43.enable_sta_mode`, `CYW43::Auth`, `CYW43::GPIO` are unchanged.

### Fixed

- `run`, `deploy`, `ls`: send `\x03` (Ctrl+C) immediately after opening the serial port to force the device to re-emit `READY`. On macOS, USB CDC TX buffers are dropped when the host closes the port, leaving the device waiting in `getchar()` without re-sending `READY`, causing a "Timeout waiting for device" error on the next invocation.

## [0.1.5] - 2026-05-27

### Added

- `ls` — Show the script currently deployed to flash: filenames and deploy timestamp.
  Requires `prremote reset` first if a script is actively running.
- `deploy` now records filenames and timestamp in the flash header (runtime protocol extended with `META` + `QURY` commands); **runtime firmware must be updated** (`prremote install`).
- `run`, `deploy`, `watch` now accept multiple files: `prremote run lib.rb main.rb`
  Files are compiled in order by mrbc into a single `.mrb`; classes defined in earlier
  files are available to later ones (no `require` needed in mruby/c).
- `watch` re-runs when any of the watched files changes.
- Sample: `test/samples/multi/` — demonstrates splitting a script into `blinker.rb` (class) and `main.rb` (entry point).

### Fixed

- `run`: Ctrl+C now sends `\x03` to the device before closing the serial port, preventing `ENXIO` on the next `run` invocation.
- `run`, `deploy`, `ls`: now wait for the device's `READY` message before sending data, eliminating intermittent "Timeout waiting for device to start execution" errors caused by the fixed 0.5 s sleep being too short.
- Runtime: on receiving `\x03` (Ctrl+C), `tud_disconnect()` is called first to cleanly detach from the host (equivalent to unplugging the cable), followed by a watchdog reset. This prevents the host USB stack from getting confused by a reset without prior detach.

## [0.1.1] - 2026-05-17

### Fixed

- Default runtime version updated to 0.1.3 (0.1.0 shipped with 0.1.2, which is missing `undeploy` support and standalone auto-run on boot)
- `RubySerial::Error` is now caught correctly in all commands (`run`, `deploy`, `eval`, `watch`, `reset`, `install`); previously `rescue RuntimeError` failed to catch it

## [0.1.0] - 2026-05-16

### Added

- `install` — Download UF2 firmware (with local cache) and flash via BOOTSEL mode
- `run FILE` — Compile `.rb` to `.mrb` with mrbc and execute on device (one-shot, not saved)
- `deploy FILE` — Compile and write script to flash; auto-runs on next boot
- `undeploy` — Erase deployed script from flash via `ERSE` protocol; disables auto-run
- `eval EXPR` — Compile and run a one-liner expression on the device
- `reset` — Send `0x03` (Ctrl+C) over serial to reboot the device
- `list` — List detected serial devices
- `version` — Show prremote version, mrbc path/version, and device runtime version
- `watch FILE` — Watch a file for changes and re-run automatically (0.5 s polling)
- `Mrbc` module — Shared mrbc binary lookup; overridable via `$MRBC` environment variable
- mruby/c runtime (`runtime/`) for Raspberry Pi Pico W

[Unreleased]: https://github.com/lumbermill/prremote/compare/v0.3.0...HEAD
[0.3.0]: https://github.com/lumbermill/prremote/compare/v0.2.1...v0.3.0
[0.1.5]: https://github.com/lumbermill/prremote/compare/v0.1.1...v0.1.5
[0.1.1]: https://github.com/lumbermill/prremote/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/lumbermill/prremote/releases/tag/v0.1.0
