# frozen_string_literal: true

require "json"
require "shellwords"
require "time"
require_relative "projects"
require_relative "project_defaults"
require_relative "harness_discovery"

class TnextHarnessRegistry
  CACHE_SECONDS = 30
  BUILTINS = %w[codex claude opencode pi agy dsh].freeze
  LABELS = { "codex" => "Codex", "claude" => "Claude Code", "opencode" => "OpenCode",
             "pi" => "Pi", "agy" => "Antigravity", "dsh" => "DeepSeek Harness" }.freeze
  KEY = /\A[a-z0-9][a-z0-9_-]{0,63}\z/
  MODEL = /\A[a-zA-Z0-9][a-zA-Z0-9._:\/-]{0,127}\z/
  EFFORT = /\A[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}\z/
  MODELS = {
    "claude" => %w[claude-fable-5-2 claude-opus-5-6 claude-opus-5-5 claude-sonnet-5-6 claude-haiku-5-5],
    "agy" => %w[gemini-3.8-flash-medium gemini-3.8-flash-high gemini-3.8-flash-low
                claude-sonnet-4-6 claude-opus-4-6-thinking gpt-oss-120b-medium],
    "dsh" => %w[deepseek-flash]
  }.freeze
  AGY_LABELS = ["Gemini 3.8 Flash (Medium)", "Gemini 3.8 Flash (High)", "Gemini 3.8 Flash (Low)",
                "Claude Sonnet 4.6 (Thinking)", "Claude Opus 4.6 (Thinking)", "GPT-OSS 120B (Medium)"].freeze
  EFFORTS = {
    "codex" => %w[minimal low medium high xhigh],
    "claude" => %w[low medium high xhigh max],
    "opencode" => %w[minimal low medium high xhigh max],
    "pi" => %w[off minimal low medium high xhigh]
  }.freeze
  SAFETY_GAPS = {
    "pi" => ["Pi has tool allowlists but no workspace-write or read-only sandbox equivalent.",
             "Pi has no native JSON Schema output flag."],
    "agy" => ["Antigravity always uses plan mode and the sandbox. Sandbox isolation is unverified.",
              "Antigravity has no supported authentication status command."],
    "dsh" => ["DeepSeek Harness has a developer preview protocol.",
              "Headless credentials are managed by the operator.",
              "DeepSeek Harness has no native JSON Schema output flag."]
  }.freeze
  SANDBOX_HELP = {
    "agy" => "Antigravity always uses plan mode and the sandbox, even with full access.",
    "pi" => "Pi uses only read, grep, find and ls for both restricted modes.",
    "claude" => "Claude Code uses its own permission settings for restricted modes.",
    "opencode" => "OpenCode applies its own permissions. Explicit denials still apply with full access."
  }.freeze
  CAPABILITIES = {
    "pi" => ["JSON event streaming", "native session resume", "model and thinking selection", "Agent Skills discovery"],
    "agy" => ["native stream-json output", "native conversation resume via --conversation",
              "native model selection", "native JSON Schema output via --json-schema"],
    "dsh" => ["headless JSON events", "stdin prompts", "native session resume", "invocation-local DeepSeek model configuration"]
  }.freeze

  class Error < StandardError
    attr_reader :status

    def initialize(message, status = 400)
      @status = status
      super(message)
    end
  end

  def initialize(state_dir, codex_path = ENV["TYCHO_CODEX"].to_s)
    @state = TnextLocalState.new(state_dir)
    @database_path = File.expand_path(TnextLocalState::DATABASE_NAME, state_dir)
    @codex_path = codex_path
    @discovery = TnextHarnessDiscovery.new(state_dir)
    @details = {}
  end

  def names
    BUILTINS + configuration.fetch("custom_harnesses", {}).keys.sort
  end

  def profiles(detailed = false)
    data = configuration
    (BUILTINS + data["custom_harnesses"].keys.sort).map { |key| profile(key, data, detailed) }
  end

  def skill_adapter(key)
    adapter_for(key, configuration)
  end

  def skill_profiles
    data = configuration
    (BUILTINS + data["custom_harnesses"].keys.sort).map do |key|
      [key, adapter_for(key, data), LABELS.fetch(key, key)]
    end
  end

  def refresh
    @details.clear
  end

  def tools
    command, path, source = builtin_resolution("tailscale")
    [readiness("tailscale", command, path, source)]
  end

  def catalog(key)
    profile(key, configuration, true, false)
  end

  def catalogs(key, discover)
    data = configuration
    keys = key ? [key] : BUILTINS + data["custom_harnesses"].keys.sort
    keys.map { |name| profile(name, data, discover, false) }
  end

  def execution(key)
    profile_execution(key, configuration).take(6)
  end

  def export_settings(credentials)
    data = configuration
    profiles = data["custom_harnesses"].map do |key, profile|
      _, env = split_command(profile["execution_command"])
      credentials.concat(env.keys)
      profile.slice("adapter", "prompt_transport").merge("key" => key)
    end
    catalogs = data["harness_catalogs"].map do |key, catalog|
      adapter_for(key, data)
      { "key" => key, "models" => normalized(catalog["models"], MODEL, "model", false),
        "reasoning_efforts" => normalized(catalog["reasoning_efforts"], EFFORT, "effort", true) }
    end
    { "custom_harnesses" => profiles, "harness_catalogs" => catalogs }
  end

  def valid_effort?(key, effort)
    return true if effort.empty?
    return false unless effort.match?(EFFORT)

    data = configuration
    adapter = adapter_for(key, data)
    return true unless adapter == "codex"
    return true if TnextProjectDefaults::EFFORTS.key?(effort)

    profile(key, data, true, false)["reasoning_effort_suggestions"].include?(effort)
  end

  def update_catalog(key, body)
    update do |data|
      adapter_for(key, data)
      models = normalized(body["models"], MODEL, "model", false)
      efforts = normalized(body["reasoning_efforts"] || body["reasoning_effort_suggestions"], EFFORT, "effort", true)
      catalogs = data["harness_catalogs"]
      if models.empty? && efforts.empty?
        catalogs.delete(key)
      else
        catalogs[key] = { "models" => models, "reasoning_efforts" => efforts }
      end
    end
  end

  def check_auth(key)
    data = configuration
    adapter = adapter_for(key, data)
    command, env, = profile_execution(key, data)
    snapshot = @discovery.auth(adapter, command, env)
    snapshot["checked_at"] = Time.now.utc.iso8601
    update do |current|
      adapter_for(key, current)
      current["harness_auth_snapshots"][key] = snapshot
    end
    refresh
  end

  private

  def adapter_for(key, data)
    return key if BUILTINS.include?(key)

    custom = data["custom_harnesses"][key]
    raise Error.new("Unknown harness: #{key}", 404) unless custom

    custom["adapter"]
  end

  def profile(key, data, detailed, version = detailed)
    adapter = adapter_for(key, data)
    command, env, source, supported, _, _, display, executable = profile_execution(key, data)
    ready = !command.empty?
    problem = TnextHarnessDiscovery.codex_problem(command, env) if adapter == "codex"
    path = command.first
    label = LABELS.fetch(key, key)
    configured = data["custom_harnesses"][key]
    result = fallback(adapter)
    metadata = {}
    if detailed && ready && !problem
      metadata = details(key, adapter, configured, command, env, version)
      result.merge!(metadata["catalog"] || {})
    end
    if configured && adapter == "claude"
      result["catalog_source"] = "claude-compatible defaults"
    end
    added = data["harness_catalogs"][key] || {}
    models = normalized(added["models"], MODEL, "model", false)
    efforts = normalized(added["reasoning_efforts"], EFFORT, "effort", true)
    result["model_suggestions"] = (result["model_suggestions"] + models.map { |value| { "value" => value, "label" => value } })
      .uniq { |model| model["value"] }
    result["reasoning_effort_suggestions"] = (result["reasoning_effort_suggestions"] + efforts).uniq
    if !models.empty? || !efforts.empty?
      result["catalog_source"] += " + custom catalog"
    end
    result.merge!(readiness(key, executable, path, source))
    result["detail"] = "adapter #{adapter}; #{result['detail']}" if configured
    result.merge!("label" => label, "adapter" => adapter, "sandbox_help" => SANDBOX_HELP[adapter],
                  "commands" => display, "configured_model_suggestions" => models,
                  "configured_reasoning_effort_suggestions" => efforts,
                  "can_run" => ready && supported && !problem,
                  "auth_snapshot" => data["harness_auth_snapshots"][key])
    result["setup_problem"] = problem if problem
    result["version"] = metadata["version"] if version && ready
    result
  end

  def details(key, adapter, configured, command, env, version)
    now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    cache = @details[key]
    if !cache || cache["expires"] <= now || cache["command"] != command || cache["env"] != env ||
       cache["adapter"] != adapter
      discovered = @discovery.catalog(adapter, command, env) unless configured && adapter == "claude"
      cache = { "catalog" => discovered, "command" => command, "env" => env,
                "adapter" => adapter, "expires" => now + CACHE_SECONDS }
      @details[key] = cache
    end
    cache["version"] = @discovery.version(command, env) if version && !cache.key?("version")
    cache
  end

  def fallback(adapter)
    models = MODELS.fetch(adapter, []).each_with_index.map do |value, index|
      { "value" => value, "label" => adapter == "agy" ? AGY_LABELS[index] : value }
    end
    result = { "model_suggestions" => models, "reasoning_effort_suggestions" => EFFORTS.fetch(adapter, []),
               "catalog_source" => "#{adapter} defaults", "safety_gaps" => SAFETY_GAPS.fetch(adapter, []),
               "capabilities" => CAPABILITIES.fetch(adapter, []), "auth_providers" => [] }
    result["auth_ready"] = false if adapter == "pi"
    result["default_model"] = models.first["value"] if %w[agy dsh].include?(adapter)
    result
  end

  def executable_adapter?(adapter, custom)
    transport = custom && custom["prompt_transport"]
    adapter != "dsh" || !transport || transport["mode"] == "stdin"
  end

  def profile_execution(key, data)
    adapter = adapter_for(key, data)
    custom = data["custom_harnesses"][key]
    env = {}
    if custom
      parts, env = split_command(custom["execution_command"])
      resolved = resolve(parts.first.to_s, env.fetch("PATH", ENV["PATH"].to_s))
      source = resolved ? "path" : "missing"
      display = parts.dup
      display[0] = resolved if resolved
      display = ["env"] + env.keys.map { |name| "#{name}=[configured]" } + display unless env.empty?
    else
      name, resolved, source = builtin_resolution(key)
      parts = [name]
      display = parts
    end
    if adapter == "codex"
      home = env.fetch("CODEX_HOME", ENV["CODEX_HOME"]).to_s
      env["CODEX_HOME"] = codex_home(home) unless home.empty?
    end
    command = resolved ? [resolved] + parts.drop(1) : []
    transport = custom && custom["prompt_transport"]
    [command, env, source, executable_adapter?(adapter, custom), adapter, transport && transport["mode"], display, parts.first]
  end

  def codex_home(home)
    # Follow links before resolving ".." and use the host directory for relative paths.
    File.realpath(home)
  rescue SystemCallError, ArgumentError
    # Keep the configured path for the missing-directory check.
    home
  end

  def builtin_resolution(key)
    configured = key == "codex" ? @codex_path : ENV["TYCHO_#{key.upcase}"].to_s
    search_path = ENV["PATH"].to_s
    return [configured, resolve(configured, search_path), "env"] unless configured.empty?

    if TnextProcessGroup.windows? && %w[codex claude].include?(key)
      candidates = [File.join(Dir.home.tr("\\", "/"), ".local", "bin", "#{key}.exe")]
      appdata = ENV["APPDATA"].to_s.tr("\\", "/")
      candidates.concat(windows_codex_candidates(File.join(appdata, "npm"))) if key == "codex" && !appdata.empty?
    else
      candidates = [File.join(Dir.home, ".local", "bin", key),
                    File.join(Dir.home, ".local", "share", "mise", "shims", key),
                    "/opt/homebrew/bin/#{key}", "/usr/local/bin/#{key}"]
    end
    fallback = candidates.find { |candidate| executable?(candidate) }
    return [fallback, fallback, "fallback"] if fallback

    resolved = resolve(key, search_path)
    [resolved || key, resolved, resolved ? "path" : "missing"]
  end

  def readiness(name, command, path, source)
    detail = if !path
               "missing #{command}"
             elsif source == "path"
               "available on PATH: #{path}"
             else
               "available at #{path}"
             end
    { "name" => name, "ready" => !path.nil?, "detail" => detail,
      "commands" => [command], "path" => path, "source" => source }
  end

  def resolve(name, search_path)
    return nil if name.empty? || name.include?("\0")
    windows = TnextProcessGroup.windows?
    name = name.tr("\\", "/") if windows
    if name.include?("/")
      candidates = [name]
      candidates << "#{name}.exe" if windows && File.extname(name).empty?
      path = candidates.find { |candidate| executable?(candidate) }
      return path && File.expand_path(path)
    end

    search_path.split(windows ? ";" : File::PATH_SEPARATOR).each do |directory|
      directory = directory.delete_prefix('"').delete_suffix('"').tr("\\", "/") if windows
      next if directory.empty?

      candidate = File.join(directory, name)
      candidates = [candidate]
      if windows && File.extname(name).empty?
        if %w[codex claude].include?(name.downcase)
          candidates = [candidate + ".exe"]
          candidates.concat(windows_codex_candidates(directory)) if name.downcase == "codex"
        else
          candidates << candidate + ".exe"
        end
      end
      path = candidates.find { |item| executable?(item) }
      return File.expand_path(path) if path
    end
    nil
  end

  def windows_codex_candidates(directory)
    packages = File.join(directory, "node_modules", "@openai")
    suffix = "codex-win32-x64/vendor/x86_64-pc-windows-msvc/bin/codex.exe"
    [File.join(packages, "codex", "node_modules", "@openai", suffix), File.join(packages, suffix)]
  end

  def executable?(path)
    File.file?(path) && File.executable?(path)
  end

  def configuration
    data = read
    custom = data.fetch("custom_harnesses", [])
    raise Error.new("Custom harness definitions must be a list") unless custom.is_a?(Array)

    profiles = {}
    custom.each do |entry|
      raise Error.new("Invalid custom harness definition") unless entry.is_a?(Hash)

      key = entry["key"].to_s.strip.downcase
      adapter = entry["adapter"].to_s.strip.downcase
      if !key.match?(KEY) || BUILTINS.include?(key) || profiles.key?(key)
        raise Error.new("Invalid, reserved or duplicate custom harness key")
      end
      raise Error.new("Unsupported adapter for #{key}") unless BUILTINS.include?(adapter)

      check_command(entry["execution_command"], key)
      if entry.key?("prompt_transport")
        transport = entry["prompt_transport"]
        unless transport.is_a?(Hash) && transport.length == 2 && transport["version"].is_a?(Integer) && transport["version"] == 1 &&
               %w[argv stdin file].include?(transport["mode"])
          raise Error.new("Invalid prompt transport for #{key}")
        end
      end
      profiles[key] = entry.merge("adapter" => adapter)
    end
    catalogs = data.fetch("harness_catalogs", {})
    snapshots = data.fetch("harness_auth_snapshots", {})
    unless catalogs.is_a?(Hash) && catalogs.values.all? { |entry| entry.is_a?(Hash) } && snapshots.is_a?(Hash)
      raise Error.new("Invalid harness catalogs or authentication states")
    end
    snapshots = snapshots.select do |_key, value|
      value.is_a?(Hash) && %w[authenticated unauthenticated unknown].include?(value["state"]) &&
        value["checked_at"].is_a?(String)
    end
    { "custom_harnesses" => profiles, "harness_catalogs" => catalogs, "harness_auth_snapshots" => snapshots }
  end

  def read
    raise Error.new("Could not read saved harness configuration", 503) if File.symlink?(@database_path)
    return {} unless File.exist?(@database_path)

    data = @state.read("settings", "harnesses") || {}
    raise Error.new("Harness configuration must be a JSON object") unless data.is_a?(Hash)

    data
  rescue JSON::ParserError, ArgumentError
    raise Error.new("Invalid saved harness configuration")
  rescue SystemCallError, IOError
    raise Error.new("Could not read saved harness configuration", 503)
  end

  def update
    transaction = @state.begin_write
    data = configuration
    yield data
    data["custom_harnesses"] = data["custom_harnesses"].map { |key, entry| entry.merge("key" => key) }
    @state.write("settings", "harnesses", data)
    @state.commit_write(transaction)
  rescue SystemCallError, IOError
    raise Error.new("Could not save harness configuration. Try again.", 503)
  ensure
    @state.finish_write(transaction)
  end

  def split_command(command)
    parts = command_parts(command)
    env = {}
    if parts[0] == "env"
      parts.shift
      while parts[0] && parts[0].match?(/\A[A-Za-z_][A-Za-z0-9_]*=/)
        name, value = parts.shift.split("=", 2)
        env[name] = value
      end
    end
    [parts, env]
  end

  def command_parts(command)
    command.is_a?(Array) ? command.dup : Shellwords.split(command.to_s)
  rescue ArgumentError
    []
  end

  def check_command(command, key)
    parts = command_parts(command)
    unless (command.is_a?(Array) || command.is_a?(String)) && !parts.empty? &&
           parts.all? { |part| part.is_a?(String) && !part.empty? && !part.include?("\0") } &&
           (parts[0] != "env" || parts.drop(1).any? { |part| !part.match?(/\A[A-Za-z_][A-Za-z0-9_]*=/) })
      raise Error.new("Invalid execution command for #{key}")
    end
  end

  def normalized(value, pattern, label, lower)
    return [] if value.nil?

    values = value.is_a?(String) ? value.split(/[\r\n,]+/) : value
    unless values.is_a?(Array) && values.all? { |item| item.is_a?(String) }
      raise Error.new("Enter #{label} values as a list or one per line")
    end

    values.map(&:strip).reject(&:empty?).map do |item|
      raise Error.new("Invalid #{label} ID") unless item.match?(pattern)

      lower ? item.downcase : item
    end.uniq
  end
end
