# frozen_string_literal: true

require_relative "result_schema"
require_relative "summary_link_validation"

module TnextProviderResultValidation
  private

  def correction_limit
    [[Integer(ENV.fetch("TYCHO_STRUCTURED_OUTPUT_CORRECTION_LIMIT", "2")), 0].max, 5].min
  rescue ArgumentError
    2
  end

  def validate_provider_result(candidate, schema)
    text = candidate.to_s.strip
    fenced = text.match(/\A```(?:json)?\s*(.*?)\s*```\z/m)
    result = JSON.parse(fenced ? fenced[1] : text)
    errors = []
    if result.is_a?(Hash)
      decode_provider_fields(result, errors)
      fill_default_result_fields(result, schema)
    end
    provider_schema_errors(result, schema, "$", errors)
    summary_result_errors(result, errors) if result.is_a?(Hash)
    [result, errors.first(30)]
  rescue JSON::ParserError
    [nil, [result_error("parse_error", "$", "Malformed JSON")]]
  end

  def decode_provider_fields(result, errors)
    %w[inquiry attachments summary_sections].each do |key|
      encoded = "#{key}_json"
      next unless result.key?(encoded) && !result.key?(key)

      value = result.delete(encoded)
      if value.is_a?(String)
        begin
          result[key] = JSON.parse(value)
        rescue JSON::ParserError
          errors << result_error("parse_error", "$.#{key}", "Malformed JSON in #{encoded}")
        end
      else
        errors << result_error("wrong_type", "$.#{key}", "Expected JSON-encoded string", "expected" => ["string"])
      end
    end
  end

  def fill_default_result_fields(result, schema)
    # Older providers can omit these nullable fields from the rebuild's default
    # contract. A configured schema controls its own types and required fields.
    return unless schema == TnextResultSchema::DEFAULT

    %w[inquiry attachments summary_sections].each { |key| result[key] = nil unless result.key?(key) }
    result["agent_title_suggestion"] = nil unless result["agent_title_suggestion"].is_a?(String)
  end

  def provider_schema_errors(value, schema, path, errors)
    return errors if errors.length >= 30 || !schema.is_a?(Hash)

    choices = schema["anyOf"]
    if choices.is_a?(Array)
      unless choices.any? { |choice| provider_schema_errors(value, choice, path, []).empty? }
        errors << result_error("no_matching_schema", path, "Value does not match any allowed schema")
      end
      return errors
    end

    types = Array(schema["type"])
    if !types.empty? && !types.any? { |type| schema_type?(value, type) }
      errors << result_error("wrong_type", path, "Value has the wrong type", "expected" => types)
      return errors
    end
    min_length = schema["minLength"]
    if value.is_a?(String) && min_length.is_a?(Integer) && value.length < min_length
      errors << result_error("too_short", path, "String is shorter than the minimum length", "min_length" => min_length)
    end
    min_items = schema["minItems"]
    if value.is_a?(Array) && min_items.is_a?(Integer) && value.length < min_items
      errors << result_error("too_few_items", path, "Array has fewer than the minimum items", "min_items" => min_items)
    end
    choices = schema["enum"]
    if choices.is_a?(Array) && !choices.include?(value)
      errors << result_error("invalid_enum", path, "Value is not an allowed enum member", "allowed" => choices)
    end
    if value.is_a?(Hash)
      provider_object_errors(value, schema, path, errors)
    elsif value.is_a?(Array) && schema["items"].is_a?(Hash)
      value.each_with_index { |item, index| provider_schema_errors(item, schema["items"], "#{path}[#{index}]", errors) }
    end
    errors
  end

  def provider_object_errors(value, schema, path, errors)
    Array(schema["required"]).each do |key|
      errors << result_error("missing_field", result_field_path(path, key), "Required field is missing") unless value.key?(key)
    end
    properties = schema["properties"].is_a?(Hash) ? schema["properties"] : {}
    if schema["additionalProperties"] == false
      (value.keys - properties.keys).sort.each do |key|
        errors << result_error("unexpected_field", result_field_path(path, key), "Field is not allowed")
      end
    end
    properties.each do |key, definition|
      provider_schema_errors(value[key], definition, result_field_path(path, key), errors) if value.key?(key)
    end
  end

  def result_field_path(path, field)
    field.to_s.match?(/\A[A-Za-z_][A-Za-z0-9_]*\z/) ? "#{path}.#{field}" : "#{path}[#{JSON.generate(field)}]"
  end

  def summary_result_errors(result, errors)
    summary_markdown_errors(result["summary"], "$.summary", errors)
    sections = result["summary_sections"]
    return unless sections.is_a?(Array)

    sections.each_with_index do |section, index|
      path = "$.summary_sections[#{index}]"
      summary_markdown_errors(section, path, errors)
    end
    sections.each_with_index do |section, index|
      break if errors.length >= 30
      next unless section.is_a?(Hash)

      path = "$.summary_sections[#{index}]"
      case section["type"]
      when "text", "link"
        if section["text"].to_s.strip.empty?
          errors << result_error("too_short", "#{path}.text", "Text must not be empty", "min_length" => 1)
        end
        if section["type"] == "text"
          summary_markdown_errors(section["text"], "#{path}.text", errors)
        elsif !TnextSummaryLinkValidation.http_url?(section["url"])
          errors << summary_link_error("#{path}.url")
        end
      when "attachment"
        summary_attachment_errors(section["attachment"], "#{path}.attachment", errors)
      end
    end
  end

  def summary_attachment_errors(item, path, errors)
    if !item.is_a?(Hash)
      errors << result_error("wrong_type", path, "Attachment block requires an attachment object", "expected" => ["object"])
    elsif item["type"] == "link" && !TnextSummaryLinkValidation.http_url?(item["url"])
      errors << result_error("invalid_target", "#{path}.url", "Link attachment requires a usable HTTP(S) URL")
    end
  end

  def summary_markdown_errors(text, path, errors)
    return unless text.is_a?(String) && errors.length < 30

    TnextSummaryLinkValidation.destinations(text).each_with_index do |target, index|
      errors << summary_link_error("#{path}.link[#{index}]") unless TnextSummaryLinkValidation.http_url?(target)
    end
  end

  def summary_link_error(path)
    result_error("local_link_not_allowed", path,
                 "Summary link targets must use HTTP(S). For a local file, add a file attachment with its path.")
  end

  def schema_type?(value, type)
    case type
    when "object" then value.is_a?(Hash)
    when "array" then value.is_a?(Array)
    when "string" then value.is_a?(String)
    when "number" then value.is_a?(Numeric)
    when "integer" then value.is_a?(Integer)
    when "boolean" then value == true || value == false
    when "null" then value.nil?
    else true
    end
  end

  def result_error(code, path, message, details = {})
    { "code" => code, "path" => path, "message" => message }.merge(details)
  end

  def provider_candidate(events, last_message)
    last_message.strip.empty? ? events["assistant"].to_s : last_message
  end

  def provider_validation(record, events, output, exit_code)
    return unless exit_code == 0 && !events["failed"]

    last_message = read_last_message(output)
    return unless events["completed"] || !last_message.strip.empty?

    candidate = provider_candidate(events, last_message)
    result, errors = validate_provider_result(candidate, provider_attempt_schema(output))
    return [candidate, errors.first(30)] unless errors.empty?

    if result.is_a?(Hash) && structured_result?(result)
      @attachments.register_files(record, result).each do |field, reason|
        errors << result_error("attachment_unavailable", field, attachment_feedback(reason), "reason" => reason)
      end
    end
    [JSON.generate(result), errors]
  end

  def attachment_errors?(errors)
    errors.first && errors.first["code"] == "attachment_unavailable"
  end

  def valid_attachment_correction?(record, validation)
    return false unless validation && validation.last.empty?

    original = parse_object(record.fetch("attachment_fallback").first)
    corrected = parse_object(validation.first)
    return false if corrected["status"] == "failed" || corrected["status"] != original["status"]

    working = @attachments.working_file_references(record, original)
    (working - @attachments.working_file_references(record, corrected)).empty?
  end

  # These errors also appear in Conversation. Identify fields without copying
  # private paths, file contents or operating system messages into the notice.
  def attachment_feedback(reason)
    case reason
    when "missing" then "File not found. Create the file or correct its path on this host."
    when "permission" then "Tycho cannot read this file. Choose a file it has permission to read."
    when "broken_link" then "Broken link. Use the path of an existing regular file."
    when "wrong_type" then "This is not a regular file. Select a file instead of a directory or device."
    when "invalid", "invalid_path" then "Use a workspace-relative path or an absolute local path on this host."
    when "restricted", "sensitive" then "File is restricted. Attach a non-sensitive file from previews/tycho/."
    else "Tycho could not open this file. Check the path and use a readable regular file."
    end
  end

  def provider_attempt_schema(output)
    schema = JSON.parse(File.read(File.join(File.dirname(output), "schema.json")))
    schema.is_a?(Hash) ? schema : TnextResultSchema::DEFAULT
  rescue JSON::ParserError, SystemCallError, IOError
    TnextResultSchema::DEFAULT
  end

  def correction_feedback(errors, attempt, limit)
    instruction = @prompts.render("validation_retry")
    if attachment_errors?(errors)
      instruction += " Correct the indicated file paths or omit files you cannot supply. " \
                     "Keep the summary, status, valid attachments and other fields. Do not change permissions."
    end
    JSON.generate(
      "type" => "structured_output_validation_error", "correction_attempt" => attempt,
      "correction_limit" => limit, "errors" => errors,
      "instruction" => instruction
    )
  end
end
