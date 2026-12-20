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
      host.check_recovery(evidence)
    end
  ensure
    evidence.update(instance.receipt) if instance
  end
ensure
  evidence[:scratch_removed] = !File.exist?(evidence.fetch(:scratch))
  puts JSON.pretty_generate(evidence)
end
