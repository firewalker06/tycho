# frozen_string_literal: true

require "digest"
require "json"
require "time"

module HQ
  class ContextPressure
    WARNING_RATIO = 0.80
    CRITICAL_RATIO = 0.95
    RUN_START = /\A=== \[([0-9-]{10} [0-9:]{8})\] start(?: failed)? ===\s*\z/
    CODEX_SESSION_ID = /\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i
    OVERFLOW_PATTERN = /(?:context (?:window )?(?:is )?(?:full|exceeded|overflow)|maximum context length|too many tokens)/i

    def initialize(agent)
      @agent = agent
    end

    def snapshot
      raw = raw_context
      signal = raw.fetch(:signal)
      if HQ.harness_adapter(@agent.agent) == "codex" && (signal.nil? || signal["stale"])
        rollout = if @agent.archived? && raw[:rollout_checked]
                    raw[:rollout_signal]
                  else
                    rollout_signal(raw)
                  end
        if @agent.archived?
          raw[:rollout_checked] = true
          raw[:rollout_signal] = rollout
        end
        signal = rollout || signal
      end
      return unknown_snapshot(raw.fetch(:has_events)) unless signal

      signal_id = Digest::SHA256.hexdigest(JSON.generate(signal))
      acknowledged = @agent.context_pressure_acknowledged_signal.to_s == signal_id
      dismissed = @agent.context_pressure_dismissed
      signal.merge(
        "signal_id" => signal_id,
        "acknowledged" => acknowledged,
        "dismissed" => dismissed,
        "warning" => signal.fetch("warning", true) && !acknowledged && !dismissed,
        "actions" => available_actions
      )
    rescue StandardError => error
      unknown_snapshot(false, "Context telemetry could not be read: #{error.class}")
    end

    def raw_snapshot
      raw_context
    end

    def load_raw_snapshot!(raw, verified: false)
      return unless raw.is_a?(Hash)

      raw = {
        signal: raw[:signal] || raw["signal"],
        run_start: raw[:run_start] || raw["run_start"],
        session_id: raw[:session_id] || raw["session_id"],
        has_events: raw[:has_events] || raw["has_events"],
        rollout_checked: raw[:rollout_checked] || raw["rollout_checked"],
        rollout_signal: raw[:rollout_signal] || raw["rollout_signal"]
      }
      @raw_cache = [verified ? :indexed : file_stamp(@agent.raw_log_path), raw]
    end

    def indexed_raw_snapshot?
      @raw_cache&.first == :indexed
    end

    private

    def raw_context
      stamp = file_stamp(@agent.raw_log_path)
      cached = @raw_cache
      return cached.last if cached && (cached.first == :indexed || cached.first == stamp)

      evidence, run_start, latest_run = scan_events
      codex = HQ.harness_adapter(@agent.agent) == "codex"
      session = evidence.reverse_each.find do |entry|
        entry["run_index"] == latest_run && entry["event"]["type"] == "thread.started" &&
          valid_codex_session_id?(entry["event"]["thread_id"])
      end
      result = {
        signal: best_signal(evidence, codex ? latest_run : evidence.last&.fetch("run_index")),
        run_start: run_start,
        session_id: session&.dig("event", "thread_id"),
        has_events: !evidence.empty?
      }
      @raw_cache = [stamp, result]
      result
    end

    def rollout_signal(raw)
      cutoff = rollout_cutoff(raw[:run_start])
      return unless cutoff

      measurement, timestamp = rollout_measurement(raw[:session_id] || @agent.session_id)
      return unless measurement

      return stale_measurement(measurement) if timestamp < cutoff

      classify_measurement(measurement).merge("stale" => false)
    end

    def rollout_cutoff(marker)
      started_at = @agent.last_run&.started_at || @agent.started_at
      if marker && started_at&.getlocal&.strftime("%Y-%m-%d %H:%M:%S") != marker
        started_at = Time.strptime(marker, "%Y-%m-%d %H:%M:%S")
      end
      return unless started_at

      # A legacy start time has only second precision. Samples from within
      # that second cannot be assigned to either run with confidence.
      started_at.nsec.zero? ? started_at + 1 : started_at
    rescue ArgumentError
      nil
    end

    def rollout_measurement(session_id)
      return unless valid_codex_session_id?(session_id)

      home = ENV["CODEX_HOME"]
      root = File.realpath(File.join(home.to_s.empty? ? File.expand_path("~/.codex") : home, "sessions"))
      scope = [root, session_id]
      cached_scope, path = @rollout_location
      if cached_scope != scope || !file_stamp(path)
        paths = Dir.glob("????/??/??/rollout-*-#{session_id}.jsonl", base: root)
        path = paths.one? ? File.join(root, paths.first) : nil
        @rollout_location = [scope, path]
      end
      return unless path && File.realpath(path) == path

      stamp = [path, file_stamp(path)]
      cached = @rollout_cache
      return cached.last if cached && cached.first == stamp

      measurement = nil
      File.foreach(path) do |line|
        next unless line.valid_encoding?

        event = JSON.parse(line)
        next unless hash_dig(event, "type") == "event_msg"
        next unless hash_dig(event, "payload", "type") == "token_count"

        timestamp = rollout_timestamp(event["timestamp"])
        next unless timestamp

        signal = measured_context_signal(event)
        measurement = [signal, timestamp] if signal
      rescue JSON::ParserError
        next
      end
      @rollout_cache = [stamp, measurement]
      measurement
    rescue SystemCallError, IOError
      nil
    end

    def rollout_timestamp(value)
      Time.iso8601(value) if value.is_a?(String)
    rescue ArgumentError
      nil
    end

    def valid_codex_session_id?(value)
      value.is_a?(String) && CODEX_SESSION_ID.match?(value)
    end

    def file_stamp(path)
      return unless path

      stat = File.stat(path)
      [stat.ino, stat.size, stat.mtime] if stat.file?
    rescue SystemCallError
      nil
    end

    def hash_dig(value, *keys)
      keys.reduce(value) { |parent, key| parent[key] if parent.is_a?(Hash) }
    end

    def scan_events
      return [[], nil, -1] unless File.file?(@agent.raw_log_path)

      run_index = -1
      run_start = nil
      evidence = File.foreach(@agent.raw_log_path).each_with_index.filter_map do |line, event_index|
        next unless line.valid_encoding?

        if line.start_with?("=== [") && line.include?(" start")
          run_index += 1
          run_start = line[RUN_START, 1]
        end
        text = line.strip
        next unless text.start_with?("{")

        event = JSON.parse(text)
        { "event" => event, "run_index" => run_index, "event_index" => event_index }
      rescue JSON::ParserError
        nil
      end
      [evidence, run_start, run_index]
    end

    def best_signal(evidence, latest_run_index)
      signals = evidence.filter_map do |entry|
        event = entry.fetch("event")
        signal = measured_context_signal(event) || compaction_signal(event) || overflow_signal(event)
        signal&.merge(
          "run_index" => entry.fetch("run_index"),
          "event_index" => entry.fetch("event_index")
        )
      end
      signal = signals.max_by { |candidate| candidate.fetch("event_index", -1) }
      return unless signal

      run_index = signal.fetch("run_index", -1)
      signal = signal.except("run_index", "event_index")
      if signal["source"] == "harness_context_window"
        return stale_measurement(signal) if latest_run_index && run_index < latest_run_index

        signal = classify_measurement(signal)
      end

      signal.merge("stale" => false)
    end

    def stale_measurement(signal)
      signal.merge(
        "state" => "stale",
        "level" => "none",
        "summary" => "Context telemetry is stale",
        "detail" => "A later run did not report active-context telemetry. Tycho will not reuse the older percentage as a warning.",
        "stale" => true,
        "warning" => false
      )
    end

    def measured_context_signal(event)
      info = if event["type"] == "event_msg" && hash_dig(event, "payload", "type") == "token_count"
               hash_dig(event, "payload", "info")
             elsif event["type"] == "token_count"
               event["info"] || event
             end
      return unless info.is_a?(Hash)

      used = number(hash_dig(info, "last_token_usage", "total_tokens") || info["context_tokens"])
      limit = number(info["model_context_window"] || info["context_window"])
      return unless used && limit&.positive?

      utilization = used / limit
      return unless (utilization * 100).finite?

      {
        "basis" => "measured",
        "detail" => "The harness reported #{format_percentage(utilization)} active-context usage.",
        "used_tokens" => used.to_i,
        "limit_tokens" => limit.to_i,
        "utilization" => utilization,
        "source" => "harness_context_window"
      }
    end

    def classify_measurement(signal)
      ratio = signal.fetch("utilization")
      level = if ratio >= CRITICAL_RATIO
                "critical"
              elsif ratio >= WARNING_RATIO
                "warning"
              else
                "none"
              end
      summary = if level == "critical"
                  "Context is almost full"
                elsif level == "warning"
                  "Context pressure is high"
                else
                  "Context pressure is low"
                end
      signal.merge(
        "state" => level == "none" ? "normal" : level,
        "level" => level,
        "summary" => summary,
        "warning" => level != "none"
      )
    end

    def compaction_signal(event)
      type = event["type"].to_s
      subtype = event["subtype"].to_s
      return unless subtype == "compact_boundary" || type == "compaction_end" || type == "session_compact"

      metadata = event["compact_metadata"] || event["compactMetadata"] || event["compaction"] || {}
      return unless metadata.is_a?(Hash)

      reason = metadata["trigger"] || event["reason"] || "automatic"
      pre_tokens = number(metadata["pre_tokens"] || metadata["preTokens"])
      post_tokens = number(metadata["post_tokens"] || metadata["postTokens"] || metadata["estimatedTokensAfter"])
      measured = pre_tokens && post_tokens
      detail = "The harness compacted the session because of #{reason} context pressure. Compaction is lossy."
      detail += " It reduced the active context from #{pre_tokens.to_i} to #{post_tokens.to_i} tokens." if measured
      {
        "state" => "warning",
        "level" => "warning",
        "basis" => measured ? "measured" : "reported",
        "summary" => "The harness compacted this session",
        "detail" => detail,
        "used_tokens" => pre_tokens&.to_i,
        "post_compaction_tokens" => post_tokens&.to_i,
        "limit_tokens" => nil,
        "utilization" => nil,
        "source" => "harness_compaction"
      }
    end

    def overflow_signal(event)
      text = [event["message"], event["error"], hash_dig(event, "error", "message"),
              hash_dig(event, "message", "errorMessage")].compact.join(" ")
      return unless text.match?(OVERFLOW_PATTERN)

      {
        "state" => "critical",
        "level" => "critical",
        "basis" => "reported",
        "summary" => "The harness reported a context overflow",
        "detail" => "The active context reached the harness limit. Start a fresh agent before more work.",
        "used_tokens" => nil,
        "limit_tokens" => nil,
        "utilization" => nil,
        "source" => "harness_overflow"
      }
    end

    def unknown_snapshot(has_events, detail = nil)
      {
        "state" => "unknown",
        "level" => "none",
        "basis" => "unknown",
        "summary" => "Context pressure is unknown",
        "detail" => detail || unknown_detail(has_events),
        "warning" => false,
        "acknowledged" => false,
        "signal_id" => nil,
        "used_tokens" => nil,
        "limit_tokens" => nil,
        "utilization" => nil,
        "source" => nil,
        "stale" => false,
        "actions" => available_actions
      }
    end

    def unknown_detail(has_events)
      return "No harness context telemetry is available yet." unless has_events

      "This harness did not report a reliable active-context limit. Token totals are not used as context-window evidence."
    end

    def available_actions
      {
        "keep_going" => true,
        "clone_fresh" => true,
        "clone_with_handoff" => true,
        "archive" => !@agent.running? &&
          (!@agent.pending_prompts? || @agent.delegation_callback_prompts_only?) &&
          !@agent.inquiry_blocking_prompt_queue?
      }
    end

    def number(value)
      result = Float(value)
      result if result.finite? && result >= 0
    rescue ArgumentError, TypeError
      nil
    end

    def format_percentage(ratio)
      rounded = (ratio * 100).round(1)
      value = rounded == rounded.to_i ? rounded.to_i : rounded
      "#{value}%"
    end
  end
end
