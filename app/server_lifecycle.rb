# frozen_string_literal: true

require "securerandom"
require_relative "runtime_config"

class TnextServerLifecycle
  attr_reader :pending

  def initialize(command, restart_enabled, updater, version)
    @command = command
    @restart_enabled = restart_enabled
    @updater = updater
    @version = TnextRuntimeConfig.version(version)
    @instance = SecureRandom.hex(12)
    @pending = false
  end

  def metadata
    { "version" => @version, "instance" => @instance, "restartable" => @restart_enabled,
      "update" => { "available" => @restart_enabled && updater_available? } }
  end

  def request(action, instance = nil)
    if instance && instance != @instance
      raise TnextConnectedServers::Error.new(409, "The host has changed. Reconnect before restarting.")
    end
    unless @restart_enabled && (action == "restart" || updater_available?)
      raise TnextConnectedServers::Error.new(409, "#{action.capitalize} is unavailable on this host.")
    end
    run_updater if action == "update"
    @pending = true
    { "restarting" => true }
  end

  def replace(port)
    ENV["TYCHO_PORT"] = port.to_s
    Process.spawn(*@command, in: File::NULL)
  end

  private

  def updater_available?
    !@updater.empty? && File.expand_path(@updater) == @updater && File.file?(@updater) && File.executable?(@updater)
  end

  def run_updater
    reader, writer = IO.pipe
    child = Process.spawn(@updater, in: File::NULL, out: writer, err: File::NULL)
    writer.close
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
    begin
      loop do
        left = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        if left <= 0 || !IO.select([reader], nil, nil, left)
          raise TnextConnectedServers::Error.new(504, "The configured updater timed out.")
        end

        reader.readpartial(4096)
      end
    rescue EOFError
      status = Process.waitpid2(child)[1]
      child = nil
      raise TnextConnectedServers::Error.new(502, "The configured updater failed.") unless status.success?
    end
  rescue SystemCallError
    raise TnextConnectedServers::Error.new(502, "Could not start the configured updater.")
  ensure
    reader.close if reader && !reader.closed?
    writer.close if writer && !writer.closed?
    if child
      begin
        Process.kill("KILL", child)
        Process.waitpid(child)
      rescue Errno::ESRCH, Errno::ECHILD
        nil
      end
    end
  end
end
