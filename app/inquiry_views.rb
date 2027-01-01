# frozen_string_literal: true

require "json"
require_relative "result_markdown"
require_relative "inquiry_fields"
require_relative "attachment_views"

class TnextInquiryViews
  def self.answer_content(text, attachments, fields = nil)
    files = Array(attachments).select { |item| item["type"] == "file" }
    details = files.map do |file|
      row = file["id"] ? TnextAttachmentViews.row(file, true) : TnextResultHTML.escape(file["title"])
      %(<li>#{row}</li>)
    end.join
    names = files.empty? ? "" : %(<ul class="inquiry-file-names" aria-label="Answer attachments">#{details}</ul>)
    content = answer_grid(text, fields) || %(<pre class="inquiry-answer-text">#{TnextResultHTML.escape(text)}</pre>)
    content + names
  end

  def self.answer_grid(text, fields)
    values = JSON.parse(text)
    return unless values.is_a?(Hash)

    labels = {}
    Array(fields).each do |field|
      labels[field["key"]] = field["label"] if field.is_a?(Hash)
    end
    labels[TnextInquiryFields::FEEDBACK] = "Feedback"
    rows = (labels.keys | values.keys).filter_map do |key|
      value = values[key]
      next if value.nil? || value == [] || (value.is_a?(String) && value.strip.empty?)

      label = labels[key].to_s.strip
      label = TnextInquiryFields.field_label(key) if label.empty?
      %(<div class="task-setting"><dt>#{TnextResultHTML.escape(label)}</dt><dd>#{answer_value(value)}</dd></div>)
    end
    %(<dl class="task-settings-grid inquiry-answer-grid">#{rows.join}</dl>)
  rescue JSON::ParserError
    nil
  end

  def self.answer_value(value)
    case value
    when true then "Yes"
    when false then "No"
    when Array
      items = value.map { |item| %(<li>#{TnextResultHTML.escape(item)}</li>) }
      %(<ul>#{items.join}</ul>)
    else TnextResultHTML.escape(value)
    end
  end

  def initialize(agent)
    @agent = agent
  end

  def render
    inquiry = @agent["latest_inquiry"]
    dismissed = @agent["suspended_inquiry"]
    id = inquiry ? inquiry["id"] : dismissed && dismissed["id"]
    editor = inquiry ? active_form(inquiry) : dismissed ? restore_menu : ""
    <<~HTML
      <div data-inquiry-surface data-refresh-key="inquiry" data-key="#{escape(@agent["key"])}" data-id="#{escape(id)}"
           data-server="#{escape(@agent["inquiry_server_id"])}" data-dismissed="#{!dismissed.nil?}">
        <section class="inquiry-recovery" aria-label="Answer delivery" hidden>
          <p data-inquiry-status role="status" tabindex="-1"></p>
          <pre data-inquiry-preview hidden></pre>
          <div class="inquiry-actions" data-inquiry-recovery-actions hidden>
            <button type="button" data-inquiry-action="retry">Retry</button>
            <button type="button" data-inquiry-action="remove">Remove</button>
          </div>
        </section>
        <p data-inquiry-lifecycle-error role="alert" hidden></p>
        #{editor}
      </div>
    HTML
  end

  private

  def active_form(inquiry)
    question = escape(inquiry["message"])
    <<~HTML
      <section class="inquiry-panel" data-inquiry-editor>
        <div class="inquiry-mobile-header">
          <button id="inquiry-disclosure" type="button" aria-expanded="false" aria-controls="inquiry-inline">
            <span class="inquiry-mark" aria-hidden="true">?</span>
            <span class="inquiry-mobile-copy"><strong>Answer required</strong><span>#{question}</span></span>
            <span class="inquiry-chevron" aria-hidden="true">⌄</span>
          </button>
          <button class="inquiry-icon" id="inquiry-open-dialog" type="button" data-inquiry-action="expand"
                  aria-label="Open full-screen inquiry" title="Open full-screen inquiry">⤢</button>
        </div>
        <div id="inquiry-inline">
          <form id="inquiry-form" aria-label="Agent inquiry" aria-describedby="inquiry-validation" novalidate>
            <div class="inquiry-banner">
              <span class="inquiry-mark" aria-hidden="true">?</span>
              <p>#{question}</p>
              <button class="inquiry-icon inquiry-desktop-expand" id="inquiry-expand-panel" type="button"
                      data-inquiry-action="expand" aria-label="Expand answer editor to panel height" aria-pressed="false">↕</button>
              <button class="inquiry-icon inquiry-dialog-close" id="inquiry-close-dialog" type="button"
                      data-inquiry-action="collapse" aria-label="Close full-screen inquiry">×</button>
            </div>
            <div class="inquiry-fields">
              #{inquiry.fetch("fields").each_with_index.map { |field, index| field_view(field, index) }.join}
              <div class="inquiry-field">
                <label for="inquiry-feedback">Leave feedback <small>Optional</small></label>
                <textarea id="inquiry-feedback" name="feedback" rows="3" aria-describedby="inquiry-feedback-help"
                          placeholder="Add anything else you want the agent to know."></textarea>
                <p class="inquiry-help" id="inquiry-feedback-help">Included with the structured answer as additional context.</p>
              </div>
            </div>
            <footer class="inquiry-footer">
              <p id="inquiry-validation" role="status"></p>
              <p data-inquiry-file-error role="alert" hidden></p>
              <ul class="inquiry-file-names" data-inquiry-files aria-label="Selected attachments" hidden></ul>
              <div class="inquiry-actions">
                <div class="inquiry-tools">
                  <label class="inquiry-file-picker inquiry-icon" title="Attach files">
                    <span aria-hidden="true">＋</span>
                    <input id="inquiry-files" type="file" aria-label="Attach files" multiple>
                  </label>
                  #{lifecycle_menu("dismiss")}
                </div>
                <button class="task-primary" type="submit" disabled>Send answer</button>
              </div>
            </footer>
          </form>
        </div>
        <dialog id="inquiry-dialog" aria-label="Full-screen inquiry" aria-modal="true"></dialog>
      </section>
    HTML
  end

  def restore_menu
    <<~HTML
      <div class="inquiry-dismissed">
        <span>Inquiry dismissed</span>
        #{lifecycle_menu("restore")}
      </div>
    HTML
  end

  def lifecycle_menu(action)
    <<~HTML
      <details class="inquiry-menu">
        <summary id="inquiry-menu-trigger" class="inquiry-icon" aria-label="Inquiry actions" title="Inquiry actions" aria-haspopup="menu">⋯</summary>
        <div role="menu" aria-label="Inquiry actions">
          <button type="button" role="menuitem" data-inquiry-action="#{action}">#{action.capitalize} inquiry</button>
        </div>
      </details>
    HTML
  end

  def field_view(field, index)
    id = "inquiry-field-#{index}"
    label = escape(field["label"])
    kind = field["required"] ? "Required" : "Optional"
    description = field["description"].to_s
    described = description.empty? ? "" : %( aria-describedby="#{id}-help")
    required = field["required"] ? " required" : ""
    type = field["input_type"]
    caption = "#{label} <small>#{kind}</small>"
    title = type == "multi_select" ? %(<div id="#{id}-label">#{caption}</div>) : %(<label for="#{id}">#{caption}</label>)
    help = description.empty? ? "" : %(<p id="#{id}-help" class="inquiry-help">#{escape(description)}</p>)
    attrs = %(id="#{id}" name="#{id}" aria-errormessage="#{id}-error"#{described})
    <<~HTML
      <div class="inquiry-field" data-answer-field="#{escape(field["key"])}" data-type="#{type}" data-required="#{field["required"]}">
        #{title}
        #{help}
        #{control(field, id, attrs, required, described)}
        <p class="inquiry-field-error" id="#{id}-error" hidden></p>
      </div>
    HTML
  end

  def control(field, id, attrs, required, described)
    type = field["input_type"]
    options = field["options"]
    case type
    when "multiline"
      %(<textarea #{attrs} rows="4"#{required}></textarea>)
    when "integer", "number"
      step = type == "integer" ? "1" : "any"
      %(<input #{attrs} type="number" step="#{step}"#{required}>)
    when "boolean", "select"
      choices = if type == "boolean"
                  '<option value="true">Yes</option><option value="false">No</option>'
                else
                  options.map { |option| %(<option value="#{escape(option)}">#{escape(option)}</option>) }.join
                end
      %(<select #{attrs}#{required}><option value="">Choose...</option>#{choices}</select>)
    when "multi_select"
      choices = options.each_with_index.map do |option, index|
        %(<label><input type="checkbox" name="#{id}" id="#{id}-#{index}" value="#{escape(option)}">#{escape(option)}</label>)
      end
      %(<div class="inquiry-choices" role="group" aria-labelledby="#{id}-label" aria-errormessage="#{id}-error"#{described}>#{choices.join}</div>)
    else
      %(<input #{attrs} type="text"#{required}>)
    end
  end

  def escape(value)
    TnextResultHTML.escape(value)
  end
end
