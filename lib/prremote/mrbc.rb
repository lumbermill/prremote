require 'open3'
require 'tempfile'
require 'tmpdir'
require_relative 'mrbc_fetcher'

module Prremote
  # Finds an mrbc whose output the runtime can load, and compiles with it.
  #
  # The runtime's mruby/c only checks the .mrb header: "RITE" followed by a
  # 4-digit bytecode version that must equal RITE_VERSION (runtime/mrubyc's
  # load.c; `rake mrbc:check_rite` keeps the two in step). So any mrbc is fine
  # as long as it writes that version — what matters is the header, not what
  # `mrbc --version` says.
  #
  # Lookup order:
  #   1. MRBC env var if set (used as-is; a wrong header is still an error)
  #   2. the cached download for MRUBY_VERSION (~/.prremote/mrbc/)
  #   3. download it from the `mrbc-<MRUBY_VERSION>` release (MrbcFetcher),
  #      skipped when PRREMOTE_OFFLINE is set
  #   4. offline / no prebuilt binary: the first local mrbc that writes
  #      RITE_VERSION — PATH entries (excluding rbenv shims, which delegate to
  #      the project's .ruby-version, typically CRuby), then rbenv direct
  #      installs (~/.rbenv/versions/mruby-*/bin/mrbc)
  module Mrbc
    SHIMS_RE = %r{\.rbenv/shims}
    RITE_VERSION = '0400'.freeze

    def self.bin
      resolve[0]
    end

    # Where bin came from: 'MRBC', 'cached', 'downloaded' or 'local'.
    def self.source
      resolve[1]
    end

    def self.reset!
      @resolve = nil
    end

    def self.resolve
      @resolve ||= resolve_uncached
    end

    def self.version
      out, = Open3.capture2e(bin, '--version')
      out.strip
    rescue RuntimeError
      '(mrbc not found)'
    end

    # The bytecode version in a .mrb header, or nil if it is not one.
    def self.rite_version(mrb)
      return nil unless mrb.bytesize >= 8 && mrb.byteslice(0, 4) == 'RITE'

      mrb.byteslice(4, 4)
    end

    # The bytecode version the given mrbc writes, or nil if it cannot compile.
    def self.rite_version_of(path)
      Dir.mktmpdir do |dir|
        src = File.join(dir, 'probe.rb')
        out = File.join(dir, 'probe.mrb')
        File.write(src, "nil\n")
        _, status = Open3.capture2e(path, '-o', out, src)
        status.success? && File.exist?(out) ? rite_version(File.binread(out)) : nil
      end
    rescue SystemCallError
      nil
    end

    # Compiles the given .rb files (in order) into one .mrb; returns its bytes.
    def self.compile(*rb_paths)
      tmp = Tempfile.new(['prremote', '.mrb'])
      out, status = Open3.capture2e(bin, '-o', tmp.path, *rb_paths)
      raise "mrbc failed:\n#{out.chomp}" unless status.success?

      mrb = File.binread(tmp.path)
      check_header!(mrb)
      mrb
    ensure
      tmp&.close!
    end

    def self.check_header!(mrb)
      got = rite_version(mrb)
      return if got == RITE_VERSION

      raise "mrbc (#{bin}) wrote bytecode version #{got || '?'}, but the runtime loads #{RITE_VERSION} " \
            "(mruby #{MRUBY_VERSION}).\n" \
            "Unset MRBC to let prremote download mruby #{MRUBY_VERSION}'s mrbc, or point MRBC at a compatible one."
    end

    private_class_method def self.resolve_uncached
      return [ENV['MRBC'], 'MRBC'] if ENV['MRBC'] && File.executable?(ENV['MRBC'])

      cached = MrbcFetcher.cached_path
      return [cached, 'cached'] if cached && File.executable?(cached)

      downloaded, download_error = try_download
      return [downloaded, 'downloaded'] if downloaded

      local = local_candidates.find { |c| rite_version_of(c) == RITE_VERSION }
      return [local, 'local'] if local

      raise not_found_message(download_error)
    end

    # [path, nil] on success, [nil, message] when the download failed or was
    # skipped (PRREMOTE_OFFLINE).
    private_class_method def self.try_download
      return [nil, 'skipped (PRREMOTE_OFFLINE is set)'] if Prremote.offline?

      [MrbcFetcher.fetch, nil]
    rescue StandardError => e
      # fetch has already printed "Downloading ..." unless there is no prebuilt binary.
      warn " failed (#{e.message}); looking for a local mrbc." if MrbcFetcher.platform
      [nil, e.message]
    end

    private_class_method def self.not_found_message(download_error)
      found = local_candidates.map { |c| "  #{c} (bytecode #{rite_version_of(c) || '?'})" }
      lines = ["No usable mrbc (one that writes bytecode version #{RITE_VERSION}, mruby #{MRUBY_VERSION})."]
      lines << "Download of mruby #{MRUBY_VERSION}'s mrbc: #{download_error}" if download_error
      lines << (found.empty? ? 'No mrbc on PATH or in rbenv.' : "Incompatible mrbc found:\n#{found.join("\n")}")
      lines << 'Install mruby 4.x (macOS: brew install mruby; ' \
               'Linux: build from source, see README "Using prremote without downloads")'
      lines << 'or set MRBC=/path/to/mrbc.'
      lines.join("\n")
    end

    private_class_method def self.local_candidates
      path_candidates + rbenv_candidates
    end

    private_class_method def self.path_candidates
      ENV['PATH'].split(File::PATH_SEPARATOR)
                 .grep_v(SHIMS_RE)
                 .map { |d| File.join(d, 'mrbc') }
                 .select { |f| File.executable?(f) }
    end

    private_class_method def self.rbenv_candidates
      Dir.glob(File.expand_path('~/.rbenv/versions/mruby-*/bin/mrbc'))
         .select { |f| File.executable?(f) }
    end
  end
end
