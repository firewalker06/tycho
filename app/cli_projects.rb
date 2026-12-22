# frozen_string_literal: true

require "securerandom"
require "uri"
require_relative "project_defaults"

module TnextCliProjects
  OPTIONS = {
    "--name" => "NAME", "--group" => "GROUP", "--harness" => "HARNESS", "--agent" => "HARNESS",
    "--model" => "MODEL", "--reasoning-effort" => "EFFORT"
  }.freeze
  FIELDS = %w[key name group path].freeze
  COMMANDS = %w[create list show update archive].freeze
  ARCHIVE_WAIT = 30
  HELP = <<~TEXT
    Usage: tycho-next project COMMAND
      create PROJECT_KEY [--path PATH] [project options]
      list
      show PROJECT_KEY
      update PROJECT_KEY [project options]
      archive PROJECT_KEY
    All commands accept --server KEY and --json.
    Project options: --name NAME, --group GROUP, --harness HARNESS (alias --agent),
                     --model MODEL, --reasoning-effort EFFORT.
  TEXT

  def self.run(args)
    json = TnextCLI.json_requested?(args)
    return puts(HELP) if args.length == 1 && TnextCLI::HELP_FLAGS.include?(args[0])

    action = args[0]
    raise TnextCLI::UsageError, "Choose create, list, show, update, or archive. Use tycho-next project --help." unless COMMANDS.include?(action)
    return puts(usage(action)) if args.length == 2 && TnextCLI::HELP_FLAGS.include?(args[1])

    fields = %w[create update].include?(action) ? OPTIONS : {}
    allowed = %w[--server --json] + fields.keys
    allowed << "--path" if action == "create"
    positionals = []
    options = TnextCLI.parse(args.drop(1), allowed, fields: fields, positional: positionals)
    key = utf8(positionals[0]) unless positionals.empty?
    valid_arguments = action == "list" ? positionals.empty? : positionals.length == 1 && valid_key?(key)
    unless valid_arguments
      raise TnextCLI::UsageError, usage(action)
    end

    server = TnextCLI.server_key(options)
    options.each_key { |option| options[option] = utf8(options[option]) unless option == "--server" }
    fields = project_fields(options)
    if action == "update" && fields.empty?
      raise TnextCLI::UsageError, "No fields to update. Use tycho-next project update --help."
    end
    client = TnextCliClient.new(server)
    path = "/projects"
    path += "/" + URI.encode_www_form_component(key).gsub("+", "%20") if key
    case action
    when "list"
      rows = client.request("GET", path)["projects"]
      unless rows.is_a?(Array) && rows.all? { |row| row.is_a?(Hash) && row["key"].is_a?(String) }
        raise TnextCliClient::Error, "The host did not return a project list."
      end
      rows = rows.map { |row| row.slice(*FIELDS, "status") }
      puts(json ? JSON.generate(rows) : list_text(rows))
    when "archive"
      project = project_record(client.request("GET", path), key)
      receipt = archive(client, path, key)
      puts(json ? JSON.generate({ "project" => detail(project), "deletion" => receipt }) : "Archived project #{key}")
    else
      reply = case action
              when "create"
                client.request("POST", "/projects", body: JSON.generate(creation_fields(key, fields, options, server)))
              when "update"
                client.request("PATCH", path, body: JSON.generate(fields))
              when "show"
                client.request("GET", path)
              end
      project = project_record(reply, key)
      git = git_status(client, path) if action == "show"
      result = detail(project, git)
      puts(json ? JSON.generate(result) : project_text(action, result))
    end
    nil
  rescue TnextCLI::UsageError => error
    TnextCLI.failure(error, json, 64)
  rescue TnextCliClient::Error, TnextRuntimeConfig::Error, TnextConnectedServers::Error, SystemCallError, IOError => error
    TnextCLI.failure(error, json, 1)
  end

  def self.usage(action)
    command = "Usage: tycho-next project #{action}"
    command += " PROJECT_KEY" unless action == "list"
    command += " [--path PATH]" if action == "create"
    command += " [--name NAME] [--group GROUP] [--harness HARNESS | --agent HARNESS]" \
               " [--model MODEL] [--reasoning-effort EFFORT]" if action == "create" || action == "update"
    command + " [--server KEY] [--json]"
  end

  def self.utf8(value)
    text = value.dup.force_encoding(Encoding::UTF_8)
    raise TnextCLI::UsageError, "Project arguments must be valid UTF-8." unless text.valid_encoding?

    text
  end

  def self.valid_key?(key)
    key && !key.strip.empty? && key == key.strip && key != "." && key != ".." && !key.match?(%r{[/\\[:cntrl:]]})
  end

  def self.project_fields(options)
    fields = {}
    %w[name group model reasoning-effort].each do |name|
      value = options["--#{name}"]
      fields[name.tr("-", "_")] = value if value
    end
    harness = options["--harness"]&.strip&.downcase
    agent = options["--agent"]&.strip&.downcase
    if harness && agent && harness != agent
      raise TnextCLI::UsageError, "--harness and --agent must match when both are provided."
    end
    fields["agent"] = harness || agent if harness || agent
    fields
  end

  def self.creation_fields(key, fields, options, server)
    path = options["--path"]&.strip
    if server == "local"
      path ||= utf8(Dir.pwd)
      unless path.start_with?("/", "~/") || File::ALT_SEPARATOR == "\\" && path.match?(%r{\A[A-Za-z]:[/\\]})
        path = File.join(utf8(Dir.pwd), path)
      end
    end
    if fields["name"].to_s.strip.empty?
      if path
        fields.delete("name")
        fields["name_from_workspace"] = true
      else
        fields["name"] = key
      end
    end
    fields["path"] = path if path
    fields.merge("key" => key)
  end

  def self.project_record(reply, key)
    project = reply["project"]
    unless project.is_a?(Hash) && project["key"] == key
      raise TnextCliClient::Error, "The host did not return the requested project."
    end

    project
  end

  def self.git_status(client, path)
    git = client.request("GET", "#{path}/git/status")["git"]
    git if git.is_a?(Hash)
  rescue TnextCliClient::Error
    # Project metadata remains available when the workspace has no Git status.
    nil
  end

  def self.detail(project, git = nil)
    project.slice(*FIELDS).merge(
      "harness" => project["agent"] || TnextProjectDefaults::HARNESS, "model" => project["model"],
      "reasoning_effort" => project["reasoning_effort"], "response_style" => project["response_style"],
      "pr_url" => project["pr_url"], "hidden" => false,
      "git" => { "branch" => git&.fetch("branch", nil), "commit" => git&.fetch("head", nil),
                 "dirty_files" => git&.fetch("dirty_files", nil), "metadata_known" => !git.nil? }
    )
  end

  def self.list_text(rows)
    return "No projects found." if rows.empty?

    (["Key\tName\tGroup\tStatus\tPath"] + rows.map do |row|
      [row["key"], row["name"], row["group"] || "(none)", row["status"], row["path"]].join("\t")
    end).join("\n")
  end

  def self.project_text(action, project)
    lines = []
    lines << "#{action == 'create' ? 'Created' : 'Updated'} project #{project['key']}" unless action == "show"
    %w[key name group path harness model reasoning_effort pr_url].each do |field|
      lines << "#{field.tr('_', ' ').capitalize}: #{project[field] || '(none)'}"
    end
    if action == "show"
      git = project.fetch("git")
      lines << "Branch: #{git['branch'] || 'n/a'}"
      lines << "Commit: #{git['commit'] || 'n/a'}"
      lines << "Dirty files: #{git['dirty_files'] || 'unknown'}"
    end
    lines.join("\n")
  end

  def self.archive(client, path, key)
    endpoint = "#{path}/deletion"
    reply = client.request("GET", endpoint)
    unless reply.key?("deletion")
      raise TnextCliClient::Error, "The host did not return archive status."
    end
    job = reply["deletion"]
    id = job ? archive_receipt(job, key).fetch("request_id") : SecureRandom.uuid
    if !job || job["status"] == "failed"
      fields = { "confirmation" => key, "request_id" => id, "remove_data" => false }
      job = client.request("POST", endpoint, body: JSON.generate(fields))["deletion"]
    end

    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + ARCHIVE_WAIT
    loop do
      archive_receipt(job, key, id)
      case job["status"]
      when "completed"
        return job
      when "failed"
        message = job["error"]
        raise TnextCliClient::Error, message.is_a?(String) ? client.redact(message) : "Project archive failed."
      end
      if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        raise TnextCliClient::Error, "Project archive is still in progress. Run project archive again to check."
      end
      sleep 0.15
      job = client.request("GET", endpoint)["deletion"]
    end
  end

  def self.archive_receipt(job, key, id = nil)
    unless job.is_a?(Hash) && job["project_key"] == key && job["request_id"].is_a?(String) &&
           (!id || id == job["request_id"]) && %w[queued running failed completed].include?(job["status"])
      raise TnextCliClient::Error, "The host did not return the requested archive receipt."
    end
    unless job["remove_data"] == false
      raise TnextCliClient::Error, "A deletion with data removal already exists for this project."
    end

    job
  end
end

TnextCLI.register("project COMMAND [--server KEY] [--json]", "Manage project records") do |args|
  TnextCliProjects.run(args)
end
