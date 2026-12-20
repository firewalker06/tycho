# frozen_string_literal: true

require_relative "project_catalog"
require_relative "schedule_store"
require_relative "process_group"
require_relative "agent_run_platform"
require_relative "state_logs"

class TnextScheduleDaemon
  DEFAULT_INTERVAL = 30
  STOP_TIMEOUT = 3.0
  ACTIVE = %w[running stale untracked starting].freeze

  def initialize(state_dir, command)
    @command = command
    @catalog = File.join(state_dir, "catalog.json")
    @state = TnextLocalState.new(state_dir)
    @control_lock = File.join(state_dir, "scheduler-control.lock")
    @worker_lock = File.join(state_dir, "scheduler-worker.lock")
    @log_root = state_dir
    @logs = TnextStateLogs.new(state_dir)
  end

  def status(fallback = { "status" => "stopped" })
    state = read_state
    return fallback if state.empty?

    pid = state["pid"].to_i
    heartbeat = state["heartbeat_at"].to_f
    label = if heartbeat.zero? && state["requested"] && child_alive?(pid)
              "starting"
            elsif worker_locked?
              if heartbeat.zero?
                "untracked"
              elsif Time.now.to_f - heartbeat > [5, state["interval"].to_i * 3].max
                "stale"
              else
                "running"
              end
            else
              "stopped"
            end
    error = state["last_error"]
    if label == "stopped" && state["requested"] && pid.positive? && heartbeat.zero?
      error ||= "Scheduler daemon exited during startup."
    end
    { "status" => label, "pid" => label == "stopped" ? nil : pid,
      "interval" => state["interval"], "dry_run" => state["dry_run"],
      "heartbeat_at" => heartbeat.positive? ? Time.at(heartbeat).utc.iso8601 : nil,
      "last_error" => error, "last_result" => state["last_result"] }
  rescue SystemCallError, IOError, JSON::ParserError
    { "status" => "untracked", "last_error" => "Scheduler daemon status is unavailable." }
  end

  def recover_logs
    TnextAgentRunPlatform.lock(@control_lock, File::LOCK_EX) { collect_logs }
  rescue JSON::ParserError, SystemCallError, IOError
    nil
  end

  def control(action, attrs)
    TnextAgentRunPlatform.lock(@control_lock, File::LOCK_EX) do
      current = status
      if action == "stop"
        running = ACTIVE.include?(current["status"])
        stop_worker if running
        next({ "stopped" => running, "daemon" => status })
      end
      if action == "start" && ACTIVE.include?(current["status"])
        if attrs["ensure_running"] == true && current["status"] == "running"
          next({ "started" => false, "pid" => current["pid"], "daemon" => current })
        end
        raise TnextScheduleStore::Error.new("Scheduler daemon is already #{current["status"]}.", 409)
      end

      interval = Integer((attrs["interval"] || current["interval"] || DEFAULT_INTERVAL).to_s, 10)
      raise ArgumentError unless interval.positive?
      dry_run = attrs.key?("dry_run") ? %w[true yes on 1].include?(attrs["dry_run"].to_s) : current["dry_run"] == true
      stop_worker if action == "restart" && ACTIVE.include?(current["status"])
      start_worker(interval, dry_run, action)
    end
  rescue ArgumentError
    raise TnextScheduleStore::Error.new("Scheduler interval must be a positive integer.")
  rescue SystemCallError, IOError, JSON::ParserError
    raise TnextScheduleStore::Error.new("Could not control the scheduler daemon. Try again.", 409)
  end

  def work(generation, schedules)
    TnextAgentRunPlatform.lock(@worker_lock, File::LOCK_EX) do
      state = read_state
      next unless intended_worker?(state, generation)

      interval = state["interval"].to_i
      dry_run = state["dry_run"] == true
      publish_heartbeat(generation, nil)
      while intended_worker?(read_state, generation)
        error = nil
        result = nil
        begin
          projects = TnextProjectCatalog.work_projects(@catalog)
          result = schedules.tick(projects) unless dry_run
        rescue TnextProjectCatalog::InvalidData
          error = "The project catalog is unavailable."
        rescue TnextScheduleStore::Error => failure
          error = failure.message
        end
        @logs.capture(log_path(generation))
        break unless publish_heartbeat(generation, error, result)

        deadline = monotonic + interval
        while monotonic < deadline && intended_worker?(read_state, generation)
          sleep (deadline - monotonic).clamp(0.001, 0.1)
        end
      end
    end
  rescue SystemCallError, IOError, JSON::ParserError => error
    warn "Scheduler daemon stopped: #{error.class}"
  ensure
    @logs.capture(log_path(generation), finished: true)
  end

  private

  def collect_logs
    state = read_state
    generation = state["generation"]
    pid = state["pid"].to_i
    # Start redirects output before the worker takes its lock. Retain spools
    # with an unknown writer. The worker finalizes its own file on exit.
    finished = pid.positive? && !child_alive?(pid) && !worker_locked?
    Dir.glob(File.join(@log_root, "scheduler-*.log")).each do |path|
      @logs.capture(path, finished: finished && generation && path == log_path(generation))
    rescue SystemCallError, IOError
      next
    end
  end

  def log_path(generation)
    raise IOError, "Invalid scheduler generation" unless generation.match?(/\A[0-9a-f]{32}\z/)

    File.join(@log_root, "scheduler-#{generation}.log")
  end

  def start_worker(interval, dry_run, action)
    collect_logs
    generation = SecureRandom.hex(16)
    state = { "generation" => generation, "requested" => true, "pid" => nil,
              "interval" => interval, "dry_run" => dry_run, "heartbeat_at" => nil }
    write_state(state)
    output = log_path(generation)
    pid = TnextProcessGroup.spawn(@command + ["--schedule-daemon", generation], output, output)
    Process.detach(pid)
    edit_state do |latest|
      latest["pid"] = pid
    end
    # The child reports readiness on its first heartbeat after Start accepts the launch.
    current = status
    if current["status"] == "stopped"
      raise TnextScheduleStore::Error.new("Scheduler daemon exited during startup.", 409)
    end
    { "started" => true, "restarted" => action == "restart", "pid" => pid, "daemon" => current }
  end

  def stop_worker
    edit_state { |state| state["requested"] = false }
    return if wait_until { !worker_locked? }

    raise TnextScheduleStore::Error.new("Scheduler daemon is still stopping. Try again.", 409)
  end

  def publish_heartbeat(generation, error, result = nil)
    updated = false
    edit_state do |state|
      if intended_worker?(state, generation)
        state["pid"] = Process.pid
        state["heartbeat_at"] = Time.now.to_f
        state["last_error"] = error
        state["last_result"] = result if result
        updated = true
      end
    end
    updated
  end

  def intended_worker?(state, generation)
    state["generation"] == generation && state["requested"] == true
  end

  def worker_locked?
    !TnextAgentRunPlatform.lock(@worker_lock, File::LOCK_EX | File::LOCK_NB) { true }
  end

  def child_alive?(pid)
    return false unless pid.positive?

    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  rescue Errno::EPERM
    true
  end

  def wait_until
    deadline = monotonic + STOP_TIMEOUT
    loop do
      return true if yield
      return false if monotonic >= deadline

      sleep 0.03
    end
  end

  def monotonic
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def read_state
    @state.read("scheduler", "daemon") || {}
  end

  def edit_state
    transaction = @state.begin_write
    state = read_state
    yield state
    write_state(state)
    @state.commit_write(transaction)
  ensure
    @state.finish_write(transaction)
  end

  def write_state(state)
    @state.write("scheduler", "daemon", state)
  end
end
