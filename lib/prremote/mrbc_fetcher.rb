require 'digest'
require 'fileutils'
require 'rbconfig'
require 'tmpdir'
require_relative 'checksums'
require_relative 'runtime_manager'
require_relative 'version'

module Prremote
  # Downloads a prebuilt mrbc for the pinned mruby version (MRUBY_VERSION) from
  # the `mrbc-X.Y.Z` GitHub release and caches it, like RuntimeManager does for
  # the runtime images. The release is tagged by mruby version rather than by
  # runtime version, so every prremote release (and a development checkout)
  # pinned to the same mruby shares one set of binaries.
  module MrbcFetcher
    PLATFORMS = %w[arm64-darwin x86_64-darwin x86_64-linux aarch64-linux].freeze

    # nil when there is no prebuilt binary for this host (e.g. Windows).
    def self.platform(os = RbConfig::CONFIG['host_os'], cpu = RbConfig::CONFIG['host_cpu'])
      os_name = case os
                when /darwin/ then 'darwin'
                when /linux/  then 'linux'
                end
      cpu_name = case cpu
                 when /\A(arm64|aarch64)/ then os_name == 'darwin' ? 'arm64' : 'aarch64'
                 when /\A(x86_64|amd64)/  then 'x86_64'
                 end
      name = "#{cpu_name}-#{os_name}"
      PLATFORMS.include?(name) ? name : nil
    end

    def self.asset_name(version, platform)
      "mrbc-#{version}-#{platform}"
    end

    def self.release_base(version)
      "https://github.com/lumbermill/prremote/releases/download/mrbc-#{version}"
    end

    def self.cache_dir
      File.join(Dir.home, '.prremote', 'mrbc')
    end

    def self.cached_path(version = MRUBY_VERSION, platform = self.platform)
      return nil unless platform

      File.join(cache_dir, asset_name(version, platform))
    end

    # Returns the cached binary's path, downloading it first if needed.
    # Raises when the host has no prebuilt binary or the download fails.
    def self.fetch(version = MRUBY_VERSION, platform = self.platform)
      raise "no prebuilt mrbc for #{RbConfig::CONFIG['host_os']} / #{RbConfig::CONFIG['host_cpu']}" unless platform

      path = cached_path(version, platform)
      return path if File.executable?(path)

      download_verified(version, platform, path)
      path
    end

    # The expected SHA256 comes from the gem (Checksums). Only when the gem
    # pins none for this mruby version (a development checkout that just
    # bumped MRUBY_VERSION) is the release's own SHA256SUMS used, which only
    # guards against a corrupt download.
    def self.download_verified(version, platform, path)
      name = asset_name(version, platform)
      FileUtils.mkdir_p(cache_dir)
      $stderr.print "Downloading #{name}..."
      $stderr.flush
      Dir.mktmpdir do |dir|
        bin = File.join(dir, name)
        RuntimeManager.download("#{release_base(version)}/#{name}", bin)
        verify_download!(bin, name, version, dir)
        File.chmod(0o755, bin)
        FileUtils.mv(bin, path)
      end
    end

    def self.verify_download!(bin, name, version, dir)
      if (expected = Checksums.pinned(name))
        Checksums.verify!(bin, name, expected)
        warn ' done (SHA256 verified).'
      else
        sums = File.join(dir, 'SHA256SUMS')
        RuntimeManager.download("#{release_base(version)}/SHA256SUMS", sums)
        verify_checksum!(bin, name, File.read(sums))
        warn ' done.'
        warn "Warning: prremote #{VERSION} pins no SHA256 for #{name}; checked against the release's SHA256SUMS only."
      end
    end

    def self.verify_checksum!(file, name, sums)
      expected = sums.lines.map(&:split).find { |_sum, n| n == name }&.first
      raise "#{name} is not listed in SHA256SUMS" unless expected
      raise "checksum mismatch for #{name}" unless Digest::SHA256.file(file).hexdigest == expected
    end
  end
end
