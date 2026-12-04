require 'digest'

module Prremote
  # SHA256 sums of the downloadable binaries (runtime images and mrbc), pinned
  # in the gem itself (the SHA256SUMS file at the gem root, `sha256sum`
  # format). A download is checked against these, so tampering with a GitHub
  # release asset is caught even if the release's own checksum list was
  # replaced too: the expected value comes from the gem on rubygems.org, not
  # from the release. `rake checksums:update` adds the entries for VERSION and
  # MRUBY_VERSION at release time.
  module Checksums
    FILE = File.expand_path('../../SHA256SUMS', __dir__)

    # { asset name => hex digest }
    def self.parse(text)
      text.each_line.filter_map do |line|
        sum, name = line.split
        [name.delete_prefix('*'), sum.downcase] if name && sum.match?(/\A\h{64}\z/)
      end.to_h
    end

    def self.pinned_sums
      @pinned_sums ||= File.exist?(FILE) ? parse(File.read(FILE)) : {}
    end

    # The pinned digest for an asset, or nil when this gem pins none for it
    # (e.g. `install --version` of an older runtime).
    def self.pinned(name)
      pinned_sums[name]
    end

    def self.verify!(file, name, expected)
      actual = Digest::SHA256.file(file).hexdigest
      return if actual == expected

      raise "SHA256 mismatch for #{name}: expected #{expected}, got #{actual}. " \
            'The download was not used.'
    end
  end
end
