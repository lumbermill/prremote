# Device: Pico / Pico W — Sharp GP2Y0A21YK0F IR distance sensor (10–80 cm)
# Wiring: Vcc → VBUS (pin 40, 5V from USB), GND → GND (pin 38), Vo → GPIO 26 (ADC0)
#         Put an electrolytic capacitor (10 µF or more) across 5V and GND
#         near the sensor: it draws current in pulses and the supply ripples.
#   The output stays below ~3.1 V, so Vo can go straight into the ADC pin.
#   See also adc.rb (the plain voltage reading this builds on).

adc = ADC.new(26) # GPIO26 = ADC0

# Typical output voltage vs. distance (white paper, from the datasheet curve).
# Closer than 10 cm the voltage falls again, so readings there are ambiguous.
CURVE = [
  [2.30, 10], [1.65, 15], [1.30, 20], [1.08, 25], [0.92, 30],
  [0.74, 40], [0.61, 50], [0.52, 60], [0.46, 70], [0.41, 80]
]

# The sensor updates every ~39 ms and its output is noisy: average a few reads.
def read_volt(adc, samples = 16)
  sum = 0
  samples.times { sum += adc.read }
  sum * 3.3 / (samples * 65_535.0)
end

# Linear interpolation between the two neighbouring CURVE points.
# Returns nil when the voltage is outside the 10–80 cm range.
def volt_to_cm(volt)
  return nil if volt > CURVE[0][0] || volt < CURVE[-1][0]

  i = 0
  i += 1 while volt < CURVE[i + 1][0]
  v0, d0 = CURVE[i]
  v1, d1 = CURVE[i + 1]
  d0 + ((v0 - volt) * (d1 - d0) / (v0 - v1))
end

loop do
  volt = read_volt(adc)
  cm = volt_to_cm(volt)
  head = sprintf("%.2f V  ", volt)
  if cm
    puts head + sprintf("%4.1f cm", cm)
  elsif volt > CURVE[0][0]
    puts "#{head}< 10 cm (too close)"
  else
    puts "#{head}> 80 cm (nothing in range)"
  end
  sleep 0.2
end
