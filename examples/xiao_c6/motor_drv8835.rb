# Device: Seeed Studio XIAO ESP32C6 — drive two DC motors with a DRV8835
# carrier board in IN/IN mode, and stop them safely on Ctrl+C.
#
# Wiring (DRV8835 carrier → XIAO ESP32C6 / battery):
#   VCC   → 3V3        (logic supply)
#   VM    → battery +  (motor supply, 2–11 V, e.g. 2–4 x AA). Not the XIAO 5V.
#   GND   → battery - and XIAO GND (common ground)
#   MODE  → GND        (IN/IN mode; the carrier's pull-down does this if open)
#   AIN1  → D0 (GPIO 0)
#   AIN2  → D1 (GPIO 1)
#   BIN1  → D2 (GPIO 2)
#   BIN2  → D3 (GPIO 21)
#   AOUT1 / AOUT2 → motor A's two leads
#   BOUT1 / BOUT2 → motor B's two leads
#
# Power: a stalled motor draws several times its running current, so two
# motors starting together can pull a small pack (e.g. 3 x AA) down far enough
# that both just hum. If each runs alone but not together, use fresh cells,
# one more cell (stay within VM's 11 V and the motors' rating), or a pack
# that can supply more current.
#
# Avoid D7 (GPIO 17) for motor inputs: it is the UART0 RX pin and is pulled
# up at boot, which beats the DRV8835's pull-down and runs the motor at full
# speed whenever the board resets, whatever the script does.
#
# IN/IN truth table: xIN1=1, xIN2=0 → forward; xIN1=0, xIN2=1 → reverse;
# both 1 → brake; both 0 → coast (stop).
#
# Speed control uses the drive/brake ("slow decay") PWM the DRV8835 datasheet
# recommends: hold one input high and PWM the other, so every off phase
# brakes instead of coasting. Speed then tracks the duty almost linearly and
# a small motor still starts at low duty; with drive/coast PWM (one input
# PWM, the other low) it often only starts near 100%.
#
# Stopping: `prremote reset` (or Ctrl+C during `prremote run`) raises
# Interrupt in the script, as Ctrl+C does in CRuby, so the `ensure` below
# stops both motors before the board reboots. Even without `ensure`, the
# runtime floats every pin the script drove before rebooting, and the
# DRV8835's own pull-downs then hold the inputs low.

# 20 kHz: above hearing. Each motor is a pair of PWM inputs.
def motor(pin1, pin2)
  [PWM.new(pin1, frequency: 20_000, duty_u16: 0),
   PWM.new(pin2, frequency: 20_000, duty_u16: 0)]
end

# speed: -100..100 (%); negative runs in reverse, 0 coasts.
def drive(m, speed)
  if speed == 0
    m[0].duty_u16 = 0
    m[1].duty_u16 = 0
    return
  end
  # High for (100 - speed)% of the period on the other input = brake phase.
  brake = 65_535 - (speed.abs * 65_535 / 100)
  fwd = speed > 0
  m[fwd ? 0 : 1].duty_u16 = 65_535
  m[fwd ? 1 : 0].duty_u16 = brake
end

motor_a = motor(0, 1)  # AIN1 = D0, AIN2 = D1
motor_b = motor(2, 21) # BIN1 = D2, BIN2 = D3

begin
  puts 'Motor demo (Ctrl+C / prremote reset to stop)...'
  loop do
    [30, 60, 100, 60, 30, 0, -30, -60, -100, -60, -30, 0].each do |speed|
      puts "A #{speed}%  B #{-speed}%"
      drive(motor_a, speed)
      drive(motor_b, -speed) # B turns the other way
      sleep 1
    end
  end
rescue Interrupt
  puts 'Interrupted'
ensure
  drive(motor_a, 0)
  drive(motor_b, 0)
  puts 'Motors stopped'
end
