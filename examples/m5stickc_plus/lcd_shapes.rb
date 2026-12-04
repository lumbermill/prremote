# Device: M5StickC PLUS (ESP32-PICO-D4)
# LCD shape primitives — no wiring needed (internal ST7789v2 panel, landscape
# 240x135). Exercises LCD#draw_line / #draw_circle / #draw_ellipse (outline
# and fill: true), the same C functions as examples/m5go/lcd_shapes.rb.
#
# What to look at:
#   - the 16 spokes (left): every slope from shallow to steep in all
#     directions; each should be a continuous line without gaps
#   - circles (top right): the outline closed and round, the filled one
#     solid with no stray pixels at the rim
#   - ellipses (bottom right): wide outline and tall filled, symmetric
stick = M5StickCPlus.new
lcd = stick.lcd(rotation: 1) # landscape
lcd.fill(LCD::BLACK)
lcd.text(4, 2, "LCD shapes", color: LCD::WHITE, scale: 1)

# 16 spokes, 22.5 degrees apart (radius 30, integer offsets; no Math).
CX = 42
CY = 75
[[30, 0], [28, 11], [21, 21], [11, 28]].each do |dx, dy|
  [[dx, dy], [-dy, dx], [-dx, -dy], [dy, -dx]].each do |x, y|
    lcd.draw_line(CX, CY, CX + x, CY + y, LCD::RED)
  end
end

# Circles: outline, then filled.
lcd.draw_circle(115, 45, 20, LCD::CYAN)
lcd.draw_circle(170, 45, 20, LCD::CYAN, fill: true)

# Ellipses: wide outline, tall filled.
lcd.draw_ellipse(120, 105, 32, 16, LCD::YELLOW)
lcd.draw_ellipse(205, 93, 18, 34, LCD::MAGENTA, fill: true)

puts "drawn #{lcd.width}x#{lcd.height}"
