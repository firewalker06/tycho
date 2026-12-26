# frozen_string_literal: true

require "securerandom"
require_relative "process_group"

class TnextHarnessDiscovery
  LIMIT = 2 * 1024 * 1024
  EFFORTS = %w[minimal low medium high xhigh max].freeze
  MODEL_DIAGNOSTIC = /\A(?:no models?|authentication|authenticate|error)(?:\s|:|\z)/i

  def initialize(state_dir)
    @state_dir = File.expand_path(state_dir)
  end

  def catalog(adapter, command, env)
    return nil if command.empty?

    case adapter
    when "codex"
      codex_catalog(command, env)
    when "claude"
      output, status, errors = capture(command + ["--help"], env)
      match = "#{output}\n#{errors}".match(/--effort\s+<[^>]+>.*?\(([^)]+)\)/m)
      if status == 0 && match
        { "reasoning_effort_suggestions" => match[1].split(",").map { |item| item.strip.downcase },
          "catalog_source" => "claude --help" }
      end
    when "opencode", "pi", "agy"
      args = adapter == "pi" ? ["--list-models"] : ["models"]
      output, status = capture(command + args, env)
      rows = status == 0 ? model_rows(adapter, output) : []
      return nil if adapter == "agy" && rows.empty?

      source = "#{adapter} #{args.first}"
      source += adapter == "pi" ? " unavailable or unauthenticated" : " unavailable" if rows.empty?
      data = { "model_suggestions" => rows, "catalog_source" => source }
      if adapter == "pi"
        data["auth_ready"] = !rows.empty?
        data["auth_providers"] = rows.map { |row| row["provider"] }.uniq
      elsif adapter == "opencode"
        auth_output, auth_status = capture(command + %w[auth list], env)
        data["auth_providers"] = auth_status == 0 ? opencode_providers(auth_output) : []
      end
      data
    end
  end

  def version(command, env)
    output, status = capture(command + ["--version"], env)
    return nil unless status == 0

    first = output.lines.first.to_s.strip
    first.empty? ? nil : first[0, 160]
  end

  def self.codex_problem(command, env)
    return "Codex executable missing. Set TNEXT_CODEX to the full path of the Codex CLI and restart Tycho Next." if command.empty?

    home = env["CODEX_HOME"]
    if home && !home.empty? && !File.directory?(home)
      "CODEX_HOME directory missing. Set it to an authorized Codex home or create a private directory and run codex login there. Restart Tycho Next."
    end
  end

  def auth(adapter, command, env)
    if adapter == "codex"
      problem = TnextHarnessDiscovery.codex_problem(command, env)
      return auth_result("unknown", problem) if problem
    end
    if adapter == "agy"
      return auth_result("unknown", "Antigravity has no supported authentication status command.")
    end
    if adapter == "dsh"
      return auth_result("unknown", "The operator manages DeepSeek Harness credentials.")
    end
    return auth_result("unknown", "Authentication check could not start") if command.empty?

    args = case adapter
    when "codex" then %w[login status]
    when "opencode" then %w[auth list]
    when "pi" then ["--list-models"]
    else %w[auth status]
    end
    output, status, errors = capture(command + args, env, 8)
    unavailable = if adapter == "codex"
                    "Codex login status failed. Run codex login status with the service executable and CODEX_HOME, then check again."
                  else
                    "Authentication check is unavailable for this harness"
                  end
    return auth_result("unknown", unavailable) if status.nil?

    if status != 0
      case adapter
      when "codex"
        if status == 1 && clean_lines("#{output}\n#{errors}").include?("Not logged in")
          return auth_result("unauthenticated", "Codex is signed out. Run codex login with the service executable and CODEX_HOME, then check again.")
        end
        return auth_result("unknown", unavailable)
      when "opencode"
        return auth_result("unauthenticated", "Authentication check could not read provider status")
      when "pi"
        return auth_result("unauthenticated", "Authentication check could not list models")
      end
      if "#{output}\n#{errors}".match?(/unknown command|unrecognized command|invalid command|not found/i)
        return auth_result("unknown", unavailable)
      end
      return auth_result("unauthenticated", "Authentication check reported no active account")
    end

    authenticated = case adapter
    when "opencode" then !opencode_providers(output).empty?
    when "pi" then !model_rows(adapter, output).empty?
    else return auth_result("authenticated", "Authentication check succeeded")
    end
    if authenticated
      auth_result("authenticated", "Authenticated providers found")
    else
      auth_result("unauthenticated", "No authenticated providers found")
    end
  end

  def auth_result(state, detail)
    { "state" => state, "detail" => detail }
  end

  def opencode_providers(output)
    clean_lines(output).filter_map do |line|
      name = line.sub(/\A[●○◐◯]\s*/, "")
      next if name.empty? || name.match?(/\A(?:[┌│└─-]|provider\b|name\b|no\b|\d+\s+credentials?)/i)

      name.split.first.downcase
    end.uniq
  end

  def codex_catalog(command, env)
    output, status = capture(command + %w[debug models], env)
    data = parse_models(output, status)
    if data.nil?
      output, status = capture(command + %w[debug models --bundled], env)
      data = parse_models(output, status)
    end
    return { "model_suggestions" => [], "reasoning_effort_suggestions" => [],
             "catalog_source" => "codex debug models unavailable" } unless data

    models = data.map do |item|
      next unless item.is_a?(Hash) && item["visibility"] != "hide"

      value = item["slug"].to_s.strip
      next if value.empty?

      label = item["display_name"].to_s.strip
      efforts = Array(item["supported_reasoning_levels"]).map do |level|
        level["effort"].to_s if level.is_a?(Hash)
      end.compact
      default = item["default_reasoning_level"].to_s.strip
      { "value" => value, "label" => label.empty? ? value : label,
        "default_reasoning_effort" => default.empty? ? nil : default, "reasoning_efforts" => sort_efforts(efforts) }
    end.compact
    { "model_suggestions" => models,
      "reasoning_effort_suggestions" => sort_efforts(models.flat_map { |item| item["reasoning_efforts"] }),
      "catalog_source" => "codex debug models" }
  end

  def parse_models(output, status)
    return nil unless status == 0

    data = JSON.parse(output)
    return data if data.is_a?(Array)
    return data["models"] if data.is_a?(Hash) && data["models"].is_a?(Array)

    nil
  rescue JSON::ParserError
    nil
  end

  def sort_efforts(values)
    values.map { |value| value.strip.downcase }.reject(&:empty?).uniq.sort_by do |value|
      [EFFORTS.index(value) || 99, value]
    end
  end

  def model_rows(adapter, output)
    heading = adapter == "pi" ? /\Aprovider\s+model(?:\s|\z)/i : /\A(?:provider|model|id):?(?:\s|\z)/i
    clean_lines(output).map do |line|
      next if line.match?(heading) || line.match?(MODEL_DIAGNOSTIC) || line.match?(/\A[-─]/)

      case adapter
      when "pi"
        provider, model = line.split(/\s+/, 3)
        next unless model

        value = "#{provider}/#{model}"
        { "value" => value, "label" => value, "provider" => provider }
      when "agy"
        value, label = line.split("\t", 2)
        next unless label && value.match?(/\A[a-zA-Z0-9][a-zA-Z0-9._:\/-]*\z/)

        { "value" => value, "label" => label.strip }
      else
        value = line.split.find { |word| word.include?("/") } || line.split.first
        { "value" => value, "label" => value }
      end
    end.compact.uniq { |item| item["value"] }
  end

  def clean_lines(output)
    output.gsub(/\e\[[0-9;?]*[ -\/]*[@-~]/, "").lines.map(&:strip).reject(&:empty?)
  end

  def capture(command, env, timeout = 2)
    path = File.join(@state_dir, ".harness-#{SecureRandom.hex(12)}")
    error_path = path + ".err"
    output = File.open(path, File::RDWR | File::CREAT | File::EXCL, 0o600)
    errors = File.open(error_path, File::RDWR | File::CREAT | File::EXCL, 0o600)
    args = env.empty? ? command : [env] + command
    pid = TnextProcessGroup.spawn(args, path, error_path, @state_dir)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    interrupted = false
    limit_reached = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline || File.size(path) + File.size(error_path) > LIMIT }
    if TnextProcessGroup.windows_ruby?
      status = TnextProcessGroup.wait_on_windows(pid) { interrupted = limit_reached.call }
    else
      watcher = Thread.new do
        sleep 0.02 until limit_reached.call
        interrupted = true
        begin
          Process.kill("KILL", -pid)
        rescue Errno::ESRCH
        end
      end
      status = Process.waitpid2(pid)[1]
    end
    return ["", nil, ""] if interrupted || File.size(path) + File.size(error_path) > LIMIT

    stdout = String.new(output.read(LIMIT).to_s).force_encoding(Encoding::UTF_8).scrub
    stderr = String.new(errors.read(LIMIT).to_s).force_encoding(Encoding::UTF_8).scrub
    [stdout, status.exitstatus, stderr]
  rescue SystemCallError, IOError, ArgumentError
    ["", nil, ""]
  ensure
    if watcher
      watcher.kill
      watcher.join
    end
    if output
      output.close
      File.unlink(path)
    end
    if errors
      errors.close
      File.unlink(error_path)
    end
  end
end
