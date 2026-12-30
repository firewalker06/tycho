# frozen_string_literal: true

require "fileutils"
require "tmpdir"

# Each runner owns its children. A suite that starts a nested pool reserves
# its entire allowance before it starts, including during setup and cleanup.
module CiPool
  Job = Data.define(:name, :command, :env, :slots) do
    def initialize(name:, command:, env: {}, slots: 1)
      super(name: name, command: command, env: env, slots: slots)
    end
  end

  def self.workers(value = ENV.fetch("TEST_WORKERS", "1"))
    raise ArgumentError, "TEST_WORKERS must be a positive integer" unless value.match?(/\A[1-9][0-9]*\z/)

    Integer(value, 10)
  end

  def self.evidence_directory(parent, sha, time = Time.now)
    FileUtils.mkdir_p(parent)
    Dir.mktmpdir("#{time.strftime("%Y%m%d-%H%M%S")}-#{sha[0, 7]}-", parent)
  end

  def self.elapsed_report(milliseconds)
    result = milliseconds < 300_000 ? "met" : "missed"
    format("elapsed: %.3f s (target < 300 s %s)", milliseconds / 1000.0, result)
  end

  def self.run(jobs, workers, directory, **spawn_options)
    raise ArgumentError, "Invalid worker allocation" unless jobs.all? { |job| job.slots.between?(1, workers) }
    raise ArgumentError, "Duplicate job name" unless jobs.map(&:name).uniq.size == jobs.size

    FileUtils.mkdir_p(directory)
    pending = jobs.dup
    active = {}
    results = {}
    available = workers
    until pending.empty? && active.empty?
      while (index = pending.index { |job| job.slots <= available })
        job = pending.delete_at(index)
        log = File.join(directory, "#{job.name}.log")
        puts "== #{job.name} started (#{job.slots} slots)"
        $stdout.flush
        begin
          pid = Process.spawn(job.env, *job.command, in: File::NULL, out: log, err: [:child, :out], **spawn_options)
          active[pid] = [job, log, Process.clock_gettime(Process::CLOCK_MONOTONIC)]
          available -= job.slots
        rescue SystemCallError => error
          warn "#{job.name}: #{error.message}"
          results[job.name] = 1
        end
      end
      next if active.empty?

      pid, status = Process.wait2
      job, log, start = active.delete(pid)
      available += job.slots
      results[job.name] = status.exitstatus || 1
      yield job.name, status, log if block_given?
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
      puts "== #{job.name}: exit #{results[job.name]} (#{elapsed.round(2)} s) #{log}"
      warn File.read(log) unless status.success?
      $stdout.flush
    end
    jobs.to_h { |job| [job.name, results.fetch(job.name)] }
  ensure
    active&.each_key do |pid|
      Process.kill("TERM", pid)
    rescue Errno::ESRCH
      # The worker exited before the signal.
    end
    active&.each_key do |pid|
      Process.wait(pid)
    rescue Errno::ECHILD
      # Already reaped.
    end
  end
end
