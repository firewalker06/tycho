# frozen_string_literal: true

require "json"
require "webrick"

reference = ENV["ENTRY_REFERENCE_DIR"]
reference = nil if reference&.empty?
if reference
  require File.join(reference, "lib/hq/remote_ui")
else
  require_relative "../../app/remote_ui"
end

FixtureCatalog = Struct.new(:projects, :agents, :archive_projects, :archived_agents)

server = WEBrick::HTTPServer.new(
  BindAddress: "127.0.0.1", Port: 0, AccessLog: [],
  Logger: WEBrick::Log.new($stderr, WEBrick::Log::FATAL)
)

project = lambda do |key, name, group|
  {
    key: key, name: name, group: group, path: "/fixture/#{key}", status: "configured", agent_count: 0,
    unread_agent_count: 0, running_agent_count: 0
  }
end
projects = [project.call("zeta", "Zeta Notes", nil), project.call("alpha", "Alpha & <Beta>", "Fixtures")]
atlas = project.call("atlas", "Atlas", nil)
catalogs = {
  "Bearer entry-proof-valid" => projects,
  "Bearer entry-proof-empty" => [],
  "Bearer entry-proof-project" => [atlas]
}
local_server = { key: "local", name: "Local", local: true, status: "online" }

# Match the original public routes when the fixture serves the pinned shell.
reference_assets = {
  "/favicon.png" => ["image/png", -> { HQ::RemoteUI.png_asset("remote-logo") }],
  "/favicon.ico" => ["image/png", -> { HQ::RemoteUI.png_asset("remote-logo") }],
  "/remote-logo.png" => ["image/png", -> { HQ::RemoteUI.png_asset("remote-logo") }],
  "/remote-logo-light.png" => ["image/png", -> { HQ::RemoteUI.png_asset("remote-logo-light") }],
  "/remote-logo-horizontal.png" => ["image/png", -> { HQ::RemoteUI.png_asset("remote-logo-horizontal") }],
  "/remote-logo-horizontal-light.png" => ["image/png", -> { HQ::RemoteUI.png_asset("remote-logo-horizontal-light") }],
  "/manifest.webmanifest" => ["application/manifest+json", -> { HQ::RemoteUI.manifest_json }],
  "/ui.css" => ["text/css", -> { HQ::RemoteUI.css }],
  "/ui.js" => ["application/javascript", -> { HQ::RemoteUI.js }],
  "/ui-helpers.js" => ["application/javascript", -> { HQ::RemoteUI.helpers_js }]
}

server.mount_proc("/") do |request, response|
  path = request.path
  case
  when ["/", "/ui", "/ui/"].include?(path)
    response["Content-Type"] = "text/html; charset=utf-8"
    response.body = reference ? HQ::RemoteUI.index : TnextUI.shell
  when !reference && (asset = TnextUI.asset(path))
    response["Content-Type"], response.body = asset
  when reference && reference_assets.key?(path)
    content_type, asset = reference_assets.fetch(path)
    response["Content-Type"] = content_type
    response.body = asset.call
  when reference && HQ::RemoteUI.font_asset_route?(path)
    response["Content-Type"] = "font/woff2"
    response.body = HQ::RemoteUI.font_asset(path)
  when reference && HQ::RemoteUI::NOW_MASCOT_ASSETS.key?(path)
    response["Content-Type"] = "image/webp"
    response.body = HQ::RemoteUI.now_mascot_asset(path)
  else
    response["Content-Type"] = "application/json"
    response["Cache-Control"] = "no-store"
    visible = catalogs[request["Authorization"]]
    unless visible
      response.status = 401
      response.body = JSON.generate(error: "Unauthorized")
      next
    end

    payload = if path == "/projects"
      { projects: visible }
    elsif path == "/setup/summary" && !reference
      { setup: { auth: { required: true } } }
    elsif path == "/setup/onboarding" && !reference
      guide = { key: "codex", name: "Codex", documentation_url: "", install_command: "", verify_command: "codex --version", setup: "" }
      { setup: { harnesses: [], onboarding: { active: visible.empty?, welcome_workspace_path: "/fixture/welcome", agent_cli_guides: [guide] } } }
    elsif !reference && path == "/ui/fragments/catalog"
      visible_projects = visible.map { |item| item.transform_keys(&:to_s) }
      catalog = FixtureCatalog.new(visible_projects, [], [], [])
      ledger = TnextAgentLedger.new(catalog, request.query["sort"], request.query["q"], request.query["archived"] == "true")
      result = case request.query["view"]
      when "agents" then ledger.agents_view
      when "now" then ledger.now_view
      when "project"
        detail = ledger.project_view(request.query["key"])
        detail["project_overview"] = TnextCatalogViews.project_overview(detail["project"]) if detail["project"]
        detail
      end
      result&.merge("projects" => visible_projects)
    elsif reference
      case path
      when "/servers/resources"
        { servers: [local_server.merge(projects: visible, agents: [])] }
      when "/servers/resources/refresh"
        { accepted: true }
      when "/projects/atlas"
        { project: atlas.merge(git_metadata_known: false, git_metadata_state: "failed") } if visible.include?(atlas)
      when "/setup/summary"
        { setup: { counts: { projects: visible.size }, onboarding: { active: visible.empty? } } }
      when "/schedules"
        { schedules: [] }
      end
    end
    response.status = 404 unless payload
    response.body = JSON.generate(payload || { error: "Not found" })
  end
end

trap("TERM") { server.shutdown }
puts "http://127.0.0.1:#{server.listeners.first.addr[1]}"
$stdout.flush
server.start
