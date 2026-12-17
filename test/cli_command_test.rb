# frozen_string_literal: true

require_relative "support/remote_fixture"
require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "socket"
require "stringio"
require "tmpdir"
require "yaml"

require_relative "../lib/hq/cli_command"
require_relative "../lib/hq/version"
require_relative "../lib/hq/domain/managed_agent"
require_relative "../lib/hq/domain/remote_cli_client"

module CLICommandTest
  ROOT = File.expand_path("..", __dir__)
  EXECUTABLE = File.join(ROOT, "bin", "tycho")

  module_function

  def run!
    assert_minimal_request_prompts_and_replies
    assert_fixture_waits_for_finalizer_process_exit
    assert_harness_list_catalogs
    assert_short_version_output
    assert_project_commands_manage_full_lifecycle
    assert_project_command_and_help_paths_do_not_create_projects
    assert_agent_queue_notice_and_read_outputs
    assert_local_parent_send_conversation_events
    assert_failed_claim_cli_inspection_and_discard
    assert_agent_pr_diff_cli_lifecycle
    assert_remote_server_commands_manage_full_agent_lifecycle
    assert_remote_client_reports_timeout_and_unsupported_operation
    assert_debug_claude_is_listed_in_usage
    assert_metrics_commands_are_listed_in_usage
    assert_doctor_claude_run_agent_uses_claude_defaults
    puts "cli_command_test: ok"
  end

  def assert_minimal_request_prompts_and_replies
    with_cli_agent_directory("hq-cli-minimal") do |dir|
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      config = File.join(dir, "hq.yml")
      prompts = File.join(dir, "prompts.yml")
      capture = File.join(dir, "prompts.jsonl")
      runner = File.join(dir, "fake-codex")
      File.write(config, { "projects" => [{ "key" => "demo", "name" => "Demo", "path" => workspace, "agent" => "codex" }] }.to_yaml)
      File.write(prompts, "{}\n")
      File.write(runner, <<~RUBY)
        #!#{RbConfig.ruby}
        require "json"
        prompt = STDIN.read
        # Keep the send older than the completed run continuation cutoff.
        sleep 1.1 if prompt.include?("SEND_REPLY")
        File.open(#{capture.inspect}, "a") { |file| file.puts(JSON.generate(prompt)) }
        if prompt.include?("HOLD_FOR_QUEUE")
          sleep 0.05 until File.exist?(#{File.join(dir, "release").inspect})
        end
        puts JSON.generate(type: "thread.started", thread_id: "019db38a-99ca-7109-9f26-be991d1a4708")
        puts JSON.generate(type: "item.completed", item: { type: "agent_message", text: JSON.generate(status: "success", summary: "Short reply.", summary_sections: nil, inquiry: nil, attachments: nil, memory_handoff: nil) })
        puts JSON.generate(type: "turn.completed", usage: {})
      RUBY
      FileUtils.chmod(0o755, runner)
      env = { "TYCHO_CONFIG_PATH" => config, "TYCHO_SYSTEM_PROMPTS_PATH" => prompts,
              "TYCHO_LOGS_ROOT" => File.join(dir, "logs"), "TYCHO_CODEX_BIN" => runner,
              "TYCHO_GITHUB_TOKEN" => nil, "TYCHO_REMOTE_TOKEN" => nil }
      route = []
      command = lambda do |*args|
        result = run_tycho(env, *args, *route, "--json")
        assert(result[:status].success?, "minimal CLI command failed: #{result}")
        JSON.parse(result[:stdout])
      end
      wait_reply = lambda do |key, count|
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 20
        loop do
          status = command.call("agent", "status", key)
          saved = JSON.parse(File.read(File.join(dir, "logs", "managed_agents.json"))).find { |agent| agent["key"] == key }
          if !status["running"] && status["run_count"].to_i >= count && saved["finished_at"] && saved.fetch("runs").length >= count
            assert(saved.dig("structured_result", "summary") == "Short reply.", "expected short structured reply: #{saved}")
            break
          end
          raise "minimal reply timed out: #{status}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          sleep 0.05
        end
      end
      check_prompt = lambda do |minimal, marker|
        actual = File.readlines(capture).map { |line| JSON.parse(line) }.last
        assert(actual.include?(marker), "expected actual harness input to contain request")
        guidance = HQ::ManagedPromptCatalog.render("run_output")
        assert(actual.include?(guidance) == !minimal, "expected request reporting mode: #{minimal}")
        assert(actual.include?("Tycho managed-agent context"), "expected managed context to remain")
      end
      scenarios = lambda do
        [false, true].each do |minimal|
          flags = minimal ? ["--minimal"] : []
          immediate = command.call("agent", "create", "demo", "IMMEDIATE_REPLY", *flags, "--run")
          wait_reply.call(immediate.fetch("key"), 1)
          check_prompt.call(minimal, "IMMEDIATE_REPLY")
          created = command.call("agent", "create", "demo", "CREATE_REPLY", *flags)
          key = created.fetch("key")
          focus_file = File.join(dir, "focus.json")
          sections = [{ "title" => "Keep this Focus", "items" => [] }]
          File.write(focus_file, JSON.generate(sections))
          focus = command.call("agent", "focus", key, "--file", focus_file, "--revision", "0")
          command.call("agent", "run", key)
          wait_reply.call(key, 1)
          check_prompt.call(minimal, "CREATE_REPLY")
          command.call("agent", "send", key, "SEND_REPLY", *flags)
          wait_reply.call(key, 2)
          check_prompt.call(minimal, "SEND_REPLY")
          command.call("agent", "run", key)
          wait_reply.call(key, 3)
          check_prompt.call(false, HQ::ManagedPromptCatalog.render("resume"))
          command.call("agent", "send", key, "NORMAL_REPLY")
          wait_reply.call(key, 4)
          check_prompt.call(false, "NORMAL_REPLY")
          command.call("agent", "send", key, "DELAY_REPLY", *flags, "--delay", "0")
          wait_reply.call(key, 5)
          check_prompt.call(minimal, "DELAY_REPLY")
          command.call("agent", "send", key, "HOLD_FOR_QUEUE")
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
          until File.readlines(capture).last.include?("HOLD_FOR_QUEUE")
            raise "harness did not start" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
            sleep 0.05
          end
          earlier_flags = minimal ? [] : ["--minimal"]
          command.call("agent", "send", key, "EARLIER_QUEUE_REPLY", *earlier_flags)
          command.call("agent", "send", key, "QUEUED_REPLY", *flags)
          File.write(File.join(dir, "release"), "go")
          wait_reply.call(key, 7)
          check_prompt.call(minimal, "QUEUED_REPLY")
          FileUtils.rm_f(File.join(dir, "release"))
          assert(command.call("agent", "focus", key) == focus, "expected all requests to preserve existing Focus")
        end
        parent = command.call("agent", "create", "demo", "PARENT_REPLY", "--run")
        wait_reply.call(parent.fetch("key"), 1)
        child = command.call("agent", "create", "demo", "DELEGATED_REPLY", "--minimal",
                             "--parent-agent", parent.fetch("key"), "--run")
        wait_reply.call(child.fetch("key"), 1)
        wait_reply.call(parent.fetch("key"), 2)
        saved = JSON.parse(File.read(File.join(dir, "logs", "managed_agents.json"))).find { |agent| agent["key"] == parent.fetch("key") }
        memory_path = HQ::LogPaths.derived_agent_log_path(saved.fetch("log_path"), "memory.jsonl")
        events = File.readlines(memory_path).map { |line| JSON.parse(line) }
        callback = events.find { |event| event.dig("metadata", "delegation_callback") }
        assert(callback && callback.fetch("content").include?("Short reply."), "expected short reply delivered to parent")
      end
      scenarios.call
      server_env = env.merge("TYCHO_REMOTE_TOKEN" => "minimal-fixture-token")
      with_remote_server(server_env, File.join(dir, "server.log")) do |port|
        local_config = File.join(dir, "local.yml")
        File.write(local_config, { "projects" => [], "remote_servers" => [{ "key" => "peer", "url" => "http://127.0.0.1:#{port}", "token_env" => "TYCHO_TEST_PEER_TOKEN" }] }.to_yaml)
        env = env.merge("TYCHO_CONFIG_PATH" => local_config, "TYCHO_TEST_PEER_TOKEN" => "minimal-fixture-token")
        route = ["--server", "peer"]
        scenarios.call
        [false, true].each do |minimal|
          deferred = command.call("agent", "create", "demo", "DEFERRED_BASE", "--run")
          key = deferred.fetch("key")
          wait_reply.call(key, 1)
          uri = URI("http://127.0.0.1:#{port}/agents/#{key}/messages")
          request = Net::HTTP::Post.new(uri)
          request["Authorization"] = "Bearer minimal-fixture-token"
          request["Content-Type"] = "application/json"
          request.body = JSON.generate(prompt: "DEFERRED_SEND_REPLY", start: false, minimal:)
          response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(request) }
          assert(response.is_a?(Net::HTTPSuccess), "expected deferred remote request: #{response.body}")
          command.call("agent", "run", key)
          wait_reply.call(key, 2)
          check_prompt.call(minimal, "DEFERRED_SEND_REPLY")
          command.call("agent", "run", key)
          wait_reply.call(key, 3)
          check_prompt.call(false, HQ::ManagedPromptCatalog.render("resume"))
        end
      end
      %w[create send].each do |action|
        help = run_tycho(env, "agent", action, "--help")
        assert((help[:stdout] + help[:stderr]).include?("--[no-]minimal"), "expected minimal in help")
      end
    end
  end

  def assert_fixture_waits_for_finalizer_process_exit
    ready_reader, ready_writer = IO.pipe
    release_reader, release_writer = IO.pipe
    done_reader, done_writer = IO.pipe
    fixture_ready = Queue.new
    thread = Thread.new do
      with_cli_agent_directory("hq-cli-finalizer-test") do |dir|
        script = <<~RUBY
          dir = ARGV.fetch(0)
          fork do
            File.write(File.join(dir, "run.status"), "0")
            IO.new(3).tap { |io| io.write("ready"); io.close }
            IO.new(4).read
            File.write(File.join(dir, "finalizer.log"), "finished")
            IO.new(5).write("done")
          end
        RUBY
        pid = Process.spawn(RbConfig.ruby, "-e", script, dir, pgroup: true,
                            3 => ready_writer, 4 => release_reader, 5 => done_writer,
                            out: File::NULL, err: File::NULL)
        @cli_agent_pids << pid
        Process.wait(pid)
        ready_writer.close
        release_reader.close
        done_writer.close
        assert(ready_reader.read(5) == "ready", "expected a finalizer with a terminal harness status")
        assert(File.read(File.join(dir, "run.status")) == "0", "expected the status before finalizer exit")
        fixture_ready << dir
      end
    end
    dir = fixture_ready.pop(timeout: 10)
    assert(dir, "expected the finalizer fixture to start")
    returned_before_exit = thread.join(0.1)
    assert(!returned_before_exit && File.directory?(dir),
           "fixture cleanup must wait for the finalizer even after the runner exits and status is terminal")
    release_writer.close
    assert(done_reader.read == "done", "expected the finalizer to write before fixture cleanup")
    thread.value
    assert(!File.exist?(dir), "expected fixture cleanup after all process groups exit")
  ensure
    release_writer&.close unless release_writer&.closed?
    thread&.join
    [ready_reader, ready_writer, release_reader, done_reader, done_writer].compact.each do |io|
      io.close unless io.closed?
    end
  end

  def assert_harness_list_catalogs
    Dir.mktmpdir("tycho-harness-list") do |dir|
      config = File.join(dir, "hq.yml")
      prompts = File.join(dir, "prompts.yml")
      marker = File.join(dir, "executed")
      tool = File.join(dir, "catalog-tool")
      File.write(tool, <<~RUBY)
        #!#{RbConfig.ruby}
        require "json"
        File.write(#{marker.inspect}, "called")
        puts({models: [{slug: "exact/model", supported_reasoning_levels: [{effort: "high"}, {effort: "low"}], default_reasoning_level: "high"}]}.to_json)
      RUBY
      FileUtils.chmod(0o755, tool)
      File.write(prompts, "{}\n")
      File.write(config, {
        "projects" => [],
        "custom_harnesses" => [{"key" => "private-codex", "adapter" => "codex", "execution_command" => ["env", "PRIVATE_TOKEN=secret-sentinel", tool]}],
        "harness_catalogs" => {"private-codex" => {"models" => ["Configured/Exact"], "reasoning_efforts" => ["turbo"]}}
      }.to_yaml)
      env = {"TYCHO_CONFIG_PATH" => config, "TYCHO_SYSTEM_PROMPTS_PATH" => prompts, "TYCHO_LOGS_ROOT" => File.join(dir, "logs"), "TYCHO_CODEX_BIN" => tool}
      result = run_tycho(env, "harness", "list", "--json")
      assert(result[:status].success?, "expected offline harness list: #{result}")
      payload = JSON.parse(result[:stdout])
      assert(payload["discovery"] == "offline", "expected offline default")
      assert(!File.exist?(marker), "offline list must not execute harnesses")
      assert(payload["harnesses"].map { |row| row["name"] } == %w[codex claude opencode pi agy dsh private-codex], "expected built-in and custom harnesses")
      custom = payload["harnesses"].last
      assert(custom["models"].map { |row| row["value"] } == ["Configured/Exact"], "expected exact configured model")
      assert(custom["reasoning_efforts"].include?("turbo"), "expected configured reasoning effort")
      assert(!result[:stdout].include?("secret-sentinel"), "must not expose execution environment")
      result = run_tycho(env, "harness", "list", "--harness", "private-codex", "--model", "exact/model", "--discover", "--json")
      assert(result[:status].success?, "expected local discovery: #{result}")
      model = JSON.parse(result[:stdout]).fetch("harnesses").first.fetch("models").first
      assert(model["reasoning_efforts"] == %w[low high], "expected model-specific levels")
      assert(model["default_reasoning_effort"] == "high" && model["reasoning_scope"] == "model", "expected model-specific default")
      assert(!result[:stdout].include?("secret-sentinel"), "discovery must not expose secrets")
      result = run_tycho(env, "harness", "list", "--harness", "claude", "--model", "claude-opus-5-5", "--json")
      model = JSON.parse(result[:stdout]).fetch("harnesses").first.fetch("models").first
      assert(model["default_reasoning_effort"].nil? && !model.key?("reasoning_efforts"), "Claude must not claim model-level support or defaults")
      text = run_tycho(env, "harness", "list", "--harness", "claude", "--model", "claude-opus-5-5")
      assert(text[:stdout].include?("claude-opus-5-5 | reasoning: unknown"), "expected useful text model output")
      assert(text[:stdout].include?("low, medium, high, xhigh, max"), "expected exact harness suggestions")
      help = run_tycho(env, "--help")
      assert((help[:stdout] + help[:stderr]).include?("harness list"), "expected discoverable command")
      help = run_tycho(env, "harness", "list", "--help")
      assert((help[:stdout] + help[:stderr]).include?("--[no-]discover"), "expected discovery help")
      result = run_tycho(env.merge("TYCHO_CODEX_BIN" => File.join(dir, "missing")), "harness", "list", "--harness", "codex", "--discover", "--json")
      assert(result[:status].success?, "expected missing executable to return a catalog with limits")
      missing = JSON.parse(result[:stdout]).fetch("harnesses").first
      assert(missing["models"].empty? && missing["catalog_source"] == "codex defaults", "expected explicit fallback catalog")
      [["--harness", "absent"], ["--model", "absent"], ["extra"]].each do |args|
        result = run_cli_probe(env, "harness", "list", *args, "--json", use_executable: args == ["extra"])
        assert(result.fetch(:exit_status) == 1, "expected invalid selection to fail: #{args}")
        assert(JSON.parse(result[:stdout])["error"], "expected JSON failure")
      end
    end
  end

  def assert_local_parent_send_conversation_events
    with_cli_agent_directory("hq-cli-parent-send-events") do |dir|
      workspace = File.join(dir, "workspace")
      logs_root = File.join(dir, "logs")
      parent_workspace = File.join(dir, "coordinator")
      FileUtils.mkdir_p([workspace, parent_workspace, File.join(logs_root, "agents")])
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")
      runner = File.join(dir, "fake-codex")
      File.write(config_path, <<~YAML)
        projects:
          - key: demo
            name: Demo
            path: #{workspace}
            agent: codex
            reasoning_effort: low
          - key: coordinator
            name: Coordinator
            path: #{parent_workspace}
            agent: codex
      YAML
      File.write(prompts_path, "{}\n")
      File.write(runner, "#!/bin/sh\nsleep 60\n")
      FileUtils.chmod(0o755, runner)
      env = {
        "TYCHO_CONFIG_PATH" => config_path,
        "TYCHO_SYSTEM_PROMPTS_PATH" => prompts_path,
        "TYCHO_LOGS_ROOT" => logs_root,
        "TYCHO_CODEX_BIN" => runner
      }

      help = run_tycho(env, "agent", "create", "--help")
      assert((help.fetch(:stdout) + help.fetch(:stderr)).include?("--reasoning-effort"),
             "expected agent create help to document the reasoning effort override")

      parent = JSON.parse(run_tycho(env, "agent", "create", "coordinator", "Coordinate", "--name", "Parent", "--run", "--json").fetch(:stdout))
      parent_run_id = JSON.parse(File.read(File.join(logs_root, "managed_agents.json"))).first.fetch("runs").last.fetch("run_id")
      child_result = run_tycho(env, "agent", "create", "demo", "Work", "--name", "Child",
                               "--parent-agent", parent.fetch("key"), "--json")
      assert(child_result.fetch(:status).success?, "expected child create: #{child_result}")
      child = JSON.parse(child_result.fetch(:stdout))
      assert(child.fetch("reasoning_effort") == "low",
             "expected an omitted effort to retain the project default")
      persisted_parent = JSON.parse(File.read(File.join(logs_root, "managed_agents.json"))).find { |item| item["key"] == parent["key"] }
      parent_agent = HQ::ManagedAgent.from_hash(
        HQ::QueueStore.new(path: File.join(logs_root, "queues.json")).hydrate(persisted_parent)
      )
      assert(HQ::AgentChatLog.new(parent_agent).chat_blocks.none? { |block| block.kind == :delegation_event },
             "expected real CLI create-only to add neither Created nor Started to Conversation")
      accepted_text = "Accepted line one\nAccepted line two"
      accepted = run_tycho(env, "agent", "send", child.fetch("key"), accepted_text, "--minimal",
                           "--parent-agent", parent.fetch("key"), "--json")
      assert(accepted.fetch(:status).success? && JSON.parse(accepted.fetch(:stdout)).fetch("running"),
             "expected local parent CLI send to accept and start an idle child")
      queued_text = "Queued line one\nQueued line two"
      queued = run_tycho(env, "agent", "send", child.fetch("key"), queued_text, "--minimal",
                         "--parent-agent", parent.fetch("key"), "--json")
      assert(queued.fetch(:status).success? && JSON.parse(queued.fetch(:stdout)).fetch("queued"),
             "expected local parent CLI send to report queued state for a running child")

      persisted_agents = JSON.parse(File.read(File.join(logs_root, "managed_agents.json")))
      parent_memory = HQ::LogPaths.derived_agent_log_path(
        persisted_agents.find { |agent| agent.fetch("key") == parent.fetch("key") }.fetch("log_path"), "memory.jsonl"
      )
      events = File.readlines(parent_memory, chomp: true).map { |line| JSON.parse(line) }
                   .select { |event| event.dig("metadata", "event") == "agent_message_sent" }
      assert(events.map { |event| [event.dig("metadata", "message"), event.dig("metadata", "delivery_status")] } ==
             [[accepted_text, "accepted"], [queued_text, "queued"]],
             "expected local parent sends to retain multiline accepted and queued Conversation evidence")

      other = JSON.parse(run_tycho(env, "agent", "create", "demo", "Other", "--name", "Other", "--json").fetch(:stdout))
      rejected = run_tycho(env, "agent", "send", child.fetch("key"), "Rejected", "--parent-agent", other.fetch("key"), "--json")
      assert(!rejected.fetch(:status).success?, "expected an unauthorized local parent CLI send to fail")
      persisted_other = JSON.parse(File.read(File.join(logs_root, "managed_agents.json"))).find do |agent|
        agent.fetch("key") == other.fetch("key")
      end
      other_memory = HQ::LogPaths.derived_agent_log_path(
        persisted_other.fetch("log_path"), "memory.jsonl"
      )
      rejected_events = File.readlines(other_memory, chomp: true).map { |line| JSON.parse(line) }
      assert(rejected_events.none? { |event| event.dig("metadata", "event") == "agent_message_sent" },
             "expected a rejected parent send to leave no misleading Conversation event")
      run_tycho(env, "agent", "stop", child.fetch("key"), "--json")
      immediate = run_tycho(env, "agent", "create", "demo", "Work", "--name", "Immediate child", "--run",
                            "--reasoning-effort", "HIGH",
                            "--parent-agent", parent.fetch("key"), "--json")
      assert(immediate.fetch(:status).success?, "expected delegated Create and Run: #{immediate}")
      immediate_payload = JSON.parse(immediate.fetch(:stdout))
      assert(immediate_payload.fetch("reasoning_effort") == "high",
             "expected local create JSON to report the selected effort")
      immediate_agent = JSON.parse(File.read(File.join(logs_root, "managed_agents.json"))).find do |agent|
        agent.fetch("key") == immediate_payload.fetch("key")
      end
      assert(immediate_agent.fetch("runs").last.fetch("command").match?(/model_reasoning_effort.*high/),
             "expected the selected local effort to reach the Codex launch")
      run_tycho(env, "agent", "stop", immediate_payload.fetch("key"), "--json")
      run_child = JSON.parse(run_tycho(env, "agent", "create", "demo", "Work", "--name", "Run child",
                                       "--parent-agent", parent.fetch("key"), "--json").fetch(:stdout))
      restarted = run_tycho(env, "agent", "run", run_child.fetch("key"), "--parent-agent", parent.fetch("key"), "--json")
      assert(restarted.fetch(:status).success?, "expected an explicit delegated start: #{restarted}")
      run_tycho(env, "agent", "stop", run_child.fetch("key"), "--json")
      run_tycho(env, "agent", "stop", child.fetch("key"), "--json")
      actions = File.readlines(parent_memory, chomp: true).map { |line| JSON.parse(line) }
                    .select { |event| event["type"] == "delegation_event" }
      assert(actions.all? { |event| event.dig("metadata", "parent_run_id") == parent_run_id },
             "expected create, send, and start events to use the active parent run")
      assert(actions.count { |event| event.dig("metadata", "event") == "agent_created" } == 3,
             "expected one event for each creation, without reattachment duplicates")
      assert(actions.count { |event| event.dig("metadata", "event") == "agent_started" } == 4,
             "expected actual starts from send, queue dispatch, Create and Run, and explicit run without duplicates")
      visible = HQ::AgentChatLog.new(parent_agent).chat_blocks.select { |block| block.kind == :delegation_event }
      assert(visible.none? { |block| block.metadata["event"] == "agent_created" } &&
             visible.count { |block| block.metadata["event"] == "agent_started" } == 4,
             "expected Conversation to show only actual starts while audit records keep creation attribution")
      # Read pending child reports so stopping the parent does not start another run.
      read = run_tycho(env, "queue", parent.fetch("key"), "--json")
      assert(read.fetch(:status).success?, "expected pending parent reports to be consumed: #{read}")
      stopped = run_tycho(env, "agent", "stop", parent.fetch("key"), "--json")
      assert(stopped.fetch(:status).success? && !JSON.parse(stopped.fetch(:stdout)).fetch("running"),
             "expected the parent to stop without dispatching another run")
    end
  end

  def assert_agent_pr_diff_cli_lifecycle
    Dir.mktmpdir("hq-cli-pr-diff-test") do |dir|
      workspace = File.join(dir, "workspace")
      logs_root = File.join(dir, "logs")
      FileUtils.mkdir_p([workspace, File.join(logs_root, "agents")])
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")
      File.write(config_path, <<~YAML)
        projects:
          - key: demo
            name: Demo
            path: #{workspace}
            agent: codex
      YAML
      File.write(prompts_path, "{}\n")
      agent = HQ::ManagedAgent.new(
        key: "pr-diff-cli-agent", name: "PR Diff CLI", project_key: "demo", template_key: "custom",
        workspace:, prompt: "Work", agent: "codex", log_path: File.join(logs_root, "agents", "pr-diff-cli-agent.raw.log")
      )
      File.write(File.join(logs_root, "managed_agents.json"), JSON.pretty_generate([agent.to_hash]))
      env = {
        "TYCHO_CONFIG_PATH" => config_path,
        "TYCHO_SYSTEM_PROMPTS_PATH" => prompts_path,
        "TYCHO_LOGS_ROOT" => logs_root
      }

      added = run_tycho(
        env, "agent", "pr-diff", "add", agent.key,
        "https://github.com/example/web/pull/123", "--json"
      )
      added_payload = JSON.parse(added.fetch(:stdout))
      assert(added.fetch(:status).success? && added_payload.dig("pull_request", "number") == 123,
             "expected the CLI to attach an exact GitHub PR URL")
      invalid = run_tycho(
        env, "agent", "pr-diff", "add", agent.key,
        "https://github.com/example/web/pull/123?diff=split"
      )
      assert(!invalid.fetch(:status).success? && invalid.fetch(:stderr).include?("exact GitHub pull request URL"),
             "expected the CLI to reject an inexact PR target")
      removed = run_tycho(
        env, "agent", "pr-diff", "remove", agent.key,
        added_payload.dig("pull_request", "id"), "--json"
      )
      assert(removed.fetch(:status).success? && JSON.parse(removed.fetch(:stdout))["action"] == "removed",
             "expected the CLI to remove an attached PR by stable ID")
      repeated = run_tycho(
        env, "agent", "pr-diff", "remove", agent.key,
        added_payload.dig("pull_request", "id")
      )
      assert(!repeated.fetch(:status).success? && repeated.fetch(:stderr).include?("not attached"),
             "expected repeated CLI removal to fail safely")

      archived_agent = HQ::ManagedAgent.new(
        key: "archived-pr-diff-cli-agent", name: "Archived PR Diff CLI", project_key: "demo", template_key: "custom",
        workspace:, prompt: "Done", agent: "codex", log_path: File.join(logs_root, "agents", "archived-pr-diff-cli-agent.raw.log")
      )
      archive_dir = File.join(logs_root, "agents", "archive", "20260930-120000-#{archived_agent.key}")
      FileUtils.mkdir_p(archive_dir)
      File.write(File.join(archive_dir, "agent_manifest.json"), JSON.pretty_generate(archived_agent.to_hash))

      {
        "unknown" => "missing-pr-diff-cli-agent",
        "archived" => archived_agent.key
      }.each do |state, key|
        {
          "add" => ["https://github.com/example/web/pull/456"],
          "remove" => ["https://github.com/example/web/pull/456"]
        }.each do |action, arguments|
          result = run_tycho(env, "agent", "pr-diff", action, key, *arguments, "--json")
          payload = JSON.parse(result.fetch(:stdout))
          assert(!result.fetch(:status).success? && result.fetch(:stderr).empty? &&
                 payload == { "ok" => false, "error" => "Unknown or archived agent: #{key}" },
                 "expected #{action} --json to return a structured error for an #{state} agent")
        end
      end
    end
  end

  def assert_short_version_output
    result = run_tycho({}, "-v")
    assert(result.fetch(:status).success? && result.fetch(:stdout) == "Tycho #{HQ::VERSION}\n" &&
           result.fetch(:stderr).empty?, "expected -v to print the Tycho version")
  end

  def assert_remote_server_commands_manage_full_agent_lifecycle
    with_cli_agent_directory("hq-cli-remote-test") do |dir|
      token = "remote-cli-test-token"
      target_dir = File.join(dir, "target")
      local_dir = File.join(dir, "local")
      workspace = File.join(target_dir, "workspace")
      FileUtils.mkdir_p([workspace, local_dir])
      fake_codex = File.join(dir, "fake-codex")
      File.write(fake_codex, <<~SH)
        #!/bin/sh
        sleep 60
      SH
      FileUtils.chmod(0o755, fake_codex)

      target_config = File.join(target_dir, "hq.yml")
      target_prompts = File.join(target_dir, "system_prompts.yml")
      target_schedules = File.join(target_dir, "schedules.yml")
      File.write(target_config, <<~YAML)
        projects:
          - key: demo
            name: Remote Demo
            path: #{workspace}
            agent: codex
            reasoning_effort: low
      YAML
      File.write(target_prompts, "{}\n")
      File.write(target_schedules, "schedules: []\n")

      local_config = File.join(local_dir, "hq.yml")
      local_prompts = File.join(local_dir, "system_prompts.yml")

      File.write(local_prompts, "{}\n")

      server_env = {
        "TYCHO_CONFIG_PATH" => target_config,
        "TYCHO_SYSTEM_PROMPTS_PATH" => target_prompts,
        "TYCHO_SCHEDULES_PATH" => target_schedules,
        "TYCHO_LOGS_ROOT" => File.join(target_dir, "logs"),
        "TYCHO_REMOTE_TOKEN" => token,
        "TYCHO_CODEX_BIN" => fake_codex
      }
      local_env = {
        "TYCHO_CONFIG_PATH" => local_config,
        "TYCHO_SYSTEM_PROMPTS_PATH" => local_prompts,
        "TYCHO_LOGS_ROOT" => File.join(local_dir, "logs"),
        "TYCHO_TEST_PEER_TOKEN" => token
      }

      with_remote_server(server_env, File.join(dir, "server.log")) do |port|
        File.write(local_config, <<~YAML)
          projects: []
          remote_servers:
            - key: peer
              name: Test Peer
              url: http://127.0.0.1:#{port}
              token_env: TYCHO_TEST_PEER_TOKEN
            - key: peer-inline
              name: Inline Test Peer
              url: http://127.0.0.1:#{port}
              token: #{token}
        YAML
        projects = run_tycho(local_env, "project", "list", "--server", "peer", "--json")
        assert(projects.fetch(:status).success?, "expected remote project list: #{projects.fetch(:stderr)}")
        assert(JSON.parse(projects.fetch(:stdout)).fetch(0).fetch("key") == "demo",
               "expected remote project list payload")
        missing_external = run_tycho(local_env.except("TYCHO_TEST_PEER_TOKEN"),
                                     "project", "list", "--server", "peer")
        assert(!missing_external.fetch(:status).success? &&
               missing_external.fetch(:stderr).include?("requires environment variable TYCHO_TEST_PEER_TOKEN"),
               "expected configured external credentials to fail without falling back")
        inline_auth = run_tycho(local_env.except("TYCHO_TEST_PEER_TOKEN"),
                                "project", "list", "--server", "peer-inline", "--json")
        assert(inline_auth.fetch(:status).success? &&
               !inline_auth.fetch(:stdout).include?(token) && !inline_auth.fetch(:stderr).include?(token),
               "expected inline token auth without credential output")
        assert(inline_auth.fetch(:stderr).include?("inline token") &&
               inline_auth.fetch(:stderr).include?("tycho server migrate peer-inline"),
               "expected the inline fallback to warn with its migration command")

        migrated = run_tycho(local_env, "server", "migrate", "peer-inline")
        credential_path = File.join(local_dir, "remote_credentials.json")
        migrated_config = YAML.safe_load_file(local_config)
        assert(migrated.fetch(:status).success? && File.stat(credential_path).mode & 0o777 == 0o600 &&
               !migrated_config.fetch("remote_servers").find { |item| item["key"] == "peer-inline" }.key?("token"),
               "expected migration to move the inline token into a private credential file")
        unverified = run_tycho(local_env, "server", "status", "peer-inline", "--json")
        assert(JSON.parse(unverified.fetch(:stdout)).fetch("state") == "unverified",
               "expected migrated credentials to start unverified")
        verified = run_tycho(local_env, "server", "verify", "peer-inline")
        assert(verified.fetch(:status).success?, "expected explicit credential verification: #{verified.fetch(:stderr)}")
        logged_out = run_tycho(local_env, "server", "logout", "peer-inline")
        assert(logged_out.fetch(:status).success? && logged_out.fetch(:stdout).include?("Removed stored credential"),
               "expected logout to remove only the stored credential")
        logged_in = run_tycho(local_env, "server", "login", "peer-inline", "--no-verify", stdin_data: "#{token}\n")
        assert(logged_in.fetch(:status).success? && !logged_in.fetch(:stdout).include?(token) &&
               !logged_in.fetch(:stderr).include?(token),
               "expected hidden-input login to save without printing the credential")
        run_tycho(local_env, "server", "verify", "peer-inline")

        project = run_tycho(local_env, "project", "show", "demo", "--server", "peer", "--json")
        assert(project.fetch(:status).success?, "expected remote project show: #{project.fetch(:stderr)}")
        assert(JSON.parse(project.fetch(:stdout)).fetch("name") == "Remote Demo",
               "expected normalized remote project detail")

        updated_project = run_tycho(local_env, "project", "update", "demo", "--name", "Renamed Remote Demo",
                                    "--server", "peer", "--json")
        assert(updated_project.fetch(:status).success? &&
               JSON.parse(updated_project.fetch(:stdout)).fetch("name") == "Renamed Remote Demo",
               "expected remote project update to use PATCH")
        rejected_project_create = run_tycho(local_env, "project", "create", "not-local", "--server", "peer", "--json")
        assert(!rejected_project_create.fetch(:status).success? && rejected_project_create.fetch(:stderr).empty? &&
               JSON.parse(rejected_project_create.fetch(:stdout)).fetch("ok") == false,
               "expected remote project create to fail as JSON without changing the local registry")

        doctor = run_tycho(local_env, "doctor", "--server", "peer")
        assert(doctor.fetch(:status).success? && doctor.fetch(:stdout).include?("Remote Tycho server peer: reachable"),
               "expected remote doctor human output to describe connectivity")
        schedule = run_tycho(local_env, "schedule", "create", "daily", "--name", "Daily", "--cron", "0 1 * * *",
                             "--timezone", "UTC", "--project-key", "demo", "--message", "Run", "--server", "peer", "--json")
        assert(schedule.fetch(:status).success? && JSON.parse(schedule.fetch(:stdout)).dig("schedule", "key") == "daily",
               "expected remote schedule create JSON")
        schedules = run_tycho(local_env, "schedule", "list", "--server", "peer")
        assert(schedules.fetch(:status).success? && schedules.fetch(:stdout).include?("daily") &&
               schedules.fetch(:stdout).include?("Daemon: stopped"),
               "expected remote schedule list to render populated schedules and daemon status")
        paused_schedule = run_tycho(local_env, "schedule", "pause", "daily", "--server", "peer")
        assert(paused_schedule.fetch(:status).success? && paused_schedule.fetch(:stdout) == "Paused daily.\n",
               "expected remote schedule pause human output")

        archived_schedule = run_tycho(local_env, "schedule", "archive", "daily", "--server", "peer", "--json")
        assert(archived_schedule.fetch(:status).success? &&
               JSON.parse(archived_schedule.fetch(:stdout)).dig("schedule", "archived"), "expected remote archive JSON")
        hidden = run_tycho(local_env, "schedule", "list", "--server", "peer", "--json")
        assert(JSON.parse(hidden.fetch(:stdout)).fetch("schedules").empty?, "expected remote default hiding")
        included = run_tycho(local_env, "schedule", "list", "--include-archived", "--server", "peer", "--json")
        assert(included.fetch(:status).success?, "expected remote inclusion request: #{included.fetch(:stderr)}")
        assert(JSON.parse(included.fetch(:stdout)).fetch("schedules").first.fetch("archived"), "expected remote inclusion")
        refused = run_tycho(local_env, "schedule", "run", "daily", "--server", "peer", "--json")
        assert(!refused.fetch(:status).success? && JSON.parse(refused.fetch(:stdout))["error"].include?("archived"),
               "expected remote archived execution refusal")

        created = run_tycho(local_env, "agent", "create", "demo", "Remote CLI lifecycle test",
                            "--name", "Remote CLI test", "--server", "peer", "--json")
        assert(created.fetch(:status).success?, "expected remote agent create: #{created.fetch(:stderr)}")
        agent_key = JSON.parse(created.fetch(:stdout)).fetch("key")
        assert(JSON.parse(created.fetch(:stdout)).fetch("reasoning_effort") == "low",
               "expected omitted remote effort to retain the project default")

        explicit_effort = run_tycho(local_env, "agent", "create", "demo", "Remote CLI reasoning effort",
                                    "--name", "Remote effort", "--reasoning-effort", "HIGH", "--run",
                                    "--server", "peer", "--json")
        explicit_effort_payload = JSON.parse(explicit_effort.fetch(:stdout))
        assert(explicit_effort.fetch(:status).success? && explicit_effort_payload.fetch("reasoning_effort") == "high",
               "expected remote create JSON to report the selected effort")
        remote_effort_agent = JSON.parse(File.read(File.join(target_dir, "logs", "managed_agents.json"))).find do |agent|
          agent.fetch("key") == explicit_effort_payload.fetch("key")
        end
        assert(remote_effort_agent.fetch("runs").last.fetch("command").match?(/model_reasoning_effort.*high/),
               "expected the selected remote effort to reach the Codex launch")
        run_tycho(local_env, "agent", "stop", explicit_effort_payload.fetch("key"), "--server", "peer", "--json")

        listed = run_tycho(local_env, "agent", "list", "demo", "--server", "peer", "--json")
        listed_payload = JSON.parse(listed.fetch(:stdout))
        assert(listed_payload.any? { |agent| agent["key"] == agent_key },
               "expected remote agent list to include created agent")
        expected_agent_keys = %w[agent archive_path archived delegation finished_at key last_exit_code last_run_at
                                 log_path model name pid project_key prompt reasoning_effort run_count running schedule_key started_at
                                 status workspace].sort
        assert(listed_payload.fetch(0).keys.sort == expected_agent_keys,
               "expected stable local/remote agent JSON fields")
        status = run_tycho(local_env, "agent", "status", agent_key, "--server", "peer", "--json")
        assert(JSON.parse(status.fetch(:stdout)).fetch("key") == agent_key,
               "expected remote agent status payload")

        started = run_tycho(local_env, "agent", "run", agent_key, "--server", "peer", "--json")
        assert(started.fetch(:status).success? && JSON.parse(started.fetch(:stdout)).fetch("running"),
               "expected remote agent run to start the target")
        queued_remote = run_tycho(local_env, "agent", "send", agent_key, "Queued remote input",
                                  "--server", "peer", "--json")
        assert(queued_remote.fetch(:status).success? && JSON.parse(queued_remote.fetch(:stdout)).fetch("queued"),
               "expected remote CLI send to queue while the target is running")
        remote_agent_env = local_env.merge("TYCHO_AGENT_KEY" => agent_key)
        remote_list = JSON.parse(run_tycho(remote_agent_env, "agent", "list", "--server", "peer", "--json")
                                 .fetch(:stdout))
        assert(remote_list.fetch("agents").any? { |item| item["key"] == agent_key } &&
               remote_list.dig("queue_notice", "pending_count") == 1,
               "expected remote structured list output to include the remote queue notice")
        remote_human_list = run_tycho(remote_agent_env, "agent", "list", "--server", "peer")
        assert(remote_human_list.fetch(:stdout).include?("Pending queue for #{agent_key}: 1 entry"),
               "expected remote human list output to include the remote queue notice")
        remote_status = JSON.parse(run_tycho(remote_agent_env, "agent", "status", agent_key,
                                             "--server", "peer", "--json").fetch(:stdout))
        assert(remote_status.dig("queue_notice", "pending_count") == 1,
               "expected remote structured status output to include the remote queue notice")
        remote_human_status = run_tycho(remote_agent_env, "agent", "status", agent_key, "--server", "peer")
        assert(remote_human_status.fetch(:stdout).include?("Pending queue for #{agent_key}: 1 entry"),
               "expected remote human status output to include the remote queue notice")
        remote_json_send = JSON.parse(run_tycho(remote_agent_env, "agent", "send", agent_key,
                                                "Remote JSON notice", "--server", "peer", "--json").fetch(:stdout))
        assert(remote_json_send.dig("queue_notice", "pending_count") == 2,
               "expected remote structured send output to include the remote queue notice")
        remote_human_send = run_tycho(remote_agent_env, "agent", "send", agent_key,
                                      "Remote human notice", "--server", "peer")
        assert(remote_human_send.fetch(:stdout).include?("Pending queue for #{agent_key}: 3 entries"),
               "expected remote human send output to include the remote queue notice")

        remote_config = HQ::RemoteServerConfig.new(
          key: "peer", name: "Test Peer", url: "http://127.0.0.1:#{port}", token:, token_env: ""
        )
        remote_client = HQ::RemoteCLIClient.new(remote_config)
        remote_client.request(
          "POST", "/agents/#{agent_key}/messages",
          body: {
            "prompt" => "Remote attachment JSON",
            "start" => true,
            "attachments" => [{
              "filename" => "remote-json.txt", "mime_type" => "text/plain",
              "content_base64" => ["remote JSON attachment"].pack("m0")
            }]
          }
        )
        read_remote = run_tycho(remote_agent_env, "queue", agent_key, "--server", "peer", "--json")
        assert(read_remote.fetch(:status).success?,
               "expected remote queue read to succeed: #{read_remote.fetch(:stderr)}")
        read_remote_payload = JSON.parse(read_remote.fetch(:stdout))
        assert(read_remote_payload.fetch("consumed_count") == 4 &&
               read_remote_payload.fetch("content").include?("TYCHO QUEUE WORK CONTRACT") &&
               read_remote_payload.dig("batch", "entries").map { |entry| entry["prompt"] } ==
               ["Queued remote input", "Remote JSON notice", "Remote human notice", "Remote attachment JSON"],
               "expected remote CLI queue read to open and return one canonical batch")
        remote_attachment = read_remote_payload.fetch("attachments").fetch(0)
        assert(remote_attachment.fetch("path").end_with?("/original.txt") &&
               remote_attachment.fetch("title") == "remote-json.txt" &&
               remote_attachment.fetch("mime_type") == "text/plain" &&
               remote_attachment.fetch("source") == "remote_upload",
               "expected remote structured reads to return attachment targets and metadata")
        remote_conversation = remote_client.request("GET", "/agents/#{agent_key}/conversation").fetch("conversation")
        remote_read_event = remote_conversation.find do |event|
          event.dig("metadata", "queue_read") == true &&
            event.dig("metadata", "attachments") == read_remote_payload.fetch("attachments")
        end
        assert(remote_read_event,
               "expected the Remote read response attachments to match the single Read queue event")
        remote_dispositions = read_remote_payload.dig("batch", "entries").map do |entry|
          { "entry_id" => entry.fetch("id"), "outcome" => "completed" }
        end
        remote_complete = run_tycho(
          remote_agent_env, "queue-work", "complete", agent_key,
          read_remote_payload.dig("batch", "batch_id"), "--dispositions-json", JSON.generate(remote_dispositions),
          "--server", "peer", "--json"
        )
        assert(remote_complete.fetch(:status).success? &&
               JSON.parse(remote_complete.fetch(:stdout)).dig("batch", "state") == "resolved",
               "expected Remote queue-work completion parity")

        remote_client.request(
          "POST", "/agents/#{agent_key}/messages",
          body: {
            "prompt" => "Remote attachment human",
            "start" => true,
            "attachments" => [{
              "filename" => "remote-human.txt", "mime_type" => "text/plain",
              "content_base64" => ["remote human attachment"].pack("m0")
            }]
          }
        )
        human_attachment_read = run_tycho(remote_agent_env, "queue", agent_key, "--server", "peer")
        assert(human_attachment_read.fetch(:stdout).include?("Attachments:") &&
               human_attachment_read.fetch(:stdout).include?("remote-human.txt") &&
               human_attachment_read.fetch(:stdout).include?("\"source\":\"remote_upload\""),
               "expected remote human reads to return attachment targets and metadata")
        human_open = JSON.parse(run_tycho(remote_agent_env, "queue", agent_key, "--server", "peer", "--json").fetch(:stdout))
        human_dispositions = human_open.dig("batch", "entries").map do |entry|
          { "entry_id" => entry.fetch("id"), "outcome" => "completed" }
        end
        run_tycho(remote_agent_env, "queue-work", "complete", agent_key,
                  human_open.dig("batch", "batch_id"), "--dispositions-json", JSON.generate(human_dispositions),
                  "--server", "peer", "--json")
        stopped = run_tycho(local_env, "agent", "stop", agent_key, "--server", "peer", "--json")
        assert(stopped.fetch(:status).success? && !JSON.parse(stopped.fetch(:stdout)).fetch("running"),
               "expected remote agent stop to stop the target")

        sent = run_tycho(local_env, "agent", "send", agent_key, "Continue remotely",
                         "--server", "peer", "--json")
        assert(sent.fetch(:status).success? && JSON.parse(sent.fetch(:stdout)).fetch("running"),
               "expected remote agent send to append and start")
        run_tycho(local_env, "agent", "stop", agent_key, "--server", "peer", "--json")

        parent = run_tycho(local_env, "agent", "create", "demo", "Coordinate children",
                           "--name", "CLI parent", "--server", "peer", "--json")
        parent_key = JSON.parse(parent.fetch(:stdout)).fetch("key")
        delegated = run_tycho(local_env, "agent", "create", "demo", "Delegated work",
                              "--parent-agent", parent_key, "--server", "peer", "--json")
        delegated_payload = JSON.parse(delegated.fetch(:stdout))
        assert(delegated.fetch(:status).success? &&
               delegated_payload.dig("delegation", "parent", "agent_key") == parent_key &&
               delegated_payload.dig("delegation", "parent", "connected") == true,
               "expected remote CLI creation to attach a server-local parent")
        delayed_remote = run_tycho(
          local_env, "agent", "send", delegated_payload.fetch("key"), "Parent continuation",
          "--delay", "75", "--parent-agent", parent_key, "--server", "peer", "--json"
        )
        delayed_remote_payload = JSON.parse(delayed_remote.fetch(:stdout))
        assert(delayed_remote.fetch(:status).success? && delayed_remote_payload["queued"] &&
               delayed_remote_payload.dig("queue_entry", "source") == "parent" &&
               Time.parse(delayed_remote_payload.dig("queue_entry", "not_before")) -
                 Time.parse(delayed_remote_payload.dig("queue_entry", "accepted_at")) == 75,
               "expected remote delayed output to match local timing and parent authorship")
        parent_status = run_tycho(local_env, "agent", "status", parent_key, "--server", "peer", "--json")
        assert(JSON.parse(parent_status.fetch(:stdout)).dig("delegation", "children", 0, "agent_key") ==
               delegated_payload.fetch("key"), "expected parent CLI JSON to list delegated children")
        rejected_self = run_tycho(local_env, "agent", "run", parent_key,
                                  "--parent-agent", parent_key, "--server", "peer")
        assert(!rejected_self.fetch(:status).success?, "expected CLI self-parent rejection")

        archived = run_tycho(local_env, "agent", "archive", agent_key, "--server", "peer", "--json")
        assert(archived.fetch(:status).success? && JSON.parse(archived.fetch(:stdout)).fetch("archived"),
               "expected remote agent archive")

        archived_status = run_tycho(local_env, "agent", "status", agent_key, "--server", "peer", "--json")
        assert(archived_status.fetch(:status).success?, "expected archived remote agent history to remain addressable")
        archived_list = run_tycho(local_env, "agent", "list", "--archived", "--server", "peer", "--json")
        archived_list_payload = JSON.parse(archived_list.fetch(:stdout))
        assert(archived_list.fetch(:status).success? && archived_list_payload.one? &&
               archived_list_payload.fetch(0).fetch("key") == agent_key &&
               archived_list_payload.fetch(0).fetch("archived") &&
               !archived_list_payload.fetch(0).fetch("archived_at").to_s.empty?,
               "expected remote CLI archived-agent discovery")
        local_archived_list = run_tycho(server_env, "agent", "list", "--archived", "--json")
        assert(local_archived_list.fetch(:status).success? &&
               JSON.parse(local_archived_list.fetch(:stdout)).any? { |item| item["key"] == agent_key && item["archived"] },
               "expected local CLI archived-agent discovery")
        local_archived_run = run_tycho(server_env, "agent", "run", agent_key)
        assert(!local_archived_run.fetch(:status).success? && local_archived_run.fetch(:stderr).include?("read-only"),
               "expected local CLI mutations to identify archived agents")
        conflicting_list = run_tycho(local_env, "agent", "list", "--archived", "--include-archived",
                                     "--server", "peer")
        assert(!conflicting_list.fetch(:status).success? && conflicting_list.fetch(:stderr).include?("either"),
               "expected conflicting archive list flags to fail clearly")
        active_list = JSON.parse(run_tycho(local_env, "agent", "list", "--server", "peer", "--json").fetch(:stdout))
        assert(active_list.none? { |item| item["key"] == agent_key },
               "expected the default agent list to remain active-only")
        combined_list = JSON.parse(run_tycho(local_env, "agent", "list", "--include-archived",
                                             "--server", "peer", "--json").fetch(:stdout))
        assert(combined_list.any? { |item| item["key"] == agent_key && item["archived"] } &&
               combined_list.any? { |item| item["key"] == parent_key && !item["archived"] },
               "expected remote CLI combined active and archived discovery")
        unknown = run_tycho(local_env, "agent", "list", "--server", "unknown")
        assert(!unknown.fetch(:status).success? && unknown.fetch(:stderr).include?("Unknown remote server: unknown"),
               "expected a clear unknown-server error")
        bad_auth = run_tycho(local_env.merge("TYCHO_TEST_PEER_TOKEN" => "wrong"),
                             "agent", "list", "--server", "peer")
        assert(!bad_auth.fetch(:status).success? && bad_auth.fetch(:stderr).include?("authentication failed") &&
               !bad_auth.fetch(:stderr).include?("wrong"),
               "expected an auth error without credentials")
        rejected = run_tycho(local_env, "server", "status", "peer", "--json")
        assert(JSON.parse(rejected.fetch(:stdout)).fetch("state") == "rejected",
               "expected rejected external credentials to remain visible as metadata")
        recovered = run_tycho(local_env, "server", "verify", "peer")
        assert(recovered.fetch(:status).success?, "expected explicit verification to recover rejected credentials")
        external_logout = run_tycho(local_env, "server", "logout", "peer")
        assert(external_logout.fetch(:stdout).include?("External source TYCHO_TEST_PEER_TOKEN is still active") &&
               !external_logout.fetch(:stdout).include?(token),
               "expected logout to report but never modify or print the external source")
      end

      unreachable = run_tycho(local_env, "agent", "list", "--server", "peer")
      assert(!unreachable.fetch(:status).success? && unreachable.fetch(:stderr).include?("is unreachable"),
             "expected a clear unreachable-server error")
    end
  end

  def assert_metrics_commands_are_listed_in_usage
    output = StringIO.new
    status = HQ::CLICommand.usage(nil, err: output)
    text = output.string

    assert(status.zero?, "expected metrics help rendering to succeed")
    assert(text.include?("metrics query") && text.include?("metrics backfill"),
           "expected metrics query and backfill in CLI usage")
  end

  def assert_remote_client_reports_timeout_and_unsupported_operation
    server = TCPServer.new("127.0.0.1", 0)
    port = server.addr.fetch(1)
    config = HQ::RemoteServerConfig.new(key: "slow", name: "Slow", url: "http://127.0.0.1:#{port}", token: "", token_env: "")
    thread = Thread.new do
      socket = server.accept
      sleep 0.2
      socket.close
    end
    client = HQ::RemoteCLIClient.new(config, open_timeout: 0.05, read_timeout: 0.05)
    begin
      client.request("GET", "/agents")
      raise "expected remote timeout"
    rescue HQ::RemoteCLIClient::Error => e
      assert(e.kind == :timeout && e.message.include?("timed out"), "expected a typed timeout error")
    ensure
      thread.join
      server.close
    end

    begin
      client.request("TRACE", "/agents")
      raise "expected unsupported remote operation"
    rescue HQ::RemoteCLIClient::Error => e
      assert(e.kind == :unsupported && e.message.include?("Unsupported remote operation"),
             "expected a typed unsupported-operation error")
    end


    token = "must-not-appear"
    error_server = TCPServer.new("127.0.0.1", 0)
    error_port = error_server.addr.fetch(1)
    error_thread = Thread.new do
      socket = error_server.accept
      while (line = socket.gets)
        break if line == "\r\n"
      end
      body = JSON.generate(error: "upstream echoed #{token}")
      socket.write("HTTP/1.1 500 Internal Server Error\r\nContent-Type: application/json\r\n" \
                   "Content-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
      socket.close
    end
    secret_config = HQ::RemoteServerConfig.new(
      key: "error",
      name: "Error",
      url: "http://127.0.0.1:#{error_port}",
      token: token,
      token_env: ""
    )
    begin
      HQ::RemoteCLIClient.new(secret_config).request("GET", "/agents")
      raise "expected remote API error"
    rescue HQ::RemoteCLIClient::Error => e
      assert(!e.message.include?(token) && e.message.include?("[REDACTED]"),
             "expected remote API errors to redact credentials")
    ensure
      error_thread.join
      error_server.close
    end
    end

  def assert_project_commands_manage_full_lifecycle
    Dir.mktmpdir("hq-cli-project-test") do |dir|
      workspace = File.join(dir, "workspace")
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")
      logs_root = File.join(dir, "logs")
      schedules_path = File.join(dir, "schedules.yml")
      FileUtils.mkdir_p(workspace)
      File.write(config_path, <<~YAML)
        custom_harnesses:
          - key: custom
            adapter: claude
            execution_command: custom-claude --stream-json
        projects: []
      YAML
      File.write(prompts_path, "{}\n")
      File.write(schedules_path, "schedules: []\n")
      env = {
        "TYCHO_CONFIG_PATH" => config_path,
        "TYCHO_SYSTEM_PROMPTS_PATH" => prompts_path,
        "TYCHO_LOGS_ROOT" => logs_root,
        "TYCHO_SCHEDULES_PATH" => schedules_path
      }

      created = run_tycho(env, "project", "create", "demo", "--path", workspace, "--name", "Demo Project",
                          "--group", "Core", "--harness", "custom", "--model", "gpt-test",
                          "--reasoning-effort", "high", "--response-style", "disabled",
                          "--pr-url", "https://github.com/example/demo/pull/7", "--hidden", "true", "--json")
      assert(created.fetch(:status).success?, "expected explicit project creation to succeed: #{created.fetch(:stderr)}")
      created_payload = JSON.parse(created.fetch(:stdout))
      assert(created_payload["key"] == "demo", "expected created project key")
      assert(created_payload["path"] == workspace, "expected created project path")
      assert(created_payload["harness"] == "custom", "expected created project harness")
      assert(created_payload["response_style"] == false, "expected disabled response style")
      assert(created_payload["hidden"] == true, "expected hidden project override")

      shown = run_tycho(env, "project", "show", "demo", "--json")
      assert(shown.fetch(:status).success?, "expected project show to succeed: #{shown.fetch(:stderr)}")
      shown_payload = JSON.parse(shown.fetch(:stdout))
      assert(shown_payload["model"] == "gpt-test", "expected project show to expose model")
      assert(shown_payload["pr_url"].end_with?("/pull/7"), "expected project show to expose PR URL")

      no_update = run_tycho(env, "project", "update", "demo", "--json")
      assert(!no_update.fetch(:status).success? && no_update.fetch(:stderr).empty? &&
             JSON.parse(no_update.fetch(:stdout)).fetch("error") == "No fields to update",
             "expected project update JSON failures to remain machine-readable")

      updated = run_tycho(env, "project", "update", "demo", "--name", "Demo Updated", "--group=",
                          "--model=", "--reasoning-effort", "low", "--response-style", "default",
                          "--pr-url=", "--hidden", "inherit", "--json")
      assert(updated.fetch(:status).success?, "expected project update to succeed: #{updated.fetch(:stderr)}")
      updated_payload = JSON.parse(updated.fetch(:stdout))
      assert(updated_payload["name"] == "Demo Updated", "expected updated project name")
      assert(updated_payload["group"].nil?, "expected project group to clear")
      assert(updated_payload["model"].nil?, "expected project model to clear")
      assert(updated_payload["reasoning_effort"] == "low", "expected project effort to update")
      assert(updated_payload["response_style"].nil?, "expected response style to return to global default")
      assert(updated_payload["pr_url"].nil?, "expected PR URL to clear")
      assert(updated_payload["hidden_override"].nil?, "expected visibility to inherit")

      updated_harness = run_tycho(env, "project", "update", "demo", "--harness", "custom", "--json")
      assert(updated_harness.fetch(:status).success?,
             "expected project update to accept the configured custom harness: #{updated_harness.fetch(:stderr)}")
      assert(JSON.parse(updated_harness.fetch(:stdout))["harness"] == "custom",
             "expected project update to retain the configured custom harness")

      registry_before_unsupported_harness = File.binread(config_path)
      unsupported_harness = run_tycho(env, "project", "update", "demo", "--harness", "unsupported", "--json")
      assert(!unsupported_harness.fetch(:status).success?, "expected project update to reject an unsupported harness")
      assert(JSON.parse(unsupported_harness.fetch(:stdout)).fetch("error").include?("Unsupported harness \"unsupported\""),
             "expected unsupported project harness error to name the rejected harness")
      assert_registry_unchanged(config_path, registry_before_unsupported_harness, "unsupported project harness")

      explicit = run_tycho(env, "project", "create", "explicit", "--path", workspace, "--json")
      assert(explicit.fetch(:status).success?, "expected explicit project create to succeed: #{explicit.fetch(:stderr)}")
      assert(JSON.parse(explicit.fetch(:stdout))["key"] == "explicit", "expected explicit project create key")
      assert(JSON.parse(explicit.fetch(:stdout))["harness"] == "codex",
             "expected project create without --harness to retain the built-in default")
      agent_created = run_tycho(env, "agent", "create", "explicit", "Check this project")
      assert(agent_created.fetch(:status).success?, "expected project fixture agent creation to succeed")
      agent_key = JSON.parse(File.read(File.join(logs_root, "managed_agents.json"))).fetch(0).fetch("key")
      explicit_archived = run_tycho(env, "project", "archive", "explicit", "--json")
      assert(explicit_archived.fetch(:status).success?,
             "expected project archive with agents to succeed: #{explicit_archived.fetch(:stderr)}")
      assert(JSON.parse(explicit_archived.fetch(:stdout)).fetch("archived_agent_keys") == [agent_key],
             "expected project archive to include managed agents")
      assert(JSON.parse(File.read(File.join(logs_root, "managed_agents.json"))).empty?,
             "expected project archive to remove managed agents from active state")

      archived = run_tycho(env, "project", "archive", "demo", "--json")
      assert(archived.fetch(:status).success?, "expected project archive to succeed: #{archived.fetch(:stderr)}")
      archived_payload = JSON.parse(archived.fetch(:stdout))
      assert(archived_payload.dig("project", "key") == "demo", "expected archived project payload")
      active = YAML.safe_load_file(config_path, aliases: true).fetch("projects")
      archived_config = YAML.safe_load_file(File.join(dir, "hq.archived.yml"), aliases: true).fetch("projects")
      assert(active.none? { |project| project["key"] == "demo" }, "expected archived project to leave active config")
      assert(archived_config.any? { |project| project["key"] == "demo" }, "expected archived project config")

      missing = run_tycho(env, "project", "show", "demo", "--json")
      assert(!missing.fetch(:status).success?, "expected archived project to be absent from project show")
      assert(missing.fetch(:stderr).empty? && JSON.parse(missing.fetch(:stdout)).fetch("error") == "Unknown project: demo",
             "expected clear JSON missing-project error")
    end
  end

  def assert_agent_queue_notice_and_read_outputs
    Dir.mktmpdir("hq-cli-queue-test") do |dir|
      workspace = File.join(dir, "workspace")
      logs_root = File.join(dir, "logs")
      agent_logs = File.join(logs_root, "agents")
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")
      FileUtils.mkdir_p([workspace, agent_logs])
      File.write(config_path, <<~YAML)
        projects:
          - key: demo
            name: Demo
            path: #{workspace}
            agent: codex
      YAML
      File.write(prompts_path, "{}\n")
      pid = Process.spawn(RbConfig.ruby, "-e", "sleep 60", pgroup: true, out: File::NULL, err: File::NULL)
      now = Time.now
      agent = HQ::ManagedAgent.new(
        key: "queue-cli-agent", name: "Queue CLI", project_key: "demo", template_key: "custom",
        workspace:, prompt: "Work", agent: "codex", pid:, started_at: now,
        runs: [HQ::ManagedAgent::AgentRun.new(started_at: now, status: "running",
                                              log_path: File.join(agent_logs, "queue-cli.raw.log"))],
        log_path: File.join(agent_logs, "queue-cli.raw.log")
      )
      attachment_path = File.join(workspace, "queue-cli.txt")
      File.write(attachment_path, "CLI attachment")
      expected_attachments = [
        { "type" => "link", "title" => "Review", "url" => "https://example.test/cli-review",
          "description" => "Delegated CLI target", "source" => "delegate" },
        { "type" => "file", "title" => "CLI note", "path" => attachment_path,
          "mime_type" => "text/plain", "description" => "Delegated CLI file", "source" => "delegate" },
        { "type" => "link", "title" => "Review", "url" => "https://example.test/cli-review",
          "description" => "User CLI target", "source" => "user" },
        { "type" => "file", "title" => "CLI note", "path" => attachment_path,
          "mime_type" => "text/plain", "description" => "User CLI context", "source" => "user" }
      ]
      agent.enqueue_prompt!(prompt: "Delegated CLI result", source: "delegation_callback",
                            attachments: [expected_attachments.fetch(0), expected_attachments.fetch(0).dup,
                                          expected_attachments.fetch(1), expected_attachments.fetch(1).dup])
      agent.enqueue_prompt!(prompt: "User CLI follow-up", source: "user",
                            attachments: [expected_attachments.fetch(2), expected_attachments.fetch(2).dup,
                                          expected_attachments.fetch(3), expected_attachments.fetch(3).dup])
      File.write(File.join(logs_root, "managed_agents.json"), JSON.pretty_generate([agent.to_hash]))
      env = {
        "TYCHO_CONFIG_PATH" => config_path,
        "TYCHO_SYSTEM_PROMPTS_PATH" => prompts_path,
        "TYCHO_LOGS_ROOT" => logs_root,
        "TYCHO_AGENT_KEY" => agent.key
      }

      json_status = run_tycho(env, "agent", "status", agent.key, "--json")
      notice = JSON.parse(json_status.fetch(:stdout)).fetch("queue_notice")
      assert(notice == {
               "agent_key" => agent.key,
               "pending_count" => 2,
               "delegated_reply_count" => 1,
               "user_prompt_count" => 1,
               "read_command" => "tycho queue #{agent.key}"
             }, "expected additive structured queue notice counts")

      json_list = run_tycho(env, "agent", "list", "--json")
      list_payload = JSON.parse(json_list.fetch(:stdout))
      assert(list_payload.fetch("agents").any? { |item| item["key"] == agent.key } &&
             list_payload.fetch("queue_notice") == notice,
             "expected local structured agent list output to include the queue notice envelope")

      human_list = run_tycho(env, "agent", "list")
      assert(human_list.fetch(:stdout).include?(agent.key) &&
             human_list.fetch(:stdout).include?("Pending queue for #{agent.key}: 2 entries"),
             "expected local human agent list output to include the queue notice")

      human_status = run_tycho(env, "agent", "status", agent.key)
      assert(human_status.fetch(:stdout).include?("Pending queue for #{agent.key}: 2 entries (1 delegated, 1 user).") &&
             human_status.fetch(:stdout).include?("Run `tycho queue #{agent.key}` to open or inspect the durable batch."),
             "expected compatible human queue notice output")

      read = run_tycho(env, "queue", agent.key, "--json")
      payload = JSON.parse(read.fetch(:stdout))
      assert(read.fetch(:status).success? && payload.fetch("consumed_count") == 2 &&
             payload.fetch("delegated_reply_count") == 1 && payload.fetch("user_prompt_count") == 1 &&
             payload.fetch("content").include?("TYCHO QUEUE WORK CONTRACT") &&
             payload.dig("batch", "entries").map { |entry| entry["prompt"] } ==
             ["Delegated CLI result", "User CLI follow-up"] &&
             payload.dig("batch", "required_actions", 0, "prompt") == "User CLI follow-up" &&
             payload.fetch("entries").map { |entry| entry.values_at("source", "state") } ==
             [["delegation_callback", "in_progress"], ["user", "in_progress"]] &&
             payload.fetch("attachments").map { |attachment| attachment["description"] } ==
             ["Delegated CLI target", "Delegated CLI file", "User CLI target", "User CLI context"],
             "expected structured queue read output to return one mixed batch with complete attachments")

      completion_json = JSON.generate([
        { "entry_id" => payload.dig("batch", "entries", 0, "id"), "outcome" => "incorporated" },
        { "entry_id" => payload.dig("batch", "entries", 1, "id"), "outcome" => "completed" }
      ])
      completed = run_tycho(env, "queue-work", "complete", agent.key, payload.dig("batch", "batch_id"),
                            "--dispositions-json", completion_json, "--json")
      assert(completed.fetch(:status).success? && JSON.parse(completed.fetch(:stdout)).dig("batch", "state") == "resolved",
             "expected local queue-work completion to resolve the canonical batch")

      persisted_path = File.join(logs_root, "managed_agents.json")
      queues = HQ::QueueStore.new(path: File.join(logs_root, "queues.json"))
      persisted = JSON.parse(File.read(persisted_path)).map { |attrs| HQ::ManagedAgent.from_hash(queues.hydrate(attrs)) }
      persisted_agent = persisted.find { |candidate| candidate.key == agent.key }
      persisted_agent.enqueue_prompt!(
        prompt: "Human attachment read", source: "user",
        attachments: [{ "type" => "link", "title" => "Human target",
                        "url" => "https://example.test/human", "description" => "Human metadata" }]
      )
      File.write(persisted_path, JSON.pretty_generate(persisted.map(&:to_hash)))
      json_send = run_tycho(env, "agent", "send", agent.key, "JSON queued prompt", "--json")
      assert(JSON.parse(json_send.fetch(:stdout)).dig("queue_notice", "pending_count") == 2,
             "expected local structured send output to include the queue notice")
      requeued = run_tycho(env, "agent", "send", agent.key, "Human queue read")
      assert(requeued.fetch(:status).success? && requeued.fetch(:stdout).include?("Pending queue for #{agent.key}: 3 entries"),
             "expected local human send output to surface the queue notice")
      human_read = run_tycho(env, "queue", agent.key)
      assert(human_read.fetch(:status).success? &&
             human_read.fetch(:stdout).include?("Read queue for #{agent.key}: 3 entries (0 delegated, 3 user)") &&
             human_read.fetch(:stdout).include?("REQUIRED") &&
             human_read.fetch(:stdout).include?("Human queue read") &&
             human_read.fetch(:stdout).include?("Attachments:") &&
             human_read.fetch(:stdout).include?("https://example.test/human") &&
             human_read.fetch(:stdout).include?("\"description\":\"Human metadata\""),
             "expected local human queue reads to return attachment targets and metadata")

      repeated = run_tycho(env, "queue", agent.key, "--json")
      repeated_payload = JSON.parse(repeated.fetch(:stdout))
      assert(repeated.fetch(:status).success? && repeated_payload["idempotent"] == true &&
             repeated_payload.dig("batch", "state") == "in_progress",
             "expected repeated reads to return the same open batch without consuming it")

      delayed_json = run_tycho(env, "agent", "send", agent.key, "Continue later", "--delay", "90", "--json")
      delayed_payload = JSON.parse(delayed_json.fetch(:stdout))
      accepted = Time.parse(delayed_payload.dig("queue_entry", "accepted_at"))
      due = Time.parse(delayed_payload.dig("queue_entry", "not_before"))
      assert(delayed_json.fetch(:status).success? && delayed_payload["queued"] && due - accepted == 90 &&
             delayed_payload.dig("queue_entry", "source") == "internal_continuation",
             "expected local delayed JSON output to expose exact timing and self-continuation authorship")
      delayed_human = run_tycho(env, "agent", "send", agent.key, "Continue much later", "--delay", "120")
      assert(delayed_human.fetch(:status).success? &&
             delayed_human.fetch(:stdout).include?("Message scheduled for #{agent.key} at ") &&
             delayed_human.fetch(:stdout).include?("durable now"),
             "expected local delayed human output to describe durable scheduling")
    ensure
      if pid
        Process.kill("TERM", -pid)
        Process.wait(pid)
      end
    end
  end

  def assert_failed_claim_cli_inspection_and_discard
    Dir.mktmpdir("hq-cli-failed-queue-test") do |dir|
      workspace = File.join(dir, "workspace")
      logs_root = File.join(dir, "logs")
      FileUtils.mkdir_p([workspace, File.join(logs_root, "agents")])
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")
      File.write(config_path, <<~YAML)
        projects:
          - key: demo
            name: Demo
            path: #{workspace}
            agent: codex
      YAML
      File.write(prompts_path, "{}\n")
      now = Time.now
      agent = HQ::ManagedAgent.new(
        key: "failed-queue-cli-agent", name: "Failed Queue CLI", project_key: "demo", template_key: "custom",
        workspace:, prompt: "Work", agent: "codex", started_at: now, finished_at: now, last_exit_code: 0,
        runs: [HQ::ManagedAgent::AgentRun.new(started_at: now, finished_at: now, exit_code: 0,
                                              status: "success", log_path: File.join(logs_root, "agent.raw.log"))],
        log_path: File.join(logs_root, "agent.raw.log")
      )
      agent.enqueue_prompt!(prompt: "failed CLI work", id: "failed-cli-entry", source: "user")
      agent.claim_pending_prompts!
      agent.prepare_prompt_queue_claim!
      agent.fail_prompt_queue_dispatch!("simulated CLI dispatch failure")
      File.write(File.join(logs_root, "managed_agents.json"), JSON.pretty_generate([agent.to_hash]))
      env = {
        "TYCHO_CONFIG_PATH" => config_path,
        "TYCHO_SYSTEM_PROMPTS_PATH" => prompts_path,
        "TYCHO_LOGS_ROOT" => logs_root
      }

      read = run_tycho(env, "queue", agent.key, "--json")
      read_payload = JSON.parse(read.fetch(:stdout))
      assert(read.fetch(:status).success? && read_payload.fetch("idempotent") &&
             read_payload.fetch("entries").map { |entry| entry["id"] } == ["failed-cli-entry"],
             "expected tycho queue to inspect a failed claimed batch")

      discarded = run_tycho(
        env, "queue-work", "discard", agent.key, "--reason", "operator cancelled stale work", "--json"
      )
      discarded_payload = JSON.parse(discarded.fetch(:stdout))
      assert(discarded.fetch(:status).success? && discarded_payload.fetch("discarded") &&
             discarded_payload.dig("batch", "state") == "resolved" &&
             discarded_payload.dig("batch", "dispositions", "failed-cli-entry", "reason") ==
               "operator cancelled stale work",
             "expected queue-work discard to resolve an allowed failed claim with an inspectable reason")

      persisted_path = File.join(logs_root, "managed_agents.json")
      queues = HQ::QueueStore.new(path: File.join(logs_root, "queues.json"))
      persisted = JSON.parse(File.read(persisted_path)).map { |attrs| HQ::ManagedAgent.from_hash(queues.hydrate(attrs)) }
      persisted_agent = persisted.find { |candidate| candidate.key == agent.key }
      persisted_agent.enqueue_prompt!(prompt: "remove through CLI", id: "cli-remove-1")
      persisted_agent.enqueue_prompt!(prompt: "keep through CLI", id: "cli-remove-2")
      File.write(persisted_path, JSON.pretty_generate(persisted.map(&:to_hash)))

      stale_process = run_tycho(
        env, "queue-work", "process", agent.key, "--entry-ids", "cli-remove-1",
        "--expected-entry-ids", "cli-remove-1,missing", "--json"
      )
      stale_payload = JSON.parse(stale_process.fetch(:stdout))
      assert(!stale_process.fetch(:status).success? && stale_payload.fetch("status") == "stale" &&
             stale_payload.fetch("processed_entry_ids").empty?,
             "expected the queue-work process CLI to return a nonzero stale no-op")

      removed = run_tycho(
        env, "queue-work", "remove", agent.key, "--entry-ids", "cli-remove-1",
        "--expected-entry-ids", "cli-remove-1,cli-remove-2", "--reason", "CLI confirmed one removal", "--json"
      )
      removed_payload = JSON.parse(removed.fetch(:stdout))
      assert(removed.fetch(:status).success? && removed_payload.fetch("status") == "removed" &&
             removed_payload.fetch("removed_entry_ids") == ["cli-remove-1"] &&
             removed_payload.fetch("current_entry_ids") == ["cli-remove-2"],
             "expected the queue-work remove CLI to act on stable IDs and report the remaining snapshot")
    end
  end

  def assert_project_command_and_help_paths_do_not_create_projects
    Dir.mktmpdir("hq-cli-project-command-test") do |dir|
      workspace = File.join(dir, "workspace")
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")
      initial_registry = "projects: []\n"
      FileUtils.mkdir_p(workspace)
      File.write(config_path, initial_registry)
      File.write(prompts_path, "{}\n")
      env = {
        "TYCHO_CONFIG_PATH" => config_path,
        "TYCHO_SYSTEM_PROMPTS_PATH" => prompts_path,
        "TYCHO_LOGS_ROOT" => File.join(dir, "logs")
      }

      %w[--help -h].each do |help_flag|
        root_help = run_cli_probe(env, "project", help_flag, use_executable: help_flag == "--help")
        assert_successful_help(root_help, "project #{help_flag}", "Create a project")
        assert_registry_unchanged(config_path, initial_registry, "project #{help_flag}")
      end

      %w[create list show update archive].each do |command|
        %w[--help -h].each do |help_flag|
          result = run_cli_probe(env, "project", command, help_flag)
          assert_successful_help(result, "project #{command} #{help_flag}", "tycho project #{command}")
          assert_registry_unchanged(config_path, initial_registry, "project #{command} #{help_flag}")
        end
      end

      missing_command = run_cli_probe(env, "project", use_executable: true)
      assert_failed_command(missing_command, "project", status: 64, error: "Missing project command")
      assert(missing_command.fetch(:stderr).include?("tycho project create <project-key> [options]"),
             "expected project usage to advertise explicit creation")
      assert_registry_unchanged(config_path, initial_registry, "project")

      help = run_cli_probe(env, "project", "help")
      assert_failed_command(help, "project help", status: 1, error: "Unexpected argument for tycho project: help")
      assert_registry_unchanged(config_path, initial_registry, "project help")

      list = run_tycho(env, "project", "list")
      assert(list.fetch(:status).success?, "expected project list to succeed: #{list.fetch(:stderr)}")
      assert(list.fetch(:stdout) == "No projects found.\n", "expected empty project list on stdout")
      assert(list.fetch(:stderr).empty?, "expected project list stderr to be empty")
      assert_registry_unchanged(config_path, initial_registry, "project list")

      %w[show update archive].each do |command|
        result = run_cli_probe(env, "project", command)
        assert_failed_command(result, "project #{command}", status: 1)
        assert_registry_unchanged(config_path, initial_registry, "project #{command}")
      end

      shorthand = run_cli_probe(env, "project", "demo", "--path", workspace)
      assert_failed_command(shorthand, "project demo", status: 1, error: 'ERROR: "tycho project" was called with arguments')
      assert_registry_unchanged(config_path, initial_registry, "project demo")

      missing_key = run_cli_probe(env, "project", "create")
      assert_failed_command(missing_key, "project create", status: 1)
      assert_registry_unchanged(config_path, initial_registry, "project create")

      malformed_commands = [
        ["project", "create", "demo", "extra"],
        ["project", "list", "extra"],
        ["project", "list", "--unknown-option"],
        ["project", "--path", workspace]
      ]
      malformed_commands.each do |args|
        result = run_cli_probe(env, *args)
        command = args.join(" ")
        assert_failed_command(result, command, status: 1)
        assert_registry_unchanged(config_path, initial_registry, command)
      end

      explicit = run_tycho(env, "project", "create", "demo", "--path", workspace,
                           "--agent", "codex", "--json")
      assert(explicit.fetch(:status).success?, "expected project create to remain intentional and clear: #{explicit.fetch(:stderr)}")
      assert(explicit.fetch(:stderr).empty?, "expected explicit project create stderr to be empty")
      explicit_payload = JSON.parse(explicit.fetch(:stdout))
      assert(explicit_payload.fetch("key") == "demo", "expected explicit project create key")
      assert(explicit_payload.fetch("harness") == "codex", "expected --agent alias to set the harness")
      assert(YAML.safe_load_file(config_path, aliases: true).fetch("projects").map { |project| project.fetch("key") } == ["demo"],
             "expected only explicit project creation to mutate the registry")

      created_registry = File.binread(config_path)
      malformed_existing_commands = [
        ["project", "show", "demo", "extra"],
        ["project", "update", "demo", "extra", "--name", "Mutated"],
        ["project", "archive", "demo", "extra"]
      ]
      malformed_existing_commands.each do |args|
        result = run_cli_probe(env, *args)
        command = args.join(" ")
        assert_failed_command(result, command, status: 1, error: "Unexpected argument for tycho project")
        assert_registry_unchanged(config_path, created_registry, command)
      end

      shown = run_tycho(env, "project", "show", "demo", "--json")
      assert(shown.fetch(:status).success?, "expected project show to remain functional: #{shown.fetch(:stderr)}")
      assert(JSON.parse(shown.fetch(:stdout)).fetch("key") == "demo", "expected project show payload")
    end
  end

  def run_cli_probe(env, *args, use_executable: false)
    if use_executable
      result = run_tycho(env, *args)
      return result.merge(exit_status: result.fetch(:status).exitstatus)
    end

    original_stdout, original_stderr, original_program = $stdout, $stderr, $PROGRAM_NAME
    original_harnesses = HQ.custom_harnesses.values
    out, err = StringIO.new, StringIO.new
    with_env(env) do
      $stdout, $stderr, $PROGRAM_NAME = out, err, EXECUTABLE
      status = HQ::CLICommand.run(args, executable: EXECUTABLE)
      { stdout: out.string, stderr: err.string, exit_status: status }
    ensure
      $stdout, $stderr, $PROGRAM_NAME = original_stdout, original_stderr, original_program
      HQ.custom_harnesses = original_harnesses
    end
  end

  def assert_successful_help(result, command, expected_usage)
    assert(result.fetch(:exit_status) == 0, "expected #{command} help to succeed: #{result.fetch(:stderr)}")
    assert(result.fetch(:stdout).include?(expected_usage), "expected #{command} help on stdout")
    assert(!result.fetch(:stdout).include?("tycho project PROJECT_KEY"),
           "expected #{command} help not to advertise shorthand creation")
    assert(result.fetch(:stderr).empty?, "expected #{command} help stderr to be empty")
  end

  def assert_failed_command(result, command, status:, error: nil)
    assert(result.fetch(:exit_status) == status,
           "expected #{command} to exit #{status}, got #{result.fetch(:exit_status)}: #{result.fetch(:stderr)}")
    assert(result.fetch(:stdout).empty?, "expected #{command} stdout to be empty")
    assert(!result.fetch(:stderr).empty?, "expected #{command} to explain the failure on stderr")
    assert(result.fetch(:stderr).include?(error), "expected #{command} stderr to include #{error.inspect}") if error
  end

  def assert_registry_unchanged(config_path, initial_registry, command)
    assert(File.binread(config_path) == initial_registry, "expected #{command} not to mutate the project registry")
  end

  def assert_debug_claude_is_listed_in_usage
    err = StringIO.new
    HQ::CLICommand.usage(nil, err: err)

    assert(err.string.include?("tycho debug claude [--run-agent]"),
           "expected usage to list the Claude debug command")
  end

  def assert_doctor_claude_run_agent_uses_claude_defaults
    Dir.mktmpdir("hq-cli-debug-claude-test") do |dir|
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")
      logs_dir = File.join(dir, "logs")
      agents_file = File.join(logs_dir, "managed_agents.json")
      agent_logs_dir = File.join(logs_dir, "agents")
      FileUtils.mkdir_p(agent_logs_dir)
      File.write(config_path, <<~YAML)
        projects:
          - key: tycho
            name: Tycho
            path: #{dir}
            agent: codex
            model: gpt-5.1-codex-max
            reasoning_effort: high
      YAML
      File.write(prompts_path, <<~YAML)
        custom: Base prompt
      YAML

      with_env("TYCHO_CONFIG_PATH" => config_path, "TYCHO_SYSTEM_PROMPTS_PATH" => prompts_path) do
        with_constant(HQ, :AGENTS_FILE, agents_file) do
          with_constant(HQ, :AGENT_LOGS_DIR, agent_logs_dir) do
            with_stubbed_agent_start do |started_agents|
              out = StringIO.new
              err = StringIO.new
              code = HQ::CLICommand.doctor(%w[--claude --run-agent], out:, err:)
              saved = JSON.parse(File.read(agents_file)).fetch(0)
              started = started_agents.fetch(0)

              assert(code == 0, "expected debug Claude managed-agent diagnostic to succeed: #{err.string}")
              assert(err.string.empty?, "expected no stderr output")
              assert(out.string.include?("Tycho Claude managed-agent diagnostic"),
                     "expected managed-agent diagnostic header")
              assert(started.agent == "claude", "expected diagnostic to force the Claude harness")
              assert(started.model.nil?, "expected diagnostic to leave Claude model unset")
              assert(started.reasoning_effort.nil?, "expected diagnostic to leave Claude effort unset")
              assert(saved["agent"] == "claude", "expected persisted diagnostic agent to use Claude")
              assert(!saved.key?("model"), "expected persisted diagnostic agent to omit model override")
              assert(!saved.key?("reasoning_effort"), "expected persisted diagnostic agent to omit effort override")
            end
          end
        end
      end
    end
  end

  def with_stubbed_agent_start
    started_agents = []
    original_start = HQ::ManagedAgent.instance_method(:start!)
    original_poll = HQ::ManagedAgent.instance_method(:poll!)
    original_running = HQ::ManagedAgent.instance_method(:running?)
    HQ::ManagedAgent.define_method(:start!) do
      started_agents << self
      @started_at = Time.now
      @finished_at = @started_at
      @pid = 12_345
      @last_exit_code = 0
      @summary = "OK"
      @runs << HQ::ManagedAgent::AgentRun.new(
        started_at: @started_at,
        finished_at: @finished_at,
        exit_code: 0,
        status: "succeeded",
        log_path: @log_path,
        command: "claude --print"
      )
      true
    end
    HQ::ManagedAgent.define_method(:poll!) { nil }
    HQ::ManagedAgent.define_method(:running?) { false }
    yield started_agents
  ensure
    HQ::ManagedAgent.define_method(:start!, original_start) if original_start
    HQ::ManagedAgent.define_method(:poll!, original_poll) if original_poll
    HQ::ManagedAgent.define_method(:running?, original_running) if original_running
  end

  def run_tycho(env, *args, stdin_data: "")
    env = { "TYCHO_AGENT_KEY" => nil }.merge(env)
    stdout, stderr, status = Open3.capture3(env, RbConfig.ruby, EXECUTABLE, *args,
                                            chdir: ROOT, stdin_data: stdin_data)
    if @cli_agent_pids
      payload = JSON.parse(stdout) rescue nil
      @cli_agent_pids << payload["pid"] if payload.is_a?(Hash) && payload["pid"].is_a?(Integer)
    end
    { stdout: stdout, stderr: stderr, status: status }
  end

  def with_cli_agent_directory(prefix)
    Dir.mktmpdir(prefix) do |dir|
      previous_pids = @cli_agent_pids
      @cli_agent_pids = []
      begin
        yield dir
      ensure
        # A terminal status describes the harness. The runner can still be
        # executing `agent finalize`, which writes into this directory.
        @cli_agent_pids.uniq.each { |pid| signal_cli_agent_group(pid, "TERM") } if $!
        wait_for_cli_agent_processes(@cli_agent_pids)
        @cli_agent_pids = previous_pids
      end
    end
  end

  def cli_agent_group_alive?(pid)
    Process.kill(0, -pid)
    true
  rescue Errno::ESRCH
    false
  rescue Errno::EPERM
    true
  end

  def signal_cli_agent_group(pid, signal)
    Process.kill(signal, -pid)
  rescue Errno::ESRCH
    nil
  end

  def wait_for_cli_agent_processes(pids, timeout: 10)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      remaining = pids.uniq.select { |pid| cli_agent_group_alive?(pid) }
      return if remaining.empty?

      if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        remaining.each { |pid| signal_cli_agent_group(pid, "KILL") }
        raise "CLI agent process groups did not exit before fixture cleanup: #{remaining.join(", ")}"
      end
      IO.select(nil, nil, nil, 0.01)
    end
  end

  def with_remote_server(env, log_path)
    log = File.open(log_path, "w")
    pid = Process.spawn(
      RemoteFixture.executable_env(env),
      RbConfig.ruby,
      EXECUTABLE,
      "serve",
      "--host",
      "127.0.0.1",
      chdir: ROOT,
      out: log,
      err: log
    )
    yield RemoteFixture.listening_port(log_path)
  ensure
    if pid
      begin
        Process.kill("TERM", pid)
        Process.wait(pid)
      rescue Errno::ESRCH, Errno::ECHILD
        nil
      end
    end
    log&.close
  end

  def with_env(values)
    previous = values.each_with_object({}) { |(key, _), memo| memo[key] = ENV.key?(key) ? ENV[key] : :__unset__ }
    values.each { |key, value| ENV[key] = value }
    yield
  ensure
    previous.each do |key, value|
      value == :__unset__ ? ENV.delete(key) : ENV[key] = value
    end
  end

  def with_constant(scope, name, value)
    old_value = scope.const_get(name)
    scope.send(:remove_const, name)
    scope.const_set(name, value)
    yield
  ensure
    scope.send(:remove_const, name)
    scope.const_set(name, old_value)
  end

  def assert(condition, message)
    raise message unless condition
  end
end

CLICommandTest.run! if $PROGRAM_NAME == __FILE__
