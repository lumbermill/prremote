# prremote

> ⚠️ This project is in early development. APIs and commands are subject to change.

**prremote** is a command-line tool for deploying and running Ruby scripts on a Raspberry Pi Pico W or ESP32 (e.g. M5Stack) over USB serial. It ships a minimal [mruby/c](https://github.com/mrubyc/mrubyc) runtime firmware and lets you compile and send `.rb` files from your Mac, Linux or WSL2 machine directly to the device.

Inspired by [mpremote](https://docs.micropython.org/en/latest/reference/mpremote.html) for MicroPython.


[![Gem Version](https://img.shields.io/gem/v/prremote)](https://rubygems.org/gems/prremote)
[![CI](https://github.com/lumbermill/prremote/actions/workflows/ci.yml/badge.svg)](https://github.com/lumbermill/prremote/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Ruby](https://img.shields.io/badge/ruby-3.4%20%7C%204.0-red)](https://github.com/lumbermill/prremote)

---

## Requirements

- Ruby 3.4 or later
- Supported hosts: macOS, Linux, and WSL2 — see [WSL](#wsl) for the extra setup WSL needs
- Supported boards:
  - [Raspberry Pi Pico W](https://www.raspberrypi.com/products/raspberry-pi-pico-w/) / [Pico](https://www.raspberrypi.com/products/raspberry-pi-pico/)
  - [Raspberry Pi Pico 2](https://www.raspberrypi.com/products/raspberry-pi-pico-2/) (RP2350) — `install` not yet verified on real hardware; reports welcome
  - ESP32 (classic) — e.g. [M5GO / M5Stack Core gen1](https://docs.m5stack.com/en/core/m5go), [M5StickC PLUS](https://docs.m5stack.com/en/core/m5stickc_plus), generic [ESP32](https://www.espressif.com/en/products/socs/esp32) dev boards
  - ESP32-C6 (RISC-V) — e.g. [Seeed Studio XIAO ESP32C6](https://wiki.seeedstudio.com/xiao_esp32c6_getting_started/)
  - Per-board feature status (GPIO / ADC / PWM / I2C / SPI / WiFi / sockets / LCD / IR): [docs/SUPPORT.md](docs/SUPPORT.md)
- `mrbc` (mruby 4.x) for `run`, `deploy`, and `eval` — downloaded automatically on first use
  (macOS arm64 / x86_64, Linux x86_64 / aarch64) and cached in `~/.prremote/mrbc/`
  - Offline or on other hosts, prremote uses a local `mrbc` that writes the bytecode version the runtime loads:
    - macOS: `brew install mruby`
    - Linux: build from source — [github.com/mruby/mruby/releases](https://github.com/mruby/mruby/releases)
      (`sudo apt install mruby` installs mruby 3.x which is **not compatible**)
  - To use a specific binary, set the `MRBC` environment variable:
    `MRBC=/path/to/mrbc prremote run app.rb`
- Every download (runtime images and `mrbc`) is checked against a SHA256 pinned in the gem.
  To use only binaries you built yourself, see [Using prremote without downloads](#using-prremote-without-downloads)

---

## Installation

```bash
gem install prremote
```

---

## Quick Start

```bash
# 1. Flash the prremote runtime to your Pico W (one-time setup)
prremote install

# 2. Write your app
echo 'puts "Hello from Pico W!"' > app.rb

# 3. Run it
prremote run app.rb
```

---

## Commands

### `install`

Flash the prremote runtime firmware to a supported board.

```bash
prremote install                          # show supported boards
prremote install -b picow                 # Pico W
prremote install -b pico                  # Pico (no wireless)
prremote install -b pico2                 # Pico 2 (RP2350)
prremote install -b esp32                 # ESP32 (M5GO / M5Stack Core, etc.)
prremote install -b m5stickc_plus         # M5StickC PLUS (esp32 runtime + board library)
prremote install -b esp32c6               # ESP32-C6 (e.g. XIAO ESP32C6)
prremote install -b picow --version 0.1.1 # specify a runtime version
```

`-b` / `--board` selects the target board. Running `install` without `--board` prints the list of supported boards.

The firmware is downloaded from GitHub Releases on first use, checked against the SHA256 pinned in the gem, and cached in `~/.prremote/runtime/`. Subsequent installs use the cache. To flash a runtime you built yourself instead, see [Using prremote without downloads](#using-prremote-without-downloads).

Pico boards: if the board is already running the prremote runtime, `install` reboots it into BOOTSEL mode by itself (a 1200 bps touch on its serial port). Otherwise — a fresh board, or one running something else — put it into BOOTSEL mode (hold BOOTSEL, connect USB, release) when prompted. The drive appears as `RPI-RP2` on Pico / Pico W and as `RP2350` on Pico 2.

ESP32 (classic): no button dance and no extra tools needed — the firmware is written over the serial port by prremote's pure-Ruby implementation of the Espressif bootloader protocol (the chip is reset into its boot ROM automatically, and the write is verified with an on-chip MD5).

ESP32-C6: flashing is delegated to [esptool](https://docs.espressif.com/projects/esptool/en/latest/), because the C6 boot ROM rejects the direct write the classic ESP32 accepts. Install it first (`brew install esptool`, or `pip3 install esptool`). The C6's USB Serial/JTAG port is reset into the boot ROM over USB, so no buttons are needed; only if that fails does prremote fall back to waiting for manual bootloader mode — on the XIAO ESP32C6, hold **BOOT**, press **RST**, then release both.

Reflashing the runtime does not erase a deployed script on either chip.

Board names such as `m5stickc_plus` install the runtime image of their chip (esp32) and record the board name on the device, which the runtime then reports (`prremote version` shows `board=m5stickc_plus`). That name decides which [board libraries](#board-libraries) scripts can use; installing with the plain chip name (`-b esp32`) clears it.

---

### `run FILE [FILE ...]`

Compile one or more local `.rb` files to mruby bytecode and run them on the device immediately (one-shot).

```bash
prremote run app.rb
prremote run blink.rb --port /dev/tty.usbmodem101
```

Multiple files are compiled in order into a single `.mrb`. Classes and methods defined in earlier files are available to later ones — this is the recommended alternative to `require`, which is not available in mruby/c.

```bash
prremote run lib.rb main.rb
```

The device responds with `RUNNING`, streams any output, then `DONE`.

You can find some examples in [examples](examples/).

---

### `deploy FILE [FILE ...]`

Compile one or more local `.rb` files and save them to the device's flash. The script runs automatically on every boot.

```bash
prremote deploy app.rb
prremote deploy lib.rb main.rb
```

The device responds with `DEPLOYED` when the write is complete.

---

### `undeploy`

Erase the deployed script from flash. After this, the device boots into idle mode.

```bash
prremote undeploy
```

---

### `eval EXPR`

Evaluate a Ruby one-liner on the device.

```bash
prremote eval "puts 1 + 1"
prremote eval "GPIO.led.write 1"
```

---

### `reset`

Send `Ctrl+C` to interrupt a running program.

```bash
prremote reset
```

As in CRuby, `Ctrl+C` raises `Interrupt` in the script, so `ensure` (or `rescue Interrupt`) can stop what it started before the board reboots:

```ruby
motor = GPIO.new(0, GPIO::OUT)
begin
  motor.write 1
  sleep            # until interrupted
ensure
  motor.write 0
end
```

`Interrupt` and `SystemExit` (raised by `exit`) are not `StandardError`s, so a bare `rescue => e` does not catch them. If the script has not finished within about a second — it swallows `Interrupt`, or is stuck in a long call — or a second `Ctrl+C` arrives, the runtime stops it anyway. Either way, every pin the script set as an output or PWM is then released (high impedance) before the reboot: on ESP32 boards a software reboot does not reset GPIO or PWM, so without this a motor would keep running. On the Pico the reboot resets every pin.

---

### `watch FILE [FILE ...]`

Watch one or more local files for changes and automatically re-run them on the device on every save.

```bash
prremote watch app.rb
prremote watch lib.rb main.rb
```

Useful during development — save any watched file and the device immediately runs the updated code.

---

### `list`

List USB serial devices that may be prremote-compatible.

```bash
prremote list
```

---

### `version`

Show the gem version, mrbc version, and the connected device's runtime version.

```bash
prremote version
# prremote: 0.5.1
# runtime:  0.5.1 board=picow (/dev/tty.usbmodem101)
# mrbc:     mruby 4.0.0 (2026-04-20) (cached: /Users/you/.prremote/mrbc/mrbc-4.0.0-arm64-darwin)
```

---

## WSL

prremote runs under WSL2, but two things are not automatic there.

**USB serial devices are not forwarded.** WSL2 does not pass USB through to the guest, so a board Windows sees perfectly well has no `/dev/ttyACM*` on the Linux side. Install [usbipd-win](https://github.com/dorssel/usbipd-win) on the Windows side and attach the board:

```powershell
winget install --exact dorssel.usbipd-win
usbipd list                              # note the BUSID of your board
usbipd bind --busid <BUSID>              # once, as Administrator
usbipd attach --wsl --auto-attach --busid <BUSID>
```

Keep that last command running in its own window. A plain `usbipd attach --wsl --busid <BUSID>` works too, but the attach ends whenever the board reconnects, and a Pico reconnects every time `install` flashes it, so you would have to run it again after each install. `--auto-attach` re-attaches the board on its own a few seconds later. It leaves the BOOTSEL drive alone (that is a different USB device, which you have not bound), so the drive still goes to Windows as described below.

Then, in WSL:

```bash
prremote list        # /dev/ttyACM0 should now show up
```

If the port is there but cannot be opened, add yourself to the `dialout` group (`sudo usermod -aG dialout $USER`) and restart WSL with `wsl --shutdown`.

**Removable drives are not mounted.** For Pico boards, the BOOTSEL volume arrives as a Windows drive letter, which WSL does not mount on its own. `install` reboots a board that is running the runtime into BOOTSEL by itself, then waits up to 60 seconds for the drive and prints the mount command. Once `RPI-RP2` shows up in Windows Explorer, run it from another terminal:

```bash
prremote install -b picow
# in another terminal, once RPI-RP2 shows up in Windows:
sudo mkdir -p /mnt/d
sudo mount -t drvfs D: /mnt/d    # use the drive letter RPI-RP2 was assigned
```

If the board is already in BOOTSEL (held the button while plugging it in), mount the drive first and `install` finds it straight away. `install` scans `/mnt/d` through `/mnt/z` for the BOOTSEL volume, so the mount point only has to match the drive letter. After the copy the board reboots and `/mnt/d` is left pointing at nothing; that is harmless, and mounting again over it next time works without `umount`.

ESP32 boards need neither step in WSL beyond the usbipd attach, since they are flashed over the serial port.

---

## Global Options

| Option | Description |
|---|---|
| `--port`, `-p PORT` | Serial port (default: auto-detect) |
| `--baud N` | Baud rate (default: `115200`) |

---

## Typical Development Workflow

```bash
# First-time setup
prremote install -b picow     # or: pico / pico2 / esp32 / esp32c6

# Manual cycle
prremote run app.rb       # compile + run (one-shot)
prremote reset            # interrupt a running program

# Automated cycle (recommended)
prremote watch app.rb     # auto-run on every file save

# Persistent deployment (auto-runs on boot)
prremote deploy app.rb
prremote undeploy         # remove from flash
```

---

## Board libraries

Some boards come with a Ruby library for their built-in hardware. You don't load it yourself: when a script mentions one of its classes, `run` / `deploy` / `watch` / `eval` compile the library in ahead of your files (it prints `Adding board library: ...`). Scripts that don't mention it pay nothing on the device.

| Board (`install -b`) | Classes | Covers |
|---|---|---|
| `m5stickc_plus` | `M5StickCPlus`, `BM8563` | AXP192 power-on, LCD preset per rotation, buttons A/B, red LED, buzzer, IR LED, BM8563 RTC (as `Time`) |

```ruby
stick = M5StickCPlus.new            # powers the LCD
lcd = stick.lcd(rotation: 1)        # pins / size / RAM offset / color order preset
lcd.text(4, 4, stick.rtc.time.to_s, scale: 1)
stick.led.on if stick.button_a.pressed?
```

A board library is refused if the device reports a different board (e.g. `M5StickCPlus` on an esp32c6). Chip drivers such as `BM8563` work on any board. The library sources live in [lib/prremote/boards/](lib/prremote/boards/) and double as the reference for driving the hardware directly.

---

## How It Works

prremote flashes a minimal C firmware (built on mruby/c) onto the board. The firmware:

1. Waits for a USB serial connection and sends `READY prremote-runtime/VERSION`
2. Receives a command from the host:
   - Raw `.mrb` bytecode → execute immediately and stream output (`run` / `eval` / `watch`)
   - `DPLY` + `.mrb` bytecode → save to flash and confirm with `DEPLOYED` (`deploy`)
3. Waits for the next command

Scripts saved via `deploy` are stored in flash and run automatically on every boot. GPIO / ADC / PWM / I2C / SPI bindings are available on all boards; `WiFi`, `Time` (NTP) and `TCPSocket` on boards with a radio (Pico W, ESP32, ESP32-C6), plus `UDPSocket` on ESP32 / ESP32-C6; an `LCD` class (ILI9342C / ILI9341 / ST7789) on ESP32 / ESP32-C6; and an `IR` transmitter class on classic ESP32 (e.g. the M5StickC PLUS IR LED). See [docs/SUPPORT.md](docs/SUPPORT.md) for the full board × feature matrix and [examples/](examples/) for copy-paste samples per board.

---

## Using prremote without downloads

By default prremote downloads two kinds of binaries from this repository's GitHub Releases:

| What | When | Release | Cached in |
|---|---|---|---|
| Runtime image (`.uf2` / `.bin`) | `install` | `runtime-X.Y.Z` | `~/.prremote/runtime/` |
| `mrbc` (mruby compiler, runs on your machine) | `run`, `deploy`, `eval`, `watch` | `mrbc-X.Y.Z` | `~/.prremote/mrbc/` |

**Verification.** Each prremote gem ships a `SHA256SUMS` file with the SHA256 of the runtime images of its own version and of the `mrbc` binaries it uses, taken when the gem was released. A download whose SHA256 differs is discarded with an error. Because the expected values come from the gem (rubygems.org) and not from the GitHub release, replacing a release asset alone is not enough to get a different binary run. Files already in `~/.prremote/` are used as they are and not checked. A runtime of another version (`install --version`) has no pinned SHA256 and is used with a warning.

**No downloads at all.** Set `PRREMOTE_OFFLINE=1` and prremote never downloads anything. It uses only what is already on your machine:

- `mrbc`: `$MRBC`, a previously cached download, or a local `mrbc` on `PATH` (or `~/.rbenv/versions/mruby-*`) that writes the bytecode version the runtime loads. `prremote version` shows which one is used.
- Runtime: the image in `~/.prremote/runtime/` for the gem's version (`prremote-<board>-runtime-<version>.uf2` / `.bin`).

To build both from source:

1. **mrbc** — build the mruby version in the gem's `MRUBY_VERSION` file (currently 4.0.0). It needs Ruby, `rake`, a C compiler and `bison`.
   ```bash
   curl -fsSL https://github.com/mruby/mruby/archive/refs/tags/4.0.0.tar.gz | tar xz
   cd mruby-4.0.0 && rake
   export MRBC=$PWD/build/host/bin/mrbc   # or copy it to a directory on PATH
   ```
   Do not build under a one-letter top-level directory such as `/w/`: mruby's build then assumes MSYS on Windows.
   On macOS, `brew install mruby` works too, as long as it is mruby 4.x.
2. **Runtime** — clone this repository at the `runtime-X.Y.Z` tag matching your gem's version and follow [Build the runtime firmware](#build-the-runtime-firmware). `rake cache` puts the images where `install` looks for them.
3. Run with downloads turned off:
   ```bash
   export PRREMOTE_OFFLINE=1
   prremote version          # mrbc: ... (MRBC: /path/to/mrbc) or (local: ...)
   prremote install -b picow
   ```

---

## Development

### Clone

This repository uses Git submodules (mruby/c, picoruby, pico-sdk, etc.).
Clone with:

```bash
git clone --recurse-submodules https://github.com/lumbermill/prremote.git
```

If you already cloned without `--recurse-submodules`:

```bash
git submodule update --init --recursive
```

### Build the runtime firmware

Pico boards require the ARM cross-compiler (`arm-none-eabi-gcc`) and CMake.

```bash
cd runtime/
rake build   # UF2 for pico and picow
```

The ESP32 runtime requires ESP-IDF v5.3, which is not vendored (it is several
GB and installs its own toolchains). One-time setup:

```bash
mkdir -p ~/sources/esp
git clone -b v5.3.2 --recursive --shallow-submodules \
    https://github.com/espressif/esp-idf.git ~/sources/esp/esp-idf
cd ~/sources/esp/esp-idf && ./install.sh esp32
```

Then (set `IDF_PATH` if you installed somewhere else):

```bash
cd runtime/
rake build:esp32   # merged .bin for esp32
rake cache         # build all boards → ~/.prremote/runtime/
```

### Run the tests

```bash
bundle exec rake test
```

---

## License

[MIT License](LICENSE)

---

## Related Projects

- [mruby/c](https://github.com/mrubyc/mrubyc) — Lightweight mruby implementation used in the runtime
- [picotool](https://github.com/raspberrypi/picotool) — Official Raspberry Pi tool for inspecting and managing Pico devices; useful for checking what's on flash or force-rebooting outside of prremote
- [mpremote](https://docs.micropython.org/en/latest/reference/mpremote.html) — MicroPython equivalent (inspiration)