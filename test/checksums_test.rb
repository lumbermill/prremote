require_relative 'test_helper'
require 'tmpdir'

class ChecksumsTest < Minitest::Test
  CS = Prremote::Checksums
  RM = Prremote::RuntimeManager
  MF = Prremote::MrbcFetcher
  NAME = 'prremote-picow-runtime-9.9.9.uf2'.freeze

  def setup
    @saved_offline = ENV.delete('PRREMOTE_OFFLINE')
  end

  def teardown
    ENV.delete('PRREMOTE_OFFLINE')
    ENV['PRREMOTE_OFFLINE'] = @saved_offline if @saved_offline
  end

  # --- the pinned list ---------------------------------------------------------

  def test_parse_reads_sha256sum_format
    sum = 'a' * 64
    sums = CS.parse("#{sum}  foo.uf2\n#{sum.upcase} *bar.bin\n\nnot a line\n")
    assert_equal({ 'foo.uf2' => sum, 'bar.bin' => sum }, sums)
  end

  def test_gem_pins_every_mrbc_of_mruby_version
    MF::PLATFORMS.each do |p|
      assert CS.pinned(MF.asset_name(Prremote::MRUBY_VERSION, p)), "no pin for mrbc #{p}"
    end
  end

  def test_gemspec_ships_the_list
    spec = Gem::Specification.load(File.expand_path('../prremote.gemspec', __dir__))
    assert_includes spec.files, 'SHA256SUMS'
  end

  # --- runtime download ----------------------------------------------------------

  def test_runtime_download_is_verified
    with_runtime_download('uf2 body', pin: Digest::SHA256.hexdigest('uf2 body')) do |path, err|
      assert_equal 'uf2 body', File.read(path)
      assert_match(/SHA256 verified/, err)
    end
  end

  def test_runtime_download_with_wrong_sum_is_discarded
    Dir.mktmpdir do |dir|
      e = assert_raises(RuntimeError) do
        with_runtime_download('tampered', pin: '0' * 64, dir: dir) { flunk 'should not return' }
      end
      assert_match(/SHA256 mismatch for #{Regexp.escape(NAME)}/, e.message)
      assert_empty Dir.children(dir), 'neither the image nor the .part file may stay in the cache'
    end
  end

  def test_unpinned_runtime_download_warns
    with_runtime_download('old image', pin: nil) do |path, err|
      assert File.exist?(path)
      assert_match(/pins no SHA256 for #{Regexp.escape(NAME)}/, err)
    end
  end

  # --- PRREMOTE_OFFLINE ------------------------------------------------------------

  def test_offline_refuses_to_download_the_runtime
    ENV['PRREMOTE_OFFLINE'] = '1'
    Dir.mktmpdir do |dir|
      RM.stub(:cache_dir, dir) do
        RM.stub(:download, ->(*) { flunk 'should not download' }) do
          e = assert_raises(RuntimeError) { RM.fetch('9.9.9', 'picow') }
          assert_match(/PRREMOTE_OFFLINE is set/, e.message)
          assert_match(/rake cache/, e.message)
        end
      end
    end
  end

  def test_offline_still_uses_a_cached_runtime
    ENV['PRREMOTE_OFFLINE'] = 'true'
    Dir.mktmpdir do |dir|
      path = File.join(dir, NAME)
      File.write(path, 'self-built')
      RM.stub(:cache_dir, dir) { assert_equal path, RM.fetch('9.9.9', 'picow') }
    end
  end

  def test_offline_values
    { '1' => true, 'yes' => true, 'TRUE' => true, '0' => false, '' => false }.each do |v, want|
      ENV['PRREMOTE_OFFLINE'] = v
      assert_equal want, Prremote.offline?, "PRREMOTE_OFFLINE=#{v.inspect}"
    end
  end

  def test_offline_skips_the_mrbc_download
    ENV['PRREMOTE_OFFLINE'] = '1'
    saved_mrbc = ENV.delete('MRBC')
    Prremote::Mrbc.reset!
    MF.stub(:cached_path, nil) do
      MF.stub(:fetch, ->(*) { flunk 'should not download' }) do
        Prremote::Mrbc.stub(:local_candidates, []) do
          e = assert_raises(RuntimeError) { Prremote::Mrbc.resolve }
          assert_match(/skipped \(PRREMOTE_OFFLINE is set\)/, e.message)
        end
      end
    end
  ensure
    Prremote::Mrbc.reset!
    ENV['MRBC'] = saved_mrbc if saved_mrbc
  end

  # --- mrbc download ----------------------------------------------------------------

  def test_mrbc_download_uses_the_pinned_sum_not_the_release_list
    name = MF.asset_name('9.9.9', 'arm64-darwin')
    Dir.mktmpdir do |dir|
      dest = File.join(dir, name)
      fake = lambda do |url, path|
        flunk "fetched #{url}: the release's SHA256SUMS must not be needed" if url.end_with?('SHA256SUMS')
        File.write(path, 'mrbc body')
      end
      RM.stub(:download, fake) do
        CS.stub(:pinned, ->(n) { n == name ? Digest::SHA256.hexdigest('mrbc body') : nil }) do
          MF.stub(:cache_dir, dir) do
            _, err = capture_io { MF.download_verified('9.9.9', 'arm64-darwin', dest) }
            assert_match(/SHA256 verified/, err)
          end
        end
      end
      assert File.executable?(dest)
    end
  end

  def test_mrbc_download_with_wrong_pinned_sum_fails
    name = MF.asset_name('9.9.9', 'arm64-darwin')
    Dir.mktmpdir do |dir|
      dest = File.join(dir, name)
      RM.stub(:download, ->(_url, path) { File.write(path, 'tampered') }) do
        CS.stub(:pinned, '0' * 64) do
          MF.stub(:cache_dir, dir) do
            capture_io do
              assert_raises(RuntimeError) { MF.download_verified('9.9.9', 'arm64-darwin', dest) }
            end
          end
        end
      end
      refute File.exist?(dest)
    end
  end

  private

  def with_runtime_download(body, pin:, dir: nil, &block)
    run = lambda do |d|
      RM.stub(:cache_dir, d) do
        RM.stub(:download, ->(_url, path) { File.write(path, body) }) do
          CS.stub(:pinned, ->(n) { n == NAME ? pin : nil }) do
            path = nil
            _, err = capture_io { path = RM.fetch('9.9.9', 'picow') }
            block.call(path, err)
          end
        end
      end
    end
    dir ? run.call(dir) : Dir.mktmpdir(&run)
  end
end
