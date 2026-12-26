# frozen_string_literal: true

require_relative "project_defaults"

module TnextSandboxView
  def self.field(mode, help = nil)
    options = TnextProjectDefaults::SANDBOX_MODES.map do |value, label|
      selected = mode == value ? " selected" : ""
      %(<option value="#{value}"#{selected}>#{label}</option>)
    end
    <<~HTML
      <label>Access
        <select name="sandbox_mode" required>#{options.join}</select>
        <small>Full access lets commands change files outside the workspace.</small>
        <small data-sandbox-help role="status">#{help}</small>
      </label>
    HTML
  end
end
