# frozen_string_literal: true

require "json"
require "securerandom"

# CRuby only. Target individual methods so even an active capture avoids a
# global call trace. Never inspect locals, arguments or exception messages.
class TnextServerProfiler
  INTERVAL = 0.01
  MAX_EVENTS = 50_000
  ROUTES = {
    "/" => "root", "/agents" => "agents", "/agents/archived" => "archive",
    "/live" => "live", "/live/ticket" => "ticket"
  }.freeze

  def self.start(directory, seconds)
    abort "TYCHO_PROFILE_SECONDS must be an integer from 0 to 300" unless seconds.match?(/\A[1-9]\d{0,2}\z/) && seconds.to_i <= 300

    path = File.join(directory, "server-profile-#{Process.pid}-#{SecureRandom.hex(6)}.jsonl")
    file = File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600)
    file.sync = true
    new(file, seconds.to_i).start
    warn "Server profile: #{path}"
  rescue SystemCallError, IOError
    file&.close
    abort "Cannot create the server profile in the state directory"
  end

  def initialize(file, seconds)
    @file = file
    @seconds = seconds
    @thread = Thread.current
    @lock = Mutex.new
    @traces = []
    @phases = []
    @events = 0
    @loop = 1
    @request = 0
    @files = Dir.glob(File.join(__dir__, "*.rb")).to_h { |path| [path, File.basename(path)] }
    @files.delete(__FILE__)
  end

  def start
    @start = clock
    @deadline = @start + @seconds
    write(event: "start", unix_ms: (Time.now.to_f * 1000).round, seconds: @seconds, interval_ms: INTERVAL * 1000)
    return if @file.closed?

    trace(TnextHost.method(:check_queues), "queue")
    trace(TnextPush.instance_method(:poll), "push")
    trace(TnextConnectedServers.instance_method(:tick), "peers")
    trace(TnextLiveUpdates.instance_method(:wait), "wait")
    trace(TnextLiveUpdates.instance_method(:sample), "refresh")
    trace(TnextHost.method(:serve), "http")
    hook(TnextHost.method(:read_request), :return) do |event|
      request = event.return_value
      @phases.last[:route] = route(request.path) if request.is_a?(TnextHost::Request)
    end
    at_exit { stop("exit") }
    Thread.new { sample }
  end

  private

  def clock
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def ms(time)
    ((time - @start) * 1000).round(3)
  end

  def route(path)
    ROUTES.fetch(path) do
      if path.match?(%r{\A/agents/[^/]+/?\z})
        "agent"
      elsif path.start_with?("/ui/fragments/")
        "fragment"
      else
        "other"
      end
    end
  end

  def hook(method, *events)
    trace = TracePoint.new(*events) do |event|
      @lock.synchronize do
        next if finished?

        yield event
      end
    end
    @traces << trace
    trace.enable(target: method, target_thread: @thread)
  end

  def trace(method, name)
    hook(method, :call, :return) do |event|
      now = clock
      if event.event == :call
        phase = {phase: name, start_ms: ms(now), loop: @loop}
        if name == "http"
          @request += 1
          phase[:request] = @request
        end
        @phases << phase
      else
        phase = @phases.pop
        write(**phase, event: "phase", end_ms: ms(now))
        @loop += 1 if name == "http" || (name == "wait" && !event.return_value)
      end
    end
  end

  def sample
    loop do
      sleep INTERVAL
      @lock.synchronize do
        next if finished?

        phase = @phases.last
        next unless phase

        sites = @thread.backtrace_locations(0, 24).filter_map do |frame|
          file = @files[frame.absolute_path]
          "#{file}:#{frame.lineno}" if file
        end
        write(**phase, event: "sample", ms: ms(clock), sites: sites)
      end
      break if @file.closed?
    end
  end

  def finished?
    return true if @file.closed?
    return false if clock < @deadline && @events < MAX_EVENTS

    finish(@events >= MAX_EVENTS ? "limit" : "timeout")
    true
  end

  def stop(reason)
    @lock.synchronize { finish(reason) unless @file.closed? }
  end

  def finish(reason)
    @traces.each(&:disable)
    write(event: "stop", reason: reason, ms: ms(clock), unfinished: @phases)
    @file.close unless @file.closed?
  end

  def write(**event)
    @file.puts(JSON.generate(event))
    @events += 1
  rescue SystemCallError, IOError
    @traces.each(&:disable)
    @file.close
    warn "Server profile stopped after a write error"
  end
end
