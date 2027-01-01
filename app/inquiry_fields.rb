# frozen_string_literal: true

module TnextInquiryFields
  TYPES = %w[text multiline number integer boolean select multi_select].freeze
  FEEDBACK = "user_feedback"

  FIELD_SCHEMA = {
    "type" => "object", "additionalProperties" => false,
    "properties" => {
      "key" => { "type" => "string" }, "label" => { "type" => "string" },
      "input_type" => { "type" => "string", "enum" => TYPES },
      "required" => { "type" => "boolean" },
      "description" => { "type" => ["string", "null"] },
      "options" => { "type" => ["array", "null"], "items" => { "type" => "string" } }
    },
    "required" => %w[key label input_type required description options]
  }.freeze
  SCHEMA = {
    "type" => ["object", "null"], "additionalProperties" => false,
    "properties" => {
      "message" => { "type" => "string" }, "fields" => { "type" => ["array", "null"], "items" => FIELD_SCHEMA }
    },
    "required" => %w[message fields]
  }.freeze

  def self.normalize(value)
    return nil unless value.is_a?(Hash)

    message = value["message"].to_s.strip
    fields = value["fields"]
    if message.empty?
      message = value["question"].to_s.strip
      options = value["options"]
      type = options.is_a?(Array) && !options.empty? ? "select" : "multiline"
      fields = [{ "key" => "answer", "label" => "Answer", "input_type" => type,
                  "description" => value["recommendation"], "required" => true, "options" => options }]
    end
    return nil if message.empty?

    fields = fields.is_a?(Array) ? fields.filter_map { |item| normalize_field(item) } : []
    fields = schema_fields(value["requested_schema"]) if fields.empty?
    fields = [normalize_field({ "key" => "response", "input_type" => "multiline", "required" => true })] if fields.empty?
    { "message" => message, "fields" => fields.uniq { |field| field["key"] } }
  end

  def self.normalize_field(item)
    return nil unless item.is_a?(Hash)

    key = item["key"].to_s.strip
    return nil if key.empty? || key == FEEDBACK

    label = item["label"].to_s.strip
    label = field_label(key) if label.empty?
    type = item["input_type"].to_s.strip.downcase
    type = "multiline" if %w[textarea text_area long_text].include?(type)
    type = "text" unless TYPES.include?(type)
    options = item["options"]
    options = options.is_a?(Array) ? options.map(&:to_s).reject(&:empty?).uniq : []
    options = ["Yes"] if type == "multi_select" && options.empty?
    {
      "key" => key, "label" => label, "input_type" => type, "options" => options,
      "required" => item["required"] == true, "description" => item["description"].to_s.strip
    }
  end

  def self.field_label(key)
    key.split(/[\s_-]+/).map(&:capitalize).join(" ")
  end

  def self.schema_fields(schema)
    return [] unless schema.is_a?(Hash) && schema["properties"].is_a?(Hash)

    required = schema["required"].is_a?(Array) ? schema["required"] : []
    schema["properties"].filter_map do |key, definition|
      next unless definition.is_a?(Hash)

      type = definition["type"].to_s
      options = definition["enum"]
      if type == "array" && definition["items"].is_a?(Hash)
        options = definition["items"]["enum"]
        type = "multi_select"
      elsif options.is_a?(Array) && !options.empty?
        type = "select"
      end
      normalize_field({
        "key" => key, "label" => definition["title"], "description" => definition["description"],
        "input_type" => definition["x-input-type"] || type, "options" => options,
        "required" => required.include?(key)
      })
    end
  end

  def self.answer(inquiry, payload)
    raw = payload["answer"]
    data = raw.is_a?(String) ? JSON.parse(raw) : raw
    unless data.is_a?(Hash)
      return [nil, "Send the answer as a JSON object.", {}]
    end

    fields = inquiry.fetch("fields")
    allowed = fields.map { |field| field["key"] } + [FEEDBACK]
    return [nil, "The answer contains an unknown field.", {}] unless (data.keys - allowed).empty?

    values = {}
    errors = {}
    fields.each do |field|
      key = field["key"]
      value = data[key]
      if %w[text multiline].include?(field["input_type"]) && value.is_a?(String)
        value = value.strip
        value = nil if value.empty?
      elsif field["input_type"] == "multi_select" && value == []
        value = nil
      end
      if value.nil?
        errors[key] = "Required" if field["required"]
      elsif !valid_value?(value, field)
        errors[key] = invalid_message(field["input_type"])
      end
      values[key] = value
    end
    feedback = payload.key?("feedback") ? payload["feedback"] : data[FEEDBACK]
    return [nil, "Feedback must be text.", {}] unless feedback.nil? || feedback.is_a?(String)

    values[FEEDBACK] = feedback.to_s.strip.empty? ? nil : feedback.strip
    return [nil, "Correct the marked fields.", errors] unless errors.empty?

    [JSON.pretty_generate(values), nil, {}]
  rescue JSON::ParserError
    [nil, "Send the answer as a JSON object.", {}]
  end

  def self.valid_value?(value, field)
    case field["input_type"]
    when "number" then value.is_a?(Integer) || (value.is_a?(Float) && value.finite?)
    when "integer" then value.is_a?(Integer)
    when "boolean" then value == true || value == false
    when "select" then field["options"].include?(value)
    when "multi_select"
      value.is_a?(Array) && value.uniq == value && (value - field["options"]).empty?
    else value.is_a?(String)
    end
  end

  def self.invalid_message(type)
    case type
    when "integer" then "Enter a whole number."
    when "number" then "Enter a number."
    when "boolean" then "Choose Yes or No."
    when "select", "multi_select" then "Choose from the listed options."
    else "Enter text."
    end
  end
end
