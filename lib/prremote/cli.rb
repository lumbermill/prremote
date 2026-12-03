require 'thor'
require 'rubyserial'
require_relative 'version'
require_relative 'detector'
require_relative 'mrbc'
require_relative 'esp_flasher'
require_relative 'runtime_manager'
require_relative 'commands/install'
require_relative 'commands/deploy'
require_relative 'commands/undeploy'
require_relative 'commands/ls'
require_relative 'commands/run'
require_relative 'commands/eval_cmd'
require_relative 'commands/watch'

module Prremote
  class CLI < Thor
    class_option :port, aliases: '-p', desc: 'Serial port (default: auto-detect)'
    class_option :baud, type: :numeric, default: 115_200, desc: 'Baud rate'

    def self.exit_on_failure?
      true
    end

    remove_command :tree

    desc 'install', 'Flash prremote runtime firmware to a supported board'
    option :version, type: :string, desc: "Firmware version to install (default: #{VERSION})"
    option :board, aliases: '-b', type: :string,
                   desc: "Board type: #{Commands::Install.board_names.join(', ')}"
    option :verbose, aliases: '-V', type: :boolean, default: false,
                     desc: 'Print step-by-step flash diagnostics'
    def install
      version = options[:version] || VERSION
      board = options[:board]

      unless board
        puts "Specify a board with --board / -b. Supported boards:"
        Commands::Install.board_names.each { |b| puts "  #{b}" }
        puts
        puts "Example: prremote install -b esp32c6"
        return
      end

      unless Commands::Install.board_names.include?(board)
        raise Thor::Error, "Unknown board '#{board}'. Supported boards: #{Commands::Install.board_names.join(', ')}"
      end

      Commands::Install.new(version: version, board: board, port: options[:port],
                            verbose: options[:verbose]).call
    rescue StandardError => e
      raise Thor::Error, e.message
    end

    desc 'run FILE [FILE ...]', 'Compile and run Ruby scripts on the device (one-shot)'
    def run_script(*files)
      raise Thor::Error, 'At least one file is required.' if files.empty?

      port = resolve_port
      Commands::Run.new(port: port, baud: options[:baud]).call(*files)
    rescue StandardError => e
      raise Thor::Error, e.message
    end
    map 'run' => :run_script

    desc 'deploy FILE [FILE ...]', 'Compile and save Ruby scripts to flash (auto-runs on boot)'
    def deploy(*files)
      raise Thor::Error, 'At least one file is required.' if files.empty?

      port = resolve_port
      Commands::Deploy.new(port: port, baud: options[:baud]).call(*files)
    rescue StandardError => e
      raise Thor::Error, e.message
    end

    desc 'ls', 'Show the script deployed to flash (use `reset` first if a script is running)'
    def ls
      port = resolve_port
      Commands::Ls.new(port: port, baud: options[:baud]).call
    rescue StandardError => e
      raise Thor::Error, e.message
    end

    desc 'undeploy', 'Erase the deployed script from flash (disables auto-run on boot)'
    def undeploy
      port = resolve_port
      Commands::Undeploy.new(port: port, baud: options[:baud]).call
    rescue StandardError => e
      raise Thor::Error, e.message
    end

    desc 'eval EXPR', 'Compile and run a one-liner Ruby expression on the device'
    def eval(expr)
      port = resolve_port
      Commands::EvalCmd.new(port: port, baud: options[:baud]).call(expr)
    rescue StandardError => e
      raise Thor::Error, e.message
    end

    desc 'watch FILE [FILE ...]', 'Watch Ruby files for changes and re-run on the device automatically'
    def watch(*files)
      raise Thor::Error, 'At least one file is required.' if files.empty?

      port = resolve_port
      Commands::Watch.new(port: port, baud: options[:baud]).call(*files)
    rescue StandardError => e
      raise Thor::Error, e.message
    end

    desc 'list', 'Show available serial devices'
    def list
      devices = Detector.new.list_devices
      if devices.empty?
        puts 'No serial devices found.'
        hint = Detector.no_device_hint
        puts hint if hint
      else
        devices.each { |d| puts "#{d[:port]}  (#{d[:label]})" }
      end
    end

    desc 'reset', 'Send Ctrl+C to interrupt the running program'
    def reset
      port = resolve_port
      serial = Serial.new(port, options[:baud])
      serial.write("\x03")
      sleep 0.1
      puts 'Reset signal sent.'
    rescue StandardError => e
      raise Thor::Error, e.message
    ensure
      serial&.close
    end

    desc 'version', 'Show prremote, mrbc, and device firmware version'
    def version
      puts "prremote: #{VERSION}"
      puts "runtime:  #{fetch_runtime_version}"

      begin
        puts "mrbc:     #{Mrbc.version} (#{Mrbc.source}: #{Mrbc.bin})"
        rite = Mrbc.rite_version_of(Mrbc.bin)
        unless rite == Mrbc::RITE_VERSION
          puts "  ** writes bytecode version #{rite || '?'}, but the runtime loads #{Mrbc::RITE_VERSION} **"
          puts "  Hint: unset MRBC to use mruby #{MRUBY_VERSION}'s mrbc, or point MRBC at a compatible one."
        end
      rescue StandardError => e
        puts "mrbc:     (#{e.message})"
      end
    end

    private

    def fetch_runtime_version # rubocop:disable Metrics/MethodLength,Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
      port = options[:port] || Detector.find_device
      return '(no device connected)' unless port

      serial = Serial.new(port, options[:baud])
      serial.write("\x03")
      buf      = +''
      deadline = Time.now + 5

      loop do
        begin
          buf << (serial.read(256) || '').gsub("\r\n", "\n").gsub("\r", '')
        rescue StandardError
          # Watchdog reboot dropped USB; wait for re-enumeration then reopen.
          begin
            serial.close
          rescue StandardError
            nil
          end
          serial = nil
          reopen_deadline = [deadline, Time.now + 8].min
          loop do
            return '(not responding)' if Time.now > reopen_deadline

            p = options[:port] || Detector.find_device
            if p && File.exist?(p)
              serial = begin
                Serial.new(p, options[:baud])
              rescue StandardError
                nil
              end
              break if serial
            end
            sleep 0.3
          end
          buf = +''
          next
        end

        ready = format_ready(buf, port)
        return ready if ready
        return '(not responding)' if Time.now > deadline

        sleep 0.05
      end
    rescue StandardError => e
      "(#{e.message})"
    ensure
      serial&.close
    end

    # "0.4.1 board=m5stickc_plus (/dev/...)" from a complete READY line, else
    # nil. Runtimes older than board names omit the board= field.
    def format_ready(buf, port)
      m = buf.match(%r{READY prremote-runtime/([\d.]+)(?: board=(\S+))?\s*\n})
      return nil unless m

      board = m[2] ? " board=#{m[2]}" : ''
      "#{m[1]}#{board} (#{port})"
    end

    def resolve_port
      return options[:port] if options[:port]

      port = Detector.find_device
      raise Thor::Error, 'No device found. Use --port to specify one.' unless port

      port
    end
  end
end
