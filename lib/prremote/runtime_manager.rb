require 'net/http'
require 'uri'
require 'fileutils'
require_relative 'checksums'
require_relative 'version'

module Prremote
  # PRREMOTE_OFFLINE=1: never download anything (runtime images, mrbc). Only
  # what is already in ~/.prremote/ (e.g. images from `rake cache`) or a local
  # mrbc is used.
  def self.offline?
    %w[1 true yes].include?(ENV.fetch('PRREMOTE_OFFLINE', '').strip.downcase)
  end

  module RuntimeManager
    BOARDS = %w[pico picow pico2 esp32 esp32c6].freeze
    ESP32_BOARDS = %w[esp32 esp32c6].freeze

    # Pico boards ship as UF2 (copied to the BOOTSEL drive); ESP32 family ships
    # as a single merged .bin (bootloader + partition table + app) flashed at
    # 0x0 with esptool.
    def self.artifact_filename(version, board)
      ext = ESP32_BOARDS.include?(board) ? 'bin' : 'uf2'
      "prremote-#{board}-runtime-#{version}.#{ext}"
    end

    def self.release_url(version, board)
      "https://github.com/lumbermill/prremote/releases/download/runtime-#{version}/#{artifact_filename(version, board)}"
    end

    def self.cache_dir
      File.join(Dir.home, '.prremote', 'runtime')
    end

    def self.cached_path(version, board)
      File.join(cache_dir, artifact_filename(version, board))
    end

    def self.fetch(version, board)
      path = cached_path(version, board)
      return path if File.exist?(path)
      raise offline_message(version, board) if Prremote.offline?

      FileUtils.mkdir_p(cache_dir)
      name = artifact_filename(version, board)
      $stderr.print "Downloading #{name}..."
      $stderr.flush
      download_verified(release_url(version, board), path, name)
      path
    end

    # Downloads next to dest, checks the SHA256 pinned in the gem and only then
    # moves it into place, so a bad download never lands in the cache.
    def self.download_verified(url, dest, name)
      part = "#{dest}.part"
      download(url, part)
      expected = Checksums.pinned(name)
      if expected
        Checksums.verify!(part, name, expected)
        warn ' done (SHA256 verified).'
      else
        warn ' done.'
        warn "Warning: prremote #{VERSION} pins no SHA256 for #{name}; it was not verified."
      end
      FileUtils.mv(part, dest)
    ensure
      FileUtils.rm_f(part)
    end

    def self.offline_message(version, board)
      "PRREMOTE_OFFLINE is set and #{cached_path(version, board)} does not exist.\n" \
        'Build the runtime and cache it with `cd runtime && rake cache` (see README "Using prremote without ' \
        'downloads"), or unset PRREMOTE_OFFLINE.'
    end

    def self.download(url, dest, redirects = 5)
      raise 'Too many redirects' if redirects.zero?

      uri = URI.parse(url)
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https') do |http|
        http.request(Net::HTTP::Get.new(uri))
      end

      case response
      when Net::HTTPRedirection
        download(response['Location'], dest, redirects - 1)
      when Net::HTTPSuccess
        File.binwrite(dest, response.body)
      else
        FileUtils.rm_f(dest)
        raise "Download failed: #{response.code} #{response.message}"
      end
    end
  end
end
