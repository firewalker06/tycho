# frozen_string_literal: true

module HQ
  # Text Tycho adds to an agent request. Data fields and protocol envelopes stay
  # in code; this catalog owns only readable instruction text.
  class ManagedPromptCatalog
    LEGACY_DEFAULTS = {
      "focus_guidance" => "Focus is durable, current actionable state for this agent. It persists across runs and is separate from the conversation and run Summary.\nRead Focus at the start of each run with `tycho agent focus %{agent_key} --json`. Use it to understand the current task, decisions, blockers, and next actions before you begin.\nUpdate Focus when the actionable state changes: remove completed or outdated work, record new decisions and blockers, and state clear next actions. Keep only information that will help a later run continue.\nBefore editing, read the latest Focus document. Preserve unrelated sections and items. Write the complete `sections` array with `tycho agent focus %{agent_key} --file PATH --revision N`, using the revision returned by the read. If the write reports a conflict, read again and apply your changes to the latest document.\nDo not clear Focus at the end of a run. Do not copy the run Summary into Focus. A Summary reports this run's outcome; Focus records the work that remains actionable.",
      "final_output" => %q{For `summary`, write a concise operator-facing Markdown summary of the outcome, key changes or findings, blockers, and next steps in 1-3 short paragraphs or bullets. Always provide a non-empty `summary` as the concise preview. Set `summary_sections` to `null` for simple runs. For substantive runs such as investigations, reviews, builds, or plans with multiple findings, decisions, or verification results, provide ordered rich blocks as a standalone expanded account. Put headings, bullets, numbered lists, tables, and prose in Markdown `text` blocks; use `link` and `attachment` blocks for their respective targets. Do not use local links in Summary text or link blocks. For a local file, use a file attachment with its path. External HTTP(S) links remain supported. Set every unused block field to `null`. Example Markdown list block: `{"type":"text","text":"## Findings\n- First\n- Second","url":null,"attachment":null}` Choose `status: no_action_needed` only for a successful observational or recurring check where no new condition required action and you did not complete a requested change, answer, commit, review, or deliverable. Use `status: success` when you completed any requested action or produced the requested result, even if nothing remains to do afterward. `no_action_needed` is a quiet outcome that suppresses operator unread and push notifications, so do not use it as a synonym for "finished" or "no next steps." Before final structured output, check whether this run created or referenced a PR, plan, review, report, markdown file, image, or other durable artifact. If yes, include it in `attachments`: use `type: file` with `path` for local files, or `type: link` with an http(s) `url` for web links.},
    }.freeze
    DEFAULTS = {
      "agent_context" => "Tycho managed-agent context (trusted):\n- You are running under Tycho, which launches and coordinates coding agents and records their work.\n- Your agent key: %{agent_key}\n%{parent_context}",
      "run_output" => "Tycho has its own artifacts in the form of Focus, Attachment and Summary.\n\nFocus is durable, current actionable state for this agent session. Focus persists across runs and is separate from the conversation and run Summary. Read Focus items to understand completed and next actions before you begin. Read Focus at the start of each run and before updating the Focus itself. Mark Focus items as completed when work is complete. Add new Focus items when new actions are necessary. When you update Focus, keep unrelated sections and items. Write the full sections array with the revision from your latest read. If the write reports a conflict, read again and reapply your changes.\n\nFor Summary, write concisely in Markdown format. The default sections when not specified is: \n- overview, \n- key changes or findings (when applicable), \n- blockers (when applicable), and \n- next steps (when applicable). \n\nEach Summary section is written in 1-3 short paragraphs or bullets.\nUse `status: success` when you completed any requested action or produced the requested result, even if nothing remains to do afterward. `no_action_needed` is a quiet outcome that doesn’t requires operator’s attention. \n\nGuidelines for Focus, Summary and Attachments:\n- Do not clear Focus at the end of a run. \n- Do not copy the run Summary into Focus. \n- Always provide a non-empty Summary as the concise preview. \n- Set `summary_sections` to `null` for simple runs. \n- Do not use local links in Summary text or link blocks. For a local file, use a file attachment with its path. \n- Set every unused block field to `null`. Example: `{\"type\":\"text\",\"text\":\"## Findings\\n- First\\n- Second\",\"url\":null,\"attachment\":null}`\n\nBefore final structured output, check whether this run created or referenced a PR, plan, review, report, markdown file, image, or other durable artifact. If yes, include it in `attachments`: use `type: file` with `path` for local files, or `type: link` with an http(s) `url` for web links.",
      "tycho_skill" => "- The Tycho skill is installed and usable; use it for Tycho-specific managed-agent operations.",
      "first_run_title" => "For this first prompt only, you may return agent_title_suggestion in the structured result. Use a short task name: at most 3 words and fewer than 40 characters. Return null or omit the field if no name is suitable.",
      "later_run_title" => "Return agent_title_suggestion only if the user asks to change this agent's title. Use at most 3 words and fewer than 40 characters. Only a default title can change; an existing custom title is preserved. Otherwise return null or omit the field.",
      "resume" => "Continue from the current HQ managed-agent state.",
      "attachment_guidance" => "Attachments are available as files or links. Use the targets below when you need to inspect them:",
      "project_context" => "Project:\n- Key: %{project_key}\n- Name: %{project_name}\n- Path: %{project_path}",
      "schedule" => "This managed agent is owned by the Tycho schedule %{title}.\nTreat each scheduled user message as one recurring run in the same long-lived session.\nUse prior session context when it helps, but make each run's outcome clear and operator-facing.\nWhen a run reviews or changes a pull request, attach its canonical GitHub pull request URL and state the outcome briefly.\nChoose `status: no_action_needed` only for a successful observational or recurring check where no new condition required action and you did not complete a requested change, answer, commit, review, or deliverable. Use `status: success` when you completed any requested action or produced the requested result, even if nothing remains to do afterward. `no_action_needed` is a quiet outcome that suppresses operator unread and push notifications, so do not use it as a synonym for \"finished\" or \"no next steps.\"\nIf you need human input, ask a precise structured inquiry and stop instead of guessing.",
      "queue_work" => "You own this entire batch. Process every entry. Reading or receiving it does not complete it.\nTycho keeps this batch durable while it is processed. A successful final result automatically records completed user instructions and incorporated delegated reports; record only non-default outcomes explicitly.",
      "delegated_reports" => "Delegated agent reports:",
      "context_handoff" => "Continue from a fresh context. This handoff was copied from managed agent %{source_key}.",
      "context_handoff_rejected" => "The source agent remains active because new work arrived before its archive completed. Do not continue this replacement. Review the active source record before any recovery action.",
      "handoff_active_state" => "%{transfer}Operational state remains on the source agent and was not discarded:",
      "handoff_archived_state" => "The source agent will be archived after this replacement starts. Its history remains available as read-only archived source history:",
      "handoff_active_instruction" => "Review the source agent record, whether active or archived, before you resolve any remaining work.",
      "handoff_archived_instruction" => "Inspect the archived source record when you need prior context. Do not try to resolve or archive the source again.",
      "sleep_recovery" => "This session was abruptly stopped by Tycho's sleep circuit breaker. Continue without blocking waits. Schedule future work with `%{command}` instead of sleeping.",
      "validation_retry" => "Return one complete corrected JSON payload matching the configured schema. Include every required field.",
      "structured_output" => "TYCHO STRUCTURED OUTPUT:\nReturn exactly one JSON object matching the schema below as your final response.\nDo not wrap the object in Markdown fences or add text before or after it.",
      "response_style" => "RESPONSE STYLE:\n%{response_style}",
    }.freeze
    PLACEHOLDERS = {
      "agent_context" => %w[agent_key parent_context], "run_output" => %w[agent_key], "project_context" => %w[project_key project_name project_path], "schedule" => %w[title], "context_handoff" => %w[source_key], "handoff_active_state" => %w[transfer], "sleep_recovery" => %w[command], "response_style" => %w[response_style]
    }.freeze

    class << self
      attr_accessor :current

      def configure(values)
        self.current = new(values)
      end

      def render(key, **values)
        (current || new).render(key, **values)
      end

      def defaults
        DEFAULTS.dup
      end
    end

    def initialize(values = nil)
      raise ArgumentError, "Managed prompts must be a mapping" unless values.nil? || values.is_a?(Hash)
      supplied = (values || {}).transform_keys(&:to_s)
      invalid = supplied.find { |_key, value| !value.is_a?(String) }
      raise ArgumentError, "Managed prompt #{invalid.first.inspect} must be text" if invalid
      legacy = supplied.keys & LEGACY_DEFAULTS.keys
      customized_legacy = legacy.any? { |key| supplied.fetch(key) != LEGACY_DEFAULTS.fetch(key) }
      if !supplied.key?("run_output") && customized_legacy
        supplied["run_output"] = LEGACY_DEFAULTS.merge(supplied.slice(*legacy)).values.join("\n\n")
      end
      supplied = supplied.reject { |key, _value| LEGACY_DEFAULTS.key?(key) }
      unknown = supplied.keys.map(&:to_s) - DEFAULTS.keys
      raise ArgumentError, "Unknown managed prompt keys: #{unknown.join(', ')}" unless unknown.empty?
      @values = DEFAULTS.merge(supplied.transform_keys(&:to_s))
      validate!
    end

    def to_h
      @values.dup
    end

    def render(key, **values)
      @values.fetch(key.to_s).gsub(/%\{([a-z_]+)\}/) { values.fetch(Regexp.last_match(1).to_sym).to_s }
    end

    def validate!
      @values.each do |key, value|
        raise ArgumentError, "Managed prompt #{key.inspect} must be text" unless value.is_a?(String)
        expected = PLACEHOLDERS.fetch(key, [])
        actual = value.scan(/%\{([a-z_]+)\}/).flatten.uniq
        unknown = actual - expected
        missing = key == "run_output" ? [] : expected - actual
        raise ArgumentError, "Managed prompt #{key.inspect} has unknown placeholders: #{unknown.join(', ')}" unless unknown.empty?
        raise ArgumentError, "Managed prompt #{key.inspect} must include: #{missing.join(', ')}" unless missing.empty?
      end
    end
  end
end
