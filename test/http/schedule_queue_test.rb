# frozen_string_literal: true

require_relative "../support/lifecycle_host"
require_relative "../support/assertions"
include Assertions

class ScheduleQueueHost < LifecycleHost
  SAVED = %w[status paused_at stopped_reason next_due_at last_target_key last_run_id last_status last_resume_reason
    run_count skip_count].freeze

  def initialize(root, command)
    super(root, command.first)
    @command = command
    @env["TYCHO_SCHEDULE_CLOCK_FILE"] = (@root / "clock").to_s
    clock("2031-03-10T10:00:00Z")
  end

  def clock(time)
    (@root / "clock-next").write("#{time}\n")
    File.rename(@root / "clock-next", @root / "clock")
  end

  def schedule(key)
    api("/schedules/#{key}").fetch("schedule").slice(*SAVED)
  end

  def queue(agent)
    api("/agents/#{agent}/prompt-queue").fetch("prompt_queue")
  end

  def waiting(agent)
    queue(agent).fetch("entries").map { |entry| entry["id"] }
  end

  # The daemon settles schedules and runs due work once at startup, then waits for the interval.
  def tick
    pid = api("/schedules/daemon/start", {interval: 60}, status: 202).fetch("pid")
    result = wait_for("daemon tick") do
      daemon = api("/schedules").fetch("daemon")
      daemon["last_result"] if daemon["pid"] == pid
    end
    api("/schedules/daemon/stop", {}, status: 202)
    result
  end

  # Leaves a schedule whose session was stopped with two messages in its queue.
  def stopped_session(key)
    target = create("Restricted session", sandbox_mode: "read-only")["key"] if key == "paused-queue"
    api("/schedules", {key: key, name: key, project_key: "atlas", agent: "codex", cron: "* * * * *", timezone: "UTC",
      agent_key: target, message: "Occurrence of #{key} [stop]"}, status: 201)
    count = launches.size
    agent = api("/schedules/#{key}/run", {client_request_id: "client-run-#{key}"}).dig("agent", "key")
    wait_for("scheduled provider") { launches.size == count + 1 }
    equal(target ? ["read-only", false] : [nil, true], launches.last.values_at("sandbox", "full_access"))
    entries = %w[First Second].map do |label|
      api("/agents/#{agent}/messages", {prompt: "#{label} message for #{key}", start: false}, status: 202).dig("queue_entry", "id")
    end
    api("/agents/#{agent}/stop", {})
    terminal(agent, 1, "stopped")
    equal(["stopped", 1], schedule(key).values_at("status", "run_count"))
    [agent, entries]
  end

  # Next holds a stopped session's queue for any schedule status. Tycho runs the second message
  # by itself when the schedule is stopped, and keeps it queued when the schedule is paused.
  def check(status, minute)
    key = "#{status}-queue"
    agent, (first, second) = stopped_session(key)
    api("/schedules/#{key}/pause", {}) if status == "paused"
    before = schedule(key)
    equal(status, before["status"])
    count = launches.size

    clock("2031-03-10T10:#{minute}:00Z")
    equal([0, 0, 0], tick.values_at("started", "skipped", "queued"))
    equal([[first, second], count], [waiting(agent), launches.size])

    reply = api("/agents/#{agent}/prompt-queue/process", {entry_ids: [first], expected_entry_ids: [first, second]})
    equal(["started", [first]], reply.values_at("status", "processed_entry_ids"))
    terminal(agent, 2)
    equal([0, 0, 0], tick.values_at("started", "skipped", "queued"))
    3.times { agent(agent) }
    equal([[second], "stopped"], [waiting(agent), queue(agent).dig("processing", "state")])
    equal(2, agent(agent)["run_count"])
    prompts = launches.drop(count).map { |row| row["prompt"] }
    equal(1, prompts.size)
    assert(prompts.first.include?("First message for #{key}"))
    assert(!prompts.first.include?("Second message") && !prompts.first.include?("Occurrence of"))

    api("/agents/#{agent}/prompt-queue/process", {entry_ids: [second], expected_entry_ids: [second]})
    terminal(agent, 3)
    tick
    equal([[], count + 2], [waiting(agent), launches.size])
    assert(launches.last["prompt"].include?("Second message for #{key}"))
    equal(before, schedule(key))
    launches.drop(count).each do |launch|
      equal(status == "paused" ? [false, ['sandbox_mode="read-only"']] : [true, []], launch.values_at("full_access", "config"))
    end
  end
end

ARGV.shift if ARGV.first == "--"
abort "Supply a host command" if ARGV.empty?
trap("TERM") { exit 143 }
Dir.mktmpdir("tnext-schedule-queue-") do |root|
  ScheduleQueueHost.open(root, ARGV) do |host|
    host.start
    host.check("paused", 10)
    host.check("stopped", 20)
  end
end
puts "Manual queue processing on paused and stopped schedules passed."
