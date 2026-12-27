# frozen_string_literal: true

require "json"
require "securerandom"
require_relative "process_group"
require_relative "project_catalog"

class TnextAgentHooks
  RUBY_HANDLER = <<~'RUBY'
    module HQ
      module Hooks
        def self.on(pattern)
          event = ENV.fetch("TYCHO_EVENT")
          pattern = pattern.to_s
          return unless pattern == event || pattern == "*" || (pattern.end_with?(".*") && event.start_with?(pattern.chop))

          result = yield @payload
          @answer ||= result if result.is_a?(Hash) && (result.key?("answer") || result.key?(:answer))
        rescue StandardError => error
          warn "Hook failed for #{event}: #{error.message}"
        end

        def self.run(path)
          @payload = JSON.parse(STDIN.read).freeze
          load(path)
          puts JSON.generate(@answer) if @answer
        end
      end
    end
    HQ::Hooks.run(ARGV.fetch(0))
  RUBY

  def initialize(root)
    @root = root
    @path = ENV["TYCHO_HOOKS_PATH"].to_s
    @path = File.expand_path("~/.tycho/config/hooks.yml") if @path.empty?
    @project_path = ENV["TYCHO_CONFIG_PATH"].to_s
    @project_path = File.expand_path("~/.tycho/config/hq.yml") if @project_path.empty?
    @config_files = {}
    @queue = Queue.new
  end

  def drain
    return unless @worker

    @queue << nil
    @worker.join
    @worker = nil
  end

  def reload
    @config_files = {}
  end

  def sync_catalog(state = nil)
    path = File.join(@root, "catalog.json")
    state ||= TnextProjectCatalog.read_state(path)
    projects = state.fetch("projects").to_h do |project|
      raise TnextProjectCatalog::InvalidData unless project.is_a?(Hash)

      [project["key"], project]
    end
    return if @projects == projects

    previous = @projects
    @projects = projects
    configuration = { "path" => path, "project_count" => projects.length }
    publish("config.loaded", {}, configuration)
    publish("config.reloaded", {}, configuration) if previous
    projects.each_value do |project|
      record = { "project_key" => project["key"], "workspace" => project["path"] }
      payload = { "project_path" => project["path"] }
      publish("project.loaded", record, payload)
      next unless previous

      old = previous[project["key"]]
      if !old
        publish("project.added", record, payload)
      elsif old != project
        fields = (old.keys | project.keys).select { |field| old[field] != project[field] }
        publish("project.updated", record, "fields" => fields)
      end
    end
    return unless previous

    (previous.keys - projects.keys).each do |key|
      publish("project.archived", "project_key" => key, "workspace" => previous[key]["path"], "hooks" => previous[key]["hooks"])
    end
  rescue TnextProjectCatalog::InvalidData, IOError, SystemCallError
    nil
  end

  def publish(event, record, fields = {})
    workspace = record["workspace"]
    payload = { "agent_key" => record["key"], "project_key" => record["project_key"] }.compact.merge(fields)
    handlers = flatten(config(@path)["hooks"]) + project_handlers(record) + ruby_handlers(workspace)
    handlers.each do |pattern, handler|
      next unless pattern == event || pattern == "*" || (pattern.end_with?(".*") && event.start_with?(pattern.chop))
      blocking = handler["blocking"] == true && event == "agent.inquiry.available"
      if blocking
        result = invoke(handler, event, payload, workspace, true)
        return result if result.is_a?(Hash) && result.key?("answer")
      else
        @queue << [handler, event, payload, workspace]
        @worker ||= Thread.new do
          while (job = @queue.pop)
            invoke(job[0], job[1], job[2], job[3], false)
          end
        end
      end
    end
    nil
  rescue SystemCallError, IOError, JSON::ParserError, ArgumentError, TnextProjectCatalog::InvalidData
    nil
  end

  private

  def ruby_handlers(workspace)
    paths = Dir.glob(File.expand_path("~/.claude/hq-hooks/*.rb")).sort
    paths.concat(Dir.glob(File.join(workspace, ".hq", "hooks", "*.rb")).sort) if workspace
    paths.map { |path| ["*", { "ruby_file" => path, "blocking" => true }] }
  end

  def config(path)
    return {} unless File.file?(path)

    version = [File.mtime(path), File.size(path)]
    cached = @config_files[path]
    return cached.last if cached && cached.first == version

    source = File.read(path)
    data = if source.lstrip.start_with?("{")
             JSON.parse(source)
           else
             # YAML is optional in the native host. Use the external Ruby CLI only for YAML files.
             reader = "print JSON.generate(YAML.safe_load(File.read(ARGV.fetch(0)), aliases: true))"
             JSON.parse(IO.popen(["ruby", "-rjson", "-ryaml", "-e", reader, path], &:read))
           end
    data = {} unless data.is_a?(Hash)
    @config_files[path] = [version, data]
    data
  rescue SystemCallError, IOError, JSON::ParserError
    {}
  end

  def project_handlers(record)
    return [] unless record["project_key"]

    key = record["project_key"]
    project = if @projects
                @projects[key]
              else
                catalog = TnextProjectCatalog.read_state(File.join(@root, "catalog.json"))
                catalog["projects"].find { |entry| entry.is_a?(Hash) && entry["key"] == key }
              end
    hooks = record["hooks"] || (project && project["hooks"])
    unless hooks
      projects = config(@project_path)["projects"]
      configured = projects.find { |entry| entry.is_a?(Hash) && entry["key"] == key } if projects.is_a?(Array)
      hooks = configured && configured["hooks"]
    end
    flatten(hooks)
  end

  def flatten(hooks)
    return [] unless hooks.is_a?(Hash)

    hooks.flat_map do |pattern, list|
      Array(list).filter_map do |handler|
        [pattern.to_s, handler] if handler.is_a?(Hash) && handler["command"].is_a?(String) && !handler["command"].empty?
      end
    end
  end

  def invoke(handler, event, payload, workspace, blocking)
    timeout = Float(handler.fetch("timeout", blocking ? 30 : 10))
    return unless timeout.positive? && timeout.finite?

    env = { "TYCHO_EVENT" => event, "TYCHO_AGENT_KEY" => payload["agent_key"].to_s,
            "TYCHO_PROJECT_KEY" => payload["project_key"].to_s, "TYCHO_PROJECT_PATH" => workspace.to_s,
            "TYCHO_BIN" => File.expand_path($0) }
    env.merge!(handler["env"].transform_values(&:to_s)) if handler["env"].is_a?(Hash)
    command = handler["command"]
    command = File.expand_path(command) if command && command.start_with?("~/")
    args = command ? [command] : ["ruby", "-rjson", "-e", RUBY_HANDLER, handler.fetch("ruby_file")]
    input = File.join(@root, "hook-#{SecureRandom.hex(16)}")
    output = input + ".out"
    errors = input + ".err"
    File.open(input, "wx", 0o600) { |file| file.write(JSON.generate(payload)) }
    pid = File.open(output, "wx", 0o600) do |out|
      File.open(errors, "wx", 0o600) { |err| TnextProcessGroup.spawn([env] + args, out, err, nil, input) }
    end
    waiter = Process.detach(pid)
    unless waiter.join(timeout)
      if TnextProcessGroup.windows?
        TnextProcessGroup.terminate_on_windows(pid)
      else
        Process.kill("TERM", -pid)
        Process.kill("KILL", -pid) unless waiter.join(0.2)
      end
      log_hook(event, "Timed out", blocking ? nil : output, errors)
      return
    end
    log_hook(event, "Exit #{waiter.value.exitstatus}", blocking ? nil : output, errors)
    return unless blocking && waiter.value.success? && File.size(output) <= 64 * 1024

    response = File.read(output)
    JSON.parse(response) unless response.strip.empty?
  rescue SystemCallError, IOError, JSON::ParserError, ArgumentError, TypeError => error
    log_hook(event, error.message, nil, nil)
    nil
  ensure
    [input, output, errors].compact.each { |path| File.delete(path) if File.exist?(path) }
  end

  def log_hook(event, status, output, errors)
    now = Time.now.utc
    path = File.join(@root, "hooks-#{now.strftime('%Y-%m-%d')}.log")
    File.open(path, File::WRONLY | File::CREAT | File::APPEND, 0o600) do |log|
      log.flock(File::LOCK_EX)
      log.puts "[#{now.iso8601}] #{event} #{status}"
      { "stdout" => output, "stderr" => errors }.each do |name, file|
        next unless file && File.size?(file)

        log.puts "#{name}: " + File.binread(file, 64 * 1024)
      end
    end
  rescue IOError, SystemCallError
    nil
  end
end
