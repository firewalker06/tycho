# frozen_string_literal: true

module TnextScheduleLoopSettings
  DEFAULT_INTERVAL = 10
  DEFAULT_END_TIME = "23:59"
  DEFAULT_TEMPLATE = {
    "key" => "pull-request-review", "name" => "Wait for PR review",
    "prompt" => "Check the open pull request for new approvals, reviews, or comments. " \
                "Address any actionable feedback, run the relevant checks, and update the pull request. " \
                "If nothing requires action, return no_action_needed."
  }.freeze
  END_TIME = /\A(?:[01]\d|2[0-3]):[0-5]\d\z/

  def loop_settings
    loop_settings_payload(read_loop_settings)
  rescue SystemCallError, IOError, JSON::ParserError
    raise TnextScheduleStore::Error.new("Could not read session loop settings. Try again.", 503)
  end

  def save_loop_settings(attrs, section)
    synchronize do
      previous = read_loop_settings
      current = loop_settings_payload(previous)
      version = case section
      when "defaults" then current["defaults_version"]
      when "prompt-templates" then current["templates_version"]
      else current["version"]
      end
      if attrs["version"] != version
        raise TnextScheduleStore::Error.new("Settings changed. Reload saved settings to keep your draft.", 409)
      end
      if section != "prompt-templates"
        previous["interval_minutes"] = loop_interval(attrs["interval_minutes"])
        previous["end_time"] = loop_end_time(attrs["end_time"])
      end
      if section != "defaults"
        previous["prompt_templates"] = normalize_loop_templates(attrs["prompt_templates"])
      end
      @state.write("settings", "loop-settings", previous)
      loop_settings_payload(previous)
    end
  end

  private

  def read_loop_settings
    data = @state.read("settings", "loop-settings")
    return { "interval_minutes" => DEFAULT_INTERVAL, "end_time" => DEFAULT_END_TIME, "prompt_templates" => [DEFAULT_TEMPLATE] } unless data
    raise TnextScheduleStore::Error.new("Session loop settings are invalid.", 503) unless data.is_a?(Hash)

    templates = Array(data["prompt_templates"]).select do |item|
      item.is_a?(Hash) && %w[key name prompt].all? { |field| item[field].is_a?(String) && !item[field].strip.empty? }
    end
    interval = data["interval_minutes"].to_s.to_i
    end_time = data["end_time"].to_s
    { "interval_minutes" => interval.between?(1, 59) ? interval : DEFAULT_INTERVAL,
      "end_time" => end_time.match?(END_TIME) ? end_time : DEFAULT_END_TIME,
      "prompt_templates" => templates }
  end

  def loop_settings_payload(settings)
    settings.merge("version" => Digest::SHA256.hexdigest(JSON.generate(settings)),
                   "defaults_version" => loop_defaults_version(settings), "templates_version" => loop_templates_version(settings))
  end

  def loop_defaults_version(settings)
    Digest::SHA256.hexdigest(JSON.generate([settings["interval_minutes"], settings["end_time"]]))
  end

  def loop_templates_version(settings)
    Digest::SHA256.hexdigest(JSON.generate(settings["prompt_templates"]))
  end

  def loop_interval(raw)
    text = raw.to_s.strip
    return DEFAULT_INTERVAL if text.empty?

    value = Integer(text, 10)
    return value if value.between?(1, 59)

    raise ArgumentError
  rescue ArgumentError
    raise TnextScheduleStore::Error.new("Loop interval must be a whole number from 1 to 59 minutes.")
  end

  def loop_end_time(raw)
    text = raw.to_s.strip
    return DEFAULT_END_TIME if text.empty?
    return text if text.match?(END_TIME)

    raise TnextScheduleStore::Error.new("Default stop time must use HH:MM in 24-hour local time.")
  end

  def normalize_loop_templates(templates)
    unless templates.is_a?(Array)
      raise TnextScheduleStore::Error.new("Prompt templates must be a list.")
    end

    seen = {}
    templates.map.with_index(1) do |entry, index|
      unless entry.is_a?(Hash) && %w[name prompt].all? { |field| entry[field].is_a?(String) && !entry[field].strip.empty? }
        raise TnextScheduleStore::Error.new("Prompt template #{index} requires a name and a prompt.")
      end

      name = entry["name"].strip
      prompt = entry["prompt"].strip
      if prompt.bytesize > TnextAgentRuns::MAX_PROMPT
        raise TnextScheduleStore::Error.new("Prompt template #{index} is too large.")
      end
      key = entry["key"].to_s.strip.downcase
      key = name.downcase.gsub(/[^a-z0-9]+/, "-").sub(/\A-+/, "").sub(/-+\z/, "") if key.empty?
      key = "template-#{index}" if key.empty?
      raise TnextScheduleStore::Error.new("Prompt template key #{key.inspect} is already in use.") if seen[key]

      seen[key] = true
      { "key" => key, "name" => name, "prompt" => prompt }
    end
  end
end
