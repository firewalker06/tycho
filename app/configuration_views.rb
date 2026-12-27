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

  def self.managed_prompts(settings)
    fields = settings.fetch("prompts").map do |key, value|
      placeholders = TnextManagedPrompts::PLACEHOLDERS.fetch(key, []).map { |name| "%{#{name}}" }
      <<~HTML
        <label>#{escape(key.tr("_", " ").capitalize)}
          <small>#{escape(placeholders.join(" "))}</small>
          <textarea name="#{key}" rows="5" required>#{escape(value)}</textarea>
        </label>
      HTML
    end
    <<~HTML
      <details class="configuration-card settings-loop-card" id="managed-prompt-settings">
        <summary><strong>Tycho added prompts</strong></summary>
        <form id="managed-prompt-settings-form" data-revision="#{escape(settings.fetch("revision"))}">
          #{fields.join}
          <button type="submit">Save Tycho prompts</button>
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
