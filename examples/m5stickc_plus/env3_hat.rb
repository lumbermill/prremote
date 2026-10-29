# Device: M5StickC PLUS (ESP32-PICO-D4) + ENV III HAT
# Shows temperature, humidity and air pressure on the LCD and the console.
#
# Wiring: plug the ENV III HAT into the 8-pin header on top of the stick
# (the sensor faces the same way as the screen). The HAT uses its own I2C bus,
# separate from the internal one (SDA=21/SCL=22):
#   SDA → G0, SCL → G26, VCC → 3V3, GND → GND
# The HAT carries two sensors:
#   SHT30   (0x44) — temperature +/-0.2 C, relative humidity +/-2 %
#   QMP6988 (0x70) — air pressure +/-0.06 hPa (and its own temperature)
#
# Register maps and the QMP6988 compensation follow the SHT3x-DIS and
# QMP6988 datasheets (floating-point formula, datasheet section 4.3).
# Note: the stick's own warmth makes the temperature read a little high and
# the humidity a little low — the HAT sits right above the ESP32.

# Both sensors of the HAT on one I2C bus.
class EnvIII
  SHT30   = 0x44
  QMP6988 = 0x70

  # QMP6988 conversion: k = A + S * OTP / 32767, OTP being the signed 16-bit
  # word at the given offset of the 25-byte calibration block (0xA0..0xB8).
  #         [A,         S,        offset]
  CONV = [[-6.30e-3,  4.30e-4,  20], # a1
          [-1.90e-11, 1.20e-10, 22], # a2
          [1.00e-1,   9.10e-2,  2],  # bt1
          [1.20e-8,   1.20e-6,  4],  # bt2
          [3.30e-2,   1.90e-2,  6],  # bp1
          [2.10e-7,   1.40e-7,  8],  # b11
          [-6.30e-10, 3.50e-10, 10], # bp2
          [2.90e-13,  7.60e-13, 12], # b12
          [2.10e-15,  1.20e-14, 14], # b21
          [1.30e-16,  7.90e-17, 16]] # bp3

  def initialize(i2c)
    @i2c = i2c
    id = @i2c.read(QMP6988, 1, 0xD1)&.getbyte(0)
    raise "QMP6988 not found (chip id #{id.inspect}, expected 0x5C)" unless id == 0x5C

    @i2c.write(QMP6988, 0xE0, 0xE6) # soft reset
    sleep 0.02
    load_calibration(@i2c.read(QMP6988, 25, 0xA0).bytes)
    @i2c.write(QMP6988, 0xF1, 0x02) # IIR filter: 4 coefficients (smooths noise)
    @i2c.write(QMP6988, 0xF4, 0x33) # temp x1, pressure x8 oversampling, normal mode
    sleep 0.1
  end

  # SHT30 → [celsius, %RH], or nil on a read or CRC error.
  def temperature_humidity
    @i2c.write(SHT30, 0x24, 0x00) # single shot, high repeatability, no clock stretching
    sleep 0.02                    # measurement takes up to 15 ms
    b = @i2c.read(SHT30, 6)&.bytes
    return nil unless b && b.size == 6 && crc_ok?(b, 0) && crc_ok?(b, 3)

    [(175.0 * u16(b, 0) / 65_535.0) - 45.0, 100.0 * u16(b, 3) / 65_535.0]
  end

  # QMP6988 → hPa, or nil on a read error.
  def pressure
    b = @i2c.read(QMP6988, 6, 0xF7)&.bytes
    return nil unless b && b.size == 6

    dp = u24(b, 0) - 0x800000
    dt = u24(b, 3) - 0x800000
    tr = @a0 + (@a1 * dt) + (@a2 * dt * dt) # compensated temperature, 1/256 C
    pascal(tr, dp) / 100.0
  end

  private

  def pascal(tr, dp)
    @b00 + (@bt1 * tr) + (@bp1 * dp) + (@b11 * tr * dp) + (@bt2 * tr * tr) +
      (@bp2 * dp * dp) + (@b12 * dp * tr * tr) + (@b21 * dp * dp * tr) + (@bp3 * dp * dp * dp)
  end

  def load_calibration(o)
    # a0 and b00 are 20-bit signed values in 1/16 units; their low 4 bits
    # share byte 24.
    @a0  = s20((u16(o, 18) << 4) | (o[24] & 0x0F)) / 16.0
    @b00 = s20((u16(o, 0) << 4) | (o[24] >> 4)) / 16.0
    @a1, @a2, @bt1, @bt2, @bp1, @b11, @bp2, @b12, @b21, @bp3 =
      CONV.map { |a, s, i| a + (s * otp(o, i)) }
  end

  # Signed 16-bit calibration word scaled to -1.0..1.0.
  def otp(o, i)
    s16(u16(o, i)) / 32_767.0
  end

  # CRC-8 (poly 0x31, init 0xFF) over the SHT30 word at b[i], b[i + 1],
  # checked against b[i + 2].
  def crc_ok?(b, i)
    c = 0xFF
    [b[i], b[i + 1]].each do |byte|
      c ^= byte
      8.times { c = ((c << 1) ^ (c >= 0x80 ? 0x31 : 0)) & 0xFF }
    end
    c == b[i + 2]
  end

  def u16(b, i)
    (b[i] << 8) | b[i + 1]
  end

  def u24(b, i)
    (b[i] << 16) | (b[i + 1] << 8) | b[i + 2]
  end

  def s16(v)
    v >= 0x8000 ? v - 0x10000 : v
  end

  def s20(v)
    v >= 0x80000 ? v - 0x100000 : v
  end
end

stick = M5StickCPlus.new
lcd = stick.lcd(rotation: 1) # landscape, 240x135
hat = I2C.new(unit: 1, sda_pin: 0, scl_pin: 26) # unit 0 is the internal bus

found = hat.scan
puts "I2C devices on the HAT bus: #{found.map { |a| sprintf('0x%02X', a) }.join(' ')}"
unless found.include?(EnvIII::SHT30) && found.include?(EnvIII::QMP6988)
  lcd.fill(LCD::BLACK)
  lcd.text(4, 50, "ENV III not found", color: LCD::RED, scale: 2)
  puts "ENV III HAT not found — check that it is pushed fully onto the header"
  return
end

env = EnvIII.new(hat)

lcd.fill(LCD::BLACK)
lcd.text(4, 4, "ENV III HAT", color: LCD::CYAN, scale: 2)
lcd.fill_rect(4, 24, 232, 2, LCD::CYAN)

loop do
  th  = env.temperature_humidity
  hpa = env.pressure

  # Fixed-width strings so each redraw fully covers the previous value.
  temp = th ? sprintf("%5.1f C  ", th[0]) : "  --- C  "
  humi = th ? sprintf("%5.1f %%  ", th[1]) : "  --- %  "
  pres = hpa ? sprintf("%6.1f hPa", hpa) : "  ---- hPa"

  lcd.text(4, 38, temp, color: LCD::ORANGE, scale: 3)
  lcd.text(4, 70, humi, color: LCD::GREEN, scale: 3)
  lcd.text(4, 104, pres, color: LCD::WHITE, scale: 3)
  puts "#{temp.strip}  #{humi.strip}  #{pres.strip}"
  sleep 1
end
