# frozen_string_literal: true

require_relative "projects"
require_relative "persistence"

module TnextWelcome
  KEY = "welcome"
  NAME = "Welcome Sandbox"
  GROUP = "Getting Started"

  FILES = {
    "README.md" => <<~MARKDOWN,
      # Welcome to Tycho

      This workspace is a safe place for first managed-agent runs.

      Try creating an agent and asking it to inspect this folder, summarize what
      Tycho is for, or make a small edit to `notes.md`.
    MARKDOWN
    "notes.md" => <<~MARKDOWN
      # First Run Notes

      - Create an agent from this project.
      - Send a short prompt.
      - Add a real project when you are ready.
    MARKDOWN
  }.freeze

  GUIDES = [
    ["codex", "Codex", "curl -fsSL https://chatgpt.com/codex/install.sh | sh",
     "Run Codex in a project. Choose a sign-in method and finish sign-in on a trusted device.",
     "https://developers.openai.com/codex/cli/"],
    ["claude", "Claude Code", "curl -fsSL https://claude.ai/install.sh | bash",
     "Run Claude Code in a project and complete its sign-in flow.",
     "https://docs.anthropic.com/en/docs/claude-code/getting-started"],
    ["opencode", "OpenCode", "curl -fsSL https://opencode.ai/install | bash",
     "Run OpenCode and use /connect to choose a provider and sign in.",
     "https://dev.opencode.ai/docs/"],
    ["pi", "Pi Coding Agent", "npm install -g --ignore-scripts @mariozechner/pi-coding-agent@0.73.1",
     "Run Pi and use /login to sign in, or configure the provider environment variable. Run pi --list-models to check your choices.",
     "https://github.com/badlogic/pi-mono/tree/main/packages/coding-agent"],
    ["dsh", "DeepSeek Harness (preview)", "npm install -g @deepseek-ai/dsh@0.2.2-rc.1",
     "Use Node.js 24.9.0 or later and configure headless API access in the harness.",
     "https://github.com/deepseek-ai/deepseek-harness"]
  ].freeze

  def self.payload(active)
    guides = GUIDES.map do |key, name, install, setup, docs|
      { "key" => key, "name" => name, "install_command" => install, "verify_command" => "#{key} --version",
        "setup" => setup, "documentation_url" => docs }
    end
    { "active" => active, "welcome_project_key" => KEY, "welcome_workspace_path" => workspace, "agent_cli_guides" => guides }
  end

  def self.workspace
    File.join(TnextProjects.creation_options.fetch("starter_directory"), KEY)
  end

  def self.create(catalog_path)
    TnextProjectCatalog.transaction(catalog_path) do
      state = TnextProjectCatalog.read_state(catalog_path)
      projects = state.fetch("projects")
      if projects.any? { |item| item["key"] == KEY }
        next TnextProjectCatalog.visible_projects(state).find { |item| item["key"] == KEY } ||
          raise(TnextProjects::RequestError.new("The Welcome Sandbox is hidden"))
      end
      unless projects.empty?
        raise TnextProjects::RequestError.new("Welcome sandbox can only be created before projects are configured")
      end
      group = state.fetch("groups", {})[GROUP]
      if group.is_a?(Hash) && group["hidden"] == true
        raise TnextProjects::RequestError.new("The Getting Started group is hidden")
      end

      path = TnextProjects.workspace("", KEY)
      write_files(path)
      projects << { "key" => KEY, "name" => NAME, "group" => GROUP, "path" => path, "agent" => "codex" }
      project = TnextProjectCatalog.visible_projects(state).first
      TnextProjects.save_catalog(catalog_path, state)
      project
    end
  rescue TnextProjectCatalog::InvalidData, SystemCallError, IOError
    raise TnextProjects::RequestError.new("Could not save the Welcome Sandbox. Check the server folder and try again.", 503)
  end

  def self.write_files(workspace)
    Dir.chdir(workspace) do
      unless Dir.pwd == workspace
        raise TnextProjects::RequestError.new("The Welcome Sandbox folder changed. Try again.")
      end
      TnextProjects.check_permissions(File.stat("."))
      FILES.each_key do |name|
        if File.symlink?(name) || (File.exist?(name) && !File.file?(name))
          raise TnextProjects::RequestError.new("Choose a Welcome Sandbox folder with ordinary starter files")
        end
      end
      FILES.each do |name, content|
        begin
          File.open(name, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
            file.write(content)
            file.flush
            file.fsync
          end
        rescue Errno::EEXIST
          raise unless !File.symlink?(name) && File.file?(name)
        end
      end
      TnextPersistence.sync_directory(".")
    end
  end
end
