# frozen_string_literal: true

require "json"
require_relative "connected_servers"
require_relative "harness_registry"
require_relative "project_catalog"
require_relative "runtime_config"

module TnextCliSettings
  HELP = <<~TEXT
    Usage: tycho-next settings export --json
    Print portable local settings and required credential names to stdout.
    Required names include environment variables and peer:KEY for saved peer tokens.
    The export omits credential values, commands, prompts and push subscriptions.
  TEXT

  def self.run(args)
    return puts(HELP) if args.empty? || (args.size == 1 && TnextCLI::HELP_FLAGS.include?(args.first))
    return puts(HELP) if args.size == 2 && args.first == "export" && TnextCLI::HELP_FLAGS.include?(args.last)

    raise TnextCLI::UsageError, HELP unless args == %w[export --json]

    puts JSON.pretty_generate(export(TnextRuntimeConfig.state_dir))
  rescue TnextCLI::UsageError => error
    TnextCLI.failure(error, TnextCLI.json_requested?(args), 64)
  rescue TnextRuntimeConfig::Error => error
    TnextCLI.failure(error, true, 1)
  rescue TnextConnectedServers::Error, TnextHarnessRegistry::Error, TnextProjectCatalog::InvalidData,
         JSON::ParserError, JSON::GeneratorError, SystemCallError, IOError, ArgumentError, TypeError, KeyError
    # Parser and validation errors may contain the original private values.
    TnextCLI.failure(RuntimeError.new("Cannot export local settings. Check the state database."), true, 1)
  end

  def self.export(root)
    state = TnextLocalState.new(root)
    credentials = []
    path = File.join(root, TnextLocalState::DATABASE_NAME)
    raise IOError if File.symlink?(path)

    settings = if File.exist?(path)
                 saved_settings(root, state, path, credentials)
               else
                 { "projects" => [], "peers" => [], "custom_harnesses" => [], "harness_catalogs" => [] }
               end
    { "schema_version" => 1, "settings" => settings, "required_credentials" => credentials.uniq.sort }
  end

  def self.saved_settings(root, state, path, credentials)
    catalog = TnextProjectCatalog.read_state(path)
    projects = catalog.fetch("projects").map do |project|
      raise TypeError unless project.is_a?(Hash)

      fields = project.slice("key", "name", "path", "group", "agent", "model", "reasoning_effort")
      raise TypeError unless fields.values.all? { |value| value.nil? || value.is_a?(String) }

      fields["hidden"] = TnextProjectCatalog.hidden?(catalog, project)
      fields
    end
    settings = TnextHarnessRegistry.new(root).export_settings(credentials)
    settings["projects"] = projects
    settings["peers"] = TnextConnectedServers.export_settings(state, credentials)
    default = TnextProjectCatalog.quick_agent_default(catalog)
    settings["default_project_key"] = default if default
    loop_settings = state.read("settings", "loop-settings")
    if loop_settings
      raise TypeError unless loop_settings.is_a?(Hash)

      interval = loop_settings["interval_minutes"]
      end_time = loop_settings["end_time"]
      raise TypeError unless interval.is_a?(Integer) && end_time.is_a?(String)

      settings["loop_settings"] = { "interval_minutes" => interval, "end_time" => end_time }
    end
    settings
  end
end

TnextCLI.register("settings export --json", "Export portable local settings without credentials") do |args|
  TnextCliSettings.run(args)
end
