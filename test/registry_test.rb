# frozen_string_literal: true

require "tmpdir"
require "stringio"
require "fileutils"
require "open3"
require "rbconfig"

require_relative "../lib/hq/registry"
require_relative "../lib/hq/cli_command"
require_relative "../lib/hq/domain/project"
require_relative "../lib/hq/domain/agent_store"

module RegistryTest
  module_function

  def run!
    assert_managed_prompt_legacy_settings_roundtrip
    assert_registry_loads_system_prompts_from_sibling_config
    assert_registry_loads_model_and_effort_defaults
    assert_registry_resolves_response_style_inheritance
    assert_registry_ignores_hq_env_aliases
    assert_registry_uses_tycho_home_defaults
    assert_registry_resolves_hidden_groups_and_project_overrides
    assert_registry_prefers_project_agent_templates
    assert_registry_loads_custom_harness_profiles
    assert_registry_persists_remote_servers
    assert_registry_persists_session_loop_settings
    assert_custom_harness_resolves_executable_after_env_assignments
    assert_custom_harness_extracts_env_assignments_for_execution
    assert_custom_harness_uses_profile_path_to_resolve_executable
    assert_registry_rejects_unknown_custom_harness_adapters
    assert_agent_store_prepends_project_tool_system_prompt
    assert_agent_store_timestamp_keys_avoid_exact_collisions
    assert_agent_store_backfills_project_tool_system_prompt
    assert_agent_store_adds_agent_system_context_to_execution_prompts
    puts "registry_test: ok"
  end

  def assert_managed_prompt_legacy_settings_roundtrip
    previous = HQ::ManagedPromptCatalog.current
    [
      HQ::ManagedPromptCatalog::LEGACY_DEFAULTS,
      { "focus_guidance" => "Focus %{agent_key}." },
      { "final_output" => "Custom output." },
      { "focus_guidance" => "Focus %{agent_key}.", "final_output" => "Custom output." }
    ].each do |legacy|
      Dir.mktmpdir("hq-managed-prompts") do |dir|
        path = File.join(dir, "hq.yml")
        File.write(path, YAML.dump("projects" => [], "managed_prompts" => legacy.merge("resume" => "Custom resume.")))
        registry = HQ::Registry.new(path: path)
        canonical = registry.managed_prompts
        if legacy == HQ::ManagedPromptCatalog::LEGACY_DEFAULTS
          assert(canonical.fetch("run_output") == HQ::ManagedPromptCatalog.defaults.fetch("run_output"), "unchanged saved legacy defaults must use the new default")
        else
          assert(canonical.fetch("run_output").include?(legacy.values.first), "legacy content must load from hq.yml")
        end
        registry.update_managed_prompts!(canonical)
        reloaded = HQ::Registry.new(path: path)
        assert(reloaded.managed_prompts == canonical, "Settings save and reload must retain canonical content")
        assert(YAML.safe_load(File.read(path)).fetch("managed_prompts") == canonical, "Settings must persist canonical keys")
      end
    end
  ensure
    HQ::ManagedPromptCatalog.current = previous
  end

  def assert_registry_persists_session_loop_settings
    Dir.mktmpdir("hq-session-loop-settings-test") do |dir|
      config_path = File.join(dir, "hq.yml")
      File.write(config_path, <<~YAML)
        projects:
          - key: web
            name: Web
            path: #{File.join(dir, "web")}
      YAML

      registry = HQ::Registry.new(path: config_path)
      defaults = registry.session_loop_settings
      assert(defaults[:interval_minutes] == 10, "expected ten-minute session loop default")
      assert(defaults[:end_time] == "23:59", "expected end-of-day session loop default")
      assert(defaults[:prompt_templates].any? { |template| template[:key] == "pull-request-review" },
             "expected a pull-request review loop template")

      updated = registry.update_session_loop_settings!(
        "interval_minutes" => 15,
        "end_time" => "18:30",
        "prompt_templates" => [
          { "name" => "Review watch", "prompt" => "Check the PR for actionable reviews." }
        ]
      )
      assert(updated[:interval_minutes] == 15, "expected configured loop interval")
      assert(updated[:end_time] == "18:30", "expected configured loop end time")
      assert(updated[:prompt_templates].first[:key] == "review-watch",
             "expected prompt template keys to derive from names")

      persisted = YAML.safe_load_file(config_path)
      assert(persisted.dig("session_loops", "interval_minutes") == 15,
             "expected loop settings to persist in hq.yml")
      assert(persisted.dig("session_loops", "prompt_templates", 0, "prompt") ==
             "Check the PR for actionable reviews.",
             "expected loop prompt templates to persist in hq.yml")
    end
  end

  def assert_agent_store_timestamp_keys_avoid_exact_collisions
    store = HQ::AgentStore.new([])
    now = Time.utc(2026, 7, 12, 12, 5, 1, 123_456)
    base = "web-agent-20260712-120501-123456"
    existing_agent = Struct.new(:key).new(base)

    generated = store.send(:next_agent_key, "web", [existing_agent], now: now)
    assert(generated.match?(/\A#{Regexp.escape(base)}-[0-9a-f]{6}\z/),
           "expected an exact timestamp collision to gain a short random suffix")
  end

  def assert_registry_resolves_response_style_inheritance
    Dir.mktmpdir("hq-registry-response-style-test") do |dir|
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")
      File.write(config_path, <<~YAML)
        projects:
          - key: demo
            name: Demo
            path: #{File.join(dir, "demo")}
            response_style: Project prose policy.
      YAML
      File.write(prompts_path, <<~YAML)
        inherited: Inherit the project style.
        overridden:
          prompt: Use a template-specific style.
          response_style: Evidence first.
        disabled:
          prompt: Preserve raw output.
          response_style: false
      YAML

      project = HQ::Registry.new(path: config_path).projects.fetch(0)
      templates = project.agent_templates.to_h { |template| [template.key, template] }
      assert(project.response_style == "Project prose policy.", "expected project response style to load")
      assert(templates.fetch("inherited").response_style == "Project prose policy.",
             "expected a template to inherit its project response style")
      assert(templates.fetch("overridden").response_style == "Evidence first.",
             "expected template response style to override its project")
      assert(templates.fetch("disabled").response_style == false,
             "expected a template to disable response style guidance")
    end
  end

  def assert_registry_loads_system_prompts_from_sibling_config
    Dir.mktmpdir("hq-registry-test") do |dir|
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")

      File.write(config_path, <<~YAML)
        projects:
          - key: demo
            name: Demo
            group: Personal
            path: #{File.join(dir, "demo")}
      YAML

      File.write(prompts_path, <<~YAML)
        custom: ""
        implementer: Work inside %{project_path}. Ship it.
        reviewer: Review %{project_key} at %{workspace}.
        inline: Inline prompt from system prompts.
      YAML

      registry = HQ::Registry.new(path: config_path)
      project = registry.projects.fetch(0)
      prompts = project.agent_templates.each_with_object({}) { |template, result| result[template.key] = template.prompt }

      assert(prompts["custom"] == "", "expected blank custom prompt from system prompts")
      assert(prompts["implementer"] == "Work inside #{File.join(dir, "demo")}. Ship it.",
             "expected implementer prompt to interpolate project_path")
      assert(prompts["reviewer"] == "Review demo at #{File.join(dir, "demo")}.",
             "expected reviewer prompt to load from the flat system prompt list")
      assert(prompts["inline"] == "Inline prompt from system prompts.",
             "expected inline prompt to load from flat system prompts")
      names = project.agent_templates.each_with_object({}) { |template, result| result[template.key] = template.name }
      assert(names["custom"] == "Custom", "expected template names to be derived from prompt keys")
    end
  end

  def assert_registry_loads_model_and_effort_defaults
    Dir.mktmpdir("hq-registry-model-test") do |dir|
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")

      File.write(config_path, <<~YAML)
        projects:
          - key: demo
            name: Demo
            group: Personal
            path: #{File.join(dir, "demo")}
            agent: codex
            model: gpt-5.1-codex-max
            reasoning_effort: HIGH
      YAML

      File.write(prompts_path, <<~YAML)
        custom: ""
        reviewer:
          name: Reviewer
          prompt: Review %{project_key} at %{workspace}.
          agent: claude
          model: sonnet
          reasoning_effort: xhigh
      YAML

      registry = HQ::Registry.new(path: config_path)
      project = registry.projects.fetch(0)
      custom = project.agent_templates.find { |template| template.key == "custom" }
      reviewer = project.agent_templates.find { |template| template.key == "reviewer" }

      assert(project.model == "gpt-5.1-codex-max", "expected project-level model to load")
      assert(project.reasoning_effort == "high", "expected project-level effort to normalize")
      assert(custom.model == "gpt-5.1-codex-max", "expected flat prompt template to inherit project model")
      assert(custom.reasoning_effort == "high", "expected flat prompt template to inherit project effort")
      assert(reviewer.agent == "claude", "expected structured prompt template to override harness")
      assert(reviewer.model == "sonnet", "expected structured prompt template to override model")
      assert(reviewer.reasoning_effort == "xhigh", "expected structured prompt template to override effort")
      assert(reviewer.prompt == "Review demo at #{File.join(dir, "demo")}.",
             "expected structured prompt template to interpolate prompt text")
    end
  end

  def assert_registry_persists_remote_servers
    Dir.mktmpdir("hq-registry-remote-server-test") do |dir|
      config_path = File.join(dir, "hq.yml")
      File.write(config_path, <<~YAML)
        projects: []
      YAML

      registry = HQ::Registry.new(path: config_path)
      server = registry.add_remote_server!(name: "tycho-peer", url: "http://127.0.0.1:7374/")
      persisted = YAML.safe_load(File.read(config_path), aliases: true)
      remote = persisted.fetch("remote_servers").fetch(0)

      assert(server.key == "tycho-peer", "expected remote server key to be derived from name")
      assert(remote["key"] == "tycho-peer", "expected remote server key to persist")
      assert(remote["name"] == "tycho-peer", "expected remote server name to persist")
      assert(remote["icon"] == "server", "expected remote server icon to default to server")
      assert(remote["url"] == "http://127.0.0.1:7374", "expected remote server URL to be normalized")
      assert(!remote.key?("token"), "expected UI-added remote server tokens to stay out of hq.yml")
      assert(!remote.key?("token_encrypted"), "expected UI-added remote server tokens to stay out of hq.yml")
      assert(server.resolved_token.empty?, "expected UI-added remote server token to stay browser-local")
      assert(registry.remote_servers.length == 1, "expected registry to reload persisted remote server")

      updated = registry.update_remote_server!("tycho-peer", name: "Studio Mac", icon: "computer")
      persisted_after_update = YAML.safe_load(File.read(config_path), aliases: true)
      remote_after_update = persisted_after_update.fetch("remote_servers").fetch(0)
      assert(updated.name == "Studio Mac", "expected remote server name to update")
      assert(updated.icon == "computer", "expected remote server icon to update")
      assert(remote_after_update["name"] == "Studio Mac", "expected updated remote server name to persist")
      assert(remote_after_update["icon"] == "computer", "expected updated remote server icon to persist")
      assert(remote_after_update["url"] == "http://127.0.0.1:7374",
             "expected identity updates to preserve the remote server URL")

      begin
        registry.update_remote_server!("tycho-peer", name: "Studio Mac", icon: "cloud")
        raise "expected unsupported remote server icon to fail"
      rescue HQ::ConfigError => e
        assert(e.message.include?("server or computer"), "expected supported remote server icons in validation error")
      end

      removed = registry.remove_remote_server!("tycho-peer")
      persisted_after_remove = YAML.safe_load(File.read(config_path), aliases: true)
      assert(removed == "tycho-peer", "expected removed remote server key")
      assert(!persisted_after_remove.key?("remote_servers"), "expected empty remote_servers list to be removed")
      assert(registry.remote_servers.empty?, "expected registry remote server list to reload after removal")
    end
  end

  def assert_registry_ignores_hq_env_aliases
    Dir.mktmpdir("tycho-registry-env-test") do |dir|
      home_dir = File.join(dir, ".tycho")
      config_dir = File.join(home_dir, "config")
      hq_dir = File.join(dir, "hq")
      FileUtils.mkdir_p(config_dir)
      FileUtils.mkdir_p(hq_dir)
      tycho_config_path = File.join(config_dir, "hq.yml")
      hq_config_path = File.join(hq_dir, "hq.yml")

      File.write(tycho_config_path, <<~YAML)
        projects:
          - key: tycho
            name: Tycho Env
            path: #{File.join(dir, "tycho-project")}
      YAML
      File.write(File.join(config_dir, "system_prompts.yml"), "---\ncustom: \"\"\n")

      File.write(hq_config_path, <<~YAML)
        projects:
          - key: hq
            name: HQ Env
            path: #{File.join(dir, "hq-project")}
      YAML
      File.write(File.join(hq_dir, "system_prompts.yml"), "---\ncustom: \"\"\n")

      script = <<~RUBY
        $LOAD_PATH.unshift("lib")
        require "hq/registry"
        registry = HQ::Registry.new
        puts registry.path
        puts registry.projects.map(&:key).join(",")
      RUBY
      env = {
        "TYCHO_HOME" => home_dir,
        "HQ_CONFIG_PATH" => hq_config_path
      }
      out, err, status = Open3.capture3(env, RbConfig.ruby, "-e", script, chdir: File.expand_path("..", __dir__))
      assert(status.success?, "expected registry subprocess to succeed, err: #{err}")
      lines = out.lines.map(&:chomp)
      assert(lines[0] == tycho_config_path, "expected TYCHO_HOME config path, got #{lines[0].inspect}")
      assert(lines[1] == "tycho", "expected HQ_CONFIG_PATH to be ignored, got #{lines[1].inspect}")
    end
  end

  def assert_registry_uses_tycho_home_defaults
    Dir.mktmpdir("tycho-home-default-test") do |dir|
      home_dir = File.join(dir, ".tycho")
      config_dir = File.join(home_dir, "config")
      logs_dir = File.join(home_dir, "logs")
      FileUtils.mkdir_p(config_dir)
      File.write(File.join(config_dir, "hq.yml"), <<~YAML)
        projects:
          - key: user
            name: User Scoped
            path: #{File.join(dir, "workspace")}
      YAML
      File.write(File.join(config_dir, "system_prompts.yml"), "---\ncustom: \"\"\n")

      script = <<~RUBY
        $LOAD_PATH.unshift("lib")
        require "hq/registry"
        registry = HQ::Registry.new
        puts registry.path
        puts HQ::LOGS_DIR
        puts HQ::SCHEDULES_FILE
        puts HQ.default_hooks_path
        puts registry.projects.map(&:key).join(",")
      RUBY
      env = {
        "TYCHO_HOME" => home_dir,
        "TYCHO_LOGS_ROOT" => nil
      }
      out, err, status = Open3.capture3(env, RbConfig.ruby, "-e", script, chdir: File.expand_path("..", __dir__))
      assert(status.success?, "expected TYCHO_HOME registry subprocess to succeed, err: #{err}")
      lines = out.lines.map(&:chomp)
      assert(lines[0] == File.join(config_dir, "hq.yml"), "expected user config path, got #{lines[0].inspect}")
      assert(lines[1] == logs_dir, "expected user logs path, got #{lines[1].inspect}")
      assert(lines[2] == File.join(config_dir, "schedules.yml"),
             "expected user schedule config path, got #{lines[2].inspect}")
      assert(lines[3] == File.join(config_dir, "hooks.yml"),
             "expected user hooks config path, got #{lines[3].inspect}")
      assert(File.exist?(File.join(config_dir, "schedules.yml")),
             "expected first run to create schedules.yml from example")
      assert(File.exist?(File.join(config_dir, "hooks.yml")),
             "expected first run to create hooks.yml from example")
      assert(File.read(File.join(config_dir, "hooks.yml")).include?("hooks: {}"),
             "expected copied hooks example to be inert by default")
      assert(lines[4] == "user", "expected user-scoped project, got #{lines[4].inspect}")
    end
  end

  def assert_registry_resolves_hidden_groups_and_project_overrides
    Dir.mktmpdir("hq-registry-hidden-test") do |dir|
      config_path = File.join(dir, "hq.yml")

      File.write(config_path, <<~YAML)
        groups:
          Cookpad:
            hidden: true
        projects:
          - key: web
            name: Web
            group: Cookpad
            path: #{File.join(dir, "web")}
          - key: web-charlie
            name: Web Charlie
            group: Cookpad
            path: #{File.join(dir, "web-charlie")}
            hidden: false
          - key: lab
            name: Lab
            group: Research
            path: #{File.join(dir, "lab")}
            hidden: true
      YAML

      registry = HQ::Registry.new(path: config_path)
      projects = registry.projects.each_with_object({}) { |project, by_key| by_key[project.key] = project }

      assert(registry.groups["Cookpad"].hidden == true, "expected group hidden config to load")
      assert(projects["web"].hidden == true, "expected project to inherit hidden group")
      assert(projects["web"].hidden_config.nil?, "expected inherited project hidden config to stay unset")
      assert(projects["web"].group_hidden == true, "expected inherited group hidden value")
      assert(projects["web-charlie"].hidden == false, "expected project hidden false to override group")
      assert(projects["web-charlie"].hidden_config == false, "expected explicit project visibility override")
      assert(projects["lab"].hidden == true, "expected project-level hidden to hide project")
      assert(projects["lab"].group_hidden.nil?, "expected missing group config to stay nil")
    end
  end

  def assert_registry_prefers_project_agent_templates
    Dir.mktmpdir("hq-project-templates-test") do |dir|
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")
      FileUtils.mkdir_p(File.join(dir, "demo"))

      File.write(config_path, <<~YAML)
        projects:
          - key: demo
            name: Demo
            path: #{File.join(dir, "demo")}
            agent: pi
            agent_templates:
              - key: default
                name: Default
                prompt: Project default template.
                sandbox_mode: workspace-write
              - key: careful
                name: Careful
                prompt: Careful template.
                sandbox_mode: read-only
      YAML
      File.write(prompts_path, <<~YAML)
        read-only:
          name: Read only
          sandbox_mode: read-only
          agent: pi
          prompt: Global read-only template.
      YAML

      project = HQ::Registry.new(path: config_path, system_prompts_path: prompts_path).projects.fetch(0)
      templates = project.agent_templates.to_h { |template| [template.key, template] }
      assert(templates.keys.sort == %w[careful default],
             "expected project agent_templates to replace global templates, got #{templates.keys.inspect}")
      assert(templates.fetch("default").sandbox_mode == "workspace-write",
             "expected project template sandbox_mode to load")
      assert(templates.fetch("default").agent == "pi",
             "expected project template to inherit the project agent")
    end
  end

  def assert_registry_loads_custom_harness_profiles
    Dir.mktmpdir("hq-registry-custom-harness-test") do |dir|
      config_path = File.join(dir, "hq.yml")
      File.write(config_path, <<~YAML)
        custom_harnesses:
          - key: codex-wrapper
            adapter: codex
            execution_command: /usr/local/bin/codex-wrapper
          - key: claude-wrapper
            adapter: claude
            execution_command:
              - /usr/local/bin/claude-wrapper
              - --profile
              - demo
          - key: opencode-wrapper
            adapter: opencode
            execution_command: /usr/local/bin/opencode-wrapper
          - key: pi-wrapper
            adapter: pi
            execution_command: /usr/local/bin/pi-wrapper
        projects:
          - key: web
            name: Web
            path: #{File.join(dir, "web")}
            agent: claude-wrapper
      YAML

      registry = HQ::Registry.new(path: config_path)
      harnesses = registry.custom_harnesses.to_h { |harness| [harness.key, harness] }
      harness = harnesses.fetch("claude-wrapper")

      assert(harness.key == "claude-wrapper", "expected custom harness key")
      assert(harness.adapter == "claude", "expected custom harness to use Claude adapter")
      assert(harness.command_parts == ["/usr/local/bin/claude-wrapper", "--profile", "demo"],
             "expected custom harness command to preserve argv parts")
      assert(registry.projects.first.agent == "claude-wrapper",
             "expected project to accept custom harness key")
      assert(harnesses.transform_values(&:adapter) == {
        "codex-wrapper" => "codex",
        "claude-wrapper" => "claude",
        "opencode-wrapper" => "opencode",
        "pi-wrapper" => "pi"
      }, "expected each custom profile to declare a supported adapter family")
      assert(HQ.harness_adapter("codex-wrapper") == "codex" &&
             HQ.harness_adapter("opencode-wrapper") == "opencode" &&
             HQ.harness_adapter("pi-wrapper") == "pi",
             "expected custom profile keys to resolve through their native adapter")
    end
  end

  def assert_custom_harness_resolves_executable_after_env_assignments
    Dir.mktmpdir("hq-harness-path-test") do |dir|
      bin_dir = File.join(dir, "bin")
      FileUtils.mkdir_p(bin_dir)
      executable = File.join(bin_dir, "wrapped-claude")
      File.write(executable, "#!/bin/sh\n")
      File.chmod(0o755, executable)

      harness = HQ::HarnessConfig.new(
        key: "wrapped",
        adapter: "claude",
        execution_command: ["env", "AWS_REGION=us-east-1", "wrapped-claude", "--profile", "demo"]
      )

      assert(harness.resolved_command_parts(path: bin_dir) ==
             ["env", "AWS_REGION=us-east-1", executable, "--profile", "demo"],
             "expected custom harness to resolve the command after env assignments")
    end
  end

  def assert_custom_harness_extracts_env_assignments_for_execution
    Dir.mktmpdir("hq-harness-env-test") do |dir|
      bin_dir = File.join(dir, "bin")
      FileUtils.mkdir_p(bin_dir)
      executable = File.join(bin_dir, "wrapped-claude")
      File.write(executable, "#!/bin/sh\n")
      File.chmod(0o755, executable)

      harness = HQ::HarnessConfig.new(
        key: "wrapped",
        adapter: "claude",
        execution_command: ["env", "AWS_REGION=us-east-1", "CLAUDE_CODE_USE_BEDROCK=1", "wrapped-claude", "--profile", "demo"]
      )
      execution = harness.resolved_execution(path: bin_dir)

      assert(execution[:command] == [executable, "--profile", "demo"],
             "expected executable command to omit env prefix and assignments")
      assert(execution[:env] == { "AWS_REGION" => "us-east-1", "CLAUDE_CODE_USE_BEDROCK" => "1" },
             "expected env prefix assignments to move into execution environment")
      assert(harness.display_command_parts == [
        "env", "AWS_REGION=[configured]", "CLAUDE_CODE_USE_BEDROCK=[configured]", "wrapped-claude", "--profile", "demo"
      ], "expected display command to redact profile environment values without hiding wrapper flags")
    end
  end

  def assert_custom_harness_uses_profile_path_to_resolve_executable
    Dir.mktmpdir("hq-harness-profile-path-test") do |dir|
      bin_dir = File.join(dir, "bin")
      FileUtils.mkdir_p(bin_dir)
      executable = File.join(bin_dir, "wrapped-codex")
      File.write(executable, "#!/bin/sh\n")
      File.chmod(0o755, executable)

      harness = HQ::HarnessConfig.new(
        key: "wrapped",
        adapter: "codex",
        execution_command: ["env", "PATH=#{bin_dir}", "wrapped-codex", "--profile", "demo"]
      )
      execution = harness.resolved_execution(path: "")

      assert(execution[:command] == [executable, "--profile", "demo"],
             "expected profile PATH to resolve the wrapper executable")
      assert(execution[:env] == { "PATH" => bin_dir },
             "expected profile PATH to remain available to the child process")
    end
  end

  def assert_registry_rejects_unknown_custom_harness_adapters
    Dir.mktmpdir("hq-registry-custom-harness-error-test") do |dir|
      config_path = File.join(dir, "hq.yml")
      File.write(config_path, <<~YAML)
        custom_harnesses:
          - key: custom-unknown
            adapter: cursor
            execution_command: custom-unknown
        projects:
          - key: web
            name: Web
            path: #{File.join(dir, "web")}
      YAML

      begin
        HQ::Registry.new(path: config_path)
      rescue HQ::ConfigError => e
        assert(e.message.include?("Unsupported adapter") && e.message.include?("codex, claude, opencode, pi"),
               "expected a finite supported-adapter error")
        return
      end

      raise "expected unsupported custom harness adapter to fail"
    end
  end

  def assert_agent_store_prepends_project_tool_system_prompt
    Dir.mktmpdir("hq-registry-tool-prompt-test") do |dir|
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "agents.json"))

      File.write(config_path, <<~YAML)
        projects:
          - key: web
            name: Web
            path: #{File.join(dir, "web")}
          - key: docs
            name: Docs
            path: #{File.join(dir, "docs")}
      YAML
      File.write(prompts_path, <<~YAML)
        custom: Work on %{project_key}.
      YAML

      registry = HQ::Registry.new(path: config_path)
      web, docs = registry.projects

      agent = HQ::AgentStore.new(registry.projects).create_from_template(web, "custom")
      assert(agent.key.match?(/\Aweb-agent-\d{8}-\d{6}-\d{6}(?:-[0-9a-f]{6})?\z/),
             "expected generated agent keys to use a timestamp instead of an incremental suffix")
      system_messages = agent.messages.select { |message| message.role == "system" }
      assert(system_messages.length == 2, "expected project context and template prompt to be separate system messages")
      assert(system_messages[0].content.include?("Project:"),
             "expected first system message to include project context")
      assert(system_messages[0].content.include?("- Path: #{File.join(dir, "web")}"),
             "expected first system message to include workspace path")
      assert(system_messages[1].content == "Work on web.",
             "expected second system message to be the selected template prompt")
      memory_system_prompts = HQ::AgentMemory.new(agent).events.select { |event| event["type"] == "system_prompt" }
      assert(memory_system_prompts.map { |event| event["content"] } == system_messages.map(&:content),
             "expected agent creation to seed each system prompt exactly once in memory")
      assert(memory_system_prompts.map { |event| event.dig("metadata", "prompt_role") } ==
             %w[project_context base],
             "expected system prompts to retain distinct project-context and base roles")
      conversation_roles = agent.conversation_messages.map(&:role)
      assert(conversation_roles.first(2) == %w[system system],
             "expected chat conversation to render both leading system messages")

      project_agent = HQ::AgentStore.new(registry.projects).create_from_template(HQ::Project.new(web), "custom")
      assert(project_agent.key != agent.key, "expected timestamp agent keys to remain unique")
      project_context = project_agent.messages.select { |message| message.role == "system" }.first.content
      assert(project_context.include?("Project:"),
             "expected Project-created agents to include project context")

      docs_agent = HQ::AgentStore.new(registry.projects).create_from_template(docs, "custom")
      docs_system_messages = docs_agent.messages.select { |message| message.role == "system" }
      assert(docs_system_messages.length == 2,
             "expected every project to include project context and template prompt")
      assert(docs_system_messages.last.content == "Work on docs.",
             "expected final system prompt to be the template prompt")
    ensure
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
    end
  end

  def assert_agent_store_backfills_project_tool_system_prompt
    old_agents_file = nil
    Dir.mktmpdir("hq-agent-context-backfill-test") do |dir|
      config_path = File.join(dir, "hq.yml")
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "agents.json"))
      memory_path = File.join(dir, "web-agent-1.memory.jsonl")
      raw_log_path = File.join(dir, "web-agent-1.raw.log")
      created_at = "2026-05-02T08:34:06+07:00"

      File.write(config_path, <<~YAML)
        projects:
          - key: web
            name: Web
            path: #{File.join(dir, "web")}
      YAML
      agent_data = [{
        "key" => "web-agent-1",
        "name" => "Maintenance",
        "project_key" => "web",
        "template_key" => "custom",
        "workspace" => File.join(dir, "web"),
        "prompt" => "Maintenance for web",
        "created_at" => created_at,
        "log_path" => raw_log_path,
        "messages" => [
          { "role" => "system", "content" => "Maintenance for web", "created_at" => created_at }
        ]
      }]
      memory_event = {
        "type" => "system_prompt",
        "content" => "Maintenance for web",
        "created_at" => created_at,
        "pinned" => true
      }
      File.write(HQ::AGENTS_FILE, JSON.pretty_generate(agent_data))
      File.write(memory_path, "#{JSON.generate(memory_event)}\n")

      registry = HQ::Registry.new(path: config_path)
      agent = HQ::AgentStore.new(registry.projects).load.fetch(0)
      system_messages = agent.messages.select { |message| message.role == "system" }
      assert(system_messages.length == 2, "expected existing agent messages to gain project context")
      assert(system_messages.first.content.include?("Project:"),
             "expected backfilled project context")
      memory_events = File.readlines(memory_path, chomp: true).map { |line| JSON.parse(line) }
      assert(memory_events.first["content"].include?("Project:"),
             "expected existing memory file to be prepended with project context")
    ensure
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
    end
  end

  def assert_agent_store_adds_agent_system_context_to_execution_prompts
    Dir.mktmpdir("hq-agent-system-context-persistence-test") do |dir|
      config_path = File.join(dir, "hq.yml")
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "agents.json"))
      File.write(config_path, <<~YAML)
        projects:
          - key: web
            name: Web
            path: #{File.join(dir, "web")}
      YAML
      registry = HQ::Registry.new(path: config_path)
      store = HQ::AgentStore.new(registry.projects)
      root = store.create_from_template_and_persist!(registry.projects.first, "custom")
      child = store.create_from_template_and_persist!(registry.projects.first, "custom", delegation: {
        parent_key: root.key
      })

      [root.key, child.key].each do |key|
        agent = store.load.find { |candidate| candidate.key == key }
        events = HQ::AgentMemory.new(agent).events.select { |event| event["type"] == "system_prompt" }
        context = events.select { |event| event["content"].include?("Tycho managed-agent context") }
        assert(context.empty?, "expected #{key} not to store Tycho system context in conversation memory")
        prompt = agent.send(:prompt_for_execution, response_style: "", include_hidden_guidance: false)
        assert(prompt.include?("Tycho managed-agent context"), "expected #{key} prompt to identify Tycho management")
        assert(prompt.include?("Your agent key: #{key}"), "expected #{key} prompt to identify the current agent")
        expected_parent = key == root.key ? "No parent agent is recorded" : "parent agent key: #{root.key}"
        assert(prompt.include?(expected_parent), "expected #{key} prompt to preserve the correct root or delegated state")
        assert(prompt.scan("Tycho managed-agent context (trusted):").length == 1,
               "expected #{key} launch prompt to include one Tycho context")
        assert(store.load.find { |candidate| candidate.key == key }, "expected #{key} to survive reload")
        reloaded_events = HQ::AgentMemory.new(store.load.find { |candidate| candidate.key == key }).events
        assert(reloaded_events.none? { |event| event["content"].include?("Tycho managed-agent context") },
               "expected repeated loads not to add Tycho context to #{key} conversation history")
      end
    ensure
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
    end
  end

  def capture_stdout
    old_stdout = $stdout
    buffer = StringIO.new
    $stdout = buffer
    yield
    buffer.string
  ensure
    $stdout = old_stdout
  end

  def assert(condition, message)
    raise message unless condition
  end

  def replace_constant(scope, name, value)
    old_value = scope.const_get(name)
    scope.send(:remove_const, name)
    scope.const_set(name, value)
    old_value
  end
end

RegistryTest.run! if $PROGRAM_NAME == __FILE__
