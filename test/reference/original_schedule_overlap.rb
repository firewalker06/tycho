# frozen_string_literal: true

require_relative "../support/assertions"
require_relative "../support/original_server"

class ScheduleProbe < IsolatedHost
  include OriginalServer
  include Assertions

  def initialize(root, source, operator)
    super(root, [])
    @operator = operator
    @workspace = @root / "work"
    @workspace.mkdir
    worker = wrapper("schedule-codex", File.expand_path("../fixtures/schedule_codex.rb", __dir__))
    configure_original(RbConfig.ruby, source, worker)
    @env.update("TZ" => "UTC", "TYCHO_DISABLE_SCHEDULE_PROCESS_DETECTION" => "1", "TYCHO_PROCESS_NAME_BOOTSTRAPPED" => "1")
    project = {key: "atlas", name: "Atlas", path: @workspace.to_s, agent: "codex"}
    (@state / "catalog.json").write(JSON.generate(projects: [project]))
  end

  def request(path, body = nil)
    response(path, body, origin: @origin, timeout: 15)
  end

  def launches
    log = @workspace / "launches"
    log.exist? ? log.readlines.map { |line| Integer(line) } : []
  end

  def active_processes(pids)
    pids.select do |pid|
      Process.kill(0, pid)
      true
    rescue Errno::ESRCH
      false
    end
  end

  def agent_row(agent)
    request("/agents/#{agent}").last.fetch("agent")
  end

  def snapshot(key, agent)
    schedule = request("/schedules/#{key}").last.fetch("schedule")
    queue = request("/agents/#{agent}/prompt-queue").last.dig("prompt_queue", "entries")
    active = agent_row(agent)
    pids = launches
    fields = %w[status last_status last_error run_count skip_count next_due_at]
    fields += %w[stopped_reason last_resume_reason session_run_count] if @operator
    counts = fields.to_h { |field| [field, schedule[field]] }
    counts.update("agent_status" => active["status"], "session_id" => active["session_id"]) if @operator
    counts.merge("workspace_launches" => pids.size, "active_processes" => active_processes(pids), "running" => active["running"],
      "queue" => queue.map { |entry| {id: entry.fetch("id"), prompt: entry.fetch("prompt"), source: entry["source"]} })
  end

  def started_payload(reply)
    {agent: reply["agent"].slice("key", "project_key", "running"),
      schedule: reply["schedule"].slice("key", "last_target_key", "last_status", "run_count", "skip_count")}
  end

  def create(key, prompt = "Hold fixture")
    status, reply = request("/schedules", {key: key, name: key, agent: "codex", project_key: "atlas",
      cron: "0 9 * * *", timezone: "UTC", message: prompt})
    assert(status == 201, reply)
  end

  def await(label, timeout = 25, &block)
    wait_for(label, timeout: timeout, interval: 0.1, &block)
  end

  def due_tick(key, agent)
    # Set the due time in the isolated store. Leave the system clock unchanged.
    script = <<~RUBY
      store = HQ::ScheduleStore.new
      store.with_lock do
        rows = store.load
        rows.fetch(ARGV[0]).next_due_at = Time.now - 2
        store.save(rows)
      end
    RUBY
    pid = spawn(@env, @ruby, "-Ilib", "-rhq/domain/schedule_store", "-e", script, key, chdir: @source, unsetenv_others: true)
    child = Process.detach(pid)
    unless child.join(15)
      Process.kill("KILL", pid)
      child.join
      raise "Timed out updating schedule"
    end
    assert(child.value.success?, "Schedule update failed")
    before = launches.size
    status, start = request("/schedules/daemon/start", {interval: 60})
    assert(status == 202 && start["pid"].positive?, start)
    begin
      result = await("daemon tick", 75) do
        daemon = request("/schedules").last.fetch("daemon")
        daemon["last_result"] if daemon["pid"] == start["pid"]
      end
      if @operator && result["started"].positive?
        await("scheduled launch") { launches.size == before + result["started"] }
      end
      payload = {started: start["started"], pid: start["pid"], daemon: start["daemon"].slice("status", "pid", "mode", "interval", "dry_run")}
      {http: status, payload: payload, result: result, after: snapshot(key, agent)}
    rescue RuntimeError
      log = Pathname(start.fetch("log_path"))
      warn log.read.scrub.chars.last(1600).join if log.file? && log.realpath.to_s.start_with?("#{@root}/")
      raise
    ensure
      equal(202, request("/schedules/daemon/stop", {}).first)
    end
  end

  def run_schedule(key, count)
    status, reply = request("/schedules/#{key}/run", {})
    assert(status == 200, reply)
    agent = reply.dig("agent", "key")
    await("#{key} run") { launches.size == count && snapshot(key, agent)["running"] }
    [agent, {http: status, payload: started_payload(reply), after: snapshot(key, agent)}]
  end

  def check_overlap
    create("overlap")
    observations = {}
    agent, observations["first"] = run_schedule("overlap", 1)
    first = launches.first
    %w[run resume-and-run].each_with_index do |action, index|
      equal(200, request("/schedules/overlap/pause", {}).first) if action == "resume-and-run"
      status, reply = request("/schedules/overlap/#{action}", {})
      after = snapshot("overlap", agent)
      observations[action] = {http: status, payload: reply, after: after}
      equal([409, "overlap", index + 1], [status, after["last_error"], after["skip_count"]])
    end
    # Keep a future prompt pending while the scheduled session changes state.
    equal(202, request("/agents/#{agent}/messages", {prompt: "Pending on scheduled session", delay: 3600}).first)
    before = snapshot("overlap", agent)
    status, reply = request("/schedules/overlap/run", {})
    after = snapshot("overlap", agent)
    observations["busy_with_pending"] = {http: status, payload: reply, before: before, after: after}
    equal([409, before["queue"], 1], [status, after["queue"], after["queue"].size])
    due = observations["due_busy"] = due_tick("overlap", agent)
    equal(1, due[:result]["skipped"])
    equal(["overlap", 1, 4, 1, [first], before["queue"]],
      due[:after].values_at("last_error", "run_count", "skip_count", "workspace_launches", "active_processes", "queue"))

    create("sibling")
    _, sibling = run_schedule("sibling", 2)
    observations["separate_schedule_same_workspace"] = sibling
    other = launches[1]
    equal([first, other], sibling[:after]["active_processes"])
    FileUtils.touch(@workspace / "release-#{first}")
    await("idle schedule") { !snapshot("overlap", agent)["running"] }
    _, idle = run_schedule("overlap", 3)
    observations["idle_with_pending_and_busy_sibling"] = idle
    equal([before["queue"], [other, launches[2]]], idle[:after].values_at("queue", "active_processes"))
    FileUtils.touch(@workspace / "release-#{launches[2]}")
    await("idle after manual run") { !snapshot("overlap", agent)["running"] }
    due = observations["due_idle_with_pending_and_busy_sibling"] = due_tick("overlap", agent)
    await("fourth launch") { launches.size == 4 }
    due[:after] = snapshot("overlap", agent)
    equal(1, due[:result]["started"])
    equal([before["queue"], [other, launches[3]]], due[:after].values_at("queue", "active_processes"))
    {reference_commit: REVISION, entry: "Public Remote HTTP API and its scheduler daemon on an isolated loopback port",
      fixture: "One disposable project, held Codex fixture processes, and one future user prompt. The fixture set next_due_at in the isolated store before each daemon start. Successful HTTP payloads include the fields relevant to dispatch.",
      observations: observations}
  end

  def schedule_request(key, agent, action)
    status, reply = request("/schedules/#{key}/#{action}", {})
    if status == 200
      fields = %w[status last_status stopped_reason last_resume_reason]
      reply = {schedule: fields.to_h { |field| [field, reply["schedule"][field]] }}
    end
    {http: status, payload: reply, after: snapshot(key, agent)}
  end

  def finished?(agent)
    row = agent_row(agent)
    row["status"] == "succeeded" && !row["running"]
  end

  def start_operator(key, prompt, terminal)
    create(key, prompt)
    before = launches.size
    status, reply = request("/schedules/#{key}/run", {})
    assert(status == 200, reply)
    agent = reply.dig("agent", "key")
    row = await("operator result") do
      current = agent_row(agent)
      current if launches.size == before + 1 && !current["running"] && current["status"] != "idle"
    end
    equal(terminal, row["status"])
    [agent, row]
  end

  def reply_to(agent, route, body)
    before = launches.size
    status, reply = request("/agents/#{agent}/#{route}", body)
    if status == 200
      await("operator reply") { launches.size == before + 1 && finished?(agent) }
      reply = {resumed_schedules: reply.fetch("resumed_schedules", []).map { |item| item["key"] }}
    end
    {http: status, payload: reply}
  end

  def operator_checks
    result = {}
    [["inquiry", "[ask-operator]", "awaiting-input"], ["blocked", "[block-operator]", "blocked"]].each do |key, prompt, terminal|
      agent, initial = start_operator(key, prompt, terminal)
      row = {due_at_completion: due_tick(key, agent)}
      %w[run resume-and-run resume].each { |action| row[action] = schedule_request(key, agent, action) }
      row[:due_after_resume] = due_tick(key, agent)
      row[:reply] = if initial["latest_inquiry"]
        reply_to(agent, "inquiries/#{initial.dig('latest_inquiry', 'id')}/answer", {answer: "Fixture answer", start: true})
      else
        reply_to(agent, "messages", {prompt: "Continue after block", start: true})
      end
      row[:after_reply] = snapshot(key, agent)
      row[:due_after_reply] = due_tick(key, agent)
      if key == "blocked"
        sleep 1.2
        row[:resume_after_interactive] = schedule_request(key, agent, "resume")
        row[:due_after_explicit_resume] = due_tick(key, agent)
      end
      result[key] = row
    end
    key = "interactive"
    agent, = start_operator(key, "Periodic fixture", "succeeded")
    row = {first: reply_to(agent, "messages", {prompt: "First manual instruction", start: true})}
    row[:manual] = schedule_request(key, agent, "run")
    sleep 1.2
    row[:resume_and_run] = schedule_request(key, agent, "resume-and-run")
    await("interactive run") { finished?(agent) }
    row[:second] = reply_to(agent, "messages", {prompt: "Second manual instruction", start: true})
    row[:due] = due_tick(key, agent)
    sleep 1.2
    row[:resume] = schedule_request(key, agent, "resume")
    row[:due_after_resume] = due_tick(key, agent)
    result[key] = row
    {reference_commit: REVISION, observations: result}
  end

  def probe
    start_original
    @operator ? operator_checks : check_overlap
  rescue StandardError
    warn @log.read.chars.last(1400).join
    warn "Fixture launches #{launches}"
    raise
  ensure
    FileUtils.touch(@workspace / "release-all")
    if @host&.alive?
      await("fixture shutdown", 8) { request("/agents").last.fetch("agents").none? { |row| row["running"] } }
    end
  end
end

abort "Usage: original_schedule_overlap.rb SOURCE [--operator]" unless ARGV.size == 1 || (ARGV.size == 2 && ARGV.last == "--operator")
Dir.mktmpdir("tnext-pinned-overlap-") do |dir|
  puts JSON.pretty_generate(ScheduleProbe.open(dir, ARGV.first, ARGV.last == "--operator", &:probe))
end
