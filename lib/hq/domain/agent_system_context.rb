# frozen_string_literal: true

require_relative "managed_prompt_catalog"

module HQ
  class AgentSystemContext
    def self.render(agent_key:, parent:, tycho_skill_installed:)
      parent_key = parent.is_a?(Hash) ? parent["agent_key"].to_s.strip : ""
      parent_context = parent_key.empty? ? "- No parent agent is recorded for this root agent." : "- Your delegating parent agent key: #{parent_key}"
      lines = [ManagedPromptCatalog.render("agent_context", agent_key:, parent_context:)]
      lines << ManagedPromptCatalog.render("focus_guidance", agent_key:)
      if tycho_skill_installed
        lines << ManagedPromptCatalog.render("tycho_skill")
      end
      lines.join("\n")
    end
  end
end
