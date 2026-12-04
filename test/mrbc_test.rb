require_relative 'test_helper'
require 'tmpdir'

class MrbcTest < Minitest::Test
  Mrbc = Prremote::Mrbc
  Fetcher = Prremote::MrbcFetcher

  def setup
    Mrbc.reset!
    @saved_mrbc = ENV.delete('MRBC')
    @saved_offline = ENV.delete('PRREMOTE_OFFLINE')
  end

  def teardown
    Mrbc.reset!
    ENV['MRBC'] = @saved_mrbc if @saved_mrbc
    ENV['PRREMOTE_OFFLINE'] = @saved_offline if @saved_offline
  end

  # --- header --------------------------------------------------------------

  def test_rite_version_reads_the_header
    assert_equal '0400', Mrbc.rite_version("RITE0400\x00\x00\x00\x2a".b)
  end

  def test_rite_version_rejects_non_mrb
    assert_nil Mrbc.rite_version('RIT'.b)
    assert_nil Mrbc.rite_version('MRUB0400xxxx'.b)
  end

  def test_check_header_accepts_the_runtime_version
    Mrbc.stub(:bin, '/x/mrbc') { Mrbc.check_header!('RITE0400xxxx'.b) }
  end

  def test_check_header_rejects_another_version
    err = assert_raises(RuntimeError) do
      Mrbc.stub(:bin, '/x/mrbc') { Mrbc.check_header!('RITE0300xxxx'.b) }
    end
    assert_match(/wrote bytecode version 0300, but the runtime loads 0400/, err.message)
  end

  # The gem's constant must match what the runtime's mruby/c accepts. Needs the
  # runtime/mrubyc submodule; CI's mrbc job checks the same with a real mrbc.
  def test_rite_version_matches_runtime_mrubyc
    load_c = File.expand_path('../runtime/mrubyc/src/load.c', __dir__)
    skip 'runtime/mrubyc not checked out' unless File.exist?(load_c)

    assert_equal File.read(load_c)[/RITE_VERSION\[4\]\s*=\s*"(\d{4})"/, 1], Mrbc::RITE_VERSION
  end

  # --- fetcher ---------------------------------------------------------------

  def test_platform_names
    assert_equal 'arm64-darwin', Fetcher.platform('darwin25', 'arm64')
    assert_equal 'x86_64-darwin', Fetcher.platform('darwin25', 'x86_64')
    assert_equal 'x86_64-linux', Fetcher.platform('linux-gnu', 'x86_64')
    assert_equal 'aarch64-linux', Fetcher.platform('linux-gnu', 'aarch64')
    assert_nil Fetcher.platform('mingw32', 'x86_64')
    assert_nil Fetcher.platform('linux-gnu', 'riscv64')
  end

  def test_release_url_is_per_mruby_version
    assert_equal 'mrbc-4.0.0-arm64-darwin', Fetcher.asset_name('4.0.0', 'arm64-darwin')
    assert_equal 'https://github.com/lumbermill/prremote/releases/download/mrbc-4.0.0',
                 Fetcher.release_base('4.0.0')
  end

  def test_mruby_version_is_pinned
    assert_match(/\A\d+\.\d+\.\d+\z/, Prremote::MRUBY_VERSION)
  end

  def test_verify_checksum
    Dir.mktmpdir do |dir|
      file = File.join(dir, 'mrbc-4.0.0-arm64-darwin')
      File.write(file, 'binary')
      sum = Digest::SHA256.hexdigest('binary')
      Fetcher.verify_checksum!(file, 'mrbc-4.0.0-arm64-darwin', "#{sum}  mrbc-4.0.0-arm64-darwin\n")
      name = 'mrbc-4.0.0-arm64-darwin'
      assert_raises(RuntimeError) { Fetcher.verify_checksum!(file, name, "#{'0' * 64}  #{name}\n") }
      assert_raises(RuntimeError) { Fetcher.verify_checksum!(file, name, "#{sum}  other\n") }
    end
  end

  # --- lookup order -----------------------------------------------------------

  def test_mrbc_env_wins
    Dir.mktmpdir do |dir|
      mine = exe(dir, 'mine')
      ENV['MRBC'] = mine
      Fetcher.stub(:fetch, ->(*) { flunk 'should not download' }) do
        assert_equal [mine, 'MRBC'], Mrbc.resolve
      end
    end
  end

  def test_cached_download_is_used_without_network
    Dir.mktmpdir do |dir|
      cached = exe(dir, 'mrbc-4.0.0-arm64-darwin')
      Fetcher.stub(:cached_path, cached) do
        Fetcher.stub(:fetch, ->(*) { flunk 'should not download' }) do
          assert_equal [cached, 'cached'], Mrbc.resolve
        end
      end
    end
  end

  def test_downloads_when_not_cached
    Fetcher.stub(:cached_path, '/nonexistent/mrbc') do
      Fetcher.stub(:fetch, '/cache/mrbc') do
        assert_equal ['/cache/mrbc', 'downloaded'], Mrbc.resolve
      end
    end
  end

  def test_falls_back_to_a_compatible_local_mrbc
    Fetcher.stub(:cached_path, nil) do
      Fetcher.stub(:platform, nil) do
        Fetcher.stub(:fetch, ->(*) { raise 'offline' }) do
          Mrbc.stub(:local_candidates, %w[/old/mrbc /new/mrbc]) do
            Mrbc.stub(:rite_version_of, ->(c) { c == '/new/mrbc' ? '0400' : '0300' }) do
              assert_equal ['/new/mrbc', 'local'], Mrbc.resolve
            end
          end
        end
      end
    end
  end

  def test_error_lists_incompatible_local_mrbc
    Fetcher.stub(:cached_path, nil) do
      Fetcher.stub(:platform, nil) do
        Fetcher.stub(:fetch, ->(*) { raise 'offline' }) do
          Mrbc.stub(:local_candidates, %w[/old/mrbc]) do
            Mrbc.stub(:rite_version_of, '0300') do
              err = assert_raises(RuntimeError) { Mrbc.resolve }
              assert_match(/offline/, err.message)
              assert_match(%r{/old/mrbc \(bytecode 0300\)}, err.message)
            end
          end
        end
      end
    end
  end

  private

  def exe(dir, name)
    path = File.join(dir, name)
    File.write(path, "#!/bin/sh\n")
    File.chmod(0o755, path)
    path
  end
end
