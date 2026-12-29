# frozen_string_literal: true

require "json"
require "net/http"
require "open3"
require "pathname"
require "rbconfig"
require "securerandom"
require "shellwords"
require "tmpdir"

module TestWait
  def wait_for(label, timeout: 45, interval: 0.025)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      result = yield
      return result if result
      raise "Timed out waiting for #{label}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep interval
    end
  end
end

class IsolatedHost
  include TestWait
  attr_reader :root, :env, :state, :workspace, :host, :origin, :token

  def initialize(root, command)
    @root = Pathname(root).realpath
    @command = command
    @token = SecureRandom.hex(16)
    @sessions = Set.new
    @env = {"PATH" => "/usr/bin:/bin", "TYCHO_PORT" => "0"}
    {"HOME" => "home", "TMPDIR" => "tmp", "TYCHO_STATE_DIR" => "state", "CODEX_HOME" => "codex"}.each do |key, folder|
      (@root / folder).mkdir(0o700)
      @env[key] = (@root / folder).to_s
    end
    @state = @root / "state"
    (@state / "remote-token").write(@token)
  end

  def wrapper(name, *args)
    path = @root / name
    path.write("#!/bin/sh\nexec #{Shellwords.join([RbConfig.ruby, *args])} \"$@\"\n")
    path.chmod(0o700)
    path.to_s
  end

  def start_process(command, directory)
    # Keep workers in a known session even when they change process groups.
    @log = @root / "host.log"
    @offset = @log.size? || 0
    pid = Process.spawn(@env, RbConfig.ruby, "-e", "Process.setsid; exec(*ARGV)", "--", *command,
      chdir: directory, unsetenv_others: true, out: [@log.to_s, "a"], err: [:child, :out])
    @host = Process.detach(pid)
    @sessions.add(pid)
  end

  def start(daemon: false)
    start_process(@command, @root)
    if daemon
      raise "Daemon launcher did not exit" unless @host.join(35)
      raise "Daemon launcher failed: #{@log.read(nil, @offset)}" unless @host.value.success?
    end
    @origin = wait_for("loopback host") do
      log = @log.read(nil, @offset)
      raise "Host exited: #{log}" unless daemon || @host.alive?
      log[%r{http://127\.0\.0\.1:\d+}]
    end
  end

  def stop(signal = "TERM")
    return unless @host&.alive?

    Process.kill(signal, @host.pid)
    return if @host.join(6)

    Process.kill("KILL", @host.pid)
    raise "Host did not exit" unless @host.join(6)
  rescue Errno::ESRCH
    @host.join
  end

  def owns?(pid)
    @sessions.include?(Process.getsid(pid))
  rescue Errno::ESRCH, Errno::EPERM
    false
  end

  def owned_processes
    processes, status = Open3.capture2("/bin/ps", "-ax", "-o", "pid=,stat=")
    raise "Cannot list processes" unless status.success?

    processes.lines.filter_map do |line|
      pid, state = line.split
      pid.to_i if !state.start_with?("Z") && owns?(pid.to_i)
    end
  end

  def drain(timeout)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      pending = owned_processes
      return pending if pending.empty? || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
      sleep 0.025
    end
  end

  def close(failed: false)
    stop
    pending = drain(failed ? 0 : 4)
    return if pending.empty?

    %w[TERM KILL].each do |signal|
      pending.each do |pid|
        Process.kill(signal, pid) if owns?(pid)
      rescue Errno::ESRCH
        next
      end
      pending = drain(2)
      break if pending.empty?
    end
    raise "Fixture processes still running: #{pending}" unless pending.empty?
    raise "Fixture processes needed termination" unless failed
  end

  def self.open(root, *args)
    instance = new(root, *args)
    begin
      yield instance
    ensure
      instance.close(failed: !$!.nil?)
    end
  end

  def response(route, body = nil, method: nil, token: @token, html: false, timeout: 6, origin: nil)
    uri = URI(@origin + route)
    http = Net::HTTP.new(uri.host, uri.port, nil)
    http.open_timeout = http.read_timeout = timeout
    headers = {"Content-Type" => "application/json"}
    headers["Origin"] = origin if origin
    headers["Authorization"] = "Bearer #{token}" if token
    reply = http.send_request(method || (body.nil? ? "GET" : "POST"), uri.request_uri, body&.to_json, headers)
    content = reply.body.to_s.force_encoding("UTF-8")
    [reply.code.to_i, html ? content : JSON.parse(content)]
  rescue SystemCallError, IOError, Timeout::Error => error
    raise "#{route}: #{error}\n#{@log.readlines.last(30).join}"
  end
end
