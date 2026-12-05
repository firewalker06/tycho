# frozen_string_literal: true

require "socket"
require_relative "test_process_session"

class TestWorkerSupervisor
  TERM_SECONDS = 2
  REAP_SECONDS = 2
  POLL_SECONDS = 0.02

  Worker = Struct.new(:lane, :socket, :started, keyword_init: true)

  attr_reader :interruption

  def initialize
    @workers = {}
  end

  def with_signals
    previous = %w[INT TERM].to_h do |name|
      [name, Signal.trap(name) { @interruption ||= Signal.list.fetch(name) }]
    end
    yield
  ensure
    previous&.each { |name, handler| Signal.trap(name, handler) }
  end

  def run(lanes)
    lanes.each do |lane, commands|
      break if interruption

      start(lane) { |control| yield lane, commands, control }
    end

    first_failure = 0
    until @workers.empty? || interruption
      ready = IO.select(@workers.values.map(&:socket), nil, nil, POLL_SECONDS)
      next unless ready

      failure = exited_worker_status
      return failure if failure

      ready_sockets = ready.first.to_h { |socket| [socket, true] }
      events = @workers.filter_map do |pid, worker|
        next unless ready_sockets.key?(worker.socket)

        message = worker.socket.read_nonblock(1, exception: false)
        [pid, message] unless message == :wait_readable
      end
      requests, terminal = events.partition { |_, message| message == "r" }

      terminal.sort_by { |_, message| message == "d" ? 1 : 0 }.each do |pid, message|
        break if interruption

        worker = @workers.fetch(pid)
        receipt = message == "d" ? worker.socket.read(1)&.getbyte(0) : nil
        stop_admissions if receipt.nil?
        status = finish(pid, cancel: receipt.nil?)
        code = record(pid, worker, status)
        if receipt.nil? || code != receipt
          stop_admissions
          warn "[#{worker.lane}] exited without a valid completion receipt"
          return interruption ? 128 + interruption : (code.zero? ? 1 : code)
        end
        first_failure = code if first_failure.zero?
      end

      requests.each do |pid, _|
        break if interruption

        failure = authorize(pid, @workers.fetch(pid))
        return failure if failure
      end
    end

    interruption ? 128 + interruption : first_failure
  ensure
    stop
  end

  def self.permit?(control)
    control.write("r")
    control.read(1) == "." && !IO.select([control], nil, nil, 0)
  rescue Errno::EPIPE, Errno::ECONNRESET
    false
  end

  private

  def start(lane)
    parent, child = Socket.pair(:UNIX, :STREAM, 0)
    pid = nil
    Thread.handle_interrupt(Exception => :never) do
      pid = fork do
        Thread.handle_interrupt(Exception => :immediate) do
          parent.close
          @workers.each_value { |worker| worker.socket.close }
          %w[INT TERM].each { |name| Signal.trap(name, "DEFAULT") }
          exit! 1 unless child.read(1) == "."

          Process.setsid
          status = yield child
          child.write("d" + [status].pack("C"))
          child.read
          exit! status
        end
      rescue StandardError => error
        warn "[#{lane}] #{error.full_message(highlight: false)}"
        exit! 1
      end
      @workers[pid] = Worker.new(lane: lane, socket: parent, started: monotonic)
      child.close
      parent.write(".") unless interruption
    end
  ensure
    child&.close unless child&.closed?
    parent&.close unless pid
  end

  def authorize(pid, worker)
    failure = exited_worker_status
    return failure if failure

    unless TestProcessSession.members(pid).empty?
      warn "[#{worker.lane}] cleaning up fixture processes after a command"
      drain_session(pid)
    end
    failure = exited_worker_status
    return failure if failure

    worker.socket.write(".") unless interruption
    nil
  rescue Errno::EPIPE, Errno::ECONNRESET
    exited_worker_status
  end

  def exited_worker_status
    pid = @workers.keys.find { |id| !TestProcessSession.leader_running?(id) }
    return unless pid

    stop_admissions
    worker = @workers.fetch(pid)
    status = finish(pid, cancel: false)
    code = record(pid, worker, status)
    warn "[#{worker.lane}] exited without completing the worker protocol"
    interruption ? 128 + interruption : (code.zero? ? 1 : code)
  end

  def stop_admissions
    @workers.each_value { |worker| stop_scheduling(worker) }
  end

  def stop
    stop_admissions
    @workers.keys.each do |pid|
      worker = @workers.fetch(pid)
      status = finish(pid, cancel: true)
      record(pid, worker, status)
    rescue StandardError => error
      warn "[#{worker.lane}] shutdown could not be verified: #{error.message}"
    end
  end

  def finish(pid, cancel:)
    worker = @workers.fetch(pid)
    stop_scheduling(worker)
    if cancel
      signal_child(pid, "TERM")
      TestProcessSession.signal_members(pid, "TERM")
    end

    unless wait_until(TERM_SECONDS) { !TestProcessSession.leader_running?(pid) }
      signal_child(pid, "KILL")
      unless wait_until(REAP_SECONDS) { !TestProcessSession.leader_running?(pid) }
        raise "owned test child #{pid} did not stop"
      end
    end
    drain_session(pid)
    wait_until(REAP_SECONDS) { reap(pid) } || raise("could not reap owned test child #{pid}")
  end

  def drain_session(pid)
    TestProcessSession.signal_members(pid, "TERM")
    return if wait_until(TERM_SECONDS) { TestProcessSession.members(pid).empty? }

    return if wait_until(REAP_SECONDS) do
      TestProcessSession.signal_members(pid, "KILL")
      TestProcessSession.members(pid).empty?
    end

    raise "processes in the owned test session #{pid} are still active"
  end

  def reap(pid)
    Thread.handle_interrupt(Exception => :never) do
      status = Process.waitpid2(pid, Process::WNOHANG)&.last
      @workers.delete(pid).socket.close if status
      status
    rescue Errno::ECHILD
      @workers.delete(pid).socket.close
      raise
    end
  end

  def stop_scheduling(worker)
    worker.socket.shutdown(Socket::SHUT_WR)
  rescue Errno::ENOTCONN
    nil
  end

  def signal_child(pid, signal)
    Process.kill(signal, pid)
  rescue Errno::ESRCH
    nil
  end

  def wait_until(seconds)
    deadline = monotonic + seconds
    loop do
      value = yield
      return value if value
      return if monotonic >= deadline

      sleep POLL_SECONDS
    end
  end

  def monotonic
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def record(pid, worker, status)
    code = status.exitstatus || 128 + status.termsig
    elapsed = monotonic - worker.started
    warn "[#{worker.lane}] #{status}" unless status.success?
    TestTiming.record({
      type: worker.lane == "preflight" ? "lane" : "worker",
      lane: worker.lane, pid: pid, wall_time_seconds: elapsed, monotonic_elapsed_seconds: elapsed,
      exit_status: code, signal: status.termsig
    })
    code
  end
end
