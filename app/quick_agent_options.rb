# frozen_string_literal: true

module TnextQuickAgentOptions
  def self.prepare(payload, peer: false)
    profiles = Array(payload["harnesses"]).filter_map do |item|
      next unless item.is_a?(Hash) && item["name"].is_a?(String)

      item = item.merge("ready" => item["ready"] != false, "can_run" => item["can_run"] != false) if peer
      catalog(item)
    end
    default_profile = profiles.find { |item| item["name"] == "codex" } || profiles.first
    fallback = default_profile ? default_profile["name"] : ""
    projects = Array(payload["projects"]).filter_map do |project|
      next unless project.is_a?(Hash) && project["key"].is_a?(String)

      default_harness = !peer && project["server_key"] ? "" : fallback
      project.merge("creation_defaults" => creation_defaults(project, default_harness))
    end
    order = projects.sort_by do |project|
      name = project["name"].to_s
      [name.empty? ? project["key"].downcase : name.downcase, project["key"]]
    end.map { |project| project["key"] }
    payload.merge("projects" => projects, "project_order" => order, "harnesses" => profiles,
                  "fallback_harness" => fallback)
  end

  def self.catalog(profile)
    efforts = Array(profile["reasoning_effort_suggestions"])
    configured = Array(profile["configured_reasoning_effort_suggestions"])
    models = Array(profile["model_suggestions"]).filter_map do |item|
      next unless item.is_a?(Hash) && item["value"].is_a?(String)

      supported = Array(item["reasoning_efforts"])
      allowed = supported.empty? ? efforts : (supported + configured).uniq
      item.merge("effort_options" => { "allowed" => allowed, "default" => item["default_reasoning_effort"].to_s })
    end
    result = profile.merge("model_suggestions" => models, "reasoning_effort_suggestions" => efforts)
    result["creation_help"] = creation_help(profile) if profile.key?("can_run")
    result
  end

  def self.creation_defaults(project, fallback)
    templates = Array(project["agent_template_summaries"]).select { |item| item.is_a?(Hash) }
    template = templates.find { |item| item["key"] == "custom" } || templates.first
    {
      "quick" => execution_defaults(project, fallback), "full" => execution_defaults(template || project, fallback),
      "template" => template, "response_style_options" => response_style_options(template)
    }
  end

  def self.creation_help(profile)
    return "" if profile["can_run"]
    return profile["setup_problem"] if profile["setup_problem"]
    return "The harness executable is missing. Check Settings → Automation." unless profile["ready"]

    "Run execution for this harness is unavailable on this host."
  end

  def self.response_style_options(template)
    configured = template ? template["response_style"] : nil
    choices = [["global", "Global"]]
    if !configured.nil? && configured != ""
      label = configured == false ? "Disabled" : "Custom"
      choices << ["template", "Prompt template (#{label})"]
    end
    choices << ["disabled", "Disabled"]
    { "choices" => choices, "default" => choices.length == 3 ? "template" : "global" }
  end

  def self.execution_defaults(source, fallback)
    harness = source["agent"].to_s
    {
      "agent" => harness.empty? ? fallback : harness,
      "model" => source["model"].to_s, "reasoning_effort" => source["reasoning_effort"].to_s
    }
  end
end
