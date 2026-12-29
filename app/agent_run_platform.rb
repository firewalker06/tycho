# frozen_string_literal: true

require "securerandom"
require_relative "persistence"
require_relative "process_group"

module TnextAgentRunPlatform
  def self.lock(path, flags)
    file = File.open(path, File::RDWR | File::CREAT, 0o600)
    return nil unless file.flock(flags)

    yield file
  ensure
    file.close if file
  end

  def self.replace(path, text)
    staged = "#{path}.#{Process.pid}.#{SecureRandom.hex(8)}.tmp"
    File.open(staged, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
      # Uploads use this path too. Windows text mode would expand LF to CRLF.
      file.binmode
      file.write(text)
      file.flush
      file.fsync
    end
    # Windows can refuse replacement while another process reads the saved file.
    deadline = nil
    begin
      File.rename(staged, path)
    rescue Errno::EACCES
      raise unless TnextProcessGroup.windows?

      deadline ||= Process.clock_gettime(Process::CLOCK_MONOTONIC) + 0.5
      raise if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep 0.01
      retry
    end
    TnextPersistence.sync_directory(File.dirname(path))
  ensure
    File.unlink(staged) if File.exist?(staged)
  end

  def self.start_worker(command, key, run_id, log, lock)
    args = command + ["--agent-run-worker", key, run_id]
    # A claim can be retried with the same run ID and committed log offset.
    pid = File.open(log, File::WRONLY | File::CREAT | File::APPEND, 0o600) do |output|
      output.binmode
      if TnextProcessGroup.windows?
        TnextProcessGroup.spawn(args, output, output)
      elsif RUBY_ENGINE == "spinel"
        spawn_spinel_worker(args, output, lock)
      else
        fd = lock.fileno
        begin
          Process.spawn(*(args + [fd.to_s]), fd => lock, in: File::NULL, out: output, err: output, pgroup: true)
        rescue ArgumentError => error
          raise IOError, error.message
        end
      end
    end
    Process.detach(pid)
    pid
  end

  def self.spawn_spinel_worker(args, output, lock)
    lock.close_on_exec = false
    TnextProcessGroup.spawn(args + [lock.fileno.to_s], output, output)
  ensure
    lock.close_on_exec = true
  end

  def self.with_worker_lock(path, inherited_fd)
    # Keep ownership from spawn through claim. If the child dies first, its
    # descriptor closes and reconciliation can restart the still-pending run.
    if inherited_fd
      file = IO.for_fd(inherited_fd.to_i)
      file.close_on_exec = true
      yield file
    else
      lock(path, File::LOCK_EX) { |existing| yield existing }
    end
  ensure
    file.close if file
  end

  def self.start_provider(command, env, workspace, input, events, errors, lock)
    # Retain the worker's lock in the child until the native session exits.
    lock.close_on_exec = false
    args = env.empty? ? command : [env] + command
    if RUBY_ENGINE == "spinel"
      Process.spawn(*args, chdir: workspace, in: input, out: events, err: errors)
    else
      Process.spawn(*args, chdir: workspace, in: input, out: events, err: errors, close_others: false)
    end
  ensure
    lock.close_on_exec = true
  end

  def self.wait(pid)
    waiter = Process.detach(pid)
    yield until waiter.join(0.05)
    exit_code(waiter.value)
  end

  def self.exit_code(status)
    status.exitstatus || (128 + status.termsig)
  end

  def self.signal_group(signal, pid)
    Process.kill(signal, -pid)
  rescue Errno::ESRCH
    nil
  end
end
