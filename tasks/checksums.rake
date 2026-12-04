require 'tmpdir'
require_relative '../lib/prremote/checksums'
require_relative '../lib/prremote/runtime_manager'
require_relative '../lib/prremote/mrbc_fetcher'

# Release-time upkeep of SHA256SUMS (Prremote::Checksums).
module ChecksumTasks
  RM = Prremote::RuntimeManager
  MF = Prremote::MrbcFetcher

  # [[asset name, release URL], ...] this gem must pin: the runtime images of
  # VERSION and the mrbc binaries of MRUBY_VERSION.
  def self.assets
    runtime = RM::BOARDS.map do |b|
      [RM.artifact_filename(Prremote::VERSION, b), RM.release_url(Prremote::VERSION, b)]
    end
    mrbc = MF::PLATFORMS.map do |p|
      name = MF.asset_name(Prremote::MRUBY_VERSION, p)
      [name, "#{MF.release_base(Prremote::MRUBY_VERSION)}/#{name}"]
    end
    runtime + mrbc
  end

  def self.update
    sums = Prremote::Checksums.pinned_sums.dup
    Dir.mktmpdir do |dir|
      release_sums = mrbc_release_sums(dir)
      assets.each do |name, url|
        sum = download_sum(url, File.join(dir, name))
        # The mrbc release publishes its own list; it must agree.
        abort "#{name}: #{sum} differs from the mrbc release's SHA256SUMS" if release_sums.fetch(name, sum) != sum
        puts "#{sum}  #{name}"
        sums[name] = sum
      end
    end
    File.write(Prremote::Checksums::FILE, sums.sort.map { |name, sum| "#{sum}  #{name}\n" }.join)
    puts "Updated #{Prremote::Checksums::FILE}"
  end

  def self.check
    missing = assets.map(&:first).reject { |name| Prremote::Checksums.pinned(name) }
    return puts('SHA256SUMS pins every runtime and mrbc asset.') if missing.empty?

    abort "SHA256SUMS pins nothing for:\n  #{missing.join("\n  ")}\n" \
          'Run `rake checksums:update` after the release is published.'
  end

  def self.mrbc_release_sums(dir)
    path = File.join(dir, 'mrbc-SHA256SUMS')
    RM.download("#{MF.release_base(Prremote::MRUBY_VERSION)}/SHA256SUMS", path)
    Prremote::Checksums.parse(File.read(path))
  end

  def self.download_sum(url, path)
    RM.download(url, path)
    Digest::SHA256.file(path).hexdigest
  end
end

namespace :checksums do
  desc 'Pin the SHA256 of the published runtime-VERSION and mrbc-MRUBY_VERSION assets in SHA256SUMS'
  task(:update) { ChecksumTasks.update }

  desc 'Fail unless SHA256SUMS pins every asset of VERSION and MRUBY_VERSION (run before building the gem)'
  task(:check) { ChecksumTasks.check }
end
