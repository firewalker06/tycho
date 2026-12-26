# frozen_string_literal: true

require_relative "local_state"

require_relative "isolated_host"

class LifecycleHost < IsolatedHost
  attr_reader :receipts, :worker

  def initialize(root, ruby)
    super(root, [ruby, File.expand_path("../../app/server.rb", __dir__)])
    @receipts = {}
    @workspace = @root / "atlas"
    @boreal = @root / "boreal"
    projects = [@workspace, @boreal].map do |path|
      path.mkdir
      {key: path.basename.to_s, name: path.basename.to_s.capitalize, path: path.to_s}
    end
    File.symlink(@workspace / "launches.jsonl", @boreal / "launches.jsonl")
    TnextStateFixture.open(@state).write("settings", "catalog", { "projects" => projects })
    @worker = Pathname(wrapper("fixture-codex", File.expand_path("../fixtures/lifecycle_worker.rb", __dir__)))
    @env.update("TZ" => "UTC", "TYCHO_CODEX" => @worker.to_s)
  end

  def close(failed: false)
    %w[allow-session release never-release].each { |name| touch(name) }
    super
  end

  def touch(name)
    [@workspace, @boreal].each { |dir| FileUtils.touch(dir / name) }
  end

  def launches
    file = @workspace / "launches.jsonl"
    file.exist? ? file.each_line.map { |line| JSON.parse(line) } : []
  end

  def request(route, body = nil, **options)
    response(route, body, timeout: 3, **options)
  end

  def discard_reply(route, body)
    port = URI(@origin).port
    payload = body.to_json
    headers = ["POST #{route} HTTP/1.1", "Host: 127.0.0.1:#{port}", "Authorization: Bearer #{@token}",
      "Content-Type: application/json", "Content-Length: #{payload.bytesize}", "Connection: close", "", ""]
    Socket.tcp("127.0.0.1", port, connect_timeout: 3) do |socket|
      socket.write(headers.join("\r\n"), payload)
      socket.close_write
    end
  end

  def api(route, body = nil, status: 200, **options)
    code, reply = request(route, body, **options)
    raise "#{route} returned #{code}, expected #{status}: #{reply}" unless code == status
    reply
  end

  def create(prompt, start: false, status: 201, **options)
    api("/agents", {project_key: "atlas", prompt: prompt, start: start, **options}, status: status).fetch("agent")
  end

  def agent(key)
    api("/agents/#{key}").fetch("agent")
  end

  def terminal(key, count = 1, status = "succeeded", timeout: 45)
    wait_for("#{key} run #{count}", timeout: timeout, interval: 0.15) do
      row = agent(key)
      next if row["running"] || row["run_count"] != count
      raise "Unexpected status #{row['status']} #{row['summary']}" unless row["status"] == status
      row
    end
  end

  def summary(key, run_id)
    api("/ui/fragments/agents/#{key}?summary=#{run_id}", html: true)
  end
end
