# frozen_string_literal: true

require_relative "values"
require_relative "session_aggregate"
require_relative "native_subagents"

module HQ
  module UsageMetrics
    # Parent messages/steps are incremental, unlike Claude and Codex totals.
    # Reconcile only metrics; historical AgentCostSnapshot values stay intact.
    module IncrementalUsage
      module_function

      def reconcile!(run, seen:)
        source = run["incremental_usage_records"]
        return unless source.is_a?(Array)

        reasons = []
        unique = {}
        anonymous = []
        source.each do |row|
          id = Values.present(row["record_id"])
          if id.nil?
            anonymous << row
            reasons << "Parent usage has no stable identity; replay detection is unavailable"
          elsif unique.key?(id) && unique[id] != row
            unique[id] = nil
            reasons << "Conflicting parent usage records share an identity"
          elsif !unique.key?(id)
            unique[id] = row
          end
        end
        rows = anonymous + unique.filter_map do |id, row|
          next unless row
          if seen.key?(id)
            reasons << "Conflicting parent usage was replayed on resume" if seen[id] != row
            next
          end
          seen[id] = row
          row
        end
        costs = rows.filter_map { |row| Values.numeric(row["reported_cost_usd"]) }
        reasons << "Some parent messages or steps did not report a cost" if costs.length != rows.length
        cost = if !costs.empty?
                 costs.sum
               elsif !source.empty? && rows.empty? && reasons.empty?
                 0.0 # Every stable record was already counted in an earlier run.
               end
        run["estimated_cost"]["amount_usd"] = cost
        run["estimated_cost"]["currency"] = cost.nil? ? nil : "USD"
        run["tokens"] = if rows.empty?
                          source.empty? || !reasons.empty? ? nil : {}
                        else
                          SessionAggregate.sum_tokens(rows.map { |r| r["tokens"] })
                        end
        adapter = run["harness_adapter"]
        run["model_attribution"] = rows.map do |row|
          row.merge("estimated_cost_usd" => row["reported_cost_usd"], "scope" => "parent_only",
                    "cost_source" => "#{adapter}_reported",
                    "tier_attribution" => row["service_tier"] ? "reported" : "unavailable")
        end
        complete = !source.empty? && reasons.empty?
        run["parent_usage_coverage"] = complete ? "complete" : cost.nil? ? "unavailable" : "partial"
        run["completeness"]["unknown_reasons"] |= reasons
        run["completeness"]["overall"] = "partial" unless reasons.empty?
        native = run["native_subagents"]
        run["cost_with_native_subagents"] = NativeSubagents.total_cost(cost, native, parent_complete: complete) if native
      end
    end
  end
end
