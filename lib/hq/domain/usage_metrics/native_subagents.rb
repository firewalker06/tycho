# frozen_string_literal: true

require "digest"
require "json"
require_relative "values"
require_relative "../openai_model_pricing"

module HQ
  module UsageMetrics
    # Only structured billing fields cross this boundary. Never retain child
    # prompts, text, tool arguments, stderr, or the extension's full details.
    module NativeSubagents
      extend Values
      module_function

      LIMIT = 32

      def pi_metadata(event)
        message = event["message"]
        if event["type"] == "tool_execution_end" && event["toolName"] == "subagent"
          details = event.dig("result", "details")
          call_id = event["toolCallId"]
        elsif event["type"] == "message_end" && message.is_a?(Hash) &&
              message["role"] == "toolResult" && message["toolName"] == "subagent"
          details = message["details"]
          call_id = message["toolCallId"]
        else
          return nil
        end
        records, reasons = pi_details(details, call_id:)
        if event["isError"] == true || (message.is_a?(Hash) && message["isError"] == true)
          reasons << "Pi subagent tool result reports an error"
        end
        { "event_type" => "native_subagents", "native_usage_records" => records,
          "native_usage_unknown_reasons" => reasons }
      end

      def pi_details(details, call_id:, ancestors: [], depth: 0)
        return [[], ["Pi subagent nesting exceeds the telemetry limit"]] if depth >= LIMIT
        return [[], ["Pi subagent call has no stable tool call ID"]] unless present(call_id)
        unless details.is_a?(Hash) && details["results"].is_a?(Array)
          return [[], ["Pi subagent extension did not report structured results"]]
        end

        records = []
        reasons = []
        reasons << "Pi subagent extension reported no child results" if details["results"].empty?
        reasons << "Pi subagent extension reports incomplete work" if details["isError"] == true
        details["results"].each_with_index do |result, index|
          next reasons << "Pi subagent result is incomplete" unless result.is_a?(Hash)

          identity = [*ancestors, call_id, index]
          messages = result["messages"]
          reasons.concat(pi_incomplete_reasons(result, messages))
          unless messages.is_a?(Array) && messages.any? { |m| m.is_a?(Hash) && m["role"] == "assistant" }
            reasons << "Pi subagent messages are unavailable; aggregate model may hide mixed models"
            aggregate = result["usage"].is_a?(Hash) ? numeric(result["usage"]["cost"]) : nil
            if aggregate
              records << { "record_id" => Digest::SHA256.hexdigest(JSON.generate([*identity, "aggregate"])),
                           "observed_model" => nil, "tokens" => {}, "reported_cost_usd" => aggregate,
                           "pricing_context" => {} }
            end
          end
          Array(messages).each do |message|
            next unless message.is_a?(Hash)

            if message["role"] == "assistant"
              record = pi_message(message, identity:)
              records << record
            elsif message["role"] == "toolResult" && message["toolName"] == "subagent"
              nested, missing = pi_details(message["details"], call_id: message["toolCallId"],
                                           ancestors: identity, depth: depth + 1)
              records.concat(nested)
              reasons.concat(missing)
            end
          end
        end
        [records, reasons.uniq]
      end

      def pi_incomplete_reasons(result, messages)
        reasons = []
        status = present(result["status"])
        failed_exit = result.key?("exitCode") && !result["exitCode"].nil? && numeric(result["exitCode"]) != 0
        if (status && status != "completed") || failed_exit || present(result["terminationSignal"]) ||
           %w[aborted error].include?(result["stopReason"])
          reasons << "Pi subagent result did not complete successfully"
        end
        messages = Array(messages).select { |message| message.is_a?(Hash) }
        assistants = messages.select { |message| message["role"] == "assistant" }
        if assistants.any? { |message| %w[aborted error].include?(message["stopReason"]) }
          reasons << "Pi subagent assistant message was aborted or failed"
        end
        nested_results = messages.select { |message| message["role"] == "toolResult" && message["toolName"] == "subagent" }
        if nested_results.any? { |message| message["isError"] == true }
          reasons << "Pi nested subagent tool result reports an error"
        end
        completed_ids = nested_results.filter_map { |message| present(message["toolCallId"]) }
        assistants.each do |message|
          Array(message["content"]).each do |block|
            next unless block.is_a?(Hash) && block["type"] == "toolCall" && block["name"] == "subagent"

            id = present(block["id"])
            unless id && completed_ids.include?(id)
              reasons << "Pi nested subagent call has no terminal result"
            end
          end
        end
        reasons.uniq
      end

      def pi_message(message, identity:)
        raw = message["usage"].is_a?(Hash) ? message["usage"] : {}
        model = present(message["model"])
        provider = present(message["provider"])
        model = "#{provider}/#{model}" if model && provider && !model.include?("/")
        timestamp = message["id"] || message["timestamp"]
        timestamp = nil unless timestamp.is_a?(String) || timestamp.is_a?(Numeric)
        record_id = Digest::SHA256.hexdigest(JSON.generate([*identity, timestamp])) if timestamp
        tokens = { "input_tokens" => numeric(raw["input"]), "output_tokens" => numeric(raw["output"]),
                   "cache_read_input_tokens" => numeric(raw["cacheRead"]),
                   "cache_creation_input_tokens" => numeric(raw["cacheWrite"]) }.compact
        { "record_id" => record_id, "observed_model" => model, "provider" => provider,
          "tokens" => tokens, "reported_cost_usd" => raw["cost"].is_a?(Hash) ? numeric(raw["cost"]["total"]) : nil,
          "pricing_context" => OpenAIModelPricing.pricing_context_for(message) }
      end

      def build(adapter:, entries:, priced_at:)
        reasons = []
        records = []
        if adapter == "pi"
          entries.each do |entry|
            value = entry.respond_to?(:metadata) && entry.metadata.is_a?(Hash) ? entry.metadata : {}
            records.concat(Array(value["native_usage_records"]))
            reasons.concat(Array(value["native_usage_unknown_reasons"]))
          end
          reasons << "Pi did not report native subagent extension telemetry" if records.empty? && reasons.empty?
        else
          reasons << case adapter
                     when "claude" then "Claude includes native subagents in total_cost_usd and modelUsage; per-child and tier splits are unavailable"
                     when "codex" then "Codex JSON does not report child tokens, models, tiers, or costs; child inclusion in turn totals is not established"
                     when "opencode" then "OpenCode JSON reports parent steps only; child session usage and models are unavailable"
                     when "agy" then "Agy usage has no native child identity, model, tier, or cost scope"
                     when "dsh" then "Dsh step usage has no native child identity, model, tier, or cost scope"
                     else "The harness has no native subagent usage contract"
                     end
        end
        scope = adapter == "claude" ? "inclusive" : %w[pi opencode].include?(adapter) ? "parent_only" : "unknown"
        report = { "parent_total_scope" => scope, "scope" => "observed_native_calls",
                   "records" => records, "telemetry_unknown_reasons" => reasons.uniq }
        reconcile(report, seen: {}, priced_at:)
      end

      def reconcile(report, seen:, priced_at:)
        reasons = Array(report["telemetry_unknown_reasons"]).dup
        unique = {}
        Array(report["records"]).each do |record|
          id = record["record_id"]
          unless present(id)
            reasons << "Pi child message has no stable identity; cost is unavailable"
            next
          end
          if unique.key?(id) && unique[id] != record
            reasons << "Conflicting native usage records share an identity"
            unique[id] = nil
          elsif !unique.key?(id)
            unique[id] = record
          end
        end
        attribution = unique.filter_map do |id, record|
          next if record.nil?
          if seen.key?(id)
            reasons << "Conflicting native usage was replayed on resume" if seen[id] != record
            next
          end

          seen[id] = record
          price_record(record, priced_at:)
        end
        reasons.concat(attribution.filter_map { |row| row["reason_unavailable"] })
        costs = attribution.filter_map { |row| numeric(row["estimated_cost_usd"]) }
        complete = reasons.empty?
        report.merge(
          "coverage" => complete ? "complete" : costs.empty? ? "unavailable" : "partial",
          "known_estimated_cost_usd" => costs.empty? ? nil : costs.sum,
          "estimated_cost_usd" => complete ? costs.sum : nil,
          "model_attribution" => attribution,
          "unknown_reasons" => reasons.uniq
        )
      end

      def price_record(record, priced_at:)
        amount = numeric(record["reported_cost_usd"])
        source = "pi_reported_message"
        pricing = nil
        reason = nil
        if amount.nil?
          model = record["observed_model"].to_s
          tokens = record["tokens"] || {}
          # Pi input excludes cache reads and writes; OpenAI input includes them.
          input = %w[input_tokens cache_read_input_tokens cache_creation_input_tokens].map { |k| numeric(tokens[k]) }
          price_tokens = tokens.merge("input_tokens" => input.all? ? input.sum : nil,
                                      "cached_input_tokens" => tokens["cache_read_input_tokens"])
          estimate = if %w[openai openai-codex].include?(record["provider"]) && model.include?("/")
                       OpenAIModelPricing.estimate(model: model.split("/", 2).last, tokens: price_tokens,
                                                  pricing_context: record["pricing_context"], priced_at:)
                     else
                       { "reason_unavailable" => "No supported price for the observed child provider and model" }
                     end
          amount = estimate["amount_usd"]
          pricing = estimate["pricing"]
          reason = estimate["reason_unavailable"]
          source = amount.nil? ? "unpriced" : "api_list_price_estimate"
        end
        reason ||= "Native child model attribution was not reported" unless present(record["observed_model"])
        record.merge("estimated_cost_usd" => amount, "cost_source" => source, "pricing" => pricing,
                     "service_tier" => record.dig("pricing_context", "service_tier"),
                     "tier_attribution" => record.dig("pricing_context", "service_tier") ? "reported" : "unavailable",
                     "reason_unavailable" => reason)
      end

      def total_cost(parent_cost, report, parent_complete: true)
        parent = numeric(parent_cost)
        child = numeric(report["known_estimated_cost_usd"])
        inclusive = report["parent_total_scope"] == "inclusive"
        separate = report["parent_total_scope"] == "parent_only"
        known = if parent && (inclusive || separate)
                  parent + (separate ? child || 0 : 0)
                elsif separate
                  child
                end
        complete = parent_complete && parent && (inclusive || report["coverage"] == "complete")
        { "known_amount_usd" => known, "amount_usd" => complete ? known : nil,
          "coverage" => complete ? "complete" : known ? "partial" : "unavailable",
          "semantics" => "estimate_not_invoice" }
      end
    end
  end
end
