# frozen_string_literal: true

require "json"
require "securerandom"
require_relative "project_defaults"
require_relative "harness_adapters/codex"
require_relative "harness_adapters/claude"
require_relative "harness_adapters/opencode"
require_relative "harness_adapters/pi"
require_relative "harness_adapters/agy"
require_relative "harness_adapters/dsh"

module TnextHarnessAdapters
  ADAPTERS = {
    "codex" => TnextCodexAdapter, "claude" => TnextClaudeAdapter, "opencode" => TnextOpenCodeAdapter,
    "pi" => TnextPiAdapter, "agy" => TnextAgyAdapter, "dsh" => TnextDshAdapter
  }.freeze
  PRIVATE_FILES = %w[provider-prompt dsh-model.json].freeze
  SESSION_ID = /\A[a-zA-Z0-9][a-zA-Z0-9._-]{0,255}\z/
  AUTH_ERROR = /unauthenticated|unauthorized|authentication|not logged in|sign.in required|invalid.{0,12}(?:api.?key|credential|token)|missing.{0,12}(?:api.?key|credential|token)|no api key|\b401\b/i

  def self.consume(adapter, event, events)
    ADAPTERS.fetch(adapter).consume(event, events)
  end

  def self.capture_session(events, id)
    return unless id.is_a?(String)

    id = id.strip
    return unless id.match?(SESSION_ID)

    previous = events["session_id"]
    events["session_changed"] = true if previous && previous != id
    events["session_id"] ||= id
  end

  def self.field(object, key)
    object[key] if object.is_a?(Hash)
  end

  def self.authentication(events, value)
    return if value.nil?

    text = value.is_a?(String) ? value : JSON.generate(value)
    events["auth_error"] = true if text.match?(AUTH_ERROR)
  end

  def self.structured(value)
    JSON.generate(value) if value.is_a?(Hash)
  end

  def self.text_blocks(value)
    return value if value.is_a?(String)

    Array(value).map do |part|
      if part.is_a?(String)
        part
      elsif field(part, "type") == "text"
        part["text"].to_s
      end
    end.compact.join("\n")
  end

  def self.clean_files(directory)
    PRIVATE_FILES.each do |name|
      File.unlink(File.join(directory, name))
    rescue Errno::ENOENT
      next
    end
  end

  class Turn
    attr_reader :workspace, :sandbox, :session, :model, :effort, :schema, :output, :transport

    def initialize(record, schema, output, input, transport)
      @workspace = record["workspace"].to_s
      @sandbox = TnextProjectDefaults.saved_sandbox(record)
      @session = record["session_id"].to_s
      @model = record["model"].to_s
      @effort = record["reasoning_effort"].to_s
      @schema = schema
      @output = output
      @input = input
      @transport = transport
    end

    def launch(adapter, prefix, worker)
      if session.empty? && %w[opencode pi dsh].include?(adapter)
        prompt = File.read(@input)
        guidance = "TYCHO STRUCTURED OUTPUT:\nReturn exactly one JSON object matching the schema below as your final response.\n" \
          "Do not wrap the object in Markdown fences or add text before or after it.\n"
        File.write(@input, guidance + File.read(schema) + "\n\n" + prompt)
      end
      args = prefix + ADAPTERS.fetch(adapter).command(self)
      if adapter == "pi" && !transport
        args = worker + ["--pi-rpc-worker", session] + args
      end

      input = @input
      if transport == "argv"
        args << File.read(@input)
        input = File::NULL
      elsif transport == "file"
        args.concat(["--tycho-prompt-file", private_file("provider-prompt", File.read(@input))])
        input = File::NULL
      end
      [args, input]
    end

    def model_args
      model.empty? ? [] : ["--model", model]
    end

    def effort_args(flag)
      effort.empty? ? [] : [flag, effort]
    end

    def private_file(name, content)
      path = File.join(File.dirname(schema), name)
      File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600) { |file| file.write(content) }
      path
    end
  end
end
