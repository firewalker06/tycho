# frozen_string_literal: true

require "json"
require "time"
require "webrick"
require_relative "../../app/remote_ui"
require_relative "../../app/result_views"
require_relative "../../app/harness_registry"
require_relative "../../app/quick_agent_options"

state = ENV.fetch("TNEXT_STATE_DIR")
catalog = JSON.parse(File.read(File.join(state, "catalog.json")))
token = File.read(File.join(state, "remote-token")).chomp
store = File.join(state, "task-fixture.json")
agents = File.exist?(store) ? JSON.parse(File.read(store)) : {}
proof = File.read(File.join(state, "proof")).chomp

server = WEBrick::HTTPServer.new(
  BindAddress: "127.0.0.1", Port: ENV.fetch("TNEXT_PORT").to_i, AccessLog: [],
  Logger: WEBrick::Log.new($stderr, WEBrick::Log::FATAL)
)
server.mount_proc("/") do |request, response|
  if request.request_method == "GET" && (asset = TnextUI.asset(request.path))
    response["Content-Type"], response.body = asset
    next
  end

  response["Content-Type"] = "application/json"
  response["Cache-Control"] = "no-store"
  if request["Authorization"] != "Bearer #{token}"
    response.status = 401
    response.body = JSON.generate(error: "Unauthorized")
    next
  end

  payload = case [request.request_method, request.path]
  when ["GET", "/projects"]
    catalog
  when ["GET", "/setup/summary"]
    { setup: { auth: { required: true } } }
  when ["GET", "/quick-agent/options"]
    profiles = TnextHarnessRegistry.new(state).profiles
    TnextQuickAgentOptions.prepare({ "projects" => catalog.fetch("projects"), "harnesses" => profiles,
      "quick_agent" => { "effective_project_key" => catalog.fetch("projects").first.fetch("key") } })
  when ["GET", "/agents"]
    { agents: agents.values.map { |entry| entry.fetch("agent") } }
  when ["POST", "/agents"]
    body = JSON.parse(request.body)
    selected = catalog.fetch("projects").find { |project| project["key"] == body["project_key"] }
    if !selected || body["prompt"].to_s.strip.empty? || body["model"] == "bad model"
      response.status = 400
      { error: "Invalid Codex model", details: { creation_rejected: true } }
    else
      id = body.fetch("client_request_id")
      existing = agents.values.find { |entry| entry["request"] == body }
      response.status = 201
      unless existing
        key = "broker/#{selected.fetch("key")} #{agents.size + 1}"
        started = body.fetch("start")
        now = Time.now.utc.iso8601
        record = {
          "key" => key, "name" => body["name"] || "Fixture agent",
          "project_key" => selected.fetch("key"), "agent" => body.fetch("agent"),
          "status" => started ? "running" : "idle", "running" => started, "run_count" => started ? 1 : 0
        }
        existing = { "request" => body, "agent" => record, "blocks" => [], "summary_id" => "run/#{id}" }
        existing["blocks"] << { "kind" => "message", "role" => "user", "content" => body.fetch("prompt"), "created_at" => now } if started
        agents[key] = existing
        File.write(store, JSON.generate(agents))
      end
      { agent: existing.fetch("agent") }
    end
  else
    parts = request.unparsed_uri.split("?").first.split("/")
    fragment = TnextResultViews::ROUTE.match(request.unparsed_uri.split("?").first)
    key = WEBrick::HTTPUtils.unescape(fragment ? fragment[1] : parts[2].to_s)
    entry = agents[key]
    if entry && request.request_method == "GET"
      agent = entry.fetch("agent")
      if agent["running"] && File.exist?(File.join(state, "release"))
        text = "## Result from the fixture\n\n- Workspace proof #{proof}"
        time = Time.now.utc.iso8601
        agent.merge!("status" => "succeeded", "running" => false, "finished_at" => time, "run_count" => 2)
        entry.fetch("blocks").concat([
          { "kind" => "run_summary", "content" => "Earlier saved result.", "created_at" => time, "metadata" => {
            "summary_id" => "older/run #1", "status" => "partial", "run_number" => 1
          } },
          { "kind" => "message", "role" => "assistant", "content" => "Finished the task.", "created_at" => time },
          { "kind" => "run_summary", "content" => "Summary preview", "created_at" => time, "metadata" => {
            "summary_id" => entry.fetch("summary_id"), "status" => "success",
            "summary_sections" => [
              { "type" => "text", "text" => text },
              { "type" => "link", "text" => "Result reference", "url" => "https://example.com/report" },
              { "type" => "link", "text" => "Unsafe reference", "url" => "javascript:void(0)" }
            ]
          } }
        ])
        File.write(store, JSON.generate(agents))
      end
      if fragment
        project = catalog.fetch("projects").find { |item| item["key"] == agent["project_key"] }
        response["Content-Type"] = "text/html; charset=utf-8"
        response.body = TnextResultViews.new(agent, entry.fetch("blocks"), project["name"], request.query["summary"]).render
        next
      end
      parts[3] == "conversation" ? { conversation: entry.fetch("blocks") } : { agent: agent }
    else
      response.status = 404
      { error: "Not found" }
    end
  end
  response.body = JSON.generate(payload)
end

trap("TERM") { server.shutdown }
puts "http://127.0.0.1:#{server.listeners.first.addr[1]}"
$stdout.flush
server.start
