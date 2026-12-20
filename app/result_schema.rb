# frozen_string_literal: true

require "json"
require_relative "inquiry_fields"
require_relative "local_state"

class TnextResultSchema
  STATUSES = %w[success no_action_needed partial failed blocked input_required].freeze
  OPTIONAL_TEXT = { "type" => ["string", "null"] }.freeze
  ATTACHMENT = {
    "type" => ["object", "null"], "additionalProperties" => false,
    "properties" => {
      "type" => { "type" => "string", "enum" => %w[file link] },
      "title" => OPTIONAL_TEXT, "path" => OPTIONAL_TEXT, "url" => OPTIONAL_TEXT,
      "description" => OPTIONAL_TEXT, "mime_type" => OPTIONAL_TEXT
    },
    "required" => %w[type title path url description mime_type]
  }.freeze
  SECTION = {
    "type" => "object", "additionalProperties" => false,
    "properties" => {
      "type" => { "type" => "string", "enum" => %w[text link attachment] },
      "text" => OPTIONAL_TEXT, "url" => OPTIONAL_TEXT, "attachment" => ATTACHMENT
    },
    "required" => %w[type text url attachment]
  }.freeze
  DEFAULT = {
    "type" => "object", "additionalProperties" => false,
    "properties" => {
      "status" => { "type" => "string", "enum" => STATUSES },
      "summary" => { "type" => "string" }, "inquiry" => TnextInquiryFields::SCHEMA,
      "attachments" => { "type" => ["array", "null"], "items" => ATTACHMENT },
      "summary_sections" => { "type" => ["array", "null"], "items" => SECTION },
      "agent_title_suggestion" => OPTIONAL_TEXT
    },
    "required" => %w[status summary inquiry attachments summary_sections agent_title_suggestion]
  }.freeze

  class Unavailable < StandardError; end

  def initialize(state_dir)
    @state = TnextLocalState.new(state_dir)
    @database = File.join(File.expand_path(state_dir), TnextLocalState::DATABASE_NAME)
    @override = ENV.fetch("TNEXT_RESULT_SCHEMA_FILE", "")
  end

  def prepare
    transaction = @state.begin_write
    @state.write("settings", "result-schema", DEFAULT) unless @state.read("settings", "result-schema")
    @state.commit_write(transaction)
  rescue SystemCallError, IOError
    # Keep Setup reachable if the operator needs to repair the database.
    nil
  ensure
    @state.finish_write(transaction)
  end

  def readiness
    path = @override.empty? ? @database : @override
    read
    { "valid" => true, "path" => path }
  rescue Unavailable => error
    { "valid" => false, "path" => path, "error" => error.message }
  end

  def read
    unless @override.empty?
      raise Unavailable, "Agent result schema is not a regular file" unless File.stat(@override).file?

      return JSON.parse(String.new(File.read(@override)).force_encoding(Encoding::UTF_8))
    end

    saved = @state.read("settings", "result-schema")
    raise Unavailable, "No saved agent result schema" if saved.nil?
    raise Unavailable, "Invalid JSON in the agent result schema" unless saved.is_a?(Hash)

    saved
  rescue JSON::ParserError, ArgumentError
    raise Unavailable, "Invalid JSON in the agent result schema"
  rescue Errno::ENOENT
    raise Unavailable, "No such file for the agent result schema"
  rescue SystemCallError, IOError
    raise Unavailable, "Could not read the agent result schema"
  end
end
