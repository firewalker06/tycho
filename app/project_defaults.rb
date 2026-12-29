# frozen_string_literal: true

require_relative "response_style"

module TnextProjectDefaults
  HARNESS = "codex"
  DEFAULT_SANDBOX = "danger-full-access"
  LEGACY_SANDBOX = "workspace-write"
  SANDBOX_MODES = {
    "danger-full-access" => "Full access", "workspace-write" => "Workspace write", "read-only" => "Read only"
  }.freeze
  MODEL = /\A[a-zA-Z0-9][a-zA-Z0-9._:\/-]{0,127}\z/
  EFFORTS = {
    "none" => "None", "minimal" => "Minimal", "low" => "Low", "medium" => "Medium",
    "high" => "High", "xhigh" => "Extra high"
  }.freeze

  def self.templates(project, include_starter_prompt: false)
    base = {
      "key" => "custom", "name" => "Custom", "prompt" => "", "sandbox_mode" => DEFAULT_SANDBOX,
      "agent" => project["agent"] || HARNESS, "model" => project["model"], "reasoning_effort" => project["reasoning_effort"],
      "response_style" => TnextResponseStyle.normalize(project["response_style"])
    }
    configured = Array(project["agent_template_summaries"]).map do |entry|
      next unless entry.is_a?(Hash) && entry["key"].is_a?(String) && !entry["key"].empty?

      template = base.merge(entry)
      template["sandbox_mode"] = template["sandbox_mode"].to_s.strip
      template["sandbox_mode"] = DEFAULT_SANDBOX if template["sandbox_mode"].empty?
      template["response_style"] = TnextResponseStyle.normalize(template["response_style"])
      template
    end.compact
    return configured unless configured.empty?

    if include_starter_prompt
      path = File.expand_path(project.fetch("path"))
      base["prompt"] = "Work inside #{path}. Inspect the repository, identify the highest-value next task, implement it if safe, run the relevant checks, and summarize the result."
    end
    [base]
  end

  def self.template(project, key)
    templates(project).find { |entry| entry["key"] == key } if project
  end

  def self.saved_sandbox(record)
    mode = record["sandbox_mode"].to_s.strip
    mode.empty? ? LEGACY_SANDBOX : mode
  end
end
