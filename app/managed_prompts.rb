# frozen_string_literal: true

require "digest"
require_relative "local_state"

class TnextManagedPrompts
  DEFAULTS = {
    "agent_context" => "Tycho managed-agent context (trusted):\n- You are running under Tycho, which launches and coordinates coding agents and records their work.\n- Your agent key: %{agent_key}\n%{parent_context}",
    "run_output" => "Tycho has its own artifacts in the form of Focus, Attachment and Summary.\n\nFocus is durable, current actionable state for this agent session. Focus persists across runs and is separate from the conversation and run Summary. Read Focus items to understand completed and next actions before you begin. Read Focus at the start of each run and before updating the Focus itself. Mark Focus items as completed when work is complete. Add new Focus items when new actions are necessary. When you update Focus, keep unrelated sections and items. Write the full sections array with the revision from your latest read. If the write reports a conflict, read again and reapply your changes.\n\nFor Summary, write concisely in Markdown format. The default sections when not specified is: \n- overview, \n- key changes or findings (when applicable), \n- blockers (when applicable), and \n- next steps (when applicable). \n\nEach Summary section is written in 1-3 short paragraphs or bullets.\nUse `status: success` when you completed any requested action or produced the requested result, even if nothing remains to do afterward. `no_action_needed` is a quiet outcome that does not require operator's attention. \n\nGuidelines for Focus, Summary and Attachments:\n- Do not clear Focus at the end of a run. \n- Do not copy the run Summary into Focus. \n- Always provide a non-empty Summary as the concise preview. \n- Set `summary_sections` to `null` for simple runs. \n- Do not use local links in Summary text or link blocks. For a local file, use a file attachment with its path. Use a workspace-relative path or an absolute path on this host. For generated workspace files, use previews/tycho/ because Tycho excludes workspace folders such as tmp and build. Attach only readable, non-sensitive regular files. \n- Set every unused block field to `null`. Example: `{\"type\":\"text\",\"text\":\"## Findings\\n- First\\n- Second\",\"url\":null,\"attachment\":null}`\n\nBefore final structured output, check whether this run created or referenced a PR, plan, review, report, markdown file, image, or other durable artifact. If yes, include it in `attachments`: use `type: file` with `path` for local files, or `type: link` with an http(s) `url` for web links.",
    "tycho_skill" => "- The Tycho skill is installed and usable; use it for Tycho-specific managed-agent operations.",
    "first_run_title" => "For this first prompt only, you may return agent_title_suggestion in the structured result. Use a short task name: at most 3 words and fewer than 40 characters. Return null or omit the field if no name is suitable.",
    "later_run_title" => "Return agent_title_suggestion only if the user asks to change this agent's title. Use at most 3 words and fewer than 40 characters. Only a default title can change; an existing custom title is preserved. Otherwise return null or omit the field.",
    "resume" => "Continue from the current Tycho managed-agent state.",
    "attachment_guidance" => "Attachments are available as files or links. Use the targets below when you need to inspect them:",
    "project_context" => "Project:\n- Key: %{project_key}\n- Name: %{project_name}\n- Path: %{project_path}",
    "schedule" => "This managed agent is owned by the Tycho schedule %{title}.\nTreat each scheduled user message as one recurring run in the same long-lived session.\nUse prior session context when it helps, but make each run's outcome clear and operator-facing.\nWhen a run reviews or changes a pull request, attach its canonical GitHub pull request URL and state the outcome briefly.\nChoose `status: no_action_needed` only for a successful observational or recurring check where no new condition required action and you did not complete a requested change, answer, commit, review, or deliverable. Use `status: success` when you completed any requested action or produced the requested result, even if nothing remains to do afterward. `no_action_needed` is a quiet outcome that suppresses operator unread and push notifications, so do not use it as a synonym for \"finished\" or \"no next steps.\"\nIf you need human input, ask a precise structured inquiry and stop instead of guessing.",
    "queue_work" => "You own this entire batch. Process every entry. Reading or receiving it does not complete it.\nTycho keeps this batch durable while it is processed. The newest entry determines ownership for the whole batch. A success, no_action_needed or partial result automatically marks user instructions completed and delegated reports incorporated. Failed, blocked and input_required runs leave unresolved work open. Before final output, use the completion_command for needs_input, declined_with_reason or superseded_with_reason. Give a reason for each _with_reason outcome.",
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

  def initialize(state)
    @state = state
  end

  def values
    DEFAULTS.merge(@state.read("settings", "managed-prompts") || {})
  end

  class Conflict < StandardError
  end

  def settings(prompts = values)
    revision = Digest::SHA256.hexdigest(JSON.generate([prompts, DEFAULTS]))
    { "prompts" => prompts, "defaults" => DEFAULTS, "revision" => revision }
  end

  def save(changes, revision)
    raise ArgumentError, "Enter managed prompts." unless changes.is_a?(Hash)

    changes.each do |key, value|
      raise ArgumentError, "Unknown prompt #{key}." unless DEFAULTS.key?(key)
      raise ArgumentError, "Enter text for #{key}." unless value.is_a?(String) && !value.strip.empty?
      expected = PLACEHOLDERS.fetch(key, [])
      actual = value.scan(/%\{([^}]*)\}/).flatten.uniq
      raise ArgumentError, "Incomplete placeholder in #{key}." if value.gsub(/%\{[^}]*\}/, "").include?("%{")
      unknown = actual - expected
      missing = key == "run_output" ? [] : expected - actual
      raise ArgumentError, "Unknown placeholder in #{key}: #{unknown.join(', ')}" unless unknown.empty?
      raise ArgumentError, "Include #{missing.join(', ')} in #{key}." unless missing.empty?
    end
    transaction = @state.begin_write
    current = settings
    unless revision == current["revision"]
      raise Conflict, "Settings changed. Reload saved settings to keep your draft."
    end
    prompts = current.fetch("prompts").merge(changes)
    @state.write("settings", "managed-prompts", prompts.reject { |key, value| DEFAULTS[key] == value })
    @state.commit_write(transaction)
    settings(prompts)
  ensure
    @state.finish_write(transaction) if transaction
  end

  def render(key, fields = {})
    values.fetch(key).gsub(/%\{([a-z_]+)\}/) { fields.fetch(Regexp.last_match(1)).to_s }
  end
end
