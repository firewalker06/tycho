# frozen_string_literal: true

require_relative "../support/local_state"

require_relative "../support/assertions"
require_relative "../support/provider_host"
require_relative "../support/original_server"
require_relative "../support/responses_server"

class NativeHost < ProviderHost
  include OriginalServer
  include Assertions

  def initialize(root, codex, command, original)
    super(root, command)
    @original = original
    @env.update("NO_COLOR" => "1", "TNEXT_CODEX" => codex)
    projects = %w[parent child].map do |key|
      dir = @workspace / key
      dir.mkdir(0o700)
      (dir / "native-proof.txt").write("Native saved attachment\n")
      {key: key, path: dir.to_s}
    end
    TnextStateFixture.open(@state).write("settings", "catalog", { "projects" => projects })
    if original
      configure_original(command.first, command.last, codex)
    else
      harness = {key: "native-wrapper", adapter: "codex", execution_command: [codex], prompt_transport: {version: 1, mode: "stdin"}}
      TnextStateFixture.open(@state).write("settings", "harnesses", { custom_harnesses: [harness] })
    end
  end

  def start
    @original ? start_original : super
  end

  def launch(key, prompt, parent = nil)
    body = {project_key: key, name: key, prompt: prompt, start: true, sandbox_mode: "read-only", response_style_mode: "disabled"}
    body[:agent] = "native-wrapper" unless @original
    if parent
      body[:parent_agent_key] = parent.fetch("key")
      body[:parent_server_id] = parent.dig("delegation", "server_id")
    end
    terminal(request("/agents", body).fetch("agent"))
  end

  def terminal(...)
    row = super
    assert(row["status"] == "succeeded" && !row["summary"].to_s.match?(/usage limit|rate limit/i), row["summary"])
    row
  end

  def check_callback(first, child, resumed, blocks)
    equal("Native parent accepted the child callback", resumed["summary"])
    [first, child, resumed].each do |agent|
      equal("disabled", agent["response_style_mode"])
      equal("native-wrapper", agent["agent"])
    end
    callback = blocks.fetch("run_summaries").map { |row| row.fetch("metadata") }.find do |row|
      row["summary_id"] == resumed["current_run_id"]
    end
    equal("success", callback["status"])
    assert(callback["summary_sections"].any? { |section| section["text"] == "Native route check" })
    assert(callback["attachments"].any? { |item| item["title"] == "Native saved attachment" })
    equal("Native child saved a structured result", child["summary"])
    equal(first["key"], child.dig("delegation", "parent", "agent_key"))
    reports = blocks["conversation"].select { |row| row["kind"] == "delegation_callback" }
    equal(1, reports.size)
    report = reports.first.dig("metadata", "delegation_report")
    equal("delegation:#{child['current_run_id']}", report["report_id"])
    equal([first["key"], child["key"], child["session_id"], child["summary"], "incorporated"],
      report.values_at("parent_key", "child_key", "native_session_id", "summary", "delivery_state"))
    link = report["attachments"].find { |item| item["title"] == "Native evidence link" }
    equal(["https://example.test/native", child["key"]], link.values_at("url", "agent_key"))
  end

  def check_archive(first)
    attachment = first["attachments"].find { |item| item["title"] == "Native saved attachment" }
    path = "/agents/#{first['key']}"
    assert(request(path + "/archive", {})["archived"])
    archived = request(path)["agent"]
    assert(archived["archived"])
    equal(first["session_id"], archived["session_id"])
    assert(history(first, "run_summary").any? { |row| row.dig("metadata", "summary_id") == first["current_run_id"] })
    saved = archived["attachments"].find { |item| item["id"] == attachment["id"] }
    equal(attachment["blob_path"], saved["blob_path"])
    equal("Native saved attachment\n", request(attachment.fetch("blob_path"), html: true))
  end

  def exercise(service)
    start
    first = launch("parent", "Native parent task")
    child = launch("child", "Native child task", first)
    resumed = terminal(first, 2)
    equal(first.fetch("session_id"), resumed.fetch("session_id"))
    assert(resumed["session_id"] != child.fetch("session_id"))
    assert(first["current_run_id"] != resumed["current_run_id"])
    equal(3, service.requests.size)
    service.requests.each do |_, payload|
      fields = payload.dig("text", "format", "schema", "required")
      equal([], %w[status summary summary_sections attachments] - fields)
    end
    sent = service.requests.last.last.to_json
    assert(sent.downcase.include?(@original ? "delegated agent reports" : "delegated report"))
    ["Native evidence link", child["current_run_id"], child["session_id"]].each { |text| assert(sent.include?(text), text) }
    stop
    start
    after = terminal(first, 2)
    blocks = conversation(first)
    ids = if @original
      blocks["conversation"].select { |row| row["kind"] == "run_summary" }.map { |row| row.dig("metadata", "run_id") }
    else
      blocks["run_summaries"].map { |row| row.dig("metadata", "summary_id") }
    end
    equal(3, service.requests.size)
    assert(ids.include?(first["current_run_id"]))
    equal(first["session_id"], after["session_id"])
    proof = {provider: "isolated loopback Responses fixture", transport_requests: 3, real_codex_child_session: true,
      real_codex_parent_resumed: true, structured_callback: true, past_summary_after_restart: true,
      disabled_style_schema_requests: service.requests.size}
    unless @original
      check_callback(first, child, resumed, blocks)
      check_archive(first)
      equal(3, service.requests.size)
      proof.update(registry_harness: true, archived_summary_and_attachment: true,
        correct_parent_report_count_after_restart: 1, disabled_style_structured_result: true)
    end
    proof
  end
end

codex = File.realpath(ARGV.shift)
original = ARGV.first == "--original"
Dir.mktmpdir("tnext-lifecycle-native-") do |dir|
  command = if original
    _, ruby, repo = ARGV
    source = File.join(dir, "original")
    Dir.mkdir(source)
    archive = File.join(dir, "source.tar")
    system("git", "-C", repo, "archive", "--output", archive, OriginalServer::REVISION,
      "bin", "lib", "config", "test/browser", "test/support", "Gemfile", "Gemfile.lock", exception: true)
    system("tar", "-xf", archive, "-C", source, exception: true)
    [File.realpath(ruby), source]
  else
    ARGV.map { |arg| File.realpath(arg) }
  end
  NativeHost.open(dir, codex, command, original) do |host|
    ResponsesServer.open(host.env.fetch("CODEX_HOME")) { |service| puts JSON.generate(host.exercise(service)) }
  end
end
