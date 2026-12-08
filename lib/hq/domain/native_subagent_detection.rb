# frozen_string_literal: true

require "json"
require_relative "../harness_registry"

module HQ
  # Presence only. These signals do not establish cost or token inclusion.
  module NativeSubagentDetection
    module_function

    def detected?(lines, harness:)
      adapter = HQ.harness_adapter(harness)
      records = Array(lines).map { |line| line.to_s.chomp }
      # Match ManagedAgent's output boundary; prompt headers are not telemetry.
      marker = records.rindex("=== process output ===")
      return false if marker.nil? && records.any? { |line| line.start_with?("prompt=") }

      records = records[(marker + 1)..] if marker
      records.any? do |line|
        event = JSON.parse(line.to_s)
        event.is_a?(Hash) && event_detected?(event, adapter:)
      rescue JSON::ParserError
        false
      end
    end

    def event_detected?(event, adapter:)
      case adapter
      when "codex"
        item = event["item"]
        event["type"] == "item.completed" && item.is_a?(Hash) && item["type"] == "collab_tool_call" &&
          item["tool"] == "spawn_agent" && item["status"] == "completed" &&
          Array(item["receiver_thread_ids"]).any? { |id| identifier?(id) }
      when "claude"
        message = event["message"]
        event["type"] == "assistant" && message.is_a?(Hash) &&
          (identifier?(event["parent_tool_use_id"]) || Array(message["content"]).any? do |block|
            block.is_a?(Hash) && block["type"] == "tool_use" && %w[Agent Task].include?(block["name"])
          end)
      when "opencode"
        part = event["part"]
        return false unless event["type"] == "tool_use" && part.is_a?(Hash) && part["type"] == "tool" && part["tool"] == "task"

        state = part["state"].is_a?(Hash) ? part["state"] : {}
        metadata = state["metadata"].is_a?(Hash) ? state["metadata"] : {}
        identifier?(metadata["sessionId"]) || identifier?(metadata["sessionID"])
      when "pi"
        if %w[tool_execution_start tool_execution_end].include?(event["type"])
          event["toolName"] == "subagent"
        elsif event["type"] == "message_end"
          message = event["message"]
          message.is_a?(Hash) && message["role"] == "toolResult" && message["toolName"] == "subagent"
        else
          false
        end
      else
        false
      end
    end

    def identifier?(value)
      value.is_a?(String) && !value.strip.empty?
    end
  end
end
