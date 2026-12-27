# frozen_string_literal: true

require "json"
require "securerandom"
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
        end

        def self.run(paths)
          @payload = JSON.parse(STDIN.read).freeze
          paths.each { |path| load(path) }
          puts JSON.generate(@answer) if @answer
        end
      end
    end
    HQ::Hooks.run(ARGV)
  RUBY

  def initialize(root)
    @root = root
    @path = ENV["TYCHO_HOOKS_PATH"].to_s
    @path = File.expand_path("~/.tycho/config/hooks.yml") if @path.empty?
    @workers = []
  end

  def drain
    @workers.each(&:join)
    @workers.clear
  end

  def sync_catalog(state = nil)
    path = File.join(@root, "catalog.json")
    state ||= TnextProjectCatalog.read_state(path)
    projects = state.fetch("projects").to_h { |project| [project["key"], project] }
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
      publish("project.archived", "project_key" => key, "workspace" => previous[key]["path"])
    end
  rescue TnextProjectCatalog::InvalidData, IOError, SystemCallError
    nil
  end

  def publish(event, record, fields = {})
    workspace = record["workspace"]
    payload = { "agent_key" => record["key"], "project_key" => record["project_key"] }.compact.merge(fields)
    handlers = global_handlers + project_handlers(record) + ruby_handlers(workspace)
    handlers.each do |pattern, handler|
      next unless pattern == event || pattern == "*" || (pattern.end_with?(".*") && event.start_with?(pattern.chop))
      next unless handler.is_a?(Hash) && (handler["command"].is_a?(String) || handler["files"])

      blocking = handler["blocking"] == true && event == "agent.inquiry.available"
      if blocking
        result = invoke(handler, event, payload, workspace, true)
        return result if result.is_a?(Hash) && result.key?("answer")
      else
        @workers.reject! { |thread| !thread.alive? }
        @workers << Thread.new { invoke(handler, event, payload, workspace, false) }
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
    paths.empty? ? [] : [["*", { "files" => paths, "blocking" => true }]]
  end

  def global_handlers
    return [] unless File.file?(@path)

    source = File.read(@path, 256 * 1024)
    data = if source.lstrip.start_with?("{")
             JSON.parse(source)
           else
             # YAML is optional in the native host. Use the external Ruby CLI only for YAML files.
             reader = "print JSON.generate(YAML.safe_load(File.read(ARGV.fetch(0))))"
             JSON.parse(IO.popen(["ruby", "-rjson", "-ryaml", "-e", reader, @path], &:read))
           end
    data.is_a?(Hash) ? flatten(data["hooks"]) : []
  rescue SystemCallError, IOError, JSON::ParserError
    []
  end

  def project_handlers(record)
    return [] unless record["project_key"]

    project = TnextProjectCatalog.read_state(File.join(@root, "catalog.json"))["projects"].find do |entry|
      entry["key"] == record["project_key"]
    end
    flatten(project && project["hooks"])
  end

  def flatten(hooks)
    return [] unless hooks.is_a?(Hash)

    hooks.flat_map { |pattern, list| Array(list).map { |handler| [pattern, handler] } }
  end

  def invoke(handler, event, payload, workspace, blocking)
    timeout = Float(handler.fetch("timeout", blocking ? 30 : 10))
    return unless timeout.positive? && timeout.finite?

    env = (handler["env"] || {}).transform_values(&:to_s)
    env.merge!("TYCHO_EVENT" => event, "TYCHO_AGENT_KEY" => payload["agent_key"],
               "TYCHO_PROJECT_KEY" => payload["project_key"], "TYCHO_PROJECT_PATH" => workspace,
               "TYCHO_BIN" => File.expand_path($0))
    command = handler["command"]
    command = File.expand_path(command) if command && command.start_with?("~/")
    args = command ? [command] : ["ruby", "-rjson", "-e", RUBY_HANDLER, *handler["files"]]
    input = File.join(@root, "hook-#{SecureRandom.hex(16)}")
    output = input + ".out"
    pid = nil
    File.open(input, "wx", 0o600) { |file| file.write(JSON.generate(payload)) }
    File.open(output, "wx", 0o600) do |file|
      pid = Process.spawn(env, *args, in: input, out: file, err: File::NULL, pgroup: true)
    end
    waiter = Process.detach(pid)
    unless waiter.join(timeout)
      Process.kill("TERM", -pid)
      Process.kill("KILL", -pid) unless waiter.join(0.2)
      return
    end
    return unless blocking && waiter.value.success? && File.size(output) <= 64 * 1024

    JSON.parse(File.read(output))
  rescue SystemCallError, IOError, JSON::ParserError, ArgumentError, TypeError
    nil
  ensure
    File.delete(input) if input && File.exist?(input)
    File.delete(output) if output && File.exist?(output)
  end
end
