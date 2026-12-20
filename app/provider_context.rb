# frozen_string_literal: true

module TnextProviderContext
  OVERFLOW = /context (?:window )?(?:is )?(?:full|exceeded|overflow)|maximum context length|too many tokens|context_length_exceeded/i
  CODEX_ID = /\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i
  module_function

  def consume(events, event)
    payload = TnextProviderUsage.object(event["payload"])
    signal = if event["type"] == "token_count"
               measurement(TnextProviderUsage.object(event["info"] || event))
             elsif event["type"] == "event_msg" && payload["type"] == "token_count"
               measurement(TnextProviderUsage.object(payload["info"]))
             elsif %w[compaction_end session_compact].include?(event["type"]) || event["subtype"] == "compact_boundary"
               compaction(event)
             elsif %w[error turn.failed result message_end].include?(event["type"])
               overflow(event)
             end
    events["context_signal"] = signal if signal
  end

  def measurement(info)
    use = TnextProviderUsage.object(info["last_token_usage"])
    used = TnextProviderUsage.number(use["total_tokens"] || info["context_tokens"])
    limit = TnextProviderUsage.number(info["model_context_window"] || info["context_window"])
    return unless used && limit && limit > 0

    ratio = used.to_f / limit
    return unless ratio.finite?

    state, summary = if ratio >= 0.95
                       ["critical", "Context is almost full"]
                     elsif ratio >= 0.80
                       ["warning", "Context pressure is high"]
                     else
                       ["normal", "Context pressure is low"]
                     end
    {
      "basis" => "measured", "state" => state, "summary" => summary, "used_tokens" => used.to_i,
      "limit_tokens" => limit.to_i, "utilization" => ratio
    }
  end

  def compaction(event)
    metadata = TnextProviderUsage.object(event["compact_metadata"] || event["compactMetadata"] || event["compaction"])
    before = TnextProviderUsage.number(metadata["pre_tokens"] || metadata["preTokens"])
    after = TnextProviderUsage.number(metadata["post_tokens"] || metadata["postTokens"] || metadata["estimatedTokensAfter"])
    {
      "basis" => before && after ? "measured" : "reported", "state" => "warning",
      "summary" => "The harness compacted this session",
      "detail" => "The harness compacted the session because of context pressure.",
      "used_tokens" => before, "post_compaction_tokens" => after
    }.compact
  end

  def overflow(event)
    message = TnextProviderUsage.object(event["message"])
    error = TnextProviderUsage.object(event["error"])
    text = [event["message"], message["errorMessage"], error["message"], error["code"], event["errors"]].flatten
    return unless text.any? { |value| value.is_a?(String) && value.match?(OVERFLOW) }

    {
      "basis" => "reported", "state" => "critical", "summary" => "The harness reported a context overflow",
      "detail" => "The active context reached the harness limit. Start a fresh agent before more work."
    }
  end

  def codex_rollout(home, session_id, started_at, max_event)
    return unless home.is_a?(String) && session_id.is_a?(String) && session_id.match?(CODEX_ID) && started_at

    root = File.realpath(File.join(home, "sessions"))
    files = Dir.glob(File.join(root, "????", "??", "??", "rollout-*-#{session_id}.jsonl"))
    return unless files.length == 1 && File.realpath(files.first) == files.first

    before = Time.iso8601(started_at)
    signal = {}
    File.open(files.first, "rb") do |stream|
      discard = false
      stream.each_line("\n", max_event + 1) do |line|
        complete = line.end_with?("\n")
        if complete && !discard && line.bytesize <= max_event
          event = parse_rollout_record(line, before)
          consume(signal, event) if event
        end
        discard = !complete
      end
    end
    signal["context_signal"]
  rescue SystemCallError, IOError, ArgumentError
    nil
  end

  def parse_rollout_record(line, cutoff)
    event = JSON.parse(line.force_encoding(Encoding::UTF_8))
    return unless event.is_a?(Hash) && event["type"] == "event_msg" &&
                  TnextProviderUsage.object(event["payload"])["type"] == "token_count"

    event if Time.iso8601(event["timestamp"].to_s) >= cutoff
  rescue JSON::ParserError, ArgumentError
    nil
  end
end
