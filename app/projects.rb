# frozen_string_literal: true

require "digest"
require "securerandom"
require_relative "project_catalog"
require_relative "project_defaults"
require_relative "persistence"

module TnextProjects
  KEY = /\A[a-z0-9][a-z0-9_-]*\z/
  REQUEST_ID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/

  class RequestError < StandardError
    attr_reader :status

    def initialize(message, status = 400)
      super(message)
      @status = status
    end
  end

  def self.creation_options
    home = File.expand_path(Dir.home)
    { "home" => home, "starter_directory" => File.join(home, "tycho-projects") }
  end

  def self.find(catalog_path, key)
    TnextProjectCatalog.read(catalog_path).fetch("projects").find { |project| project["key"] == key }
  end

  def self.create(catalog_path, fields, harnesses = nil)
    key, name, group, path = %w[key name group path].map { |field| fields[field].to_s.strip }
    id = fields["creation_request_id"].to_s.downcase
    derive_name = name.empty? && fields["name_from_workspace"] == true
    raise RequestError.new("Use a project key with letters, numbers, hyphens, or underscores") unless key.match?(KEY)
    raise RequestError.new("Enter a project name") if name.empty? && !derive_name
    raise RequestError.new("Invalid project creation request ID") unless id.empty? || id.match?(REQUEST_ID)

    defaults = fields.slice("agent", "model", "reasoning_effort")
    identity = [key, name, group, path]
    identity << defaults.sort.to_h unless defaults.empty?
    identity << "name_from_workspace" if derive_name
    fingerprint = Digest::SHA256.hexdigest(JSON.generate(identity))
    lock = File.open("#{catalog_path}.lock", File::RDWR | File::CREAT, 0o600)
    raise IOError unless lock.flock(File::LOCK_EX)

    state = TnextProjectCatalog.read_state(catalog_path)
    visible = TnextProjectCatalog.visible_projects(state)
    receipts = state.fetch("project_creation_receipts", {})
    raise TnextProjectCatalog::InvalidData unless receipts.is_a?(Hash)

    saved = id.empty? ? nil : receipts[id]
    if saved
      result = replay(saved, state, visible, id, fingerprint)
    else
      if state["projects"].any? { |project| project["key"] == key }
        raise RequestError.new("Duplicate project key: #{key}", 409)
      end
      settings = state.fetch("groups", {})[group]
      if settings.is_a?(Hash) && settings["hidden"] == true
        raise RequestError.new("Choose a visible group; this group is hidden")
      end

      entry = { "key" => key, "name" => name }
      apply_fields(entry, {}, defaults, harnesses)
      entry["path"] = workspace(path, key)
      entry["name"] = File.basename(entry["path"]) if derive_name
      entry["group"] = group unless group.empty?
      unless id.empty?
        entry["creation_request_id"] = id
        receipts[id] = { "key" => key, "fingerprint" => fingerprint }
        state["project_creation_receipts"] = receipts
      end
      state["projects"] << entry
      result = TnextProjectCatalog.visible_projects(state).find { |project| project["key"] == key }
      save_catalog(catalog_path, state)
    end
    id.empty? ? result : result.merge("creation_request_id" => id)
  rescue TnextProjectCatalog::InvalidData, SystemCallError, IOError
    raise RequestError.new("Project creation could not be confirmed. Retry the same request", 503)
  ensure
    lock.close if lock
  end

  def self.update(catalog_path, key, fields, harnesses)
    lock = File.open("#{catalog_path}.lock", File::RDWR | File::CREAT, 0o600)
    raise IOError unless lock.flock(File::LOCK_EX)

    state = TnextProjectCatalog.read_state(catalog_path)
    current = TnextProjectCatalog.visible_projects(state).find { |project| project["key"] == key }
    raise RequestError.new("Project not found", 404) unless current
    raise RequestError.new("Project deletion is in progress. Check its status.", 409) if TnextProjectCatalog.deleting?(state, key)

    %w[key path pr_url].each do |field|
      next unless fields.key?(field) && fields[field].to_s.strip != current[field].to_s

      raise RequestError.new("Project #{field} cannot be changed")
    end

    entry = state["projects"].find { |project| project["key"] == key }
    apply_fields(entry, current, fields, harnesses)
    result = TnextProjectCatalog.visible_projects(state).find { |project| project["key"] == key }
    raise RequestError.new("Choose a visible group; this group is hidden") unless result

    save_catalog(catalog_path, state)
    result
  rescue TnextProjectCatalog::InvalidData, SystemCallError, IOError
    raise RequestError.new("Project changes could not be confirmed. Try saving again", 503)
  ensure
    lock.close if lock
  end

  def self.apply_fields(entry, current, fields, harnesses)
    %w[name group agent model reasoning_effort].each do |field|
      next unless fields.key?(field)

      value = fields[field]
      unless value.is_a?(String) || value.nil? && %w[group model reasoning_effort].include?(field)
        raise RequestError.new("Invalid project #{field.tr("_", " ")}")
      end
      value = value.to_s.strip
      if value.bytesize > 512 || value.match?(/[[:cntrl:]]/)
        raise RequestError.new("Invalid project #{field.tr("_", " ")}")
      end
      case field
      when "name"
        raise RequestError.new("Name is required") if value.empty?
      when "agent"
        value = value.downcase
        unless value == current["agent"] || harnesses.names.include?(value)
          raise RequestError.new("Unknown harness: #{value}")
        end
      when "model"
        raise RequestError.new("Invalid Codex model") unless value.empty? || value.match?(TnextProjectDefaults::MODEL)
      when "reasoning_effort"
        value = value.downcase
        agent = entry["agent"] || TnextProjectDefaults::HARNESS
        if (agent != current["agent"] || value != current["reasoning_effort"]) && !harnesses.valid_effort?(agent, value)
          raise RequestError.new(agent == TnextProjectDefaults::HARNESS ? "Invalid Codex reasoning effort" : "Invalid harness reasoning effort")
        end
      end
      value.empty? ? entry.delete(field) : entry[field] = value
    end
  end

  def self.replay(saved, state, visible, id, fingerprint)
    raise TnextProjectCatalog::InvalidData unless saved.is_a?(Hash)
    if saved["fingerprint"] != fingerprint
      raise RequestError.new("This creation request has different project details", 409)
    end

    key = saved["key"]
    entry = state["projects"].find { |project| project["key"] == key }
    result = visible.find { |project| project["key"] == key }
    return result if result && entry["creation_request_id"] == id

    raise RequestError.new("The previously created project is no longer available; it was not created again", 409)
  end

  def self.save_catalog(path, state)
    TnextProjectCatalog.write(path, state)
  end

  def self.workspace(input, key)
    options = creation_options
    home_path = options["home"]
    home = File.realpath(home_path)
    starter = File.join(home, File.basename(options["starter_directory"]))
    raw = input.empty? ? File.join(starter, key) : input
    raw = raw.tr("\\", "/") if File::ALT_SEPARATOR == "\\"
    if raw.split("/").include?("..")
      raise RequestError.new("Use a folder inside the server user home; parent traversal is not allowed")
    end
    unless raw.start_with?("~/", "/") || File::ALT_SEPARATOR == "\\" && raw.match?(/\A[A-Za-z]:\//)
      raise RequestError.new("Use ~/ or an absolute server folder path")
    end

    path = File.expand_path(raw.start_with?("~/") ? File.join(home, raw.delete_prefix("~/")) : raw)
    path = home + path.delete_prefix(home_path) if path == home_path || path.start_with?("#{home_path}/")
    check_home(path, home)
    ensure_directory(starter, home) if File.dirname(path) == starter
    ensure_directory(path, home)
  rescue SystemCallError, IOError, ArgumentError => error
    raise RequestError.new("Cannot use this server folder: #{error.message}")
  end

  def self.check_home(path, home, allow_home = false)
    return if path.start_with?("#{home}/") || (allow_home && path == home)

    raise RequestError.new("Choose a folder inside the server user home (#{home})")
  end

  def self.ensure_directory(path, home)
    parent = File.realpath(File.dirname(path))
    check_home(parent, home, true)
    ancestor = parent
    loop do
      check_permissions(File.stat(ancestor))
      break if ancestor == home

      ancestor = File.dirname(ancestor)
    end
    leaf = File.basename(path)

    # The host handles requests in one loop. Use a relative mkdir from the
    # checked working directory so a replaced parent symlink is never followed.
    Dir.chdir(parent) do
      unless Dir.pwd == parent
        raise RequestError.new("The server folder changed during creation. Check the path and try again")
      end
      check_permissions(File.stat("."))
      begin
        Dir.mkdir(leaf, 0o700)
        TnextPersistence.sync_directory(".")
      rescue Errno::EEXIST
        # Register an existing directory without writing files to it.
      end
    end

    resolved = File.realpath(path)
    check_home(resolved, home)
    target = File.stat(resolved)
    raise RequestError.new("Choose a directory, not a file") unless target.directory?
    check_permissions(target)

    resolved
  end

  def self.check_permissions(stat)
    return if File::ALT_SEPARATOR == "\\"

    unless stat.uid == 0 || stat.uid == Process.euid
      raise RequestError.new("Folder owner must be the server user or root")
    end
    if (stat.mode & 0o022) != 0 && (stat.mode & 0o1000) == 0
      raise RequestError.new("Folder is writable by other users; use a protected folder")
    end
  end
end
