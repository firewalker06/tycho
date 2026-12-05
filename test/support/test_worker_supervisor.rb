# frozen_string_literal: true

require "socket"
require "tempfile"

class TestWorkerSupervisor
  DRAIN_SECONDS = 10
  TERM_SECONDS = 2
  REAP_SECONDS = 2
  POLL_SECONDS = 0.05

  Worker = Struct.new(:lane, :socket, :started, :group, keyword_init: true)
  Result = Struct.new(:exit_status, :complete, :drained, keyword_init: true)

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

  def run(lanes, drain: false)
    lanes.each do |lane, commands|
      break if interruption

      start(lane) { |control| yield lane, commands, control }
    end

    first_failure = 0
    complete = true
    until @workers.empty?
      return stop(drain:) if interruption

      ready = IO.select(@workers.values.map(&:socket), nil, nil, POLL_SECONDS)
      next unless ready

      @workers.keys.each do |pid|
        worker = @workers.fetch(pid)
        next unless ready.first.include?(worker.socket)

        reported = worker.socket.read_nonblock(1, exception: false)
        next if reported == :wait_readable

        receipt = reported&.getbyte(0)
        status, drained = finish(pid, trusted: !receipt.nil?)
        code = record(pid, worker, status)
        if !receipt || !drained || code != receipt
          complete = false
          warn "[#{worker.lane}] exited without a valid completion receipt"
          code = 1 if code.zero?
        end
        first_failure = code if first_failure.zero?
      end
      break unless complete
    end

    Result.new(exit_status: interruption ? 128 + interruption : first_failure,
               complete: complete && !interruption, drained: complete)
  ensure
    stop(drain: false) unless @workers.empty?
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

          status = yield child
          child.write([status].pack("C"))
          child.read
          exit! status
        end
      rescue SignalException => error
        exit! 128 + error.signo
      rescue StandardError => error
        warn "[#{lane}] #{error.full_message(highlight: false)}"
        exit! 1
      end
      @workers[pid] = Worker.new(lane: lane, socket: parent, started: monotonic, group: false)
      child.close
      Process.setpgid(pid, pid)
      @workers.fetch(pid).group = true
      parent.write(".") unless interruption
    end
  ensure
    child&.close unless child&.closed?
    parent&.close unless pid
  end

  def stop(drain:)
    @workers.each_value { |worker| stop_scheduling(worker) }
    until_ready = monotonic + (drain ? DRAIN_SECONDS : 0)
    drained = drain
    @workers.keys.each do |pid|
      worker = @workers.fetch(pid)
      ready = IO.select([worker.socket], nil, nil, [until_ready - monotonic, 0].max)
      reported = ready && worker.socket.read_nonblock(1, exception: false)
      trusted = reported == "\0"
      status, group_drained = finish(pid, trusted: trusted, graceful: true)
      drained &&= trusted && group_drained && status.success?
      record(pid, worker, status)
    rescue StandardError => error
      drained = false
      warn "[#{worker.lane}] shutdown could not be verified: #{error.message}"
    end
    Result.new(exit_status: interruption ? 128 + interruption : 1, complete: false, drained: drained)
  end

  def finish(pid, trusted:, graceful: false)
    worker = @workers.fetch(pid)
    stop_scheduling(worker)
    drained = trusted && !group_members?(pid, worker)
    unless drained
      if graceful
        stop_owned(pid, worker, "TERM")
        wait_until(TERM_SECONDS) { !group_members?(pid, worker, include_leader: true) }
      end
      stop_owned(pid, worker, "KILL")
      unless wait_until(REAP_SECONDS) { !group_members?(pid, worker) }
        raise "processes in the owned group are still active"
      end
    end

    wait_until(REAP_SECONDS) do
      Thread.handle_interrupt(Exception => :never) do
        status = reap(pid)
        return [status, drained] if status
      end
      false
    end
    raise "could not reap owned child within #{REAP_SECONDS} seconds"
  end

  def reap(pid)
    status = Process.waitpid2(pid, Process::WNOHANG)&.last
    retire(pid) if status
    status
  rescue Errno::ECHILD
    retire(pid)
    raise
  end

  def retire(pid)
    @workers.delete(pid).socket.close
  end

  def stop_scheduling(worker)
    worker.socket.shutdown(Socket::SHUT_WR)
  rescue Errno::ENOTCONN
    nil
  end

  def stop_owned(pid, worker, signal)
    Process.kill(signal, worker.group ? -pid : pid)
  rescue Errno::ESRCH
    nil
  end

  def group_members?(pid, worker, include_leader: false)
    return false unless worker.group

    Tempfile.create("tycho-test-processes-") do |snapshot|
      inspector = Process.spawn("/bin/ps", "-axo", "pid=,pgid=,stat=", out: snapshot)
      status = nil
      unless wait_until(REAP_SECONDS) { status = Process.waitpid2(inspector, Process::WNOHANG)&.last }
        Process.kill("KILL", inspector)
        wait_until(REAP_SECONDS) { Process.waitpid2(inspector, Process::WNOHANG) }
        return true
      end
      return true unless status.success?

      snapshot.rewind
      snapshot.each_line.any? do |line|
        member, group, state = line.split
        group == pid.to_s && state && !state.start_with?("Z") && (include_leader || member != pid.to_s)
      end
    end
  rescue SystemCallError
    true
  end

  def wait_until(seconds)
    deadline = monotonic + seconds
    loop do
      return true if yield
      return false if monotonic >= deadline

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
      type: worker.lane.start_with?("worker-") ? "worker" : "lane",
      lane: worker.lane, pid: pid, wall_time_seconds: elapsed, monotonic_elapsed_seconds: elapsed,
      exit_status: code, signal: status.termsig
    })
    code
  end
end
