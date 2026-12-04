# Checks what is inside a built runtime image, so a release never ships an
# image that reports another version or carries wrapper bytecode the runtime
# cannot load. Used by `rake check:<board>` (and CI right after each build).
#
#   - the READY banner must name exactly this VERSION
#     ("READY prremote-runtime/<VERSION> board=")
#   - every embedded .mrb (hw_wrap etc., compiled with `mrbc -B`) must carry the
#     bytecode version runtime/mrubyc's load.c accepts ("RITE" + RITE_VERSION)
#
# Plain Ruby (no gems): it runs in the pico and IDF build containers too.
module ImageCheck
  UF2_MAGIC = [0x0A324655, 0x9E5D5157].freeze
  UF2_BLOCK = 512
  BANNER = 'READY prremote-runtime/'.b

  # The bytes the image puts in flash. A UF2 spreads them over 512-byte blocks
  # with 256-byte payloads, so a string can straddle two blocks: put the
  # payloads back together in address order. An ESP32 .bin is already flat.
  def self.payload(path)
    data = File.binread(path)
    return data unless path.end_with?('.uf2')

    blocks = (0...data.bytesize / UF2_BLOCK).map do |i|
      block = data.byteslice(i * UF2_BLOCK, UF2_BLOCK)
      magic0, magic1, _flags, addr, size = block.unpack('V5')
      raise "#{path}: block #{i} is not UF2" unless [magic0, magic1] == UF2_MAGIC

      [addr, block.byteslice(32, size)]
    end
    blocks.sort_by(&:first).map(&:last).join.b
  end

  def self.rite_version(load_c)
    File.read(load_c)[/RITE_VERSION\[4\]\s*=\s*"(\d{4})"/, 1] or raise "RITE_VERSION not found in #{load_c}"
  end

  # Problems found, as messages; empty when the image is fine.
  def self.problems(path, version:, rite:)
    bytes = payload(path)
    found = []

    banners = bytes.scan(/#{Regexp.escape(BANNER)}([0-9A-Za-z.\-]+) board=/n).flatten.uniq
    found << "no READY banner for #{version} (found: #{banners.empty? ? 'none' : banners.join(', ')})" unless banners == [version]

    rites = bytes.scan(/RITE(\d{4})/n).flatten.uniq
    other = rites - [rite]
    found << 'no embedded .mrb (RITE header) found' if rites.empty?
    found << "embedded .mrb with bytecode version #{other.join(', ')}, runtime loads #{rite}" unless other.empty?
    found
  end
end
