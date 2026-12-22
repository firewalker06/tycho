# frozen_string_literal: true

require "time"

module TnextAgentRunMetrics
  METRIC_FILTERS = %w[group project agent harness model status].freeze
  METRIC_FILTER_KEYS = { "project" => "project_key", "agent" => "agent_key" }.freeze
  TIMEZONES = %w[UTC local].freeze
  # A date, an optional time (space or "T" separator, optional seconds), and
  # an optional zone that only follows a time. One parser extracts every
  # component so an accepted zoned value and an accepted offset-free value
  # never disagree about what counts as valid.
  BOUNDARY = /\A(\d{4})-(\d{2})-(\d{2})(?:[ T](\d{2}):(\d{2})(?::(\d{2}(?:\.\d+)?))?([zZ]|[+-]\d{2}:?\d{2})?)?\z/

  # Reads recorded run usage across visible projects. This is a point-in-time
  # report over saved agent records, the same state the Conversation view
  # reads, not a live aggregation service.
  def usage_metrics(projects, options)
    filters = METRIC_FILTERS.to_h { |key| [key, metric_filter_values(options[key])] }
    timezone = options["timezone"].to_s.strip
    timezone = "UTC" if timezone.empty?
    raise ArgumentError, "Unknown timezone #{timezone.inspect}. Use UTC or local." unless TIMEZONES.include?(timezone)

    from = metric_boundary(options["from"], timezone, "from")
    to = metric_boundary(options["to"], timezone, "to")
    raise ArgumentError, "--to must be after --from" if from && to && to <= from

    groups = projects.to_h { |project| [project["key"], metric_present(project["group"])] }
    visible = projects.to_h { |project| [project["key"], true] }
    matched = records.each_with_object([]) do |saved, list|
      next unless visible[saved["project_key"]] && !saved["clone_pending"] && !saved["project_hidden_at_archive"]

      list.concat(metric_runs(reconcile(saved), groups))
    end
    # Spinel has no in-place select! for this array type.
    selected = matched.select { |run| metric_selected?(run, filters, from, to) }
      .sort_by { |run| [run["started_at"].to_s, run["run_id"].to_s] }
    [200, metric_result(selected, from, to, timezone, filters)]
  rescue ArgumentError => error
    [400, { "error" => error.message }]
  end

  private

  def metric_result(matched, from, to, timezone, filters)
    sessions = matched.select { |run| run["native_session_id"] }.group_by { |run| run["native_session_id"] }
    priced = matched.select { |run| !run["cost_usd"].nil? }
    {
      "query" => {
        "from" => from&.utc&.iso8601(6), "to" => to&.utc&.iso8601(6),
        "range_semantics" => "from_inclusive_to_exclusive", "timezone" => timezone,
        "filters" => filters.reject { |_key, value| value.empty? }
      },
      "summary" => {
        "run_starts" => matched.length,
        "managed_agents" => matched.map { |run| run["agent_key"] }.uniq.length,
        "distinct_native_sessions" => sessions.length,
        "runs_without_native_session" => matched.length - sessions.values.sum(&:length),
        "average_runs_per_session" => sessions.empty? ? nil : sessions.values.sum(&:length).to_f / sessions.length,
        "known_estimated_cost_usd" => priced.empty? ? nil : priced.sum { |run| run["cost_usd"] },
        "priced_run_count" => priced.length,
        "unpriced_run_count" => matched.length - priced.length,
        "priced_run_coverage" => matched.empty? ? nil : priced.length.to_f / matched.length,
        "cost_semantics" => "estimate_not_invoice"
      },
      "runs" => matched
    }
  end

  # Tycho Next keeps one native provider session per agent record, so every
  # run in its history shares that agent's current session_id. There is no
  # cross-agent session grouping to reproduce here.
  def metric_runs(record, groups)
    active_id = TnextAgentRunHistory::ACTIVE_PHASES.include?(record["phase"]) ? record["current_run_id"] : nil
    session_id = metric_present(record["session_id"])
    all_runs(record).filter_map do |run|
      started = run["started_at"]
      next unless started

      usage = run["run_usage"]
      tokens = usage.is_a?(Hash) ? usage["tokens"] : nil
      tokens = nil if tokens.is_a?(Hash) && tokens.empty?
      observed = usage.is_a?(Hash) && usage["models"].is_a?(Hash) ? usage["models"].keys : []
      {
        "run_id" => run["current_run_id"], "agent_key" => record["key"], "project_key" => record["project_key"],
        "group" => groups[record["project_key"]], "harness" => metric_present(record["agent"]),
        "model" => metric_present(record["model"]), "observed_models" => observed,
        "status" => run["current_run_id"] == active_id ? "running" : (run["result"] || "unknown").to_s,
        "started_at" => started, "finished_at" => run["finished_at"],
        "native_session_id" => session_id, "cost_usd" => usage.is_a?(Hash) ? usage["cost_usd"] : nil,
        "tokens" => tokens
      }
    end
  end

  def metric_selected?(run, filters, from, to)
    started = Time.iso8601(run["started_at"])
    return false if from && started < from
    return false if to && started >= to

    METRIC_FILTERS.all? do |filter|
      accepted = filters.fetch(filter)
      accepted.empty? || metric_values_for(run, filter).any? { |value| accepted.include?(value) }
    end
  rescue ArgumentError
    false
  end

  def metric_values_for(run, filter)
    values = filter == "model" ? [run["model"], *run["observed_models"]] : [run[METRIC_FILTER_KEYS.fetch(filter, filter)]]
    values.filter_map { |value| metric_present(value)&.downcase }
  end

  def metric_filter_values(value)
    Array(value).flat_map { |entry| entry.to_s.split(",") }.map { |entry| entry.strip.downcase }.reject(&:empty?).uniq
  end

  def metric_present(value)
    return nil unless value.is_a?(String)

    value unless value.strip.empty?
  end

  # The caller already validated timezone before parsing either boundary. A
  # zone in the value (Z or a numeric offset) always wins; otherwise the
  # selected --timezone (UTC or the host's local clock) applies.
  def metric_boundary(value, timezone, label)
    text = value.to_s.strip
    return nil if text.empty?

    match = BOUNDARY.match(text)
    invalid = ArgumentError.new("Invalid #{label} boundary #{text.inspect}")
    raise invalid unless match

    year, month, day = match.captures[0, 3].map(&:to_i)
    hour, minute = match[4].to_i, match[5].to_i
    second = (match[6] || "0").to_f
    zone = match[7]

    if zone
      Time.new(year, month, day, hour, minute, second, metric_zone_offset(zone))
    elsif timezone == "UTC"
      Time.utc(year, month, day, hour, minute, second)
    else
      Time.local(year, month, day, hour, minute, second)
    end
  rescue ArgumentError
    raise invalid
  end

  def metric_zone_offset(zone)
    return 0 if zone.match?(/\A[zZ]\z/)

    sign = zone.start_with?("-") ? -1 : 1
    digits = zone[1..].delete(":")
    sign * (digits[0, 2].to_i * 3600 + digits[2, 2].to_i * 60)
  end
end
