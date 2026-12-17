# Device: Pico / Pico W — 28BYJ-48 stepper motor (5 V) on a ULN2003 driver board
# Wiring (ULN2003 board → Pico):
#   IN1 → GPIO 2    IN2 → GPIO 3    IN3 → GPIO 4    IN4 → GPIO 5
#   +   → VBUS (pin 40, 5V from USB)
#   -   → GND  (pin 38)
#   Plug the motor's 5-wire cable into the board's white connector.
#   The motor draws about 250 mA while its coils are energised: fine on USB,
#   but use the 5 V version of the motor (the 12 V one barely moves at 5 V).
#   The board's four LEDs show which coils are on.
#
# Half-step drive: one, then two, then one coil... giving 8 patterns per cycle
# and 4076 steps per output-shaft revolution. Datasheets say 4096 (a 64:1
# gearbox), but the gear teeth give 63.684:1, i.e. 4075.8 steps: with 4096,
# every revolution overshoots by about 1.8 degrees.
#
# Speed: each step waits `delay` seconds. 0.002 (2 ms) is safe for a 28BYJ-48;
# much below 1 ms it starts to miss steps. `sleep` counts whole milliseconds,
# so the delay is rounded down to one.
#
# Stopping: the coils stay energised between moves (holding the shaft) and get
# warm, so #off cuts the current when you are done. Ctrl+C raises Interrupt and
# the `ensure` below turns the coils off.

class Stepper
  HALF_STEP = [
    [1, 0, 0, 0], [1, 1, 0, 0], [0, 1, 0, 0], [0, 1, 1, 0],
    [0, 0, 1, 0], [0, 0, 1, 1], [0, 0, 0, 1], [1, 0, 0, 1]
  ]

  attr_reader :position

  # pins: the four GPIOs for IN1..IN4. If the motor turns the wrong way,
  # reverse them.
  def initialize(pins, steps_per_rev, delay = 0.002)
    @coils = pins.map { |p| GPIO.new(p, GPIO::OUT) }
    @steps_per_rev = steps_per_rev
    @delay = delay
    @phase = 0     # index into HALF_STEP; kept across moves and #off
    @position = 0  # steps from the start, forward positive
    @degrees = 0   # angle commanded through #rotate
  end

  # Move by n steps: positive forward, negative backward.
  def step(n, delay = @delay)
    dir = n > 0 ? 1 : -1
    n.abs.times do
      @phase = (@phase + dir) % HALF_STEP.size
      pattern = HALF_STEP[@phase]
      4.times { |i| @coils[i].write(pattern[i]) }
      @position += dir
      sleep delay # also holds the last pattern until the rotor gets there
    end
    @degrees = @position * 360 / @steps_per_rev
  end

  # Turn by whole degrees. The target is kept as an angle, so rounding does
  # not add up: 360 calls of rotate(1) make exactly one revolution.
  def rotate(degrees, delay = @delay)
    target = @degrees + degrees
    step((target * @steps_per_rev / 360) - @position, delay)
    @degrees = target
  end

  # Cut the current to every coil, letting the shaft turn freely.
  def off
    @coils.each { |c| c.write(0) }
  end
end

STEPS_PER_REV = 4076
motor = Stepper.new([2, 3, 4, 5], STEPS_PER_REV)

begin
  puts "One revolution forward..."
  motor.step(STEPS_PER_REV)
  sleep 0.5

  puts "...and back"
  motor.step(-STEPS_PER_REV)
  sleep 0.5

  puts "Quarter turns"
  4.times do
    motor.rotate(90)
    sleep 0.5
  end
  puts "position: #{motor.position} (#{STEPS_PER_REV} = one revolution)"
ensure
  motor.off
end
puts "done"
