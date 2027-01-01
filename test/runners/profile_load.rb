# frozen_string_literal: true

require_relative "../support/profile_host"
require_relative "../../app/agent_run_history"

def clock
  Process.clock_gettime(Process::CLOCK_MONOTONIC)
end

def cpu(pid)
  # Only account for the host, excluding the fixture workers and client.
  time = IO.popen(["ps", "-p", pid.to_s, "-o", "time="], &:read).strip
  time.split(":").reduce(0) { |seconds, part| seconds * 60 + Float(part) }
end

def measure(host, paths, phase, history, count)
  timings = paths.to_h { |path| [path, []] }
  before = cpu(host.host.pid)
  started = clock
  host.touch("release") if phase == "completion"
  count.times do
    paths.each do |path|
      sent = clock
      response = Net::HTTP.get_response(URI(host.origin + path), {"Authorization" => "Bearer #{host.token}"})
      raise "#{path} failed with #{response.code}" unless response.code == "200"

      timings.fetch(path) << (clock - sent) * 1000
    end
  end
  elapsed = clock - started
  used = cpu(host.host.pid) - before
  values = timings.values.flat_map do |samples|
    samples.sort!
    median = (samples[(count - 1) / 2] + samples[count / 2]) / 2
    [median, samples[(count * 0.95).ceil - 1], samples.last].map { |value| value.round(2) }
  end
  puts [history, phase, count, (100 * used / elapsed).round(1), *values].join(" ")
end

def fixture(host, history)
  state = TnextStateFixture.open(host.state)
  300.times do |index|
    state.save_agent("key" => "atlas-agent-#{index.to_s.rjust(24, '0')}", "project_key" => "atlas",
                     "name" => "Archived", "archived" => true, "archived_at" => "2026-01-01T00:00:00Z", "phase" => "idle")
  end
  host.start
  keys = 6.times.map { |index| host.create("Active #{index}", start: true).fetch("key") }
  keys.each { |key| host.terminal(key) }
  host.stop
  keys.each do |key|
    record = state.read("agent", key)
    saved = record.slice(*TnextAgentRunHistory::RUN_FIELDS)
    record["history"] = history.times.map do |index|
      saved.merge("current_run_id" => SecureRandom.uuid, "run_count" => index + 1,
                  "transcript" => [{"role" => "assistant", "content" => "Fixture text " * 100}])
    end
    record["run_count"] = history + 1
    state.save_agent(record)
  end
  host.env["TYCHO_PROFILE_SECONDS"] = ARGV[1] if ARGV[1]
  host.start
  keys
end

count = Integer(ARGV.fetch(0, "50"))
abort "Expected a positive sample count" unless count.positive?
$stdout.sync = true
puts "TYCHO_PROFILE_SECONDS=#{ARGV[1] || 'unset'}"
puts "history phase requests_per_path host_cpu_pct root_ms agents_ms status_ms (median p95 max)"
[0, 200].each do |history|
  Dir.mktmpdir do |root|
    ProfileHost.open(root, RbConfig.ruby) do |host|
      keys = fixture(host, history)
      live = host.connect_live
      host.live_update(live)
      paths = ["/", "/agents", "/agents/#{keys.first}"]
      paths.each { |path| host.api(path, html: path == "/") }
      measure(host, paths, "idle", history, count)
      running = keys.first(4)
      running.each do |key|
        host.api("/agents/#{key}/messages", {prompt: "[profile-stream]", start: true, client_request_id: SecureRandom.uuid})
      end
      host.wait_for("four streaming workers") { host.launches.size == keys.size + running.size }
      measure(host, paths, "streaming", history, count)
      raise "Workers finished before release" unless running.all? { |key| host.agent(key).fetch("running") }
      measure(host, paths, "completion", history, count)
      running.each { |key| host.terminal(key, history + 2) }
      raise "Unexpected profile file" if [nil, "0"].include?(ARGV[1]) && !host.state.glob("server-profile-*").empty?
      live.close
    end
  end
end
