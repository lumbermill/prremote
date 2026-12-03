namespace :mrbc do
  desc 'Check that mrbc ($MRBC, or the one prremote picks), Mrbc::RITE_VERSION and runtime/mrubyc agree on the bytecode version'
  task :check_rite do
    require_relative '../lib/prremote/mrbc'

    load_c = File.expand_path('../runtime/mrubyc/src/load.c', __dir__)
    abort "#{load_c} not found (git submodule update --init runtime/mrubyc)" unless File.exist?(load_c)

    runtime = File.read(load_c)[/RITE_VERSION\[4\]\s*=\s*"(\d{4})"/, 1] ||
              abort("RITE_VERSION not found in #{load_c}")
    bin = ENV['MRBC'] || Prremote::Mrbc.bin
    emitted = Prremote::Mrbc.rite_version_of(bin)
    gem = Prremote::Mrbc::RITE_VERSION

    puts "runtime/mrubyc loads:  #{runtime}"
    puts "Mrbc::RITE_VERSION:    #{gem}"
    puts "mrbc writes:           #{emitted || '?'} (#{bin})"
    abort 'Bytecode versions differ.' unless [gem, emitted].all?(runtime)
    puts 'OK'
  end
end
