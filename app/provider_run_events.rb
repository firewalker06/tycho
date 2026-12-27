# frozen_string_literal: true

require_relative "provider_usage"

module TnextProviderRunEvents
  private

  def provider_usage_state(record, events)
    meter = TnextProviderUsage
    prior = Array(record["history"]).last
    previous = prior && prior["provider_baseline"]
    same_session = previous && previous["session_id"] == record["session_id"] &&
      previous["adapter"] == run_adapter(record)
    previous = nil unless same_session
    current = events["usage"]
    completed_usage = record["retry_usage"]
    status = events["provider_status"] || record["provider_status"]
    native = events["native_subagents_detected"] || record["native_subagents_detected"]
    session_total = nil
    observed = nil
    baseline = nil
    basis = "harness_estimate"
    adapter = run_adapter(record)
    if adapter == "codex"
      current ||= completed_usage
      if current
        observed = current["tokens"]
        baseline = { "tokens" => observed }
        tokens = provider_token_delta(observed, previous && previous["tokens"], record["provider_resumed"])
        model = events["pricing_context"] || record["retry_pricing_context"] || {}
        saved = record["cost_snapshot"]
        cost = if saved && saved["token_snapshot"] == observed && saved["run_tokens"] == tokens
                 saved["run_amount_usd"]
               elsif !tokens.empty?
                 meter.estimate(tokens, model, record["model"], Time.now.utc)
               end
        current = current.merge("tokens" => tokens.empty? ? observed : tokens, "cost_usd" => cost)
        basis = "api_list_price_estimate"
      end
    elsif adapter == "claude" && (events["claude_session_total"] || record["retry_claude_session_total"])
      current ||= completed_usage
      if current
        session_total = current["cost_usd"]
        older_amount = previous && previous["amount_usd"]
        delta = if !record["provider_resumed"]
                  session_total
                elsif session_total && older_amount && session_total >= older_amount
                  session_total - older_amount
                end
        baseline = { "amount_usd" => session_total } if !older_amount || (session_total && session_total >= older_amount)
        current = current.merge("cost_usd" => delta)
      end
    else
      current = meter.combine(completed_usage, current)
    end
    if current
      groups = meter.merge_groups(record["retry_subagents"] || {}, events["native_subagents"] || {})
      current = current.merge("native_subagents" => groups, "native_subagents_detected" => !!native)
    end
    if baseline && record["session_id"]
      baseline = baseline.merge("session_id" => record["session_id"], "adapter" => adapter)
    end
    snapshot = provider_cost_snapshot(record, prior, current, session_total, basis)
    if snapshot && observed
      snapshot["token_snapshot"] = observed
      snapshot["run_tokens"] = tokens unless tokens.empty?
    end
    { "run_usage" => current, "provider_status" => status,
      "provider_baseline" => baseline, "native_subagents_detected" => !!native, "cost_snapshot" => snapshot }
  end

  def provider_token_delta(observed, baseline, resumed)
    return observed unless resumed
    return {} unless baseline.is_a?(Hash)

    observed.each_with_object({}) do |(name, value), tokens|
      prior = baseline[name]
      tokens[name] = prior ? [value - prior, 0].max : value
    end
  end

  def provider_cost_snapshot(record, prior, usage, session_total, basis)
    previous = Array(record["history"]).reverse.find { |run| run["cost_snapshot"].is_a?(Hash) }
    previous_snapshot = previous && previous["cost_snapshot"]
    prior_amount = previous_snapshot && previous_snapshot["amount_usd"]
    return if !usage && prior_amount.nil?

    run_amount = usage && usage["cost_usd"]
    basis = previous_snapshot["basis"] || basis if run_amount.nil? && previous_snapshot
    known = [prior_amount, run_amount].compact
    amount = session_total || (known.sum unless known.empty?)
    adjacent = previous && prior && previous["current_run_id"] == prior["current_run_id"]
    complete = session_total || (!run_amount.nil? && (!prior || (adjacent && previous_snapshot["coverage"] == "complete")))
    {
      "currency" => "USD", "run_cost_scope" => "run", "run_amount_usd" => run_amount,
      "amount_usd" => amount, "coverage" => complete ? "complete" : amount ? "partial" : "unavailable",
      "through_run_count" => record["run_count"], "basis" => amount ? basis : "unavailable",
      "source" => basis == "api_list_price_estimate" && amount ? TnextProviderUsage::PRICING_SOURCE : nil
    }.compact
  end

  def save_retry_usage(record, events)
    usage = events["usage"]
    if usage
      if run_adapter(record) == "codex" || events["claude_session_total"]
        record["retry_usage"] = usage
      else
        record["retry_usage"] = TnextProviderUsage.combine(record["retry_usage"], usage)
      end
    end
    record["context_signal"] = events["context_signal"] || provider_rollout_context(record, events) || record["context_signal"]
    record["provider_status"] = events["provider_status"] || record["provider_status"]
    record["retry_pricing_context"] = events["pricing_context"] || record["retry_pricing_context"]
    record["retry_claude_session_total"] ||= events["claude_session_total"]
    record["retry_subagents"] = TnextProviderUsage.merge_groups(record["retry_subagents"] || {}, events["native_subagents"] || {})
    record["native_subagents_detected"] ||= events["native_subagents_detected"]
  end

  def usage_block(run, usage, status)
    return unless usage || status

    observed_at = run["finished_at"] || run["attempt_output_started_at"] || run["output_started_at"] || run["started_at"]
    {
      "kind" => "agent_usage", "content" => "Run usage", "created_at" => observed_at,
      "metadata" => { "run_id" => run["current_run_id"], "run_number" => run["run_count"], "usage" => usage, "provider_status" => status }
    }
  end

  def provider_notice(kind, content, metadata)
    message("system", content, timestamp).merge("kind" => kind, "metadata" => metadata)
  end
end
