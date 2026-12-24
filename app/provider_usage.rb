# frozen_string_literal: true

module TnextProviderUsage
  TOKEN_KEYS = %w[input_tokens cached_input_tokens cache_creation_input_tokens cache_read_input_tokens
                  output_tokens reasoning_output_tokens total_tokens].freeze
  CLAUDE_FIELDS = {
    "input_tokens" => "inputTokens", "output_tokens" => "outputTokens",
    "cache_creation_input_tokens" => "cacheCreationInputTokens", "cache_read_input_tokens" => "cacheReadInputTokens"
  }.freeze
  # Standard short-context USD per million input, cached input, output and cache write tokens.
  # The reference pricing table is pinned at Tycho 6375f0e. GPT-6.3 Astra is from Tycho 99334e9.
  OPENAI_PRICES = {
    "gpt-6.3-astra" => [8.0, 0.4, 40.0, 10.0],
    "gpt-6.2-sol" => [2.0, 0.1, 10.0, 2.5], "gpt-6.2-astra" => [8.0, 0.4, 40.0, 10.0],
    "gpt-6.1-terra" => [1.0, 0.05, 5.0, 1.25], "gpt-6.1-sol" => [2.0, 0.1, 10.0, 2.5],
    "gpt-6-astra" => [10.0, 1.0, 50.0, 12.5], "gpt-6-sol" => [2.0, 0.2, 10.0, 2.5],
    "gpt-6-luna" => [0.1, 0.01, 0.5, 0.125], "gpt-5.6-sol" => [5.0, 0.5, 30.0],
    "gpt-5.6-terra" => [2.5, 0.25, 15.0], "gpt-5.6-luna" => [1.0, 0.1, 6.0],
    "gpt-5.5" => [5.0, 0.5, 30.0], "gpt-5.4" => [2.5, 0.25, 15.0],
    "gpt-5.4-mini" => [0.75, 0.075, 4.5], "gpt-5.3-codex" => [1.75, 0.175, 14.0],
    "gpt-5.2" => [1.75, 0.175, 14.0], "gpt-5.2-codex" => [1.75, 0.175, 14.0],
    "gpt-5.1" => [1.25, 0.125, 10.0], "gpt-5.1-codex" => [1.25, 0.125, 10.0],
    "gpt-5.1-codex-max" => [1.25, 0.125, 10.0], "gpt-5.1-codex-mini" => [0.25, 0.025, 2.0],
    "gpt-5" => [1.25, 0.125, 10.0], "gpt-5-codex" => [1.25, 0.125, 10.0],
    "codex-mini-latest" => [1.5, 0.375, 6.0]
  }.freeze
  PRICING_SOURCE = "https://developers.openai.com/api/docs/pricing"
  module_function

  def object(value)
    value.is_a?(Hash) ? value : {}
  end

  def number(value)
    value if value.is_a?(Numeric) && value.finite? && value >= 0
  end

  def counts(values)
    TOKEN_KEYS.each_with_object({}) do |name, result|
      value = number(values[name])
      result[name] = value.to_i if value && value == value.to_i
    end
  end

  def consume(adapter, event, events)
    capture_provider_status(event, events)
    case adapter
    when "codex" then codex(event, events)
    when "claude" then claude(event, events)
    when "pi" then pi(event, events)
    when "opencode" then opencode(event, events)
    when "dsh" then dsh(event, events)
    when "agy" then agy(event, events)
    end
  end

  def codex(event, events)
    item = object(event["item"])
    if event["type"] == "item.completed" && item["type"] == "collab_tool_call" &&
       item["tool"] == "spawn_agent" && item["status"] == "completed" && Array(item["receiver_thread_ids"]).any?
      events["native_subagents_detected"] = true
    end
    return unless event["type"] == "turn.completed"

    raw = object(event["usage"])
    input = object(raw["input_tokens_details"])
    output = object(raw["output_tokens_details"])
    tokens = counts(raw.merge(
      "cached_input_tokens" => raw["cached_input_tokens"] || input["cached_tokens"],
      "cache_creation_input_tokens" => raw["cache_creation_input_tokens"] || raw["cache_write_tokens"] || raw["cache_write_input_tokens"] || input["cache_write_tokens"],
      "reasoning_output_tokens" => raw["reasoning_output_tokens"] || output["reasoning_tokens"]
    ))
    return if tokens.empty?

    events["usage"] = usage(tokens)
    events["pricing_context"] = %w[service_tier prompt_cache_retention].each_with_object({}) do |key, result|
      value = event[key] || raw[key]
      result[key] = value if value.is_a?(String)
    end
  end

  def claude(event, events)
    case event["type"]
    when "system"
      version = event["claude_code_version"]
      events["claude_version"] = version if event["subtype"] == "init" && version.is_a?(String)
    when "assistant"
      message = object(event["message"])
      parent = event["parent_tool_use_id"]
      if parent.is_a?(String) && !parent.empty?
        events["native_subagents_detected"] = true
        tokens = counts(object(message["usage"]))
        if !tokens.empty? && unique?(events, "claude-child", message["id"])
          group = (events["native_subagents"] ||= {})
          add_group(group, parent, tokens)
        end
      elsif Array(message["content"]).any? { |part| object(part)["type"] == "tool_use" && %w[Agent Task].include?(part["name"]) }
        events["native_subagents_detected"] = true
      end
    when "result"
      version = events["claude_version"].to_s
      events["claude_session_total"] = version.match?(/\A\d+\.\d+\.\d+\z/) && (version.split(".").map(&:to_i) <=> [2, 1, 277]) >= 0
      cost = number(event["total_cost_usd"])
      cost = nil if event["subtype"] == "error_during_execution" && cost == 0
      models = object(event["modelUsage"] || event["model_usage"]).each_with_object({}) do |(name, details), results|
        detail = object(details)
        normalized = CLAUDE_FIELDS.each_with_object({}) { |(key, wire), values| values[key] = detail[key] || detail[wire] }
        add_group(results, name, costs(counts(normalized), number(detail["costUSD"] || detail["cost_usd"])))
      end
      events["usage"] = usage(counts(object(event["usage"])), cost, models)
    end
  end

  def pi(event, events)
    events["native_subagents_detected"] = true if %w[tool_execution_start tool_execution_end].include?(event["type"]) && event["toolName"] == "subagent"
    return unless event["type"] == "message_end"

    message = object(event["message"])
    events["native_subagents_detected"] = true if message["role"] == "toolResult" && message["toolName"] == "subagent"
    return unless message["role"] == "assistant" && unique?(events, "pi-message", message["id"] || message["timestamp"])

    raw = object(message["usage"])
    tokens = counts(
      "input_tokens" => raw["input"], "output_tokens" => raw["output"],
      "cache_read_input_tokens" => raw["cacheRead"], "cache_creation_input_tokens" => raw["cacheWrite"],
      "total_tokens" => raw["totalTokens"]
    )
    accumulate(events, tokens, number(object(raw["cost"])["total"]), message["model"])
  end

  def opencode(event, events)
    part = object(event["part"])
    if event["type"] == "tool_use" && part["tool"] == "task"
      metadata = object(object(part["state"])["metadata"])
      events["native_subagents_detected"] = true if metadata["sessionId"] || metadata["sessionID"]
    end
    return unless event["type"] == "step_finish" && unique?(events, "opencode-step", part["id"])

    raw = object(part["tokens"] || event["usage"] || object(event["message"])["usage"])
    cache = object(raw["cache"])
    tokens = counts(
      "input_tokens" => raw["input_tokens"] || raw["input"] || raw["prompt_tokens"],
      "output_tokens" => raw["output_tokens"] || raw["output"] || raw["completion_tokens"],
      "reasoning_output_tokens" => raw["reasoning_output_tokens"] || raw["reasoning"],
      "total_tokens" => raw["total_tokens"] || raw["total"],
      "cache_creation_input_tokens" => raw["cache_creation_input_tokens"] || raw["cache_write_input_tokens"] || cache["write"],
      "cache_read_input_tokens" => raw["cache_read_input_tokens"] || cache["read"]
    )
    accumulate(events, tokens, number(part["cost"] || event["total_cost_usd"] || event["cost"] || raw["cost"]))
  end

  def dsh(event, events)
    return unless event["type"] == "status" && event["phase"] == "step_end"

    raw = object(event["usage"])
    tokens = counts(
      "input_tokens" => raw["inputTokens"], "output_tokens" => raw["outputTokens"],
      "cache_read_input_tokens" => raw["cacheReadTokens"], "cache_creation_input_tokens" => raw["cacheWriteTokens"]
    )
    accumulate(events, tokens, nil) if unique?(events, "dsh-step", event["stepId"])
  end

  def agy(event, events)
    return unless event["event"] == "result" && events["completed"] && !events["failed"]

    raw = object(object(event["result"])["usage"])
    tokens = counts(raw.merge("cache_read_input_tokens" => raw["cache_read_tokens"]))
    events["usage"] = usage(tokens) unless tokens.empty?
  end

  def capture_provider_status(event, events)
    error = object(event["error"])
    status = case event["type"]
             when "rate_limit_event", "rate_limit", "provider_status"
               details = event["rate_limit_info"] || event["rateLimitInfo"] || event["status"]
               details.is_a?(Hash) ? details : event
             when "turn.failed", "error"
               error if error["code"] || error["reset_at"]
             end
    return unless status && !status.empty?

    reset = status["resetsAt"] || status["reset_at"] || status["resets_at"]
    reset = text(reset, 128) if reset.is_a?(String)
    reset = nil unless reset.is_a?(String) || reset.is_a?(Integer)
    events["provider_status"] = {
      "code" => text(status["code"] || status["status"], 128),
      "message" => text(status["message"], 4096), "reset_at" => reset
    }
  end

  def text(value, limit)
    value.is_a?(String) ? value.byteslice(0, limit).scrub : ""
  end

  def unique?(events, source, id)
    return true unless id.is_a?(String) || id.is_a?(Integer)

    key = [source, id]
    seen = events["usage_ids"] ||= {}
    return false if seen[key]

    seen[key] = true
  end

  def add_group(groups, name, values)
    return unless name.is_a?(String) && !name.empty? && !values.empty?

    name = text(name, 128)
    return unless groups.key?(name) || groups.length < 40

    groups[name] = add_counts(groups[name] || {}, values)
  end

  def add_counts(first, second)
    first.merge(second) { |_, left, right| left + right }
  end

  def costs(tokens, cost)
    cost.nil? ? tokens : tokens.merge("cost_usd" => cost)
  end

  def usage(tokens, cost = nil, models = {})
    return if tokens.empty? && cost.nil? && models.empty?

    { "tokens" => tokens, "models" => models, "native_subagents" => {}, "cost_usd" => cost }
  end

  def accumulate(events, tokens, cost, model = nil)
    current = usage(tokens, cost)
    return unless current

    add_group(current["models"], model, costs(tokens, cost))
    events["usage"] = combine(events["usage"], current)
  end

  def combine(first, second)
    return second unless first
    return first unless second

    amounts = [first["cost_usd"], second["cost_usd"]].compact
    merged = usage(add_counts(first["tokens"], second["tokens"]), amounts.empty? ? nil : amounts.sum,
                   merge_groups(first["models"], second["models"]))
    merged["native_subagents"] = merge_groups(first["native_subagents"], second["native_subagents"])
    merged
  end

  def merge_groups(first, second)
    combined = first.dup
    second.each { |name, detail| add_group(combined, name, detail) }
    combined
  end

  def estimate(tokens, context, model, now)
    model = model.to_s.strip.downcase.sub(/\Aopenai\./, "").sub(/-\d{4}-\d{2}-\d{2}\z/, "")
    model = "gpt-5.6-sol" if model == "gpt-5.6"
    rates = OPENAI_PRICES[model]
    input, cached, output, written = tokens.values_at("input_tokens", "cached_input_tokens", "output_tokens", "cache_creation_input_tokens")
    written ||= 0
    return unless rates && input && cached && output && cached + written <= input

    read_rate, cached_rate, output_rate, write_rate = rates
    tier = context["service_tier"].to_s.downcase
    multiplier = tier_rate(model, tier, now)
    retention = context["prompt_cache_retention"].to_s
    return unless multiplier && ["", "30m", "12h"].include?(retention)
    return if retention == "12h" && !current_openai_model?(model)
    return if written > 0 && !write_rate

    write_rate = (write_rate || 0) * (retention == "12h" ? 2 : 1)
    ((input - cached - written) * read_rate + cached * cached_rate + output * output_rate +
      written * write_rate) * multiplier / 1_000_000.0
  end

  def tier_rate(model, tier, now)
    return 1.0 if ["", "standard", "default", "auto"].include?(tier)
    return unless current_openai_model?(model)
    return 2.0 if %w[fast priority].include?(tier)
    return 0.5 if tier == "batch" || (tier == "flex" && model == "gpt-6.1-terra")

    (now < Time.utc(2027, 3, 1, 8) ? 3.0 : 6.0) if tier == "ultrafast" && model.start_with?("gpt-6.2-")
  end

  def current_openai_model?(model)
    %w[gpt-6.3-astra gpt-6.2-sol gpt-6.2-astra gpt-6.1-terra].include?(model)
  end
end
