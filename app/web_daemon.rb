# frozen_string_literal: true

require "securerandom"
require_relative "child_wait"
require_relative "process_group"
require_relative "runtime_config"

module TnextWebDaemon
  def self.ready_path(state_dir, generation)
    raise ArgumentError unless generation.match?(/\A[0-9a-f]{32}\z/)

    File.join(state_dir, ".server-#{generation}.ready")
  end

  def self.start(state_dir, command)
    generation = SecureRandom.hex(16)
    ready = ready_path(state_dir, generation)
    log = File.join(state_dir, "server.log")
    if File.symlink?(log) || (File.exist?(log) && !File.file?(log))
      raise TnextRuntimeConfig::Error, "Invalid server log: #{log}"
    end

    ENV["TYCHO_ALLOW_RESTART"] = "1" unless ENV["TYCHO_ALLOW_RESTART"]
    pid = File.open(log, File::WRONLY | File::APPEND | File::CREAT, 0o600) do |output|
      TnextProcessGroup.spawn(command + ["--web-daemon", generation], output, output)
    end
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 30
    # Only this child can announce its bound port, even if another host is already listening.
    until File.file?(ready)
      unless TnextChildWait.poll(pid).nil?
        pid = nil
        raise TnextRuntimeConfig::Error, "Server startup failed. Check #{log}"
      end
      if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        raise TnextRuntimeConfig::Error, "Server startup timed out. Check #{log}"
      end
      sleep 0.05
    end
    puts File.read(ready)
    puts "Server PID: #{pid}"
    puts "Server log: #{log}"
    pid = nil
    nil
  rescue Errno::ECHILD
    pid = nil
    raise TnextRuntimeConfig::Error, "Server startup failed. Check #{log}"
  rescue SystemCallError, IOError => error
    raise TnextRuntimeConfig::Error, "Could not start the server: #{error.message}"
  ensure
    if pid
      begin
        Process.kill("KILL", pid)
      rescue Errno::ESRCH
        nil
      end
      Process.waitpid(pid)
    end
    File.unlink(ready) if ready && File.file?(ready)
  end
end
