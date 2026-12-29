# frozen_string_literal: true

require_relative "local_state"

require_relative "isolated_host"

class ProviderHost < IsolatedHost
  def initialize(root, command)
    super
    @env["TYCHO_STRUCTURED_OUTPUT_CORRECTION_LIMIT"] = "2"
    @workspace = @root / "workspace"
    @workspace.mkdir(0o700)
    (@workspace / "case").write("")
    TnextStateFixture.open(@state).write("settings", "catalog", { projects: [{key: "fixture", path: @workspace.to_s}] })
    harness = {key: "pi-fixture", adapter: "pi", execution_command: [fixture("pi")],
      prompt_transport: {version: 1, mode: "stdin"}}
    TnextStateFixture.open(@state).write("settings", "harnesses", { custom_harnesses: [harness] })
    %w[codex claude opencode agy dsh].each { |name| @env["TYCHO_#{name.upcase}"] = fixture(name) }
  end

  def fixture(adapter)
    wrapper("fixture-#{adapter}", File.expand_path("../fixtures/provider.rb", __dir__), adapter)
  end

  def request(route, body = nil, html: false)
    code, data = response(route, body, html: html)
    raise "#{route} returned #{code}: #{data}" unless (200..299).cover?(code)
    data
  end

  def create(adapter = "codex", prompt: "Run once", model: "fixture-model", start: true)
    name = adapter == "pi" ? "pi-fixture" : adapter
    request("/agents", {project_key: "fixture", agent: name, name: prompt, start: start, model: model,
      sandbox_mode: "read-only", prompt: prompt, client_request_id: SecureRandom.uuid}).fetch("agent")
  end

  def terminal(agent, count = 1, timeout: 25)
    wait_for("#{agent['name']} run #{count}", timeout: timeout, interval: 0.15) do
      row = request("/agents/#{agent['key']}").fetch("agent")
      row if row["run_count"] == count && row["finished_at"] && !row["running"]
    end
  end

  def conversation(agent)
    request("/agents/#{agent['key']}/conversation")
  end

  def history(agent, kind)
    data = conversation(agent)
    return data.fetch("run_summaries") if kind == "run_summary"
    data.fetch("conversation").select { |item| item["kind"] == kind }
  end

  def send_prompt(agent, prompt, request_id = SecureRandom.uuid)
    request("/agents/#{agent['key']}/messages", {prompt: prompt, start: true, client_request_id: request_id})
  end

  def launches
    (@workspace / "provider-launches.jsonl").each_line.map { |line| JSON.parse(line) }
  end
end
