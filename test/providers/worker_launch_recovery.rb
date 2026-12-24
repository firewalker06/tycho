# frozen_string_literal: true

require_relative "../support/local_state"

require "optparse"
require_relative "../support/provider_host"
require_relative "../support/assertions"
include Assertions

class WorkerHost < ProviderHost
  def initialize(root, options)
    @binary = options[:binary]
    @bootstrap = root / (@binary ? "bootstrap" : "bootstrap.rb")
    (root / "worker-config.json").write(JSON.generate([@binary, options[:server]]))
    source = File.read(File.expand_path("../fixtures/worker_bootstrap.rb", __dir__))
    @bootstrap.write(@binary ? "#!#{RbConfig.ruby}\n#{source}" : source)
    @bootstrap.chmod(0o700)
    super(root, @binary ? [@bootstrap.to_s] : [options.fetch(:ruby), @bootstrap.to_s])
    @env["TNEXT_CODEX"] = wrapper("fixture-codex", File.expand_path("../fixtures/worker_provider.rb", __dir__))
    @ports = []
    @hosts = []
  end

  def start
    super
    @ports << URI(@origin).port
  end

  def stop
    return unless @host
    super
    status = @host.value
    @hosts << {pid: @host.pid, exit: status.exitstatus || -status.termsig}
    @host = nil
  end

  def rows(path)
    path.file? ? path.each_line.map { |line| JSON.parse(line) } : []
  end

  def workers(run_id)
    rows(@root / "worker-launches.jsonl").select { |row| row["run_id"] == run_id }
  end

  def launches
    rows(@workspace / "provider-launches.jsonl")
  end

  def record(agent)
    TnextStateFixture.open(@state).read("agent", agent.fetch("key"))
  end

  def await(label, &block)
    wait_for(label, timeout: 5, interval: 0.08, &block)
  end

  def terminate_worker(pid)
    assert(owns?(pid), pid)
    Process.kill("KILL", pid)
    await("worker exit") { !owns?(pid) }
  end

  def check_lock(agent)
    path = @state / "agent-runs" / agent["key"] / "run.lock"
    path.open("r+") { |lock| assert(lock.flock(File::LOCK_EX | File::LOCK_NB), path) }
  end

  def receipt
    ports = @ports.to_h do |port|
      Socket.tcp("127.0.0.1", port, connect_timeout: 1) { [port, 0] }
    rescue SystemCallError => error
      [port, error.errno]
    end
    {hosts: @hosts, ports: ports, pending_processes: owned_processes.sort, workers: rows(@root / "worker-launches.jsonl"),
      providers: launches, host_spawns: rows(@root / "host-spawns.jsonl"), discovery: rows(@root / "discovery.jsonl")}
  end

  def check_pending(evidence)
    first = create(prompt: "First synthetic prompt")
    id = first.fetch("current_run_id")
    initial = await("worker claim gate") { workers(id).first }
    equal(@host.pid, initial["parent"])
    equal(initial["pid"], initial["group"])
    path = "/agents/#{first['key']}"
    reads = [path, "/agents", path + "/conversation", path].map do |route|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      request(route)
      row = {route: route, phase: record(first)["phase"], at: started, workers: workers(id).size}
      sleep 0.2
      row
    end
    pending = workers(id)
    evidence[:pending_reads] = {reads: reads, workers: pending, providers: launches}
    assert(reads.all? { |row| row[:phase] == "pending" }, reads)
    equal([], launches)
    FileUtils.touch(@root / "release-workers")
    await("released run") { record(first)["phase"] == "finished" }
    equal("succeeded", terminal(first)["status"])
    equal(1, launches.size)
    equal(1, pending.size)
    equal(pending.first["pid"], launches.first["parent"])
    equal(initial["pid"], launches.first["group"])
  end

  def failing_spawn
    if @binary
      moved = @root / "bootstrap.disabled"
      @bootstrap.rename(moved)
      begin
        yield
      ensure
        moved.rename(@bootstrap)
      end
    else
      FileUtils.touch(@root / "fail-next-worker")
      yield
    end
  end

  def check_failures(evidence)
    failed = failing_spawn { create(prompt: "Worker spawn failure") }
    expected = ["failed", "Could not start the agent run worker"]
    equal(expected, failed.values_at("status", "summary"))
    equal([], workers(failed["current_run_id"]))
    equal(1, launches.size)
    check_lock(failed)
    evidence[:failed_spawn] = {status: failed["status"], lock_available: true, provider_launches: 0}
    return if @binary

    FileUtils.touch(@root / "reject-worker-spawn-arguments")
    rejected = create(prompt: "Worker spawn argument error")
    id = rejected["current_run_id"]
    equal(id, (@root / "rejected-worker-run-id").read)
    detail = request("/agents/#{rejected['key']}")["agent"]
    equal(expected, detail.values_at("status", "summary"))
    equal("finished", record(rejected)["phase"])
    equal([], workers(id))
    equal(1, launches.size)
    check_lock(rejected)
    evidence[:rejected_spawn_arguments] = {run_id: id, status: detail["status"], lock_available: true, workers: 0, provider_launches: 0}
  end

  def check_independent(evidence)
    (@root / "release-workers").unlink
    agents = %w[A B].map { |label| create(prompt: "Independent synthetic prompt #{label}") }
    simultaneous = agents.map do |agent|
      await("independent worker") do
        group = workers(agent["current_run_id"])
        group unless group.empty?
      end
    end
    equal([1, 1], simultaneous.map(&:size))
    assert(simultaneous.all? { |group| owns?(group.first["pid"]) })
    assert(agents.all? { |agent| record(agent)["phase"] == "pending" })
    FileUtils.touch(@root / "release-workers")
    agents.each { |agent| equal("succeeded", terminal(agent)["status"]) }
    providers = launches.drop(1)
    equal(2, providers.size)
    equal(simultaneous.map { |group| group.first["pid"] }.sort, providers.map { |entry| entry["parent"] }.sort)
    equal(2, providers.map { |entry| entry["session"] }.uniq.size)
    evidence[:independent_agents] = {workers: simultaneous, providers: providers}
  end

  # Waits for the shared barrier to close before it connects and sends one request.
  CALLER = <<~'RUBY'
    require "json"
    require "net/http"
    uri = URI(ARGV.fetch(0))
    http = Net::HTTP.new(uri.host, uri.port, nil)
    http.read_timeout = 6
    $stdout.sync = true
    puts "ready"
    $stdin.read
    http.start
    headers = {"Content-Type" => "application/json", "Authorization" => "Bearer #{ENV.fetch("CALLER_TOKEN")}"}
    reply = http.post(uri.path, ARGV.fetch(1), headers)
    puts JSON.generate([reply.code.to_i, JSON.parse(reply.body)])
  RUBY

  def race(route, bodies)
    barrier, release = IO.pipe
    callers = bodies.map do |body|
      output, writer = IO.pipe
      pid = Process.spawn({"CALLER_TOKEN" => @token}, RbConfig.ruby, "-e", CALLER, "--", @origin + route, body.to_json,
        in: barrier, out: writer, release => :close)
      writer.close
      [pid, output]
    end
    barrier.close
    callers.each { |_pid, output| equal("ready\n", output.gets) }
    release.close
    callers.map { |_pid, output| JSON.parse(output.gets || raise("A caller exited without a response")) }
  ensure
    release.close unless release.closed?
    callers&.each do |pid, output|
      Process.wait(pid)
      output.close
    end
  end

  # Two callers start one idle agent. Start returns the active run to the later caller.
  # Send queues the later message for the next run.
  def check_same_agent(evidence)
    evidence[:same_agent] = %w[start messages].to_h do |action|
      count = launches.size
      [@root / "release-workers", @workspace / "release-provider"].each { |gate| gate.unlink if gate.exist? }
      agent = create(prompt: "Hold provider after claim: contested #{action}", start: false)
      equal("idle", record(agent)["phase"])
      bodies = %w[A B].map { |label| {client_request_id: "client-#{action}-#{label}"} }
      bodies.each { |body| body.update(start: true, prompt: "Hold provider after claim: #{body[:client_request_id]}") } if action == "messages"
      replies = race("/agents/#{agent['key']}/#{action}", bodies)

      equal([], replies.filter_map { |_status, reply| reply["error"] })
      # Both callers have their response, and the first worker is still behind its claim gate.
      active = record(agent)
      id = active["current_run_id"]
      equal(["pending", 1], active.values_at("phase", "run_count"))
      if action == "start"
        equal([[200, id], [200, id]], replies.map { |status, reply| [status, reply["run_id"]] })
        prompts = [active["prompt"]]
      else
        started, queued = replies.partition { |_status, reply| reply["started"] }
        equal([[200, id, false]], started.map { |status, reply| [status, reply["run_id"], reply["queued"]] })
        equal([[202, nil, true]], queued.map { |status, reply| [status, reply["run_id"], reply["queued"]] })
        prompts = (started + queued).map { |_status, reply| reply.dig("queue_entry", "prompt") }
        equal(bodies.map { |body| body[:prompt] }.sort, prompts.sort)
      end

      FileUtils.touch(@root / "release-workers")
      provider = await("contested provider") { launches[count] }
      other = terminal(create(prompt: "Other agent during contested #{action}"))
      equal("succeeded", other["status"])
      equal(["running", id], record(agent).values_at("phase", "current_run_id"))
      equal([prompts.first, "Other agent during contested #{action}"], prompts_since(count))
      equal([provider["parent"]], workers(id).map { |row| row["pid"] })

      FileUtils.touch(@workspace / "release-provider")
      done = terminal(agent, prompts.size)
      equal("succeeded", done["status"])
      equal(prompts, prompts_since(count).reject { |prompt| prompt.start_with?("Other agent") })
      saved = record(agent)
      runs = saved.fetch("history", []) + [saved]
      equal(id, runs.first["current_run_id"])
      runs.each do |run|
        equal(1, workers(run["current_run_id"]).size)
        equal(1, rows(@root / "host-spawns.jsonl").count { |row| row["run_id"] == run["current_run_id"] }) unless @binary
      end
      equal(runs.size, history(agent, "run_summary").size)
      equal([], request("/agents/#{agent['key']}").dig("agent", "prompt_queue", "entries"))
      check_lock(agent)
      [action, {responses: replies.map { |status, reply| [status, reply["run_id"]] }, runs: runs.map { |run| run["current_run_id"] }}]
    end
    (@workspace / "release-provider").unlink
  end

  # The fixture prompt is part of the full provider input. Compare only the first line of the instruction.
  def prompts_since(count)
    launches.drop(count).map { |row| row["prompt"][/^(?:Hold provider after claim|Other agent)[^\n]*/] }
  end

  def check_recovery(evidence)
    # A worker that exits before it claims the run must be replaced on restart.
    count = launches.size
    (@root / "release-workers").unlink
    agent = create(prompt: "Recover the pending claim")
    id = agent["current_run_id"]
    lost = await("recovery worker") { workers(id).first }
    stop
    terminate_worker(lost["pid"])
    equal("pending", record(agent)["phase"])
    equal(count, launches.size)
    start
    recovered = await("replacement worker") { workers(id)[1] if workers(id).size == 2 }
    FileUtils.touch(@root / "release-workers")
    equal(id, terminal(agent)["current_run_id"])
    equal(count + 1, launches.size)
    equal(recovered["pid"], launches.last["parent"])
    evidence[:pending_recovery] = {lost_worker: lost["pid"], signal: "SIGKILL", replacement: recovered}

    # The running provider inherits the lock. Only recover its result after it exits.
    send_prompt(agent, "Hold provider after claim")
    provider = await("claimed provider") { launches.last if launches.size == count + 2 }
    assert(provider["resumed"])
    equal(launches[-2]["session"], provider["session"])
    terminate_worker(provider["parent"])
    stop
    start
    assert(request("/agents/#{agent['key']}").dig("agent", "running"))
    assert(owns?(provider["pid"]))
    equal(count + 2, launches.size)
    FileUtils.touch(@workspace / "release-provider")
    done = terminal(agent, 2)
    equal("succeeded", done["status"])
    saved = history(agent, "run_summary")
    equal([id, done["current_run_id"]], saved.map { |row| row.dig("metadata", "run_id") })
    equal(count + 2, launches.size)
    check_lock(agent)
    evidence[:claimed_recovery] = {lost_worker: provider["parent"], signal: "SIGKILL", provider: provider["pid"], summaries: saved}
  end
end

options = {server: File.expand_path("../../app/server.rb", __dir__)}
OptionParser.new do |parser|
  parser.on("--binary PATH") { |path| options[:binary] = File.realpath(path) }
  parser.on("--ruby PATH") { |path| options[:ruby] = path }
  parser.on("--server PATH") { |path| options[:server] = File.realpath(path) }
end.parse!
abort "Supply --ruby or --binary" unless options.values_at(:ruby, :binary).compact.one?
trap("TERM") { exit 143 }
File.umask(0o077)
evidence = {}
begin
  Dir.mktmpdir("tnext-worker-") do |dir|
    evidence[:scratch] = dir
    instance = nil
    WorkerHost.open(Pathname(dir).realpath, options) do |host|
      instance = host
      host.start
      host.check_pending(evidence)
      host.check_failures(evidence)
      host.check_independent(evidence)
      host.check_same_agent(evidence)
      host.check_recovery(evidence)
    end
  ensure
    evidence.update(instance.receipt) if instance
  end
ensure
  evidence[:scratch_removed] = !File.exist?(evidence.fetch(:scratch))
  puts JSON.pretty_generate(evidence)
end
