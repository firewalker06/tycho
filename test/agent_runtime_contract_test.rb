# frozen_string_literal: true

require "json"
require "time"
require "tmpdir"
require_relative "../lib/hq/domain/managed_agent"

module AgentRuntimeContractTest
  module_function

  def run!
    assert_structured_result_overrides_fallback_summary_and_status
    assert_structured_result_persists_attachments
    assert_composed_prompt_includes_compact_tool_summaries_from_memory
    assert_agent_chat_log_projects_from_memory_without_raw_log
    assert_codex_failed_run_error_appears_in_chat_log
    assert_failed_run_summary_from_memory_appears_in_chat_log
    assert_custom_claude_harness_builds_configured_command
    assert_claude_schema_is_compact_json
    assert_claude_resume_uses_incremental_prompt
    assert_codex_session_id_is_captured_from_log
    assert_failed_claude_run_does_not_reuse_previous_structured_result
    assert_codex_agent_message_unwraps_structured_payload
    assert_agent_session_id_persists
    puts "agent_runtime_contract_test: ok"
  end

  def assert(condition, message)
    raise message unless condition
  end

  def assert_structured_result_overrides_fallback_summary_and_status
    run = HQ::ManagedAgent::AgentRun.new(
      started_at: Time.parse("2026-04-05 17:55:00"),
      finished_at: Time.parse("2026-04-05 17:56:00"),
      exit_code: 0,
      status: "succeeded"
    )
    agent = HQ::ManagedAgent.new(
      key: "structured-agent-test",
      name: "structured agent",
      project_key: "warehouse",
      template_key: "custom",
      workspace: "/Users/example/Code/warehouse",
      prompt: "Test",
      runs: [run],
      last_exit_code: 0,
      finished_at: Time.parse("2026-04-05 17:56:00")
    )
    agent.structured_result = { "status" => "partial", "summary" => "structured summary" }
    agent.summary = "structured summary"

    assert(agent.last_result_label == "partial", "expected structured status to override fallback result label")
    assert(agent.last_summary == "structured summary", "expected structured summary to override fallback summary")
  end

  def assert_structured_result_persists_attachments
    Dir.mktmpdir do |dir|
      started_at = Time.parse("2026-04-06 10:00:00")
      finished_at = Time.parse("2026-04-06 10:01:00")
      log_path = File.join(dir, "attachment-agent.raw.log")
      structured_output = {
        "status" => "success",
        "summary" => "Created review artifacts.",
        "inquiry" => nil,
        "attachments" => [
          {
            "kind" => "pr",
            "title" => "PR #1234: bugfixing some log",
            "url" => "https://github.com/example/app/pull/1234",
            "description" => "Generated implementation PR."
          },
          {
            "kind" => "markdown",
            "title" => "Plan for attachment feature",
            "url" => File.join(dir, "attachments-plan.md"),
            "description" => nil
          },
          {
            "kind" => "photo",
            "title" => "Infographic for a plan",
            "url" => File.join(dir, "plan.png"),
            "description" => ""
          }
        ]
      }
      File.write(File.join(dir, "attachments-plan.md"), "# Plan\n")
      File.binwrite(File.join(dir, "plan.png"), "png")
      File.write(log_path, [
        "=== [#{started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ===",
        "workspace=#{dir}",
        "prompt=Test attachments",
        JSON.generate("type" => "result", "structured_output" => structured_output)
      ].join("\n"))

      agent = HQ::ManagedAgent.new(
        key: "attachment-agent",
        name: "attachment agent",
        project_key: "warehouse",
        template_key: "custom",
        workspace: dir,
        prompt: "Test attachments",
        agent: "claude",
        log_path: log_path,
        created_at: started_at - 1,
        started_at: started_at,
        last_exit_code: 0,
        runs: [
          HQ::ManagedAgent::AgentRun.new(
            started_at: started_at,
            status: "running",
            log_path: log_path
          )
        ]
      )
      agent.instance_variable_set(:@finished_at, finished_at)
      agent.instance_variable_set(:@last_exit_code, 0)

      agent.send(:finalize_latest_run!)

      attachments = agent.attachments
      assert(attachments.map { |item| item["type"] } == %w[file file link],
             "expected attachment types to normalize for compact rendering, got #{attachments.inspect}")
      assert(attachments.map { |item| item["kind"] } == %w[image document link],
             "expected attachment kinds to normalize for compact rendering, got #{attachments.inspect}")
      assert(attachments.map { |item| item["title"] } == [
        "Infographic for a plan",
        "Plan for attachment feature",
        "PR #1234: bugfixing some log"
      ], "expected compact attachments to render newest first")
      assert(attachments.map { |item| item["title"] }.include?("PR #1234: bugfixing some log"),
             "expected PR attachment title to persist")
      assert(File.exist?(agent.attachments_path), "expected attachments to persist outside rebuildable memory")
      memory_events = HQ::AgentMemory.new(agent).events
      assert(memory_events.any? { |event| event["type"] == "attachment" },
             "expected finalized run to write attachment events to memory")
      run_summary = memory_events.reverse.find { |event| event["type"] == "run_summary" }
      assert(run_summary&.dig("metadata", "attachments").is_a?(Array),
             "expected run summary metadata to keep structured attachments")

      HQ::AgentChatLog.new(agent).rebuild_memory_from_raw_log!
      rebuilt_attachments = agent.attachments
      assert(rebuilt_attachments.map { |item| item["title"] }.include?("PR #1234: bugfixing some log"),
             "expected attachments to survive memory rebuilds")
      rebuilt_events = HQ::AgentMemory.new(agent).events
      assert(rebuilt_events.any? { |event| event["type"] == "attachment" },
             "expected memory rebuild to restore attachment events from durable attachments")
    end
  end

  def assert_composed_prompt_includes_compact_tool_summaries_from_memory
    Dir.mktmpdir do |dir|
      started_at = Time.parse("2026-04-13 09:15:00")
      finished_at = Time.parse("2026-04-13 09:16:00")
      log_path = File.join(dir, "agent.raw.log")

      assistant_event = {
        "type" => "assistant",
        "message" => {
          "role" => "assistant",
          "content" => [
            {
              "type" => "tool_use",
              "id" => "toolu_check_login",
              "name" => "Bash",
              "input" => {
                "description" => "Check login page",
                "command" => 'curl -s -o /dev/null -w "%{http_code}" http://localhost:3000/login'
              }
            }
          ]
        }
      }
      message_event = {
        "type" => "item.completed",
        "item" => {
          "type" => "agent_message",
          "text" => "I checked the login page and it returned 200."
        }
      }
      result_event = {
        "type" => "result",
        "structured_output" => {
          "status" => "success",
          "summary" => "Checked login page successfully."
        }
      }

      File.write(log_path, [
        "=== [#{started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ===",
        "workspace=#{dir}",
        "prompt=SYSTEM:",
        "Inspect the app.",
        "USER:",
        "Please verify the login page.",
        "",
        JSON.generate(assistant_event),
        JSON.generate(message_event),
        JSON.generate(result_event)
      ].join("\n"))

      agent = HQ::ManagedAgent.new(
        key: "memory-prompt-agent",
        name: "memory prompt",
        project_key: "warehouse",
        template_key: "custom",
        workspace: dir,
        prompt: "Inspect the app.",
        agent: "claude",
        log_path: log_path,
        created_at: Time.parse("2026-04-13 09:14:00"),
        started_at: started_at,
        last_exit_code: 0,
        runs: [
          HQ::ManagedAgent::AgentRun.new(
            started_at: started_at,
            status: "running",
            log_path: log_path
          )
        ],
        messages: [
          HQ::ManagedAgent::AgentMessage.new(role: "system", content: "Inspect the app.",
                                             created_at: Time.parse("2026-04-13 09:14:00")),
          HQ::ManagedAgent::AgentMessage.new(role: "user", content: "Please verify the login page.",
                                             created_at: started_at)
        ]
      )

      agent.instance_variable_set(:@finished_at, finished_at)
      agent.instance_variable_set(:@last_exit_code, 0)
      agent.send(:finalize_latest_run!)

      prompt = agent.send(:composed_prompt)
      assert(File.exist?(agent.memory_path), "expected finalized runs to persist canonical memory")
      assert(prompt.include?("tool: Bash: Check login page"),
             "expected prompt assembly to include the compact Bash tool summary")
      assert(prompt.include?("ASSISTANT:\nI checked the login page and it returned 200."),
             "expected prompt assembly to carry forward the assistant reply from memory")
    end
  end

  def assert_agent_chat_log_projects_from_memory_without_raw_log
    Dir.mktmpdir do |dir|
      started_at = Time.parse("2026-04-13 10:00:00")
      finished_at = Time.parse("2026-04-13 10:01:00")
      log_path = File.join(dir, "agent.raw.log")

      assistant_event = {
        "type" => "assistant",
        "message" => {
          "role" => "assistant",
          "content" => [
            {
              "type" => "tool_use",
              "id" => "toolu_repo_search",
              "name" => "Bash",
              "input" => {
                "description" => "Search for login route",
                "command" => "rg -n \"login\" config routes app"
              }
            }
          ]
        }
      }
      message_event = {
        "type" => "item.completed",
        "item" => {
          "type" => "agent_message",
          "text" => "I found the login route in config/routes.rb."
        }
      }
      result_event = {
        "type" => "result",
        "structured_output" => {
          "status" => "success",
          "summary" => "Found the login route."
        }
      }

      File.write(log_path, [
        "=== [#{started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ===",
        "workspace=#{dir}",
        "prompt=SYSTEM:",
        "Inspect the app.",
        "USER:",
        "Where is the login route?",
        "",
        JSON.generate(assistant_event),
        JSON.generate(message_event),
        JSON.generate(result_event)
      ].join("\n"))

      agent = HQ::ManagedAgent.new(
        key: "memory-chat-log-agent",
        name: "memory chat log",
        project_key: "warehouse",
        template_key: "custom",
        workspace: dir,
        prompt: "Inspect the app.",
        agent: "claude",
        log_path: log_path,
        created_at: Time.parse("2026-04-13 09:59:00"),
        started_at: started_at,
        last_exit_code: 0,
        runs: [
          HQ::ManagedAgent::AgentRun.new(
            started_at: started_at,
            status: "running",
            log_path: log_path
          )
        ],
        messages: [
          HQ::ManagedAgent::AgentMessage.new(role: "system", content: "Inspect the app.",
                                             created_at: Time.parse("2026-04-13 09:59:00")),
          HQ::ManagedAgent::AgentMessage.new(role: "user", content: "Where is the login route?", created_at: started_at)
        ]
      )

      agent.instance_variable_set(:@finished_at, finished_at)
      agent.instance_variable_set(:@last_exit_code, 0)
      agent.send(:finalize_latest_run!)
      File.delete(log_path)

      chat_log = HQ::AgentChatLog.new(agent)
      chat_log.ensure_generated

      conversation = File.read(agent.conversation_log_path)
      system = File.read(agent.system_log_path)

      assert(conversation.include?("Where is the login route?"),
             "expected conversation log to be projected from memory")
      assert(conversation.include?("I found the login route in config/routes.rb."),
             "expected assistant reply to survive without raw.log")
      assert(system.include?("Search for login route"),
             "expected system log to project tool summaries from memory")
      assert(system.include?("Found the login route."),
             "expected system log to include run summary entries from memory")

      blocks = chat_log.chat_blocks
      tool_blocks = blocks.select { |b| b.kind == :tool_call }
      assert(tool_blocks.any? { |b| b.tool_name == "Bash" && b.content.include?("Search for login route") },
             "expected chat blocks to expand compact tool summaries from memory")
      messages = blocks.select { |b| b.kind == :message }
      assert(messages.any? { |b| b.role == "user" && b.content.include?("Where is the login route?") },
             "expected chat blocks to include user message from memory")
      assert(messages.any? { |b| b.role == "assistant" && b.content.include?("I found the login route") },
             "expected chat blocks to include assistant message from memory")
    end
  end

  def assert_codex_failed_run_error_appears_in_chat_log
    lines = [
      "workspace=/tmp/blog",
      "prompt=All looks good. Publish this draft",
      "",
      JSON.generate("type" => "thread.started", "thread_id" => "thread-1"),
      JSON.generate("type" => "turn.started"),
      JSON.generate(
        "type" => "error",
        "message" => "You've hit your usage limit. Try again at 2:01 PM."
      ),
      JSON.generate(
        "type" => "turn.failed",
        "error" => {
          "message" => "You've hit your usage limit. Try again at 2:01 PM."
        }
      )
    ]

    conversation, system = HQ::Parser.parse_run(lines, agent_type: "codex")
    blocks = HQ::Parser.compose_chat_blocks(conversation, system)

    user_messages = blocks.select { |b| b.kind == :message && b.role == "user" }
    summaries = blocks.select { |b| b.kind == :summary }.map(&:content)

    assert(user_messages.any? { |b| b.content.include?("All looks good. Publish this draft") },
           "expected one-line codex prompt header to appear as a user chat message")
    assert(summaries.any? { |content| content.include?("usage limit") },
           "expected codex error event to appear in chat summaries")
  end

  def assert_failed_run_summary_from_memory_appears_in_chat_log
    Dir.mktmpdir do |dir|
      log_path = File.join(dir, "agent.raw.log")
      File.write(log_path, "")

      agent = HQ::ManagedAgent.new(
        key: "failed-memory-chat-agent",
        name: "failed memory chat",
        project_key: "warehouse",
        template_key: "custom",
        workspace: dir,
        prompt: "SYSTEM:\nManage the blog.",
        agent: "codex",
        log_path: log_path,
        created_at: Time.parse("2026-04-30 13:50:00"),
        messages: [
          HQ::ManagedAgent::AgentMessage.new(
            role: "user",
            content: "All looks good. Publish this draft",
            created_at: Time.parse("2026-04-30 13:51:35")
          )
        ]
      )

      memory = HQ::AgentMemory.new(agent)
      memory.append_user_message!(
        "All looks good. Publish this draft",
        created_at: Time.parse("2026-04-30 13:51:35")
      )
      memory.append_run_summary!(
        summary: "{\"type\":\"error\",\"message\":\"You've hit your usage limit. Try again at 2:01 PM.\"}",
        status: "failed",
        created_at: Time.parse("2026-04-30 13:51:55")
      )

      blocks = HQ::AgentChatLog.new(agent).chat_blocks
      run_summaries = blocks.select { |b| b.kind == :run_summary }.map(&:content)

      assert(blocks.any? { |b| b.kind == :message && b.role == "user" && b.content.include?("Publish this draft") },
             "expected failed run user message to remain visible from memory")
      assert(run_summaries.any? { |content| content.include?("failed: You've hit your usage limit") },
             "expected failed run summary to appear in chat run summaries")
    end
  end

  def assert_custom_claude_harness_builds_configured_command
    previous = HQ.custom_harnesses.values
    HQ.custom_harnesses = [
      HQ::HarnessConfig.new(
        key: "claude-wrapper",
        adapter: "claude",
        execution_command: ["/usr/local/bin/claude-wrapper", "--profile", "demo"]
      )
    ]
    agent = HQ::ManagedAgent.new(
      key: "custom-claude-agent-test",
      name: "custom Claude agent",
      project_key: "warehouse",
      template_key: "custom",
      workspace: "/Users/example/Code/warehouse",
      prompt: "Test custom Claude harness integration.",
      agent: "claude-wrapper"
    )

    command = agent.send(:build_command).fetch(:command)

    assert(command[0..2] == ["/usr/local/bin/claude-wrapper", "--profile", "demo"],
           "expected custom harness execution_command to prefix Claude invocation")
    assert(command.include?("--output-format"), "expected custom Claude harness to use structured Claude output")
    assert(command.include?("--json-schema"), "expected custom Claude harness to use the Claude schema path")
  ensure
    HQ.custom_harnesses = previous if defined?(previous)
  end

  def assert_claude_schema_is_compact_json
    agent = HQ::ManagedAgent.new(
      key: "claude-schema-test",
      name: "claude schema",
      project_key: "warehouse",
      template_key: "custom",
      workspace: "/Users/example/Code/warehouse",
      prompt: "Test schema compaction.",
      agent: "claude"
    )

    command = agent.send(:build_command).fetch(:command)
    schema = command[command.index("--json-schema") + 1]
    assert(!schema.include?("\n"), "expected compact json schema without newlines")
    parsed = JSON.parse(schema)
    canonical = JSON.parse(File.read(HQ::AGENT_RESULT_SCHEMA))
    assert(parsed == canonical, "expected Claude to receive the canonical Codex result schema")
  end

  def assert_claude_resume_uses_incremental_prompt
    Dir.mktmpdir do |dir|
      session_id = "22222222-2222-4222-8222-222222222222"
      finished_at = Time.parse("2026-04-08 17:40:00 +0700")
      run = HQ::ManagedAgent::AgentRun.new(
        started_at: finished_at - 60,
        finished_at:,
        status: "succeeded",
        log_path: File.join(dir, "agent.raw.log")
      )
      agent = HQ::ManagedAgent.new(
        key: "claude-resume-test",
        name: "claude resume",
        project_key: "warehouse",
        template_key: "custom",
        workspace: dir,
        prompt: "Base system prompt.",
        agent: "claude",
        session_id:,
        runs: [run]
      )
      agent.add_user_message!("Use only this follow-up.")

      execution = agent.send(:build_command)
      command = execution.fetch(:command)
      assert(command.include?("--resume"), "expected Claude to resume known native session")
      assert(command[command.index("--resume") + 1] == session_id, "expected Claude resume to use persisted session id")
      assert(execution[:prompt_transport] == "stdin", "expected resumed Claude prompt to use stdin")
      assert(execution[:stdin_data].start_with?("Use only this follow-up."),
             "expected resumed run stdin to start with latest user message")
      assert(execution[:stdin_data].end_with?(HQ::ManagedPromptCatalog.render("run_output")),
             "expected resumed run stdin to append final output checklist")
      assert(!execution[:stdin_data].include?("Base system prompt."),
             "expected resumed run stdin to avoid replaying full memory prompt")
    end
  end

  def assert_codex_session_id_is_captured_from_log
    Dir.mktmpdir do |dir|
      log_path = File.join(dir, "agent.raw.log")
      started_at = Time.parse("2026-04-08 17:48:40 +0700")
      File.write(log_path, <<~LOG)
        === [2026-04-08 17:48:40] start ===
        {"type":"thread.started","thread_id":"019db38a-99ca-7109-9f26-be991d1a4708"}
        {"type":"turn.completed","usage":{"input_tokens":10,"output_tokens":5}}
      LOG
      agent = HQ::ManagedAgent.new(
        key: "codex-session-test",
        name: "codex session",
        project_key: "warehouse",
        template_key: "custom",
        workspace: dir,
        prompt: "Test Codex session capture.",
        agent: "codex",
        started_at:,
        log_path:
      )

      agent.send(:capture_session_id!)
      assert(agent.session_id == "019db38a-99ca-7109-9f26-be991d1a4708",
             "expected Codex thread id to persist as session id")
    end
  end

  def assert_failed_claude_run_does_not_reuse_previous_structured_result
    Dir.mktmpdir do |dir|
      log_path = File.join(dir, "agent.log")
      started_at = Time.parse("2026-04-08 17:48:40 +0700")
      File.write(log_path, <<~LOG)
        === [2026-04-08 17:40:00] start ===
        {"type":"result","structured_output":{"status":"success","summary":"old summary"}}

        === [2026-04-08 17:48:40] start ===
        error: unknown option '--json-schema'
      LOG

      run = HQ::ManagedAgent::AgentRun.new(started_at:, status: "running", log_path:)
      agent = HQ::ManagedAgent.new(
        key: "claude-log-reuse-test",
        name: "claude log reuse",
        project_key: "warehouse",
        template_key: "custom",
        workspace: dir,
        prompt: "Test stale result handling.",
        agent: "claude",
        started_at:,
        log_path:,
        runs: [run]
      )

      payload = agent.send(:read_structured_result_payload_from_log)
      assert(payload.nil?, "expected current failed run to ignore previous structured result lines")
    end
  end

  def assert_codex_agent_message_unwraps_structured_payload
    structured_text = {
      "status" => "input_required",
      "summary" => "I need the implementation context before writing the markdown plan.",
      "inquiry" => {
        "message" => "Please provide the implementation context.",
        "fields" => [{ "key" => "what", "label" => "What", "input_type" => "multiline", "required" => true }]
      }
    }.to_json

    lines = [
      %({"type":"thread.started","thread_id":"abc"}),
      %({"type":"turn.started"}),
      %({"type":"item.completed","item":{"id":"item_0","type":"agent_message","text":#{structured_text.to_json}}}),
      %({"type":"turn.completed","usage":{"input_tokens":10,"output_tokens":5}})
    ]

    conversation, = HQ::Parser.parse_stream(lines, agent_type: "codex")
    assistant = conversation.find { |entry| entry.role == "assistant" }

    assert(assistant, "expected assistant conversation entry from structured agent_message")
    assert(assistant.content == "I need the implementation context before writing the markdown plan.",
           "expected assistant message to unwrap to the structured summary, got #{assistant.content.inspect}")
    assert(!assistant.content.include?("\"inquiry\""),
           "expected unwrapped assistant message to omit the raw JSON payload")

    inquiry_only = { "inquiry" => { "message" => "What should we do?" } }.to_json
    inquiry_lines = [
      %({"type":"item.completed","item":{"type":"agent_message","text":#{inquiry_only.to_json}}})
    ]
    inquiry_conversation, = HQ::Parser.parse_stream(inquiry_lines, agent_type: "codex")
    inquiry_assistant = inquiry_conversation.find { |entry| entry.role == "assistant" }
    assert(inquiry_assistant && inquiry_assistant.content == "What should we do?",
           "expected assistant message to fall back to inquiry.message when summary is empty")

    plain_text = "Here is a plain response."
    plain_lines = [
      %({"type":"item.completed","item":{"type":"agent_message","text":#{plain_text.to_json}}})
    ]
    plain_conversation, = HQ::Parser.parse_stream(plain_lines, agent_type: "codex")
    plain_assistant = plain_conversation.find { |entry| entry.role == "assistant" }
    assert(plain_assistant && plain_assistant.content == plain_text,
           "expected non-structured assistant messages to render verbatim")
  end

  def assert_agent_session_id_persists
    session_id = "11111111-1111-4111-8111-111111111111"
    agent = HQ::ManagedAgent.new(
      key: "session-agent-test",
      name: "session agent",
      project_key: "warehouse",
      template_key: "custom",
      workspace: "/Users/example/Code/warehouse",
      prompt: "Test session persistence.",
      agent: "claude",
      session_id:
    )

    restored = HQ::ManagedAgent.from_hash(agent.to_hash)
    assert(restored.session_id == session_id, "expected managed-agent session_id to round-trip through AgentStore data")
  end
end

AgentRuntimeContractTest.run! if $PROGRAM_NAME == __FILE__
