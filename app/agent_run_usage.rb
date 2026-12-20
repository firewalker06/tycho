# frozen_string_literal: true

module TnextAgentRunUsage
  TOKEN_FIELDS = {
    "input_tokens" => "inputTokens", "cached_input_tokens" => "cacheReadInputTokens",
    "cache_creation_input_tokens" => "cacheCreationInputTokens", "cache_read_input_tokens" => "cacheReadInputTokens",
    "output_tokens" => "outputTokens", "reasoning_output_tokens" => "reasoningOutputTokens",
    "total_tokens" => "totalTokens"
  }.freeze

  private

  def usage_amount(value)
    value if value.is_a?(Numeric) && value.finite? && value >= 0
  end

  def usage_counts(value)
    return {} unless value.is_a?(Hash)

    counts = {}
    TOKEN_FIELDS.each do |name, alternate|
      number = usage_amount(value[name] || value[alternate])
      counts[name] = number.to_i if number
    end
    counts
  end

  def usage_breakdown(value)
    return {} unless value.is_a?(Hash)

    results = {}
    value.to_a.first(40).each do |name, details|
      next unless details.is_a?(Hash)

      counts = usage_counts(details)
      cost = usage_amount(details["cost_usd"] || details["costUSD"])
      counts["cost_usd"] = cost if cost
      results[limited_text(name, 128)] = counts unless counts.empty?
    end
    results
  end

  def collect_usage(events, event)
    usage = usage_counts(event["usage"])
    models = usage_breakdown(event["model_usage"] || event["modelUsage"])
    subagents = usage_breakdown(event["native_subagent_usage"])
    cost = usage_amount(event["total_cost_usd"] || event.dig("usage", "cost_usd")) if event["usage"].is_a?(Hash)
    cost ||= usage_amount(event["total_cost_usd"])
    return if usage.empty? && models.empty? && subagents.empty? && !cost

    events["usage"] = { "tokens" => usage, "models" => models, "native_subagents" => subagents, "cost_usd" => cost }
  end

  def collect_provider_status(events, event)
    status = event["rate_limit_info"] || event["status"] || event["error"]
    status = event unless status.is_a?(Hash)
    message = limited_text(status["message"], 4096)
    code = limited_text(status["code"] || status["status"] || event["code"], 128)
    reset = status["resetsAt"] || status["reset_at"] || status["resets_at"]
    reset = limited_text(reset, 128) if reset.is_a?(String)
    reset = nil unless reset.is_a?(String) || reset.is_a?(Integer)
    return if message.empty? && code.empty? && !reset

    events["provider_status"] = { "code" => code, "message" => message, "reset_at" => reset }
  end

  def save_run_usage(record, events)
    usage = events["usage"]
    record["provider_status"] = events["provider_status"]
    record["run_usage"] = usage
    return unless usage

    history = Array(record["history"])
    prior = history.last
    measured_prior = history.reverse.find { |run| run["cost_snapshot"].is_a?(Hash) }
    previous = measured_prior && measured_prior["cost_snapshot"]
    measured = usage["cost_usd"]
    prior_cost = previous && usage_amount(previous["amount_usd"])
    total = (measured || 0) + (prior_cost || 0) if measured || prior_cost
    complete = measured && (!prior || (previous && previous["through_run_count"] == prior["run_count"] && previous["coverage"] == "complete"))
    record["cost_snapshot"] = {
      "currency" => "USD", "run_cost_scope" => "run", "run_amount_usd" => measured,
      "amount_usd" => total, "coverage" => complete ? "complete" : "partial",
      "through_run_count" => record["run_count"]
    }
  end

  def usage_block(run, usage, status)
    return unless usage || status

    {
      "kind" => "agent_usage", "content" => "Run usage", "created_at" => run["finished_at"] || run["output_started_at"],
      "metadata" => { "run_id" => run["current_run_id"], "run_number" => run["run_count"], "usage" => usage, "provider_status" => status }
    }
  end
end
