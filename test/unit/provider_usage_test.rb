# frozen_string_literal: true

require "json"
require_relative "../../app/provider_usage"
require_relative "../support/assertions"

include Assertions

MODEL = "gpt-6.3-astra"
# 700 uncached input, 100 cached reads, 200 cache writes and 100 output tokens.
USAGE = { "input_tokens" => 1_000, "cached_input_tokens" => 100, "cache_write_tokens" => 200, "output_tokens" => 100 }.freeze
NOW = Time.utc(2026, 12, 11)

# Follow the path of a Codex event: parse the usage and tier, then price the tokens.
def astra_cost(tier, retention, usage = USAGE)
  events = {}
  event = { "type" => "turn.completed", "service_tier" => tier, "prompt_cache_retention" => retention, "usage" => usage }.compact
  TnextProviderUsage.consume("codex", event, events)
  TnextProviderUsage.estimate(events.fetch("usage").fetch("tokens"), events.fetch("pricing_context"), MODEL, NOW)
end

def equal_cost(expected, actual, label)
  assert(actual && (actual - expected).abs < 1e-12, "#{label}: expected #{expected}, got #{actual.inspect}")
end

# Frozen in Tycho's openai_model_pricing_test.rb at 99334e9. These are fixture values, not billing guidance.
{
  %w[standard 30m] => 0.01164, %w[standard 12h] => 0.01364, %w[fast 12h] => 0.02728,
  %w[priority 30m] => 0.02328, %w[batch 12h] => 0.00682
}.each { |(tier, retention), amount| equal_cost(amount, astra_cost(tier, retention), "#{tier} #{retention}") }

# One kind of token at a time, so a read or write that is counted twice changes the amount.
{
  "uncached input" => [{}, 0.008], "cached reads" => [{ "cached_input_tokens" => 1_000 }, 0.0004],
  "cache writes" => [{ "cache_write_tokens" => 1_000 }, 0.01]
}.each do |label, (tokens, amount)|
  usage = { "input_tokens" => 1_000, "cached_input_tokens" => 0, "output_tokens" => 0 }.merge(tokens)
  equal_cost(amount, astra_cost("standard", "30m", usage), label)
end

[%w[flex 30m], %w[ultrafast 30m], %w[unknown 30m], %w[standard 24h]].each do |tier, retention|
  assert(astra_cost(tier, retention).nil?, "#{tier} #{retention} must stay unavailable")
end

puts "PASS GPT-6.3 Astra estimates by service tier and cache retention"
