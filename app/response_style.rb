# frozen_string_literal: true

require "digest"
require_relative "local_state"

class TnextResponseStyle
  MAX_BYTES = 65_536

  class Error < StandardError
    attr_reader :status

    def initialize(message, status = 400)
      @status = status
      super(message)
    end
  end

  def initialize(state_dir)
    @state = TnextLocalState.new(state_dir)
    @path = File.join(state_dir, TnextLocalState::DATABASE_NAME)
  end

  def settings
    saved = @state.read("settings", "response-style")
    content = saved.to_s
    { "exists" => !saved.nil?, "path" => @path, "content" => content, "bytes" => content.bytesize,
      "revision" => Digest::SHA256.hexdigest(JSON.generate(saved)) }
  rescue SystemCallError, IOError
    raise Error.new("Could not read response style. Try again.", 503)
  end

  def save(content, revision)
    raise Error.new("Response style content must be a string.") unless content.is_a?(String)
    raise Error.new("Response style must be 64 KB or smaller.") if content.bytesize > MAX_BYTES

    update(revision) { @state.write("settings", "response-style", content) }
  rescue SystemCallError, IOError
    raise Error.new("Could not save response style. Try again.", 503)
  end

  def remove(revision)
    update(revision) { @state.delete("settings", "response-style") }
  rescue SystemCallError, IOError
    raise Error.new("Could not remove response style. Try again.", 503)
  end

  def update(revision)
    transaction = @state.begin_write
    unless revision == settings["revision"]
      raise Error.new("Settings changed. Reload saved settings to keep your draft.", 409)
    end

    yield
    result = settings
    @state.commit_write(transaction)
    result
  ensure
    @state.finish_write(transaction)
  end
  private :update

  def self.normalize(value)
    return false if value == false

    text = value.is_a?(String) ? value.strip : ""
    return nil if text.empty? || text.casecmp("default").zero?
    return false if %w[disabled none off false].include?(text.downcase)

    text
  end

  def self.saved_override(record)
    case record["response_style_mode"]
    when "disabled" then false
    when "global" then nil
    else record["response_style"]
    end
  end

  def self.mode(value, template_value)
    mode = storage_mode(value)
    mode == "template" && value != template_value ? "current" : mode
  end

  def self.storage_mode(value)
    return "disabled" if value == false
    return "global" if value.nil?

    "template"
  end

  def apply(prompt, override, prompts)
    return [prompt, "disabled"] if override == false

    style = override || global_text
    return [prompt, "disabled"] if style.empty?

    text = prompt.include?(style) ? prompt : [prompt.rstrip, prompts.render("response_style", "response_style" => style)].join("\n\n")
    [text, override ? "custom" : "global"]
  end

  private

  def global_text
    settings.fetch("content").strip
  rescue Error
    ""
  end
end
