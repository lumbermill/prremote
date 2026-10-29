# Device: M5StickC PLUS (ESP32-PICO-D4)
# Shows a logo image across the LCD and spins it like a coin — no wiring.
#   Button A (front) → one full turn
#   Button B (side)  → keep spinning / stop (stops facing front)
#
# The image is RGB565 run-length data (4 bytes per run: color, length; runs
# never cross a row) made with examples/tools/img2rle.rb. Reduce it to a few
# flat colors first so the runs stay long and the redraw stays fast. This
# logo (Ito Manufacturing's mark: two overlapping orange squares) is
# 120x120 px in 2 colors (186 runs, 744 bytes), drawn straight as
# rectangles so the edges stay sharp:
#   magick -size 120x120 xc:white -fill '#F5A723' \
#     -draw 'rectangle 0,0 86,86' -draw 'rectangle 33,33 119,119' logo.png
#   ruby examples/tools/img2rle.rb logo.png -w 120 -h 120 -c LOGO_RLE
# For a picture, resize it and reduce the colors instead:
#   magick pic.png -background white -flatten -resize 120x120! \
#     +dither -remap palette.png pic2.png     # palette.png: 1 px per color
# Each colored run is one fill_rect drawn straight from the string, without
# a pixel buffer. The spin squeezes every run horizontally by cos(angle)
# around the screen's center line (mirrored while the back faces you).

IMG_W = 120
IMG_H = 120
BG    = LCD::WHITE # the logo's own background

LOGO_RLE =
  "\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57" \
  "\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21" \
  "\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57" \
  "\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21" \
  "\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57" \
  "\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21" \
  "\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57" \
  "\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21" \
  "\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57" \
  "\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78" \
  "\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78" \
  "\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78" \
  "\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78" \
  "\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78" \
  "\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78" \
  "\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78" \
  "\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78\xf5\x24\x00\x78" \
  "\xf5\x24\x00\x78\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57" \
  "\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21" \
  "\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57" \
  "\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21" \
  "\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57" \
  "\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21" \
  "\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57" \
  "\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21" \
  "\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57" \
  "\xff\xff\x00\x21\xf5\x24\x00\x57\xff\xff\x00\x21\xf5\x24\x00\x57"

# Horizontal scale for each frame of one turn: cos(0°, 15°, ... 345°) x 1024.
# (The runtime has no Math module, so the values are written out; integers
# keep the per-run arithmetic fast.)
SPIN = [1024, 989, 887, 724, 512, 265,
        0, -265, -512, -724, -887, -989,
        -1024, -989, -887, -724, -512, -265,
        0, 265, 512, 724, 887, 989]

# The logo, centered on the screen, drawn at any horizontal scale.
class Logo
  def initialize(lcd)
    @lcd = lcd
    @cx = lcd.width / 2
    @top = (lcd.height - IMG_H) / 2
    @left = 0 # box drawn last: [@left, @right)
    @right = lcd.width
    @runs = colored_runs
    lcd.fill(BG)
    draw(1024)
  end

  # Draws the image squeezed to scale / 1024 (negative = mirrored). Each
  # row with color is first wiped to the background in one fill_rect, then
  # only its colored runs are drawn — far fewer calls than drawing the
  # background runs one by one. All-background rows are never touched.
  # The loop calls nothing but fill_rect: in mruby/c a method call costs
  # about as much as the fill itself.
  def draw(scale)
    box(scale)
    runs = @runs
    last_y = -1
    i = 0
    while i < runs.size
      y = runs[i]
      @lcd.fill_rect(@left, y, @right - @left, 1, BG) if y != last_y
      last_y = y
      a = @cx + ((runs[i + 1] * scale) >> 11)
      b = @cx + ((runs[i + 2] * scale) >> 11)
      a, b = b, a if b < a
      @lcd.fill_rect(a, y, b - a, 1, runs[i + 3]) if a < b
      i += 4
    end
  end

  private

  # LOGO_RLE → flat Array of [screen y, 2*x0 - IMG_W, 2*x1 - IMG_W, color]
  # for the colored runs only. Columns are kept centered and doubled so a
  # frame turns them into screen x with one multiply and shift; neighboring
  # runs share their boundary, so the squeezed image has no gaps.
  def colored_runs
    runs = []
    x = 0
    y = @top
    i = 0
    while i < LOGO_RLE.bytesize
      color = word(i)
      len = word(i + 2)
      # (chained << : mruby/c Array#push takes only one value)
      runs << y << ((x * 2) - IMG_W) << (((x + len) * 2) - IMG_W) << color if color != BG
      x += len
      if x >= IMG_W
        x = 0
        y += 1
      end
      i += 4
    end
    runs
  end

  # New box for this frame; clears what the previous, wider one left on
  # either side.
  def box(scale)
    r = @cx + ((IMG_W * scale) >> 11)
    l = (@cx * 2) - r
    l, r = r, l if r < l
    @lcd.fill_rect(@left, @top, l - @left, IMG_H, BG) if l > @left
    @lcd.fill_rect(r, @top, @right - r, IMG_H, BG) if r < @right
    @left = l
    @right = r
  end

  def word(i)
    (LOGO_RLE.getbyte(i) << 8) | LOGO_RLE.getbyte(i + 1)
  end
end

stick = M5StickCPlus.new
lcd = stick.lcd(rotation: 1) # landscape, 240x135
btn_a = stick.button_a
btn_b = stick.button_b
logo = Logo.new(lcd)

frame = 0       # index into SPIN; 0 = facing front
turns_left = 0  # frames still to go for button A
spinning = false

loop do
  if btn_b.pressed?
    spinning = !spinning
    sleep 0.02 while btn_b.pressed? # one toggle per press
  end
  turns_left = SPIN.size if btn_a.pressed? && turns_left == 0

  if spinning || turns_left > 0 || frame != 0
    frame = (frame + 1) % SPIN.size # keeps going until it faces front again
    turns_left -= 1 if turns_left > 0
    logo.draw(SPIN[frame])
  else
    sleep 0.02
  end
end
