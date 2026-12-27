# frozen_string_literal: true

require_relative "result_markdown"
require_relative "managed_prompts"

module TnextConfigurationViews
  def self.response_style(policy)
    exists = policy.fetch("exists")
    <<~HTML
      <div class="configuration-card" data-response-style data-revision="#{policy.fetch("revision")}">
        <h3>Response style</h3>
        <div data-style-summary>
          <p data-style-preview>#{escape(policy["content"].strip[0, 180])}</p>
          <div class="configuration-actions">
            <button type="button" data-style-edit>#{exists ? "Edit response style" : "Add response style"}</button>
            <button type="button" data-style-remove#{exists ? "" : " hidden"}>Remove response style</button>
          </div>
          <div data-style-confirm hidden>
            <p>Remove the global response style?</p>
            <div class="configuration-actions">
              <button type="button" data-style-cancel-remove>Cancel</button>
              <button type="button" data-style-delete>Remove</button>
            </div>
          </div>
        </div>
        <form data-style-form hidden>
          <label>Global policy
            <textarea name="content" rows="9" spellcheck="true" aria-describedby="settings-style-help">
      #{escape(policy["content"])}</textarea>
          </label>
          <p id="settings-style-help">Applies to new and resumed runs that use Global.</p>
          <div class="configuration-actions">
            <button type="button" data-style-cancel>Cancel</button>
            <button type="submit">#{exists ? "Save response style" : "Create response style"}</button>
          </div>
        </form>
        <p role="status" data-configuration-status hidden></p>
        <p role="alert" data-configuration-error hidden></p>
      </div>
    HTML
  end

  PROMPT_GROUPS = [
    ["Every managed run", "Adds the agent identity and output instructions.", %w[agent_context run_output]],
    ["Installed Tycho skill", "Identifies the installed skill.", %w[tycho_skill]],
    ["Configured response style", "Applies the selected response style.", %w[response_style]],
    ["Project context and native start", "Identifies the project on a fresh start.", %w[project_context]],
    ["First managed run", "Provides the first title instruction.", %w[first_run_title]],
    ["Later managed runs", "Controls later title changes.", %w[later_run_title]],
    ["Native resume", "Provides a fallback instruction on resume.", %w[resume]],
    ["Schedule setup", "Supplies the default instructions for a scheduled agent.", %w[schedule]],
    ["Queued work", "Explains how to process a pending batch.", %w[queue_work]],
    ["Child reports", "Introduces the reports delivered to a parent.", %w[delegated_reports]],
    ["Context handoff", "Identifies the source and who owns its work.",
     %w[context_handoff handoff_active_state handoff_archived_state handoff_active_instruction handoff_archived_instruction]],
    ["Archive rejection", "Applies when new work prevents archive.", %w[context_handoff_rejected]],
    ["Wait recovery", "Provides the delayed message command after repeated waits.", %w[sleep_recovery]],
    ["Attachments", "Introduces available files and links.", %w[attachment_guidance]],
    ["Structured output", "Introduces the required result schema.", %w[structured_output]],
    ["Output correction", "Requests a corrected result after validation fails.", %w[validation_retry]]
  ].freeze

  def self.managed_prompts(settings)
    prompts = settings.fetch("prompts")
    groups = PROMPT_GROUPS.map do |title, description, keys|
      fields = keys.map do |key|
        placeholders = TnextManagedPrompts::PLACEHOLDERS.fetch(key, []).map { |name| "%{#{name}}" }
        hint = placeholders.empty? ? "" : "<small>#{escape(placeholders.join(" "))}</small>"
        condition = case key
                    when "handoff_active_state", "handoff_active_instruction" then "<small>Used when the source stays active.</small>"
                    when "handoff_archived_state", "handoff_archived_instruction" then "<small>Used when the source is archived after the replacement starts.</small>"
                    else ""
                    end
        field_label = key.tr("_", " ")
        default = settings.fetch("defaults").fetch(key)
        hidden = prompts.fetch(key) == default ? " hidden" : ""
        <<~HTML
          <div class="managed-prompt">
            <label for="prompt-#{key}">#{escape(field_label)}#{condition}#{hint}</label>
            <div class="managed-prompt-values">
              <div>
                <small data-prompt-override#{hidden}>Override</small>
                <textarea id="prompt-#{key}" name="#{key}" rows="4" required>#{escape(prompts.fetch(key))}</textarea>
              </div>
              <div data-prompt-comparison#{hidden}>
                <small>Default</small>
                <pre data-prompt-default>#{escape(default)}</pre>
              </div>
            </div>
            <button type="button" data-prompt-reset="#{key}" aria-label="Reset #{escape(field_label)}"#{hidden}>Reset</button>
          </div>
        HTML
      end
      %(<section class="managed-prompt-group"><h4>#{title}</h4><p>#{description}</p>#{fields.join}</section>)
    end
    <<~HTML
      <details class="configuration-card settings-loop-card" id="managed-prompt-settings">
        <summary><strong>Tycho added prompts</strong><small>Text added by Tycho to managed runs.</small></summary>
        <form id="managed-prompt-settings-form" data-revision="#{escape(settings.fetch("revision"))}">
          <p>Changes apply to new launches and resumes.</p>
          #{groups.join}
          <div class="configuration-actions"><button type="submit">Save Tycho prompts</button></div>
          <p role="status" data-configuration-status hidden></p>
          <p role="alert" data-configuration-error hidden></p>
        </form>
      </details>
    HTML
  end

  def self.loop_settings(settings)
    templates = settings.fetch("prompt_templates")
    <<~HTML
      <details class="configuration-card settings-loop-card">
        <summary><span><strong>Session loop defaults</strong><small>Quick schedule presets.</small></span></summary>
        <form data-loop-defaults data-version="#{escape(settings["defaults_version"])}">
          <label>Default interval
            <input name="interval_minutes" type="number" min="1" max="59" step="1" required value="#{escape(settings["interval_minutes"])}">
          </label>
          <label>Default stop time
            <input name="end_time" type="time" required value="#{escape(settings["end_time"])}">
          </label>
          <p>Interval in minutes. Stop time on the Tycho server.</p>
          <div class="configuration-actions">
            <button type="reset">Cancel</button>
            <button type="submit">Save loop defaults</button>
          </div>
          <p role="status" data-configuration-status hidden></p>
          <p role="alert" data-configuration-error hidden></p>
        </form>
      </details>
      <details class="configuration-card settings-loop-card">
        <summary><span><strong>Prompt templates</strong><small>Reusable starting points.</small></span>
          <span class="settings-status-badge ui-badge" data-loop-template-count>(#{templates.length})</span>
        </summary>
        <form data-loop-templates novalidate data-version="#{escape(settings["templates_version"])}">
          <div data-loop-rows>#{templates.map { |entry| loop_prompt(entry) }.join}</div>
          <template>#{loop_prompt({})}</template>
          <div class="configuration-actions">
            <button type="button" data-loop-add>Add prompt template</button>
            <button type="button" data-loop-cancel>Cancel</button>
            <button type="submit">Save templates</button>
          </div>
          <p role="status" data-configuration-status hidden></p>
          <p role="alert" data-configuration-error hidden></p>
        </form>
      </details>
    HTML
  end

  def self.loop_prompt(entry)
    <<~HTML
      <details class="configuration-card" data-loop-row>
        <summary>#{escape(entry["name"] || "New prompt template")}</summary>
        <input name="template_key" type="hidden" value="#{escape(entry["key"])}">
        <label>Template name <input name="template_name" required value="#{escape(entry["name"])}"></label>
        <label>Prompt <textarea name="template_prompt" rows="4" required>
      #{escape(entry["prompt"])}</textarea></label>
        <button type="button" data-loop-remove>Remove prompt template</button>
      </details>
    HTML
  end

  def self.escape(text)
    TnextResultHTML.escape(text)
  end
end
