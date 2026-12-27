# frozen_string_literal: true

require "cgi"
require_relative "../support/original_server"
require_relative "../support/provider_host"
require_relative "../support/assertions"
require_relative "../fixtures/parity_provider"
include Assertions

class ParityHost < ProviderHost
  def fixture(adapter)
    wrapper("fixture-#{adapter}", File.expand_path("../fixtures/parity_provider.rb", __dir__), adapter)
  end

  def create(adapter = "codex", prompt: "priced-first", model: "gpt-6.2-sol")
    request("/agents", {project_key: "fixture", agent: adapter, name: prompt, start: true, model: model,
      sandbox_mode: "read-only", prompt: prompt, response_style_mode: "disabled"}).fetch("agent")
  end

  def summaries(agent)
    blocks = conversation(agent)
    blocks.fetch("run_summaries") { blocks.fetch("conversation").select { |entry| entry["kind"] == "run_summary" } }
  end

  def cost(agent, index = 0)
    summaries(agent).fetch(index).dig("metadata", "cost_snapshot")
  end

  def selected_run(agent)
    id = agent.fetch("current_run_id")
    matches = summaries(agent).map { |block| block.fetch("metadata") }.select { |row| row["run_id"] == id }
    raise "Expected one summary for #{id}" unless matches.one?
    {key: agent.fetch("key"), run_id: id, summary_id: matches.first.fetch("summary_id"), run_number: matches.first.fetch("run_number")}
  end
end

class OriginalHost < ParityHost
  include OriginalServer

  def initialize(root, ruby, source)
    super(root, [])
    configure_original(ruby, source, @env.fetch("TYCHO_CODEX"))
    @env["TYCHO_CLAUDE_BIN"] = @env.fetch("TYCHO_CLAUDE")
  end

  alias start start_original
end

def check_tools(host, agent, commands, marker: false)
  transcript = host.conversation(agent).fetch("conversation").map { |block| block.fetch("content") }
  positions = commands.map do |command|
    transcript.index { |block| block.include?(command.lines.first.chomp) } || raise("Missing #{command}")
  end
  equal(positions.uniq.sort, positions)
  assert(transcript.index { |text| text.include?("Before fixture tools") } < positions.first) if marker
end

def exercise(host, original)
  host.start
  data = host.terminal(host.create(prompt: "data-only"))
  equal("succeeded", data["status"])
  broken = host.terminal(host.create(prompt: "compound-waits"))
  equal("stopped", broken["status"])
  check_tools(host, data, ParityProvider::DATA_ONLY)
  unless original
    notices = host.history(broken, "system_notice")
    assert(notices.any? { |row| row.dig("metadata", "trigger_call_id") == "fixture-tool-7" &&
      row.dig("metadata", "blocking_call_count") == 3 }, notices)
  end
  check_tools(host, broken, ParityProvider::DATA_ONLY + ParityProvider::COMPOUND_WAITS.first(2), marker: true)

  priced = host.terminal(host.create)
  { "gpt-5.6-luna" => [0.2, 0.02, 1.2], "gpt-5.6-terra" => [2.0, 0.2, 12.0] }.each do |model, rates|
    %w[input cached-input output].each_with_index do |kind, index|
      run = host.terminal(host.create(prompt: "rate-only #{kind}", model: model))
      close_amount(host.cost(run)["amount_usd"], rates[index])
    end
  end
  saved = host.cost(priced)
  close_amount(saved["amount_usd"], 0.00562)
  host.send_prompt(priced, "zero-resume")
  resumed = host.terminal(priced, 2)
  equal(priced["session_id"], resumed["session_id"])
  snapshot = host.cost(resumed, 1)
  close_amount(snapshot["run_amount_usd"], 0.002492)
  close_amount(snapshot["amount_usd"], 0.008112)
  equal(3, snapshot.dig("token_snapshot", "reasoning_output_tokens"))
  equal(0, snapshot.dig("run_tokens", "reasoning_output_tokens"))
  equal(40, snapshot.dig("run_tokens", "cache_creation_input_tokens"))

  host.send_prompt(priced, "without-provider-measurement")
  missing = host.terminal(priced, 3)
  partial = host.cost(missing, 2)
  close_amount(partial["amount_usd"], 0.008112)
  equal("partial", partial["coverage"])
  unfunded = host.terminal(host.create(prompt: "unpriced-retention", model: "gpt-5.4"))
  equal(nil, host.cost(unfunded)["amount_usd"])
  zero = host.terminal(host.create(prompt: "known-zero"))
  close_amount(host.cost(zero)["amount_usd"], 0.0)

  mixed = host.terminal(host.create("claude", prompt: "mixed-model-attribution", model: "claude-sonnet-4-5"))
  close_amount(host.cost(mixed)["amount_usd"], 1.5)
  host.send_prompt(mixed, "Continue with the same two models")
  mixed_resumed = host.terminal(mixed, 2)
  close_amount(host.cost(mixed_resumed, 1)["run_amount_usd"], 0.0)
  close_amount(host.cost(mixed_resumed, 1)["amount_usd"], 1.5)
  large = host.terminal(host.create("claude", prompt: "large-estimate", model: "claude-sonnet-4-5"))
  close_amount(host.cost(large)["amount_usd"], 1000.0)

  host.stop
  host.start
  equal(saved, host.cost(priced))
  rows = [[priced, "$0.0056"], [resumed, "$0.0081"], [missing, "$0.0081+"], [unfunded, "Unavailable"],
    [zero, "$0.0000"], [mixed, "~$1.50"], [mixed_resumed, "~$1.50"], [large, "~$1,000.00"]]
  if original
    results = host.history(mixed, "summary").map { |row| row["metadata"] }.select { |row| row["event_type"] == "result" }
    equal(2, results.size)
    equal(120, results.last.dig("model_usage", "claude-haiku-4-5", "inputTokens"))
    equal(1.0, results.last.dig("model_usage", "claude-sonnet-4-5", "costUSD"))
    input = {origin: host.origin, token: host.token, rows: rows.map { |agent, cost| host.selected_run(agent).merge(expected: cost) },
      data_key: data["key"], stopped: host.selected_run(broken), mixed_key: mixed["key"]}
    output, status = Open3.capture2("node", File.expand_path("../browser/provider_parity_original_browser.cjs", __dir__),
      stdin_data: input.to_json)
    print output
    assert(status.success?, "Original browser check failed")
  else
    live = host.history(resumed, "agent_usage").last.dig("metadata", "usage")
    equal({"input_tokens" => 1000, "cached_input_tokens" => 120, "cache_creation_input_tokens" => 40,
      "output_tokens" => 70, "reasoning_output_tokens" => 0}, live["tokens"])
    convo = host.request("/ui/fragments/agents/#{mixed['key']}", html: true)
    %w[claude-sonnet-4-5 claude-haiku-4-5 ~$0.0000].each { |value| assert(convo.include?(value), value) }
    assert(host.request("/ui/fragments/agents/#{unfunded['key']}", html: true).include?("Unpriced"))
    rows.each do |agent, expected|
      id = agent.fetch("current_run_id")
      html = host.request("/ui/fragments/agents/#{agent['key']}?summary=#{id}", html: true)
      equal(id, html[/data-selected-run="([^"]+)"/, 1])
      metric = html[%r{<dt>Est\. total cost</dt>\s*<dd>(.*?)</dd>}m, 1]
      equal(expected, CGI.unescapeHTML(metric.gsub(/<[^>]*>/, "")).strip)
    end
  end
  {original: original, compound_waits: 3, data_commands: 5, ordered_tool_events: true,
    saved_prior_summary: true, selected_summary_costs: rows.map(&:last), mixed_model_attribution: true}
end

trap("TERM") { exit 143 }
original = ARGV.first == "--original"
ARGV.shift if original || ARGV.first == "--"
abort "Supply --original RUBY SOURCE or a host command" if ARGV.empty? || (original && ARGV.size != 2)
Dir.mktmpdir("tnext-provider-parity-") do |dir|
  klass = original ? OriginalHost : ParityHost
  args = original ? ARGV : [ARGV]
  puts JSON.generate(klass.open(dir, *args) { |host| exercise(host, original) })
end
