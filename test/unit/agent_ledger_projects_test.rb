# frozen_string_literal: true

require_relative "../../app/agent_catalog"
require_relative "../../app/agent_ledger"
require_relative "../../app/agent_switcher_view"
require_relative "../../app/now_view"

def project(key, name, group = nil)
  { "key" => key, "name" => name, "group" => group }
end

def server(key, projects, agents = [], archived = [], status: "online")
  { "key" => key, "name" => key.capitalize, "local" => key == "local", "status" => status,
    "projects" => projects, "agents" => agents, "archived_agents" => archived }
end

def check(label, servers, links, sort: "", query: "", owner: nil, archived: false, message: nil, directory: false)
  catalog = TnextOwnedCatalog.new("servers" => servers)
  ledger = TnextAgentLedger.new(catalog, sort, query, archived, nil, owner)
  result = directory ? ledger.directory_view : ledger.agents_view
  html = result.fetch("html")
  primary_links = html.scan(%r{<a (?:class="catalog-project-link" )?href="(#(?:agent|project)/[^"]+)" aria-label=}).flatten
  first = links.first
  if primary_links != links || result["first_href"] != first || (message && !html.include?(message))
    raise "#{label}: expected #{links.inspect} with first #{first.inspect}, got #{primary_links.inspect} with first #{result['first_href'].inspect}; missing message #{message.inspect}"
  end
  puts "PASS #{label}"
end

atlas = project("atlas-work", "Atlas Research", "Field Notes")
zeta = project("zeta", "Zeta Notes")
local = server("local", [zeta, atlas])
peer = server("east", [atlas])
check("default empty agent list", [local], [], message: "No agents")
check("explicit ascending", [local], %w[#project/atlas-work #project/zeta], sort: "project_asc", directory: true)
check("explicit descending", [local], %w[#project/zeta #project/atlas-work], sort: "project_desc", directory: true)
check("same name and scoped key", [local, peer], %w[#project/atlas-work #project/east%2Fatlas-work], query: " Atlas ", directory: true)
check("filtered to the peer", [local, peer], %w[#project/east%2Fatlas-work], owner: "east", query: "atlas", directory: true)

older = { "key" => "older", "name" => "Earlier note", "project_key" => "zeta", "created_at" => "2026-01-01T00:00:00Z" }
newer = older.merge("key" => "newer", "name" => "Atlas note", "created_at" => "2026-01-02T00:00:00Z")
running = older.merge("running" => true, "status" => "running")
running_catalog = TnextOwnedCatalog.new("servers" => [server("local", [zeta], [running])])
sport_shoe = 'm15 10.42 4.8-5.07 M19 18h3 M9.5 22 21.414 9.415A2 2 0 0 0 21.2 6.4l-5.61-4.208A1 1 0 0 0 14 3v2a2 2 0 0 1-1.394 1.906L8.677 8.053A1 1 0 0 0 8 9c-.155 6.393-2.082 9-4 9a2 2 0 0 0 0 4h14'
[
  TnextAgentLedger.new(running_catalog, "", "").agents_view,
  TnextNowView.new(running_catalog, []).render
].each do |view|
  raise "Running status must show the sport-shoe" unless view.fetch("html").match?(
    /role="img" aria-label="Running"[^>]*><svg[^>]*><path d="#{Regexp.escape(sport_shoe)}"/
  )
end
puts "PASS Running sport-shoe in Agents and Now"

retained = older.merge("key" => "retained", "archived" => true)
populated = server("local", [atlas, zeta], [older, newer], [retained])
[
  ["succeeded", "success", "Succeeded", "success"],
  ["succeeded", "no action", "No action", "default"],
  ["partial", "partial", "Partial", "success"],
  ["idle", "never run", "Never run", "default"]
].each do |status, result, label, tone|
  entry = older.merge("status" => status, "last_result" => result)
  child = running.merge("key" => "child", "name" => "Child", "delegation" => { "parent" => { "key" => entry["key"] } })
  catalog = TnextOwnedCatalog.new("servers" => [server("local", [zeta], [entry, child])])
  agents = TnextAgentLedger.new(catalog, "", "").agents_view.fetch("html")
  switcher = TnextAgentSwitcherView.new(catalog, {}).render.fetch("html")
  now = TnextNowView.new(catalog, []).render.fetch("html")
  mark = %(data-status="check" data-tone="#{tone}" role="img" aria-label="#{label}")
  raise "Agents status for #{label}" unless agents.include?(mark)
  raise "Switcher parent status for #{label}" unless switcher.include?(mark)
  raise "Now parent status for #{label}" unless now.include?(mark)
  raise "Missing running child for #{label}" unless now.include?("1 delegated agents running") &&
    now.include?('aria-label="Running"') && now.include?('aria-label="Open Child, Running, delegated agent"')
  puts "PASS parent status for #{label} with a running child"
end
check("agents omit empty projects", [populated], %w[#agent/newer #agent/older])
check("agent search omits empty projects", [populated], %w[#agent/newer], query: "atlas")
check("empty project group match", [populated], %w[#project/atlas-work], query: "FIELD NOTES", directory: true)
check("empty project key match", [populated], %w[#project/atlas-work], query: "atlas-work", directory: true)
check("unrelated projects excluded", [populated], %w[#agent/older], query: "Earlier")
check("no matches", [populated], [], query: "missing", message: "No matches")
check("archived results", [populated], %w[#agent/retained], archived: true)
check("archive search excludes active projects", [populated], [], archived: true, query: "atlas", message: "No matches")
check("agent matches project group", [
  server("local", [project("empty", "Atlas", "Unused"), project("zeta", "Zeta Notes", "Atlas")], [older])
], %w[#agent/older], query: "atlas")
check("onboarding", [server("local", [])], [], message: "No projects configured")
check("unavailable server", [local, server("east", [], status: "offline")], [], owner: "east",
      message: "Server data unavailable")
check("unavailable server with a cached project", [local, server("east", [atlas], status: "offline")], [],
      owner: "east", message: "Server data unavailable")

mixed = [
  older.merge("agent" => "codex", "model" => 1, "reasoning_effort" => true),
  newer.merge("agent" => 2, "model" => "Model A", "reasoning_effort" => "high")
]
catalog = TnextOwnedCatalog.new("servers" => [server("east", [zeta], mixed)])
html = TnextAgentSwitcherView.new(catalog, {}).render.fetch("html")
raise "Invalid peer metadata" unless html.include?("codex") && html.include?("Model A / high") &&
  !html.match?(%r{ / (?:1|2|true)\b})
puts "PASS switcher skips non-string peer metadata"

unnamed = server("local", [zeta], [older.merge("name" => nil)])
check("unnamed agent matches displayed key", [unnamed], %w[#agent/older], query: "older")
catalog = TnextOwnedCatalog.new("servers" => [unnamed])
reply = TnextAgentSwitcherView.new(catalog, { "q" => "older" }).render
raise "Missing unnamed agent" unless reply["first_key"] == "older" && reply["html"].include?('data-search-fields="[&quot;older&quot;')

# The classic peer orders equal timestamps by its own archive sequence.
# The first page consumes just 24 rows from its first 25-row window.
north = 27.downto(1).map { |i| retained.merge("key" => format("r%02d", i), "archived_at" => "2026-01-01T00:00:00Z") }
host = [retained.merge("key" => "recent", "archived_at" => "2026-01-02T00:00:00Z")]
streams = { "local" => host, "north" => north }
read_page = lambda do |page, cursor|
  positions = TnextAgentLedger.archive_positions(streams.keys.map { |key| { "key" => key } },
                                                 { "page" => page, "cursor" => cursor })
  windows = positions.map do |owner, offset|
    rows = streams.fetch(owner)
    boundary = (offset / 25 + 1) * 25
    server(owner, [zeta], [], rows[offset...boundary]).merge("archive_more" => boundary < rows.size)
  end
  ledger = TnextAgentLedger.new(TnextOwnedCatalog.new("servers" => windows), "agent_updated_desc", "", true, page)
  reply = ledger.agents_view
  ledger.paginate_archive(reply, positions)
  links = reply.fetch("html").scan(/href="(#agent\/[^"]+)" aria-label=/).flatten
  [links, reply["next_cursor"]]
end
pages = []
cursor = nil
3.times do |index|
  links, cursor = read_page.call(index + 1, cursor)
  pages << [links, cursor]
end
expected = ["#agent/recent"] + north.map { |row| "#agent/north%2F#{row['key']}" }
raise "Mixed pages lost or repeated rows: #{pages.inspect}" unless pages.flat_map(&:first) == expected
raise "Wrong window boundaries" unless pages.map { |links, _| links.size } == [25, 1, 2] && cursor.nil?
raise "Wrong peer offset" unless JSON.parse(pages.first.last) == { "north" => 24 }
raise "Previous page changed" unless read_page.call(2, pages.first.last) == pages[1] && read_page.call(1, nil) == pages[0]
puts "PASS mixed archive: 28 unique links, 25/1/2 rows, previous pages restored"
