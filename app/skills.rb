# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "securerandom"

module TnextSkills
  PERSONAL = {
    "codex" => [".codex/skills", ".agents/skills"],
    "claude" => [".claude/skills"],
    "opencode" => [".config/opencode/skills", ".claude/skills", ".agents/skills"],
    "pi" => [".pi/agent/skills", ".agents/skills"],
    "agy" => [".gemini/config/skills", ".gemini/antigravity-cli/skills"]
  }.freeze
  WORKSPACE = {
    "codex" => [".agents/skills"],
    "claude" => [".claude/skills"],
    "opencode" => [".opencode/skills", ".claude/skills", ".agents/skills"],
    "pi" => [".pi/skills", ".agents/skills"],
    "agy" => [".agents/skills"]
  }.freeze
  TARGET = { "codex" => ".agents/skills", "claude" => ".claude/skills", "opencode" => ".config/opencode/skills",
             "pi" => ".pi/agent/skills", "agy" => ".gemini/config/skills" }.freeze
  MARKER = ".tycho-owned.json"
  SKILL = "SKILL.md"
  NAME = /\A[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}\z/
  # Pin the release from Tycho's lib/hq/skill_assets.json. Next must never
  # offer to overwrite this shared installation with its own bundle.
  TYCHO_SOURCE = "https://github.com/firewalker06/tycho/tree/main/lib/hq/skill_assets"
  TYCHO_RELEASES = {
    "2026.11.28.1" => "398798a02effca3337f085c6176fb7e3a28e407391bd55a941e717e5cce21b03"
  }.freeze
  BUNDLED = <<~TEXT
    ---
    name: tycho
    description: Manage Tycho Next projects, agents, Focus, queues and schedules.
    ---

    # Tycho Next CLI

    Use the host's TYCHO_EXECUTABLE when set. Otherwise use tycho from the
    Tycho Next installation. Check --version and doctor --json before making
    changes. Keep the host's credentials private. Use --server KEY to select
    a connected server on commands that support it.

    - Find projects with tycho project list --json and tycho project show KEY.
    - Check tycho agent status KEY --json and tycho agent focus KEY --json.
      Read Focus again before writing. Preserve unrelated items and use
      tycho agent focus KEY --file PATH --revision N with the latest revision.
    - Create an agent with tycho agent create PROJECT PROMPT. Use --run to
      start it and --parent-agent KEY for delegated work. Use tycho agent
      send KEY MESSAGE for a follow-up. Read tycho agent logs KEY for the
      conversation or add --type system for events.
    - Use tycho queue KEY --json to claim pending work. Process the entire
      batch. Follow the batch instructions for tycho queue-work complete.
      Reading a queue does not complete the work.
    - Attach a review with tycho agent pr-diff add KEY URL. Use tycho
      schedule list to see schedules and tycho schedule restart to restart
      the scheduler. Use tycho serve restart for the web host.
    - Use --help on a command for options. Report results in the run summary
      and publish requested files as attachments.
  TEXT

  class Error < StandardError
    attr_reader :status

    def initialize(message, status = 409)
      @status = status
      super(message)
    end
  end

  def self.home
    custom = ENV["TYCHO_SKILLS_HOME"].to_s
    File.expand_path(custom.empty? ? Dir.home : custom)
  end

  def self.trigger(adapter)
    return "/" if adapter == "claude"
    return "/skill:" if adapter == "pi"

    "$"
  end

  def self.discover(workspace, adapter)
    unless File.directory?(workspace.to_s)
      raise Error.new("The selected workspace is unavailable.", 503)
    end

    seen = {}
    roots = PERSONAL.fetch(adapter, []).map { |path| File.join(home, path) }
    roots += WORKSPACE.fetch(adapter, []).map { |path| File.join(workspace, path) }
    roots.each do |root|
      next unless File.directory?(root)

      scan(File.realpath(root), seen)
    end
    { "trigger" => trigger(adapter), "skills" => seen.keys.sort.map { |name| { "name" => name, "path" => seen[name] } } }
  end

  def self.scan(root, seen)
    pending = [root]
    until pending.empty? || seen.length >= 2000
      directory = pending.pop
      file = File.join(directory, SKILL)
      name = File.basename(directory)
      if directory != root && name.match?(NAME) && File.file?(file)
        seen[name] = file
      else
        Dir.children(directory).sort.reverse_each do |entry|
          child = File.join(directory, entry)
          pending << child if !entry.start_with?(".") && !File.symlink?(child) && File.directory?(child)
        end
      end
    end
  end

  def self.source
    manifest = ENV["TYCHO_SKILL_SOURCE_MANIFEST"].to_s
    if manifest.empty?
      return { "name" => "tycho", "source" => "Bundled with Tycho Next", "version" => "2",
               "content" => BUNDLED, "sha256" => Digest::SHA256.hexdigest(BUNDLED) }
    end

    item = JSON.parse(File.binread(manifest, 256 * 1024))
    unless item.is_a?(Hash) && item["name"].to_s.match?(NAME) && !item["source"].to_s.empty? &&
           !item["version"].to_s.empty? && item["content"].is_a?(String) && !item["content"].empty? &&
           Digest::SHA256.hexdigest(item["content"]) == item["sha256"]
      raise Error.new("The skill source has an invalid manifest or checksum.", 503)
    end

    item
  rescue SystemCallError, IOError, JSON::ParserError
    raise Error.new("The skill source could not be read.", 503)
  end

  def self.safe_path!(path, base)
    current = path
    loop do
      raise Error.new("Symbolic link blocks skill management at #{current}.") if File.symlink?(current)
      break if current == base

      current = File.dirname(current)
    end
  end

  def self.installed_state(directory, base, item)
    safe_path!(directory, base)
    return ["missing", nil] unless File.exist?(directory)

    marker_path = File.join(directory, MARKER)
    skill_path = File.join(directory, SKILL)
    safe_path!(marker_path, base)
    safe_path!(skill_path, base)
    unless File.lstat(directory).directory? && File.lstat(marker_path).file? && File.lstat(skill_path).file?
      return ["conflict", "A skill already uses this name. Move it before installing."]
    end

    if Dir.children(directory).sort != [MARKER, SKILL]
      return ["conflict", "This skill has local changes. Move it before updating."]
    end
    return ["conflict", "The Tycho ownership marker is invalid."] if File.size(marker_path) > 16 * 1024

    marker = JSON.parse(File.binread(marker_path, 16 * 1024))
    marker_state(marker, item, Digest::SHA256.file(skill_path).hexdigest)
  rescue Errno::ENOENT
    ["conflict", "A skill already uses this name. Move it before installing."]
  rescue JSON::ParserError
    ["conflict", "The Tycho ownership marker is invalid."]
  rescue TnextSkills::Error => error
    ["conflict", error.message]
  end

  def self.marker_state(marker, item, digest)
    invalid = ["conflict", "The Tycho ownership marker is invalid."]
    unless marker.is_a?(Hash) && marker["owner"] == "tycho" && marker["skill"] == item["name"] &&
           marker["schema_version"] == 1 && marker["files"].is_a?(Hash)
      return invalid
    end
    if marker["files"] != { SKILL => digest }
      return ["conflict", "This skill has local changes. Move it before updating."]
    end

    if marker["source"] != item["source"]
      return invalid unless ENV["TYCHO_SKILL_SOURCE_MANIFEST"].to_s.empty? && marker["source"] == TYCHO_SOURCE &&
                            TYCHO_RELEASES[marker["version"]] == digest

      return ["installed", nil, marker]
    end

    current = digest == item["sha256"] && marker["version"] == item["version"]
    [current ? "installed" : "outdated", nil]
  end

  def self.status(profile, adapter, label, base = home)
    relative = TARGET[adapter]
    row = { "harness" => profile, "adapter" => adapter, "label" => label, "skills" => [], "actions" => {} }
    unless relative
      return row.merge("status" => "unsupported", "detail" => "This adapter has no managed skill root.")
    end

    target = File.join(base, relative)
    row["target_path"] = target
    item = source
    path = File.join(target, item["name"])
    state, detail, shared = installed_state(path, base, item)
    origin = shared || item
    skill = { "name" => item["name"], "path" => path, "status" => state, "error" => detail }
    detail = "Managed by Tycho (#{shared['version']})." if shared
    row.merge("status" => state, "skills" => [skill], "source" => origin["source"], "version" => origin["version"],
              "actions" => { "install" => state == "missing", "update" => state == "outdated" }, "detail" => detail)
  rescue TnextSkills::Error => error
    row.merge("status" => "error", "detail" => error.message)
  rescue SystemCallError, IOError
    row.merge("status" => "error", "detail" => "The target skill directory could not be read.")
  end

  def self.statuses(registry)
    base = home
    profiles = registry.skill_profiles
    { "harnesses" => profiles.map { |profile, adapter, label| status(profile, adapter, label, base) } }
  end

  def self.apply(profile, adapter, action)
    relative = TARGET[adapter]
    raise Error.new("This adapter has no managed skill root.") unless relative

    item = source
    base = home
    target = File.join(base, relative)
    destination = File.join(target, item["name"])
    safe_path!(destination, base)
    FileUtils.mkdir_p(target, mode: 0o700)
    lock_path = File.join(target, ".tycho-skills.lock")
    safe_path!(lock_path, base)
    lock = File.open(lock_path, File::RDWR | File::CREAT, 0o600)
    raise Error.new("The skill directory could not be locked.", 503) unless lock.flock(File::LOCK_EX)

    state, detail = installed_state(destination, base, item)
    return { "harness" => profile, "action" => action, "changed_skills" => [], "target_path" => target } if state == "installed"

    expected = action == "install" ? "missing" : "outdated"
    if state != expected
      raise Error.new(detail || (state == "missing" ? "The skill is missing. Choose Install." : "The skill is outdated. Choose Update."))
    end

    transaction = File.join(target, ".tycho-skill-" + SecureRandom.uuid)
    stage = File.join(transaction, "new")
    backup = File.join(transaction, "previous")
    Dir.mkdir(transaction, 0o700)
    Dir.mkdir(stage, 0o700)
    write_stage(stage, item)
    replace(destination, stage, backup, state)
    changed = true
    { "harness" => profile, "action" => action, "changed_skills" => [item["name"]], "target_path" => target }
  rescue SystemCallError, IOError
    raise Error.new("Could not save the skill in the selected adapter root.", 503)
  ensure
    if transaction && File.directory?(transaction)
      # Keep the prior version recoverable if an external change prevented rollback.
      FileUtils.rm_rf(transaction) if changed || !File.exist?(backup)
    end
    lock.close if lock
  end

  def self.write_stage(stage, item)
    File.binwrite(File.join(stage, SKILL), item["content"])
    File.binwrite(File.join(stage, MARKER), JSON.generate({
      "schema_version" => 1, "owner" => "tycho", "skill" => item["name"],
      "source" => item["source"], "version" => item["version"], "files" => { SKILL => item["sha256"] }
    }))
  end

  def self.replace(destination, stage, backup, state)
    File.rename(destination, backup) if state == "outdated"
    File.rename(stage, destination)
  rescue SystemCallError, IOError
    File.rename(backup, destination) if File.directory?(backup) && !File.exist?(destination) && !File.symlink?(destination)
    raise
  end
end
