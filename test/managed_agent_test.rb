# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require "json"
require "stringio"

require_relative "../lib/hq/domain/managed_agent"
require_relative "../lib/hq/cli_command"

module ManagedAgentTest
  module_function

  def run!
    assert_new_agents_use_unique_log_stems
    assert_lifetime_run_count_survives_retained_window
    assert_running_agent_with_history_has_in_progress_summary
    assert_never_run_agent_keeps_empty_summary
    assert_completed_status_finalizes_live_pid
    assert_structured_result_status_overrides_transport_exit
    assert_operator_attention_suppression_requires_current_parent_ownership
    assert_start_finalizes_unpolled_previous_run
    assert_cli_status_finalizes_unpolled_dead_pid
    assert_start_reconciles_session_after_restart
    assert_pi_session_identity_is_captured_and_resumed
    assert_fallback_summary_uses_assistant_message_not_tool_json
    assert_unusable_structured_summaries_use_bounded_safe_fallbacks
    assert_utf8_raw_log_captures_memory_under_ascii_default_external
    assert_opencode_fallback_summary_uses_text_event_not_prompt
    assert_structured_output_summary_beats_later_agent_message
    assert_claude_scalar_json_structured_output_normalizes
    assert_summary_sections_normalize_and_persist_with_run
    assert_delegated_actions_are_saved_per_run
    assert_opencode_assistant_json_structured_output_normalizes
    assert_completed_run_persists_cost_snapshot
    assert_large_completed_run_persists_cost_snapshot
    assert_memory_rebuild_backfills_cost_snapshots
    assert_memory_rebuild_prices_codex_token_deltas
    assert_memory_rebuild_uses_each_runs_recorded_model
    assert_final_output_checklist_is_ephemeral_execution_context
    assert_current_agent_context_covers_root_delegation_and_skill_states
    assert_agent_context_follows_each_user_prompt_without_memory_changes
    assert_current_agent_context_reaches_real_root_and_delegated_launches
    assert_summary_sections_guidance_reaches_every_harness_run
    assert_queue_work_contract_reaches_every_harness
    assert_response_style_applies_to_cold_and_resumed_runs
    assert_native_resume_includes_same_second_follow_up
    assert_response_style_can_be_disabled_and_run_session_is_recorded
    assert_agent_result_schema_describes_summary
    assert_harness_structured_output_contracts
    assert_no_action_status_conflicts_are_normalized
    assert_agent_updates_replace_the_prior_base_prompt
    assert_initial_user_message_attachments_seed_memory
    assert_model_and_reasoning_effort_persist_and_update
    assert_legacy_run_commands_backfill_model_and_reasoning_effort
    assert_model_and_reasoning_effort_arguments_apply_to_harnesses
    assert_custom_harness_profiles_reuse_adapter_contracts
    assert_opencode_schema_guidance_hidden_from_logs
    assert_start_records_missing_harness_without_spawning
    assert_poll_stops_stale_unstructured_output
    assert_poll_preserves_stale_structured_output
    assert_external_process_environment_removes_ruby_loader_state
    assert_non_correction_start_clears_inherited_native_ack_delegation
    assert_internal_runners_ignore_incompatible_json_gems
    assert_start_spawns_harness_through_validation_runner
    assert_running_harness_persists_assistant_messages_incrementally
    assert_started_agent_persists_status_after_launcher_exits
    assert_incomplete_status_files_are_not_completion
    assert_stop_kills_term_ignoring_harness_before_restart
    assert_stop_finalizes_when_group_exits_before_signal
    assert_agent_runner_warns_when_command_cannot_execute
    assert_deleted_ruby_executable_resolves_current_path_or_actionable_recovery
    assert_spawn_failure_clears_stale_result_and_persists_run
    assert_store_spawn_failure_persists_failed_run
    puts "managed_agent_test: ok"
  end

  def assert_lifetime_run_count_survives_retained_window
    Dir.mktmpdir("hq-managed-agent-run-count-test") do |dir|
      log_path = File.join(dir, "retained-window.raw.log")
      runs = 10.times.map do |index|
        HQ::ManagedAgent::AgentRun.new(
          started_at: Time.utc(2026, 7, 24, 10, index, 0),
          finished_at: Time.utc(2026, 7, 24, 10, index, 30),
          status: "success"
        )
      end
      agent = HQ::ManagedAgent.new(
        key: "retained-window-agent",
        name: "Retained window",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "Prompt",
        log_path: log_path,
        runs: runs
      )
      memory = HQ::AgentMemory.new(agent)
      12.times do |index|
        memory.append_run_summary!(
          summary: "Run #{index + 1}",
          status: "success",
          created_at: Time.utc(2026, 7, 24, 11, index, 0)
        )
      end

      legacy_state = agent.to_hash
      legacy_state.delete("total_run_count")
      restored = HQ::ManagedAgent.from_hash(legacy_state)
      summary_numbers = HQ::AgentChatLog.new(restored).chat_blocks
        .select { |block| block.kind == :run_summary }
        .map { |block| block.metadata["run_number"] }

      assert(restored.runs.length == 10, "expected detailed run retention to remain capped at 10")
      assert(restored.run_count == 12, "expected the lifetime run count to recover from summary history")
      assert(restored.to_hash["total_run_count"] == 12, "expected the lifetime run count to persist")
      assert(summary_numbers == (1..12).to_a, "expected legacy summaries to receive stable run numbers")

      restored.send(:record_run!, HQ::ManagedAgent::AgentRun.new(status: "running"))
      assert(restored.run_count == 13, "expected a new run to advance the lifetime count past the retained window")
      assert(restored.runs.length == 10, "expected adding a run to retain only the latest 10 details")
    end
  end

  def assert_running_agent_with_history_has_in_progress_summary
    agent = HQ::ManagedAgent.new(
      key: "running-history-agent",
      name: "Running history",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "Prompt",
      total_run_count: 2,
      runs: [HQ::ManagedAgent::AgentRun.new(status: "running")]
    )
    agent.define_singleton_method(:running?) { true }

    assert(agent.run_count == 2, "expected persisted lifetime run history to be retained")
    assert(agent.last_summary == "Run in progress",
           "expected a running agent with history not to render as never run")
  end

  def assert_pi_session_identity_is_captured_and_resumed
    Dir.mktmpdir("hq-pi-session-test") do |dir|
      log_path = File.join(dir, "pi.raw.log")
      fixture = File.read(File.join(__dir__, "fixtures", "parser", "pi", "structured.jsonl"))
      File.write(log_path, fixture)
      run = HQ::ManagedAgent::AgentRun.new(
        started_at: Time.utc(2026, 8, 21),
        finished_at: Time.utc(2026, 8, 21, 0, 1),
        status: "succeeded",
        log_path: log_path,
        log_start_offset: 0,
        agent: "pi"
      )
      agent = HQ::ManagedAgent.new(
        key: "pi-session-agent",
        name: "Pi Session",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "System prompt",
        agent: "pi",
        started_at: run.started_at,
        finished_at: run.finished_at,
        log_path: log_path,
        runs: [run]
      )

      agent.send(:capture_session_id!)
      assert(agent.session_id == "00000000-1111-4222-8333-444444444444",
             "expected Pi JSON session header identity to persist")
      command = agent.send(:build_command).fetch(:command)
      assert(argument_after(command, "--session") == agent.session_id,
             "expected the next Pi run to resume the captured session")
    end
  end

  def assert_never_run_agent_keeps_empty_summary
    agent = HQ::ManagedAgent.new(
      key: "never-run-agent",
      name: "Never run",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "Prompt"
    )

    assert(agent.run_count.zero?, "expected a fresh agent to have no recorded runs")
    assert(agent.last_summary == "No runs yet", "expected a fresh agent to retain the empty state")
  end

  def assert_structured_result_status_overrides_transport_exit
    run = HQ::ManagedAgent::AgentRun.new(
      started_at: Time.utc(2026, 8, 10, 1),
      finished_at: Time.utc(2026, 8, 10, 1, 1),
      exit_code: 1,
      status: "partial"
    )
    agent = HQ::ManagedAgent.new(
      key: "structured-status-agent",
      name: "Structured status",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "Prompt",
      last_exit_code: 1,
      runs: [run],
      structured_result: { "status" => "partial", "summary" => "Work is ready; CI is flaky." }
    )

    assert(agent.status == "partial",
           "expected a validated structured result to prevent a transport exit from rendering as failed")

    agent.structured_result = { "status" => "success", "summary" => "Completed." }
    assert(agent.status == "succeeded",
           "expected a successful structured result to override a nonzero transport exit")

    agent.structured_result = { "status" => "failed", "summary" => "Validation failed." }
    agent.instance_variable_set(:@last_exit_code, 0)
    assert(agent.status == "failed",
           "expected an explicitly failed structured result to override a zero transport exit")

    agent.structured_result = { "status" => "success", "summary" => "Stopped after completion." }
    agent.instance_variable_set(:@last_exit_code, 143)
    assert(agent.status == "stopped",
           "expected an explicit stop exit to remain a lifecycle state despite a structured result")
  end

  def assert_operator_attention_suppression_requires_current_parent_ownership
    run = HQ::ManagedAgent::AgentRun.new(
      status: "success",
      delegation_owner: "parent",
      delegation_generation: 3
    )
    agent = HQ::ManagedAgent.new(
      key: "delegated-attention-agent",
      name: "Delegated attention",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "Prompt",
      runs: [run]
    )

    assert(agent.suppresses_operator_attention?(
             delegation_stamp: { "owner" => "parent", "generation" => 3 }
           ), "expected the current parent-owned generation to suppress operator attention")
    assert(!agent.suppresses_operator_attention?(
             delegation_stamp: { "owner" => "user", "generation" => 4 }
           ), "expected a takeover to restore operator attention for a stale parent-owned run")
    assert(!agent.suppresses_operator_attention?(
             delegation_stamp: { "owner" => "parent", "generation" => 5 }
           ), "expected a reclaimed generation not to suppress an older parent-owned run")
    assert(!agent.suppresses_operator_attention?(delegation_stamp: nil),
           "expected a detached or legacy parent stamp to fail open to operator attention")

    run.delegation_owner = "user"
    run.delegation_generation = 4
    assert(!agent.suppresses_operator_attention?(
             delegation_stamp: { "owner" => "user", "generation" => 4 }
           ), "expected a user-owned takeover run to retain operator attention")
  end

  def assert_completed_run_persists_cost_snapshot
    Dir.mktmpdir("hq-managed-agent-cost-snapshot-test") do |dir|
      started_at = Time.utc(2026, 7, 22, 10, 0, 0)
      finished_at = started_at + 10
      log_path = File.join(dir, "cost.raw.log")
      File.write(log_path, <<~LOG)
        === [#{started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ===
        {"type":"result","total_cost_usd":1.25,"usage":{"input_tokens":10,"output_tokens":5},"session_id":"cost-session"}
      LOG
      run = HQ::ManagedAgent::AgentRun.new(
        started_at: started_at,
        finished_at: finished_at,
        exit_code: 0,
        status: "success",
        log_path: log_path,
        command: "claude --print",
        session_id: "cost-session"
      )
      agent = HQ::ManagedAgent.new(
        key: "cost-snapshot-agent",
        name: "Cost snapshot",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "Prompt",
        agent: "claude",
        session_id: "cost-session",
        session_bootstrapped: true,
        started_at: started_at,
        finished_at: finished_at,
        log_path: log_path,
        runs: [run],
        summary: "Completed"
      )

      agent.send(:capture_run_memory!, run)
      snapshot = agent.cost_snapshot
      summary = HQ::AgentMemory.new(agent).events.find { |event| event["type"] == "run_summary" }
      restored = HQ::ManagedAgent.from_hash(agent.to_hash)

      assert(snapshot["amount_usd"] == 1.25, "expected the completed run to update session cost")
      assert(summary.dig("metadata", "cost_snapshot", "amount_usd") == 1.25,
             "expected the run summary to keep its cost snapshot")
      assert(summary.dig("metadata", "run_number") == 1,
             "expected the run summary to keep its lifetime run number")
      assert(restored.cost_snapshot == snapshot, "expected the agent-level cost snapshot to persist")
    end
  end

  def assert_large_completed_run_persists_cost_snapshot
    Dir.mktmpdir("hq-managed-agent-large-cost-snapshot-test") do |dir|
      started_at = Time.utc(2026, 7, 24, 11, 18, 7)
      finished_at = started_at + 81
      log_path = File.join(dir, "large-cost.raw.log")
      oversized_event = JSON.generate(
        "type" => "assistant",
        "message" => {
          "role" => "assistant",
          "content" => [{ "type" => "text", "text" => "x" * (512 * 1024) }]
        },
        "session_id" => "large-cost-session"
      )
      result_event = JSON.generate(
        "type" => "result",
        "subtype" => "success",
        "total_cost_usd" => 0.927996,
        "session_id" => "large-cost-session"
      )
      File.write(log_path, <<~LOG)
        === [#{started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ===
        #{oversized_event}
        #{result_event}
      LOG
      run = HQ::ManagedAgent::AgentRun.new(
        started_at: started_at,
        finished_at: finished_at,
        exit_code: 0,
        status: "success",
        log_path: log_path,
        command: "claude --print",
        session_id: "large-cost-session"
      )
      agent = HQ::ManagedAgent.new(
        key: "large-cost-snapshot-agent",
        name: "Large cost snapshot",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "Prompt",
        agent: "claude",
        session_id: "large-cost-session",
        session_bootstrapped: true,
        started_at: started_at,
        finished_at: finished_at,
        log_path: log_path,
        runs: [run],
        summary: "Completed"
      )

      assert(File.size(log_path) > 512 * 1024, "expected the fixture to exceed the tail window")
      agent.send(:capture_run_memory!, run)

      assert(agent.cost_snapshot["amount_usd"] == 0.927996,
             "expected a completed run larger than the tail window to retain its reported cost")
    end
  end

  def assert_memory_rebuild_backfills_cost_snapshots
    Dir.mktmpdir("hq-managed-agent-cost-rebuild-test") do |dir|
      log_path = File.join(dir, "cost-rebuild.raw.log")
      File.write(log_path, <<~LOG)
        === [2026-07-22 10:00:00] start ===
        session_id=rebuild-session
        {"type":"result","total_cost_usd":1.25,"usage":{"input_tokens":10,"output_tokens":5},"session_id":"rebuild-session"}
        === [2026-07-22 10:05:00] start ===
        session_id=rebuild-session
        {"type":"result","total_cost_usd":0.75,"usage":{"input_tokens":12,"output_tokens":6},"session_id":"rebuild-session"}
      LOG
      agent = HQ::ManagedAgent.new(
        key: "cost-rebuild-agent",
        name: "Cost rebuild",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "Prompt",
        agent: "claude",
        session_id: "rebuild-session",
        log_path: log_path
      )

      written = HQ::AgentChatLog.new(agent).rebuild_memory_from_raw_log!
      summaries = HQ::AgentMemory.new(agent).events.select { |event| event["type"] == "run_summary" }

      assert(written && written.positive?, "expected memory rebuild to write events")
      assert(agent.cost_snapshot["amount_usd"] == 2.0, "expected memory rebuild to restore the session total")
      assert(summaries.map { |event| event.dig("metadata", "cost_snapshot", "amount_usd") } == [1.25, 2.0],
             "expected rebuilt run summaries to keep as-of cost snapshots")
      assert(summaries.map { |event| event.dig("metadata", "run_number") } == [1, 2],
             "expected rebuilt run summaries to keep their run numbers")
    end
  end

  def assert_memory_rebuild_prices_codex_token_deltas
    Dir.mktmpdir("hq-managed-agent-codex-cost-rebuild-test") do |dir|
      log_path = File.join(dir, "codex-cost-rebuild.raw.log")
      File.write(log_path, <<~LOG)
        === [2026-07-22 10:00:00] start ===
        {"type":"thread.started","thread_id":"codex-rebuild-session"}
        {"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":40,"output_tokens":20,"reasoning_output_tokens":5}}
        === [2026-07-22 10:05:00] start ===
        {"type":"thread.started","thread_id":"codex-rebuild-session"}
        {"type":"turn.completed","usage":{"input_tokens":175,"cached_input_tokens":90,"output_tokens":32,"reasoning_output_tokens":8}}
      LOG
      agent = HQ::ManagedAgent.new(
        key: "codex-cost-rebuild-agent",
        name: "Codex cost rebuild",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "Prompt",
        agent: "codex",
        model: "gpt-5.5",
        session_id: "codex-rebuild-session",
        log_path: log_path,
        runs: [
          HQ::ManagedAgent::AgentRun.new(
            status: "succeeded", session_id: "codex-rebuild-session", agent: "codex", model: "gpt-5.5"
          ),
          HQ::ManagedAgent::AgentRun.new(
            status: "succeeded", session_id: "codex-rebuild-session", agent: "codex", model: "gpt-5.5"
          )
        ]
      )

      written = HQ::AgentChatLog.new(agent).rebuild_memory_from_raw_log!
      summaries = HQ::AgentMemory.new(agent).events.select { |event| event["type"] == "run_summary" }
      amounts = summaries.map { |event| event.dig("metadata", "cost_snapshot", "amount_usd") }

      assert(written && written.positive?, "expected Codex memory rebuild to write events")
      assert((agent.cost_snapshot["amount_usd"] - 0.00143).abs < 0.000_000_001,
             "expected Codex memory rebuild to price cumulative token deltas")
      assert((amounts[0] - 0.00092).abs < 0.000_000_001,
             "expected the first rebuilt Codex summary cost")
      assert((amounts[1] - 0.00143).abs < 0.000_000_001,
             "expected the second rebuilt Codex summary session cost")
    end
  end

  def assert_memory_rebuild_uses_each_runs_recorded_model
    Dir.mktmpdir("hq-managed-agent-cost-model-rebuild-test") do |dir|
      log_path = File.join(dir, "codex-model-cost-rebuild.raw.log")
      File.write(log_path, <<~LOG)
        === [2026-07-22 10:00:00] start ===
        {"type":"thread.started","thread_id":"codex-model-session"}
        {"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":40,"output_tokens":20}}
        === [2026-07-22 10:05:00] start ===
        {"type":"thread.started","thread_id":"codex-model-session"}
        {"type":"turn.completed","usage":{"input_tokens":175,"cached_input_tokens":90,"output_tokens":32}}
      LOG
      runs = [
        HQ::ManagedAgent::AgentRun.new(
          started_at: Time.utc(2026, 7, 22, 10, 0, 0), status: "succeeded",
          session_id: "codex-model-session", agent: "codex", model: "gpt-5.4"
        ),
        HQ::ManagedAgent::AgentRun.new(
          started_at: Time.utc(2026, 7, 22, 10, 5, 0), status: "succeeded",
          session_id: "codex-model-session", agent: "codex", model: "gpt-5.5"
        )
      ]
      agent = HQ::ManagedAgent.new(
        key: "codex-model-cost-rebuild-agent", name: "Codex model cost rebuild",
        project_key: "demo", template_key: "custom", workspace: dir, prompt: "Prompt",
        agent: "codex", model: "gpt-5.5", session_id: "codex-model-session",
        log_path: log_path, runs: runs
      )

      HQ::AgentChatLog.new(agent).rebuild_memory_from_raw_log!
      summaries = HQ::AgentMemory.new(agent).events.select { |event| event["type"] == "run_summary" }
      amounts = summaries.map { |event| event.dig("metadata", "cost_snapshot", "amount_usd") }

      assert((amounts.fetch(0) - 0.00046).abs < 0.000_000_001,
             "expected the first rebuilt run to use its recorded GPT-5.4 price")
      assert((amounts.fetch(1) - 0.00097).abs < 0.000_000_001,
             "expected the second rebuilt run to use its recorded GPT-5.5 price")
    end
  end

  def assert_response_style_applies_to_cold_and_resumed_runs
    style = "Lead with evidence and stop when the point has landed."
    agent = HQ::ManagedAgent.new(
      key: "styled-agent",
      name: "Styled",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "Inspect the project.",
      response_style: style
    )

    cold_prompt = agent.send(:prompt_for_execution)
    assert(cold_prompt.include?("RESPONSE STYLE:\n#{style}"),
           "expected response style guidance on a cold run")
    assert(cold_prompt.index(style) < cold_prompt.index(HQ::ManagedAgent::FINAL_OUTPUT_CHECKLIST),
           "expected response style before structured final-output guidance")
    assert(agent.effective_response_style_source == "custom",
           "expected an explicit response style to report a custom source")

    resumed = HQ::ManagedAgent.from_hash(agent.to_hash.merge(
      "session_id" => "codex-session",
      "session_bootstrapped" => true,
      "runs" => [{ "finished_at" => Time.now.iso8601, "status" => "success" }]
    ))
    resume_prompt = resumed.send(:prompt_for_execution)
    assert(resume_prompt.include?("RESPONSE STYLE:\n#{style}"),
           "expected response style guidance on a native resumed run")
    assert(!resume_prompt.include?("Inspect the project."),
           "expected a native resumed run not to replay the base prompt")
  end

  def assert_native_resume_includes_same_second_follow_up
    old_logs_dir = nil
    Dir.mktmpdir("hq-managed-agent-resume-prompt-test") do |dir|
      logs_dir = File.join(dir, "agents")
      FileUtils.mkdir_p(logs_dir)
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, logs_dir)
      finished_at = Time.parse("2026-07-18T13:09:48+07:00") + 0.75
      follow_up = "Resume immediately with this same-second follow-up."
      agent = HQ::ManagedAgent.new(
        key: "same-second-resume",
        name: "Same second resume",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "Cold prompt",
        agent: "opencode",
        session_id: "ses_same_second",
        runs: [HQ::ManagedAgent::AgentRun.new(
          started_at: finished_at - 5,
          finished_at: finished_at,
          exit_code: 0,
          status: "success",
          command: "opencode run"
        )]
      )
      agent.send(:memory_store).append_user_message!(follow_up, created_at: finished_at)

      prompt = agent.send(:prompt_for_execution)
      assert(prompt.include?(follow_up),
             "expected native resume prompt to include follow-up created at the prior finish timestamp")
      assert(!prompt.include?("Continue from the current HQ managed-agent state."),
             "expected same-second follow-up to replace generic resume prompt")
    end
  ensure
    replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
  end

  def assert_response_style_can_be_disabled_and_run_session_is_recorded
    agent = HQ::ManagedAgent.new(
      key: "unstyled-agent",
      name: "Unstyled",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "Inspect the project.",
      response_style: false
    )
    assert(!agent.send(:prompt_for_execution).include?("RESPONSE STYLE:"),
           "expected response_style false to disable global guidance")
    assert(agent.to_hash["response_style"] == false,
           "expected an explicit response style opt-out to persist")
    assert(agent.effective_response_style_source == "disabled",
           "expected a response style opt-out to report a disabled source")

    run = HQ::ManagedAgent::AgentRun.from_hash(
      "status" => "success",
      "session_id" => "session-123",
      "response_style_source" => "global"
    )
    assert(run.to_hash["session_id"] == "session-123",
           "expected the harness session id to round-trip with a run")
    assert(run.to_hash["response_style_source"] == "global",
           "expected the response style source to round-trip with a run")
  end

  def assert_new_agents_use_unique_log_stems
    old_logs_dir = nil
    Dir.mktmpdir("hq-managed-agent-test") do |dir|
      logs_dir = File.join(dir, "agents")
      FileUtils.mkdir_p(logs_dir)
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, logs_dir)
      created_at = Time.parse("2026-05-14 12:34:56")
      attrs = {
        key: "demo-agent-1",
        name: "Demo",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "Test",
        created_at: created_at
      }

      first = HQ::ManagedAgent.new(**attrs)
      second = HQ::ManagedAgent.new(**attrs)

      assert(first.raw_log_path != second.raw_log_path,
             "expected agents with a reused key to get distinct raw log paths")
      assert(File.basename(first.raw_log_path).start_with?("demo-20260514-123456-"),
             "expected raw log filename to include project key and creation timestamp")
      assert(!File.basename(first.raw_log_path).start_with?("demo-agent-1-"),
             "expected raw log filename to omit the agent sequence suffix")
      assert(first.send(:status_file_path) == first.raw_log_path.sub(/\.raw\.log\z/, ".status"),
             "expected status files to share the raw log stem")
      assert(first.send(:last_message_file_path) == first.raw_log_path.sub(/\.raw\.log\z/, ".last_message.json"),
             "expected structured-output files to share the raw log stem")
    end
  ensure
    replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
  end

  def assert_completed_status_finalizes_live_pid
    old_logs_dir = nil
    Dir.mktmpdir("hq-managed-agent-status-test") do |dir|
      logs_dir = File.join(dir, "agents")
      FileUtils.mkdir_p(logs_dir)
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, logs_dir)
      started_at = Time.now - 1
      log_path = File.join(logs_dir, "demo.raw.log")
      memory_handoff = {
        "outcome" => "Captured completed run",
        "decisions" => [],
        "continuing_context" => "",
        "references" => []
      }
      File.write(log_path, "")
      agent = HQ::ManagedAgent.new(
        key: "demo-agent-status",
        name: "Demo",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "Test",
        started_at: started_at,
        log_path: log_path,
        runs: [HQ::ManagedAgent::AgentRun.new(
          started_at: started_at,
          status: "running",
          log_path: log_path,
          run_id: "completed-status-run",
          run_scoped_status: true
        )]
      )
      live_process_group = Process.getpgrp
      agent.instance_variable_set(:@pid, live_process_group)
      File.write(agent.send(:last_message_file_path), JSON.generate(
        "status" => "success",
        "summary" => "Completed with a handoff.",
        "inquiry" => nil,
        "attachments" => nil,
        "memory_handoff" => memory_handoff
      ))
      File.write(agent.send(:status_file_path), "0")

      assert(!agent.running?,
             "expected an authoritative completion status to override a live or reused pid")
      agent.poll!
      assert(agent.last_run.status == "success",
             "expected finalization to preserve the terminal run status after consuming the status file")
      assert(agent.last_run.metadata["memory_handoff"] == memory_handoff,
             "expected finalization to persist the completed run's memory handoff")
      assert(agent.to_hash.dig("runs", 0, "metadata", "memory_handoff") == memory_handoff,
             "expected the completed run's memory handoff to survive agent serialization")
    ensure
      replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
    end
  end

  def assert_cli_status_finalizes_unpolled_dead_pid
    old_agents_file = nil
    old_logs_dir = nil
    old_archive_dir = nil
    Dir.mktmpdir("hq-cli-agent-status-test") do |dir|
      logs_dir = File.join(dir, "agents")
      FileUtils.mkdir_p(logs_dir)
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, logs_dir)
      old_archive_dir = replace_constant(HQ, :AGENT_ARCHIVE_DIR, File.join(logs_dir, "archive"))

      started_at = Time.now - 60
      log_path = File.join(logs_dir, "demo.raw.log")
      File.open(log_path, "w") do |f|
        f.puts "=== [#{started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ==="
        f.puts "workspace=#{dir}"
        f.puts "prompt=SYSTEM: test"
        f.puts JSON.generate(
          "type" => "text",
          "sessionID" => "ses_cli_status",
          "part" => {
            "type" => "text",
            "text" => "{\"status\":\"success\",\"summary\":\"CLI_STATUS_DONE\"}"
          }
        )
      end
      File.write(log_path.sub(/\.raw\.log\z/, ".status"), "0")

      agent = HQ::ManagedAgent.new(
        key: "demo-agent-1",
        name: "Demo",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "test",
        agent: "opencode",
        pid: 999_999,
        started_at: started_at,
        log_path: log_path,
        runs: [HQ::ManagedAgent::AgentRun.new(
          started_at: started_at,
          status: "running",
          log_path: log_path,
          command: "opencode run"
        )]
      )
      File.write(HQ::AGENTS_FILE, JSON.pretty_generate([agent.to_hash]))

      output = StringIO.new
      code = HQ::CLICommand.agent_status("demo-agent-1", out: output, err: StringIO.new)
      saved = JSON.parse(File.read(HQ::AGENTS_FILE)).first

      assert(code == 0, "expected CLI agent status to succeed")
      assert(output.string.include?("Schedule key") && output.string.include?("n/a"),
             "expected CLI agent status to show an empty schedule association")
      assert(saved["last_exit_code"] == 0, "expected CLI status to persist finalized exit code")
      assert(saved["summary"] == "CLI_STATUS_DONE", "expected CLI status to persist finalized summary")
      assert(saved["session_id"] == "ses_cli_status", "expected CLI status to persist OpenCode session id")
      assert(saved.dig("runs", 0, "session_id") == "ses_cli_status",
             "expected the finalized run to record the session id emitted by the harness")
      assert(saved.dig("runs", 0, "finished_at"), "expected CLI status to persist run finish time")
    end
  ensure
    replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
    replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
    replace_constant(HQ, :AGENT_ARCHIVE_DIR, old_archive_dir) if old_archive_dir
  end

  # Regression for a bug where a Claude run that exited before the 10s poll tick
  # could be followed by a user-triggered restart; the previous run was never
  # finalized, so `capture_session_id!` never flipped `session_bootstrapped`,
  # and the second run was launched with `--session-id` instead of `--resume`,
  # producing "Session ID ... is already in use."
  def assert_start_finalizes_unpolled_previous_run
    old_logs_dir = nil
    Dir.mktmpdir("hq-managed-agent-test") do |dir|
      logs_dir = File.join(dir, "agents")
      FileUtils.mkdir_p(logs_dir)
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)

      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, logs_dir)

      session_id = "3ee7587e-7224-4570-901d-d7db53c1df80"
      log_path = File.join(logs_dir, "demo.raw.log")
      started_at = Time.now - 60

      # Simulate an unfinalized first run: raw.log has the session_id event
      # but finalize_latest_run! never ran.
      marker = "=== [#{started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ==="
      File.open(log_path, "w") do |f|
        f.puts
        f.puts marker
        f.puts "workspace=#{workspace}"
        f.puts "session_id=#{session_id}"
        f.puts "prompt=SYSTEM: test"
        f.puts
        f.puts JSON.generate(
          "type" => "system", "subtype" => "init", "session_id" => session_id
        )
        f.puts JSON.generate(
          "type" => "result", "subtype" => "success",
          "is_error" => false, "session_id" => session_id
        )
      end

      # Status file so read_exit_code returns 0.
      File.write(File.join(logs_dir, "demo.status"), "0")

      agent = HQ::ManagedAgent.new(
        key: "demo",
        name: "Demo",
        project_key: "demo",
        template_key: "custom",
        workspace: workspace,
        prompt: "SYSTEM: test",
        agent: "claude",
        session_id: session_id,
        session_bootstrapped: false,
        runs: [HQ::ManagedAgent::AgentRun.new(
          started_at: started_at,
          status: "running",
          log_path: log_path,
          command: "claude --session-id #{session_id}"
        )],
        log_path: log_path
      )

      # The detached pid is gone (run already exited, before poll tick).
      # Spawn a throwaway child and reap it so its pid is recycled/dead.
      dead_pid = spawn("true", out: File::NULL, err: File::NULL)
      Process.wait(dead_pid)
      agent.instance_variable_set(:@pid, dead_pid)
      agent.instance_variable_set(:@started_at, started_at)

      # Sanity: pid 1 is alive but not in our pgroup, so running? is false.
      raise "expected agent to be non-running for this test" if agent.running?

      assert(agent.session_bootstrapped == false,
             "precondition: session_bootstrapped should start false")
      assert(agent.send(:claude_session_arguments) == ["--session-id", session_id],
             "precondition: unfinalized run should still pass --session-id")

      # Stub build_command to avoid launching a real agent subprocess.
      # We capture the command the next run would use.
      captured = []
      agent.define_singleton_method(:build_command) do
        args = send(:claude_session_arguments)
        captured.concat(args)
        { command: ["true"], env: {} }
      end
      agent.define_singleton_method(:structured_output_correction_supported?) { false }

      expected_response_style_source = agent.effective_response_style_source
      agent.start!

      assert(captured.first(2) == ["--resume", session_id],
             "start! should finalize the prior run and launch the next with --resume, got: #{captured.inspect}")
      assert(agent.session_bootstrapped == true,
             "start! should flip session_bootstrapped to true via finalize_previous_run!")
      assert(agent.session_id == session_id,
             "session_id should be preserved across restart")
      assert(agent.runs.last.response_style_source == expected_response_style_source,
             "start! should record the effective response style source on the run")
      assert(agent.runs.first.status != "running",
             "the prior run should have been finalized, not left as running")

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2.0
      while agent.running?
        raise "replacement run did not finish" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        sleep 0.01
      end
      agent.poll!
      assert(agent.last_exit_code == 0, "expected replacement run exit status")
    end
  ensure
    replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
  end

  # Regression for a bug where, after HQ restarts, `@pid` is nil so
  # `finalize_previous_run!` short-circuits, leaving `session_bootstrapped`
  # stuck at false even though the raw.log already contains the session_id
  # event. The next `start!` then keeps using `--session-id` and the CLI
  # rejects it. `reconcile_session_bootstrap!` self-heals from the log.
  def assert_start_reconciles_session_after_restart
    old_logs_dir = nil
    Dir.mktmpdir("hq-managed-agent-test") do |dir|
      logs_dir = File.join(dir, "agents")
      FileUtils.mkdir_p(logs_dir)
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)

      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, logs_dir)

      session_id = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
      log_path = File.join(logs_dir, "restart-demo.raw.log")
      old_started_at = Time.now - 3600

      File.open(log_path, "w") do |f|
        f.puts
        f.puts "=== [#{old_started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ==="
        f.puts "session_id=#{session_id}"
        f.puts JSON.generate(
          "type" => "system", "subtype" => "init", "session_id" => session_id
        )
        f.puts JSON.generate(
          "type" => "result", "subtype" => "success",
          "is_error" => false, "session_id" => session_id
        )
      end

      # State after an HQ restart: no pid, bootstrapped still false,
      # a prior run record stuck in "running" status.
      agent = HQ::ManagedAgent.new(
        key: "restart-demo",
        name: "Restart Demo",
        project_key: "demo",
        template_key: "custom",
        workspace: workspace,
        prompt: "SYSTEM: test",
        agent: "claude",
        session_id: session_id,
        session_bootstrapped: false,
        runs: [HQ::ManagedAgent::AgentRun.new(
          started_at: old_started_at,
          status: "running",
          log_path: log_path,
          command: "claude --session-id #{session_id}"
        )],
        log_path: log_path
      )

      raise "precondition: no pid expected" if agent.pid
      assert(agent.send(:claude_session_arguments) == ["--session-id", session_id],
             "precondition: bootstrapped=false should emit --session-id")

      captured = []
      agent.define_singleton_method(:build_command) do
        args = send(:claude_session_arguments)
        captured.concat(args)
        { command: ["true"], env: {} }
      end
      agent.define_singleton_method(:structured_output_correction_supported?) { false }

      agent.start!

      assert(captured.first(2) == ["--resume", session_id],
             "start! after restart should reconcile from log and launch with --resume, got: #{captured.inspect}")
      assert(agent.session_bootstrapped == true,
             "reconcile_session_bootstrap! should flip the flag via the raw log")
      agent.instance_variable_get(:@process_monitors).each_value do |monitor|
        assert(monitor.join(10), "restart fixture runner must exit before its directory is removed")
      end
    end
  ensure
    replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
  end

  def assert_fallback_summary_uses_assistant_message_not_tool_json
    Dir.mktmpdir("hq-managed-agent-summary-test") do |dir|
      log_path = File.join(dir, "summary.raw.log")
      started_at = Time.parse("2026-05-12 09:30:00")
      finished_at = started_at + 30
      marker = "=== [#{started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ==="
      File.open(log_path, "w") do |f|
        f.puts marker
        f.puts "workspace=#{dir}"
        f.puts "prompt=Summarize fallback behavior"
        f.puts JSON.generate(
          "type" => "item.completed",
          "item" => {
            "id" => "item_message",
            "type" => "agent_message",
            "text" => "Finished useful work."
          }
        )
        f.puts JSON.generate(
          "type" => "item.completed",
          "item" => {
            "id" => "item_command",
            "type" => "command_execution",
            "command" => "git status --short",
            "aggregated_output" => "",
            "exit_code" => 0,
            "status" => "completed"
          }
        )
        f.puts JSON.generate(
          "type" => "turn.completed",
          "usage" => { "input_tokens" => 10, "output_tokens" => 5 }
        )
      end

      run = HQ::ManagedAgent::AgentRun.new(
        started_at: started_at,
        finished_at: finished_at,
        exit_code: 0,
        status: "success",
        log_path: log_path,
        command: "codex test"
      )
      agent = HQ::ManagedAgent.new(
        key: "summary-demo",
        name: "Summary Demo",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "Summarize fallback behavior",
        agent: "codex",
        started_at: started_at,
        finished_at: finished_at,
        last_exit_code: 0,
        runs: [run],
        log_path: log_path
      )

      rejected_contexts = [
        '{"status":"success","summary":[],"attachments":[{"description":"SECRET_TOOL_PAYLOAD"}]',
        "```json\n{\"status\":\"success\",\"summary\":\"Do not use fenced output\"}\n```",
        "status=success\nsummary=unsafe",
        "  status   =   success\n  summary = unsafe",
        "\"summary\" = unsafe",
        "'inquiry'=unsafe",
        "attachments = [unsafe",
        "memory_handoff=unsafe",
        "summary_sections = [unsafe",
        "status: success\nsummary = \"truncated",
        "status = success\nsummary: unsafe\nattachments = [unsafe",
        "```text\nstatus = success\nsummary = unsafe\n```",
        '{"type":"tool_result","result":"SECRET_TOOL_RESULT"}',
        "tool_payload=SECRET_TOOL_PAYLOAD",
        "function_call: SECRET_TOOL_ARGUMENTS",
        '{"type":"analysis","content":"SECRET_REASONING"}',
        "prompt=SECRET_PROMPT",
        "analysis: SECRET_ANALYSIS"
      ]
      rejected_contexts.each do |content|
        assert(agent.send(:safe_assistant_context_text, content).nil?,
               "expected structured, raw, prompt, and analysis records to be rejected: #{content.inspect}")
      end
      [
        "The equation x = y is safe operator prose.",
        "Build output says a=b, with no structured record key.",
        "The values are equal = true in this explanation."
      ].each do |content|
        assert(agent.send(:safe_assistant_context_text, content) == content,
               "expected benign equals prose to remain available: #{content.inspect}")
      end

      pi_event = {
        "type" => "message_end",
        "message" => {
          "role" => "assistant",
          "content" => [
            { "type" => "thinking", "thinking" => "SECRET_PI_REASONING" },
            { "type" => "text", "text" => "Visible Pi assistant text." },
            { "type" => "toolCall", "name" => "read", "arguments" => { "secret" => "SECRET_PI_TOOL" } }
          ],
          "errorMessage" => "SECRET_PI_ERROR",
          "provider" => "SECRET_PI_METADATA"
        },
        "metadata" => { "secret" => "SECRET_EVENT_METADATA" }
      }
      pi_text = agent.send(:raw_assistant_text_from_event, pi_event)
      assert(pi_text == "Visible Pi assistant text.", "expected Pi message_end to select only visible assistant text")
      assert(!pi_text.match?(/SECRET_PI|SECRET_EVENT/), "expected Pi reasoning, tools, errors, and metadata to stay excluded")

      shared_secret_samples = [
        "AKIAABCDEFGHIJKLMNOP",
        "AIza#{"a" * 30}",
        "ghp_#{"a" * 20}",
        "glpat-#{"a" * 16}",
        "npm_#{"a" * 16}",
        "sk-proj-#{"a" * 24}",
        "sk_live_#{"a" * 16}",
        "xoxb-#{"a" * 12}",
        "postgresql://user:password@example.test/db",
        "{\"api_key\":\"#{"a" * 16}\"}",
        "const client_secret = \"#{"a" * 16}\"",
        "export TOKEN=#{"a" * 16}",
        "-----BEGIN PRIVATE KEY-----\n#{"a" * 32}\n-----END PRIVATE KEY-----"
      ]
      shared_secret_samples.each do |secret|
        redacted = agent.send(:redact_fallback_context, "Safe prefix\n#{secret}\nSafe suffix")
        assert(redacted.include?("[REDACTED]") && !redacted.include?(secret),
               "expected shared credential pattern to be redacted: #{secret.inspect}")
      end

      summary = agent.build_summary!
      assert(summary.include?("## Summary unavailable") && summary.include?("> Finished useful work."),
             "fallback summary should explain the problem and include the assistant message, got #{summary.inspect}")

      agent.send(:capture_run_memory!, run)
      run_summary = HQ::AgentMemory.new(agent).events.reverse.find { |event| event["type"] == "run_summary" }
      assert(run_summary["content"] == summary && run_summary.dig("metadata", "summary_fallback") == true,
             "memory run_summary should not contain raw item.completed JSON, got #{run_summary.inspect}")
    end
  end

  def assert_unusable_structured_summaries_use_bounded_safe_fallbacks
    Dir.mktmpdir("hq-managed-agent-empty-summary-test") do |dir|
      normalizer = HQ::AgentResultNormalizer.new(workspace: dir)
      invalid_results = [
        { "status" => "success" },
        { "status" => "success", "summary" => "  " },
        { "status" => "success", "summary" => ["not", "text"] },
        { "status" => { "unexpected" => true }, "summary" => "Wrong status type" },
        { "status" => "unknown", "summary" => "Wrong status value" },
        { "status" => "success", "summary" => "", "summary_sections" => [{ "type" => "text", "text" => "Rich detail" }] }
      ]
      invalid_results.each do |payload|
        assert(normalizer.normalize_structured_result(payload).nil?,
               "expected unusable structured result to stay invalid: #{payload.inspect}")
      end

      started_at = Time.utc(2026, 10, 4, 8, 0, 0)
      log_path = File.join(dir, "fallback.raw.log")
      rich_lines = ["## Work in progress", "", "- Kept a safe Markdown list.", "token=do-not-show-this-value"] +
                   15.times.map { |index| "Context line #{index + 1}: #{"x" * 90}" }
      File.open(log_path, "w") do |file|
        file.puts "=== [#{started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ==="
        file.puts JSON.generate(
          "type" => "item.completed",
          "item" => { "type" => "command_execution", "aggregated_output" => "SECRET_TOOL_PAYLOAD" }
        )
        file.puts JSON.generate(
          "type" => "item.completed",
          "item" => { "type" => "agent_message", "text" => rich_lines.join("\n") }
        )
        file.puts JSON.generate(
          "type" => "item.completed",
          "item" => {
            "type" => "agent_message",
            "text" => JSON.generate(
              "status" => "success",
              "summary" => [],
              "attachments" => [{ "description" => "SECRET_STRUCTURED_PAYLOAD" }]
            )
          }
        )
      end
      run = HQ::ManagedAgent::AgentRun.new(
        started_at: started_at,
        finished_at: started_at + 5,
        exit_code: 0,
        status: "succeeded",
        log_path: log_path,
        command: "codex test"
      )
      agent = HQ::ManagedAgent.new(
        key: "empty-summary-demo",
        name: "Empty Summary Demo",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "Return structured output.",
        agent: "codex",
        started_at: started_at,
        finished_at: started_at + 5,
        last_exit_code: 0,
        runs: [run],
        log_path: log_path
      )

      summary = agent.build_summary!
      assert(summary.include?("This run returned without a usable structured summary."),
             "expected an explicit fallback explanation")
      assert(summary.include?("> ## Work in progress") && summary.include?("> - Kept a safe Markdown list."),
             "expected rich assistant content to stay readable in the bounded quote")
      assert(summary.end_with?("…"), "expected long assistant context to be visibly truncated")
      assert(!summary.include?("SECRET_TOOL_PAYLOAD") && !summary.include?("SECRET_STRUCTURED_PAYLOAD"),
             "expected fallback context to exclude tool and invalid structured payload data")
      assert(summary.include?("[REDACTED]") && !summary.include?("do-not-show-this-value"),
             "expected fallback context to redact common secret assignments")
      assert(summary.length < 1_100, "expected fallback summary to stay bounded, got #{summary.length} characters")

      stopped = HQ::ManagedAgent.new(
        key: "interrupted-summary-demo",
        name: "Interrupted Summary Demo",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "Stop early.",
        agent: "codex",
        last_exit_code: 143,
        runs: [HQ::ManagedAgent::AgentRun.new(status: "stopped")],
        log_path: File.join(dir, "missing.log")
      )
      stopped_summary = stopped.build_summary!
      assert(stopped_summary.include?("interrupted") && stopped_summary.include?("usable assistant message"),
             "expected interrupted runs with no assistant message to explain the missing context")

      prior_run_log = File.join(dir, "prior-run.raw.log")
      File.open(prior_run_log, "w") do |file|
        file.puts "=== [2026-10-04 07:00:00] start ==="
        file.puts JSON.generate("type" => "item.completed", "item" => {
          "type" => "agent_message", "text" => "PRIOR_RUN_MESSAGE_MUST_NOT_APPEAR"
        })
        file.puts "=== [2026-10-04 08:00:00] start ==="
        file.puts JSON.generate("type" => "turn.completed", "usage" => {})
      end
      current_run_only = HQ::ManagedAgent.new(
        key: "current-run-only-summary-demo",
        name: "Current Run Only Summary Demo",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "Stop without a message.",
        agent: "codex",
        last_exit_code: 143,
        runs: [HQ::ManagedAgent::AgentRun.new(status: "stopped", log_path: prior_run_log)],
        log_path: prior_run_log
      )
      current_summary = current_run_only.build_summary!
      assert(current_summary.include?("interrupted") && !current_summary.include?("PRIOR_RUN_MESSAGE_MUST_NOT_APPEAR"),
             "expected fallback context to stay inside the current run")
    end
  end

  def assert_opencode_fallback_summary_uses_text_event_not_prompt
    Dir.mktmpdir("hq-managed-agent-opencode-summary-test") do |dir|
      log_path = File.join(dir, "opencode-summary.raw.log")
      started_at = Time.parse("2026-06-27 22:21:20")
      finished_at = started_at + 6
      File.open(log_path, "w") do |f|
        f.puts "=== [#{started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ==="
        f.puts "workspace=#{dir}"
        f.puts "prompt=SYSTEM:"
        f.puts "this is just a test. reply with OK"
        f.puts
        f.puts "For `summary`, write a concise operator-facing Markdown summary."
        f.puts
        f.puts JSON.generate(
          "type" => "step_start",
          "sessionID" => "ses_test",
          "part" => { "type" => "step-start", "sessionID" => "ses_test" }
        )
        f.puts JSON.generate(
          "type" => "text",
          "sessionID" => "ses_test",
          "part" => { "type" => "text", "text" => "OK" }
        )
        f.puts JSON.generate(
          "type" => "step_finish",
          "sessionID" => "ses_test",
          "part" => {
            "type" => "step-finish",
            "tokens" => { "input" => 3, "output" => 4 },
            "cost" => 0.08288375
          }
        )
      end

      run = HQ::ManagedAgent::AgentRun.new(
        started_at: started_at,
        finished_at: finished_at,
        exit_code: 0,
        status: "succeeded",
        log_path: log_path,
        command: "opencode run"
      )
      agent = HQ::ManagedAgent.new(
        key: "opencode-summary-demo",
        name: "OpenCode Summary Demo",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "this is just a test. reply with OK",
        agent: "opencode",
        started_at: started_at,
        finished_at: finished_at,
        last_exit_code: 0,
        runs: [run],
        log_path: log_path
      )

      summary = agent.build_summary!
      assert(summary.include?("## Summary unavailable") && summary.include?("> OK"),
             "OpenCode fallback summary should explain and quote the text event, got #{summary.inspect}")
    end
  end

  def assert_utf8_raw_log_captures_memory_under_ascii_default_external
    old_default_external = Encoding.default_external
    Encoding.default_external = Encoding::US_ASCII

    Dir.mktmpdir("hq-managed-agent-utf8-log-test") do |dir|
      log_path = File.join(dir, "utf8.raw.log")
      started_at = Time.parse("2026-07-05 17:29:13")
      finished_at = started_at + 30
      line = JSON.generate(
        "type" => "item.completed",
        "item" => {
          "type" => "agent_message",
          "text" => "Résumé captured"
        }
      )
      File.binwrite(
        log_path,
        [
          "=== [#{started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ===",
          "workspace=#{dir}",
          "prompt=USER:",
          "Tell me about café highlights.",
          line
        ].join("\n") + "\n"
      )

      run = HQ::ManagedAgent::AgentRun.new(
        started_at: started_at,
        finished_at: finished_at,
        exit_code: 0,
        status: "succeeded",
        log_path: log_path,
        command: "codex test"
      )
      agent = HQ::ManagedAgent.new(
        key: "utf8-log-demo",
        name: "UTF-8 Log Demo",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "Tell me about café highlights.",
        agent: "codex",
        started_at: started_at,
        finished_at: finished_at,
        last_exit_code: 0,
        runs: [run],
        log_path: log_path
      )

      summary = agent.build_summary!
      assert(summary.include?("## Summary unavailable") && summary.include?("> Résumé captured"),
             "expected UTF-8 assistant context in fallback summary, got #{summary.inspect}")

      agent.send(:capture_run_memory!, run)
      assistant = HQ::AgentMemory.new(agent).events.find { |event| event["type"] == "assistant_message" }
      assert(assistant && assistant["content"] == "Résumé captured",
             "expected UTF-8 assistant memory event, got #{assistant.inspect}")
    end
  ensure
    Encoding.default_external = old_default_external if old_default_external
  end

  def assert_structured_output_summary_beats_later_agent_message
    Dir.mktmpdir("hq-managed-agent-structured-summary-test") do |dir|
      log_path = File.join(dir, "structured-summary.raw.log")
      started_at = Time.parse("2026-05-12 09:45:00")
      marker = "=== [#{started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ==="
      File.open(log_path, "w") do |f|
        f.puts marker
        f.puts "workspace=#{dir}"
        f.puts "prompt=Prefer structured output"
        f.puts JSON.generate(
          "type" => "assistant",
          "message" => {
            "role" => "assistant",
            "content" => [
              {
                "type" => "tool_use",
                "name" => "StructuredOutput",
                "input" => {
                  "status" => "success",
                  "summary" => "Structured summary wins.",
                  "inquiry" => nil,
                  "attachments" => nil
                }
              }
            ]
          }
        )
        f.puts JSON.generate(
          "type" => "assistant",
          "message" => {
            "role" => "assistant",
            "content" => [
              {
                "type" => "text",
                "text" => "Later plain agent message."
              }
            ]
          }
        )
      end

      agent = HQ::ManagedAgent.new(
        key: "structured-summary-demo",
        name: "Structured Summary Demo",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "Prefer structured output",
        agent: "claude",
        started_at: started_at,
        finished_at: started_at + 20,
        last_exit_code: 0,
        runs: [
          HQ::ManagedAgent::AgentRun.new(
            started_at: started_at,
            finished_at: started_at + 20,
            exit_code: 0,
            status: "success",
            log_path: log_path,
            command: "claude test"
          )
        ],
        log_path: log_path
      )

      summary = agent.build_summary!
      assert(summary == "Structured summary wins.",
             "structured output summary should beat later agent message, got #{summary.inspect}")
      assert(agent.structured_result&.dig("summary") == "Structured summary wins.",
             "expected StructuredOutput tool payload to populate structured_result")
    end
  end

  def assert_claude_scalar_json_structured_output_normalizes
    Dir.mktmpdir("hq-managed-agent-scalar-structured-test") do |dir|
      log_path = File.join(dir, "scalar-structured.raw.log")
      started_at = Time.parse("2026-05-12 10:15:00")
      inquiry = {
        "message" => "Release now?",
        "fields" => [
          {
            "key" => "confirm",
            "label" => "Confirm release",
            "description" => "Approve the release.",
            "input_type" => "boolean",
            "required" => true,
            "options" => nil
          }
        ]
      }
      attachments = [
        {
          "type" => "link",
          "title" => "Issue 9",
          "url" => "https://github.com/firewalker06/tycho/issues/9",
          "description" => "StructuredOutput compatibility issue."
        }
      ]
      summary_sections = [
        { "type" => "text", "text" => "Kept the legacy summary." },
        { "type" => "link", "text" => "Implementation", "url" => "https://github.com/firewalker06/tycho/pull/143" },
        { "type" => "attachment", "attachment" => attachments.first }
      ]
      File.open(log_path, "w") do |f|
        f.puts "=== [#{started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ==="
        f.puts "workspace=#{dir}"
        f.puts "prompt=Prefer scalar structured output"
        f.puts JSON.generate(
          "type" => "assistant",
          "message" => {
            "role" => "assistant",
            "content" => [
              {
                "type" => "tool_use",
                "name" => "StructuredOutput",
                "input" => {
                  "status" => "input_required",
                  "summary" => "Need release approval.",
                  "inquiry_json" => JSON.generate(inquiry),
                  "attachments_json" => JSON.generate(attachments),
                  "summary_sections_json" => JSON.generate(summary_sections)
                }
              }
            ]
          }
        )
      end

      agent = HQ::ManagedAgent.new(
        key: "scalar-structured-demo",
        name: "Scalar Structured Demo",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "Prefer scalar structured output",
        agent: "claude",
        started_at: started_at,
        finished_at: started_at + 20,
        last_exit_code: 0,
        runs: [
          HQ::ManagedAgent::AgentRun.new(
            started_at: started_at,
            finished_at: started_at + 20,
            exit_code: 0,
            status: "success",
            log_path: log_path,
            command: "claude test"
          )
        ],
        log_path: log_path
      )

      summary = agent.build_summary!
      structured = agent.structured_result
      assert(summary == "Need release approval.", "expected scalar structured summary")
      assert(structured["inquiry"]["message"] == "Release now?", "expected scalar inquiry JSON to normalize")
      assert(structured["inquiry"]["fields"].first["input_type"] == "boolean",
             "expected scalar inquiry fields to normalize")
      assert(structured["attachments"].first["url"] == "https://github.com/firewalker06/tycho/issues/9",
             "expected scalar attachments JSON to normalize")
      assert(structured["summary_sections"].map { |block| block["type"] } == %w[text link attachment],
             "expected scalar rich summary blocks to preserve their order")
      assert(structured.dig("summary_sections", 1, "url") == "https://github.com/firewalker06/tycho/pull/143" &&
             structured.dig("summary_sections", 2, "attachment", "url") == "https://github.com/firewalker06/tycho/issues/9",
             "expected scalar link and attachment blocks to normalize")
      assert(!structured.key?("inquiry_json"), "expected scalar inquiry field to be removed")
      assert(!structured.key?("attachments_json"), "expected scalar attachments field to be removed")
      assert(!structured.key?("summary_sections_json"), "expected scalar summary sections field to be removed")

      grilling = HQ::AgentResultNormalizer.new(workspace: dir).normalize_structured_result(
        "status" => "input_required",
        "summary" => "Need a design decision.",
        "inquiry" => {
          "question" => "Use the LLM only?",
          "recommendation" => "Prefer LLM-only for the first version.",
          "options" => ["LLM-only", "LLM plus detector", "Detector-only"]
        }
      )
      grilling_inquiry = grilling["inquiry"]
      assert(grilling_inquiry["message"] == "Use the LLM only?",
             "expected question-shaped Claude inquiries to retain their prompt")
      assert(grilling_inquiry.dig("fields", 0, "input_type") == "select" &&
             grilling_inquiry.dig("fields", 0, "options") == ["LLM-only", "LLM plus detector", "Detector-only"],
             "expected question-shaped Claude inquiries to become selectable fields")
    end
  end

  def assert_delegated_actions_are_saved_per_run
    Dir.mktmpdir("hq-delegated-summary") do |dir|
      first = HQ::ManagedAgent::AgentRun.new(run_id: "first", status: "running")
      agent = HQ::ManagedAgent.new(
        key: "parent", name: "Parent", project_key: "demo", template_key: "custom", workspace: dir,
        prompt: "Coordinate", log_path: File.join(dir, "parent.raw.log"), runs: [first],
        summary: "Done", structured_result: { "status" => "success", "summary" => "Done", "inquiry" => { "message" => "Choose" } }
      )
      memory = HQ::AgentMemory.new(agent)
      reference = { "agent_key" => "child", "name" => "Original name", "server_id" => "local-id", "native_session_id" => "SECRET_SESSION" }
      memory.append_delegation_event!("Created", event_id: "created", metadata: { "event" => "agent_created", "agent_reference" => reference })
      memory.append_delegation_event!("New creation audit", event_id: "new-created", metadata: {
        "event" => "agent_created", "agent_reference" => reference, "conversation_visible" => false
      })
      original_memory = File.binread(agent.memory_path)
      reloaded = HQ::ManagedAgent.from_hash(agent.to_hash)
      assert(HQ::AgentChatLog.new(reloaded).chat_blocks.any? { |block| block.content == "Created" } &&
             HQ::AgentChatLog.new(reloaded).chat_blocks.none? { |block| block.content == "New creation audit" },
             "expected old Created logs to stay visible and new creation audit records to be absent from Conversation")
      assert(File.binread(agent.memory_path) == original_memory, "expected Conversation reads to preserve saved memory bytes")
      chat_log = HQ::AgentChatLog.new(reloaded)
      assert(!chat_log.chat_text.include?("New creation audit"), "expected text Conversation to omit new creation records")
      chat_log.ensure_generated
      assert(File.read(reloaded.system_log_path).include?("New creation audit"), "expected the system log to retain creation audit evidence")
      2.times do
        memory.append_delegation_event!("Sent", event_id: "sent", metadata: {
          "event" => "agent_message_sent", "delivery_status" => "queued", "agent_reference" => reference, "message" => "SECRET_PROMPT"
        })
      end
      first.status = "success"
      agent.send(:capture_run_memory!, first)
      saved = memory.events.find { |event| event["type"] == "run_summary" }
      actions = saved.dig("metadata", "delegated_actions")
      assert(actions.map { |action| action["action"] } == %w[agent_created agent_created agent_message_sent],
             "expected each accepted action once, including new creation attribution excluded from Conversation")
      assert(actions.last["delivery_status"] == "queued", "expected accurate queued delivery")
      assert(!JSON.generate(actions).include?("SECRET"), "expected only safe reference fields, without prompts or sessions")
      assert(saved.dig("metadata", "inquiry", "message") == "Choose", "expected inquiry preservation")
      reference["name"] = "Changed later"
      memory.append_delegation_event!("Outside run", event_id: "outside", metadata: { "event" => "agent_created", "agent_reference" => reference })
      agent.send(:capture_run_memory!, first)
      assert(memory.events.find { |event| event["type"] == "run_summary" } == saved, "expected immutable Summary on replay")
      second = HQ::ManagedAgent::AgentRun.new(run_id: "second", status: "running")
      agent.runs << second
      memory.append_delegation_event!("Started", event_id: "started-second", metadata: { "event" => "agent_started", "agent_reference" => reference })
      second.status = "success"
      agent.send(:capture_run_memory!, second)
      restored = HQ::AgentMemory.new(HQ::ManagedAgent.from_hash(agent.to_hash)).events.select { |event| event["type"] == "run_summary" }
      assert(restored.length == 2, "expected replay to keep one Summary per run")
      assert(restored.last.dig("metadata", "delegated_actions").map { |action| action["event_id"] } == ["started-second"], "expected no cross-run or idle action leakage")
      assert(restored.first.dig("metadata", "delegated_actions", 0, "agent_reference", "name") == "Original name", "expected the saved name to survive reload")
    end
  end

  def assert_summary_sections_normalize_and_persist_with_run
    Dir.mktmpdir("hq-managed-agent-summary-sections-test") do |dir|
      inline_file = File.join(dir, "inline-notes.md")
      File.write(inline_file, "Inline attachment fixture.\n")
      agent = HQ::ManagedAgent.new(
        key: "summary-sections-agent", name: "Summary sections", project_key: "demo", template_key: "custom",
        workspace: dir, prompt: "Prompt", log_path: File.join(dir, "summary.raw.log"),
        structured_result: {
          "status" => "success", "summary" => "Legacy summary stays exactly as written.  ",
          "summary_sections" => [
            { "type" => "text", "text" => " Added section. " },
            { "type" => "attachment", "attachment" => { "type" => "link", "title" => "PR", "url" => "https://example.test/pr" } },
            { "type" => "attachment", "attachment" => { "type" => "file", "title" => "Notes", "path" => inline_file } },
            { "type" => "link", "text" => " ", "url" => "https://example.test/discarded" }
          ]
        }
      )
      normalized = agent.send(:normalize_structured_result, agent.structured_result)
      assert(normalized["summary"] == "Legacy summary stays exactly as written.",
             "expected legacy summary normalization to remain unchanged")
      assert(normalized["summary_sections"].map { |block| block["type"] } == %w[text attachment attachment],
             "expected invalid summary blocks to be removed")
      assert(normalized["attachments"].map { |attachment| attachment["type"] }.sort == %w[file link],
             "expected inline-only file and link attachments to join the same-run registry")

      agent.structured_result = normalized
      agent.instance_variable_set(:@summary, normalized["summary"])
      run = HQ::ManagedAgent::AgentRun.new(run_id: "summary-sections-run", status: "success")
      agent.send(:capture_run_memory!, run)
      event = HQ::AgentMemory.new(agent).events.find { |item| item["type"] == "run_summary" }
      assert(event.dig("metadata", "summary_sections") == normalized["summary_sections"],
             "expected sections to persist beside their run summary")
      assert(event.dig("metadata", "attachments") == normalized["attachments"],
             "expected same-run attachments to remain beside sections")
      reloaded = HQ::ManagedAgent.from_hash(agent.to_hash)
      restored = HQ::AgentMemory.new(reloaded).events.find { |item| item["type"] == "run_summary" }
      assert(restored.dig("metadata", "summary_sections") == normalized["summary_sections"],
             "expected sections to survive agent reload")
      assert(restored.dig("metadata", "attachments") == normalized["attachments"],
             "expected inline-only file and link attachments to survive reload")
    end
  end

  def assert_opencode_assistant_json_structured_output_normalizes
    payload = {
      "status" => "success",
      "summary" => "OpenCode summary.",
      "attachments" => [
        { "type" => "file", "path" => "/tmp/opencode-report.md" }
      ]
    }
    structured = HQ::AgentStructuredResult.normalize_payload(
      "type" => "text",
      "sessionID" => "opencode-session-1",
      "part" => {
        "type" => "text",
        "text" => "```json\n#{JSON.generate(payload)}\n```"
      }
    )

    assert(structured["summary"] == "OpenCode summary.",
           "expected OpenCode assistant JSON to normalize")
    assert(structured["attachments"].first["path"] == "/tmp/opencode-report.md",
           "expected OpenCode attachments to normalize")
  end

  def assert_final_output_checklist_is_ephemeral_execution_context
    Dir.mktmpdir("hq-managed-agent-checklist-test") do |dir|
      checklist = HQ::ManagedAgent::FINAL_OUTPUT_CHECKLIST
      assert(checklist.include?("For `summary`, write a concise operator-facing Markdown summary"),
             "final output guidance should explain the summary field")
      assert(checklist.include?("did not complete a requested change, answer, commit, review, or deliverable"),
             "final output guidance should distinguish no-op checks from completed work")
      assert(checklist.include?("quiet outcome that suppresses operator unread and push notifications"),
             "final output guidance should disclose the quiet no-action consequence")
      assert(checklist.include?(HQ::ManagedAgent::SUMMARY_SECTIONS_GUIDANCE),
             "final output guidance should include the shared summary sections decision rule")
      assert(checklist.include?(HQ::ManagedAgent::SUMMARY_SECTIONS_EXAMPLE),
             "final output guidance should include a strict Markdown list block example")
      log_path = File.join(dir, "checklist.raw.log")

      agent = HQ::ManagedAgent.new(
        key: "checklist",
        name: "Checklist",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "System prompt",
        agent: "codex",
        log_path: log_path
      )
      agent.add_user_message!("Create the plan")

      prompt = agent.send(:prompt_for_execution)
      assert(prompt.include?("USER:\nCreate the plan"),
             "composed prompt should include the persisted user message")
      assert(prompt.end_with?(checklist),
             "composed prompt should append the final output checklist")

      user_event = HQ::AgentMemory.new(agent).events.find { |event| event["type"] == "user_message" }
      assert(user_event["content"] == "Create the plan",
             "checklist should not be persisted into memory user messages")

      resumed_log_path = File.join(dir, "resumed.raw.log")
      prior_finished_at = Time.now - 60
      resumed = HQ::ManagedAgent.new(
        key: "checklist-resumed",
        name: "Checklist Resumed",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "System prompt",
        agent: "codex",
        session_id: "session-123",
        session_bootstrapped: true,
        runs: [
          HQ::ManagedAgent::AgentRun.new(
            started_at: prior_finished_at - 30,
            finished_at: prior_finished_at,
            exit_code: 0,
            status: "success",
            log_path: resumed_log_path,
            command: "codex exec"
          )
        ],
        log_path: resumed_log_path
      )
      resumed.add_user_message!("Attach the PR")

      resumed_prompt = resumed.send(:prompt_for_execution)
      assert(resumed_prompt.start_with?("Attach the PR"),
             "native resume prompt should start with the latest user message")
      assert(resumed_prompt.end_with?(checklist),
             "native resume prompt should append the final output checklist")

      resumed_user_event = HQ::AgentMemory.new(resumed).events.find { |event| event["type"] == "user_message" }
      assert(resumed_user_event["content"] == "Attach the PR",
             "native resume memory should keep the user message unchanged")
    end
  end

  def assert_current_agent_context_covers_root_delegation_and_skill_states
    Dir.mktmpdir("hq-agent-system-context-test") do |dir|
      root = HQ::ManagedAgent.new(
        key: "root-agent", name: "Root", project_key: "demo", template_key: "custom",
        workspace: dir, prompt: "Do work.", log_path: File.join(dir, "root.log")
      )
      root.define_singleton_method(:tycho_skill_installed?) { false }
      root_context = root.send(:current_agent_system_context)
      assert(root_context.include?("Tycho managed-agent context (trusted):"),
             "expected a clearly marked trusted Tycho context")
      assert(root_context.include?("Your agent key: root-agent"), "expected the root agent key")
      assert(root_context.include?("No parent agent is recorded for this root agent."),
             "expected root context not to invent a parent")
      assert(!root_context.include?("Tycho skill is installed"), "expected missing skills not to be advertised")

      delegated = HQ::ManagedAgent.new(
        key: "child-agent", name: "Child", project_key: "demo", template_key: "custom",
        workspace: dir, prompt: "Do delegated work.", log_path: File.join(dir, "child.log"),
        delegation_parent: { "server_id" => "local", "agent_key" => "archived-parent", "name" => "Mutable name" }
      )
      delegated.define_singleton_method(:tycho_skill_installed?) { true }
      delegated_context = delegated.send(:current_agent_system_context)
      assert(delegated_context.include?("Your delegating parent agent key: archived-parent"),
             "expected a recorded parent key even when the parent is unavailable")
      assert(!delegated_context.include?("Mutable name"),
             "expected trusted context to omit mutable parent fields")
      assert(delegated_context.include?("The Tycho skill is installed and usable"),
             "expected only a verified installed Tycho skill to be mentioned")

      %w[codex claude opencode pi].each do |harness|
        agent = HQ::ManagedAgent.new(
          key: "#{harness}-agent", name: harness, project_key: "demo", template_key: "custom",
          workspace: dir, prompt: "Prompt", agent: harness, log_path: File.join(dir, "#{harness}.log")
        )
        agent.define_singleton_method(:tycho_skill_installed?) { false }
        prompt = agent.send(:prompt_for_execution, response_style: "", include_hidden_guidance: false)
        assert(prompt.include?("Your agent key: #{harness}-agent"),
               "expected #{harness} cold launch prompt to include its agent context")
      end

      previous_harnesses = HQ.custom_harnesses
      HQ.custom_harnesses = %w[codex claude opencode pi].map do |adapter|
        HQ::HarnessConfig.new(key: "#{adapter}-context-wrapper", adapter:, execution_command: "#{adapter}-wrapper")
      end
      HQ.custom_harnesses.values.each do |profile|
        agent = HQ::ManagedAgent.new(
          key: "#{profile.key}-agent", name: profile.key, project_key: "demo", template_key: "custom",
          workspace: dir, prompt: "Prompt", agent: profile.key, log_path: File.join(dir, "#{profile.key}.log")
        )
        agent.define_singleton_method(:tycho_skill_installed?) { false }
        assert(agent.send(:prompt_for_execution, response_style: "", include_hidden_guidance: false)
                    .include?("Your agent key: #{profile.key}-agent"),
               "expected custom #{profile.adapter} adapter to reuse persisted agent context")
      end
    ensure
      HQ.custom_harnesses = previous_harnesses if defined?(previous_harnesses)
    end
  end

  def assert_agent_context_follows_each_user_prompt_without_memory_changes
    Dir.mktmpdir("hq-agent-context-order-test") do |dir|
      agent = HQ::ManagedAgent.new(
        key: "focus-order-agent", name: "Focus order", project_key: "demo", template_key: "custom",
        workspace: dir, prompt: "Base instructions.", log_path: File.join(dir, "focus-order.log"),
        messages: [
          { "role" => "system", "content" => "Base instructions." },
          { "role" => "user", "content" => "First request." },
          { "role" => "assistant", "content" => "First answer." },
          { "role" => "user", "content" => "Second request." }
        ]
      )
      agent.define_singleton_method(:tycho_skill_installed?) { false }
      memory = agent.send(:memory_store)
      memory.append_system_prompt!("Project system prompt", prompt_role: "project_context")
      memory.append_system_prompt!("Legacy Focus context", prompt_role: "agent_context")
      memory.append_system_prompt!("Additional system prompt")
      before_events = memory.events
      prompt = agent.send(:prompt_for_execution, response_style: "", include_hidden_guidance: false)
      focus_context = prompt.index("Focus is durable, current actionable state")

      assert(focus_context && focus_context > prompt.index("USER:\nSecond request."),
             "expected Focus guidance after the current user prompt")
      assert(!prompt.include?("USER:\nFirst request.\n") ||
             prompt.index("Focus is durable, current actionable state") > prompt.index("USER:\nFirst request."),
             "expected Focus guidance after prior user prompts in full transcript")
      assert(prompt.include?("Do not copy the run Summary into Focus."),
             "expected distinct Focus and Summary instructions")
      assert(!prompt.include?("Legacy Focus context"),
             "expected legacy stored Focus context to be omitted from execution prompt history")
      assert(agent.send(:composed_prompt).include?("Second request."),
             "expected legacy context filtering to preserve user conversation history")
      chat_messages = HQ::AgentChatLog.new(agent).chat_blocks.select { |block| block.kind == :message }
      system_messages = chat_messages.select { |block| block.role == "system" }.map(&:content)
      assert(!system_messages.any? { |content| content.include?("Legacy Focus context") },
             "expected Conversation to hide migrated legacy Focus context")
      assert(system_messages.include?("Base instructions.") &&
             !system_messages.include?("Project system prompt") &&
             system_messages.include?("Additional system prompt"),
             "expected Conversation to hide Tycho project context but preserve operator system prompts")
      assert(before_events == memory.events,
             "building an execution prompt must not change stored conversation history")

      adopted = HQ::ManagedAgent.new(
        key: "adopted-template-agent", name: "Adopted template", project_key: "demo", template_key: "custom",
        workspace: dir, prompt: "Operator base template.", schedule_key: "adopted-schedule"
      )
      HQ::AgentMemory.new(adopted).append_system_prompt!("Operator base template", prompt_role: "base")
      adopted_system = HQ::AgentChatLog.new(adopted).chat_blocks.select { |block| block.kind == :message && block.role == "system" }
      assert(adopted_system.any? { |block| block.content == "Operator base template" },
             "adopting a schedule must not hide an ordinary agent base template")

      quoted_agent = HQ::ManagedAgent.new(
        key: "focus-quote-agent", name: "Focus quote", project_key: "demo", template_key: "custom",
        workspace: dir, prompt: "Base instructions.", log_path: File.join(dir, "focus-quote.log")
      )
      quoted_agent.define_singleton_method(:tycho_skill_installed?) { false }
      context = quoted_agent.send(:current_agent_system_context)
      quoted_agent.send(:memory_store).append_user_message!(context)
      quoted_agent.send(:memory_store).append_assistant_message!(context)
      quoted_prompt = quoted_agent.send(:prompt_for_execution, response_style: "", include_hidden_guidance: false)
      assert(quoted_prompt.scan(context).length == 3,
             "expected quoted user and assistant context plus current trusted guidance")

      agent.reconcile_run_count!(1)
      agent.instance_variable_set(:@session_id, "focus-order-session")
      agent.instance_variable_set(:@runs, [HQ::ManagedAgent::AgentRun.new(started_at: Time.now - 60, finished_at: Time.now - 30, status: "success", agent: "codex")])
      agent.instance_variable_set(:@total_run_count, 1)
      resumed_prompt = agent.send(:prompt_for_execution, response_style: "", include_hidden_guidance: false)
      assert(resumed_prompt.include?("Focus is durable, current actionable state"),
             "expected Focus context in a native resumed prompt")
    end
  end

  def assert_current_agent_context_reaches_real_root_and_delegated_launches
    Dir.mktmpdir("hq-agent-system-context-launch-test") do |dir|
      capture_dir = File.join(dir, "captures")
      FileUtils.mkdir_p(capture_dir)
      harness = File.join(dir, "capture-harness.sh")
      File.write(harness, <<~SH)
        #!/bin/sh
        last=""
        for argument in "$@"; do last="$argument"; done
        if [ "$last" = "-" ]; then last=$(cat); fi
        printf '%s\\n---\\n' "$last" >> "$TYCHO_TEST_CONTEXT_CAPTURE_DIR/$TYCHO_AGENT_KEY"
      SH
      FileUtils.chmod(0o755, harness)
      previous_codex_bin = ENV["TYCHO_CODEX_BIN"]
      ENV["TYCHO_CODEX_BIN"] = harness
      previous_capture_dir = ENV["TYCHO_TEST_CONTEXT_CAPTURE_DIR"]
      ENV["TYCHO_TEST_CONTEXT_CAPTURE_DIR"] = capture_dir

      root = HQ::ManagedAgent.new(
        key: "launched-root", name: "Launched root", project_key: "demo", template_key: "custom",
        workspace: dir, prompt: "Root request.", agent: "codex", log_path: File.join(dir, "root.log")
      )
      child = HQ::ManagedAgent.new(
        key: "launched-child", name: "Launched child", project_key: "demo", template_key: "custom",
        workspace: dir, prompt: "Child request.", agent: "codex", log_path: File.join(dir, "child.log"),
        delegation_parent: { "server_id" => "local", "agent_key" => "launched-root" }
      )
      [root, child].each { |agent| agent.define_singleton_method(:tycho_skill_installed?) { false } }
      root.start!
      child.start!
      deadline = Time.now + 5
      sleep 0.05 until %w[launched-root launched-child].all? { |key| File.file?(File.join(capture_dir, key)) } || Time.now >= deadline
      root_prompt = File.read(File.join(capture_dir, "launched-root"))
      child_prompt = File.read(File.join(capture_dir, "launched-child"))
      assert(root_prompt.include?("Your agent key: launched-root") && root_prompt.include?("No parent agent is recorded"),
             "expected the real root harness launch to receive root context")
      assert(child_prompt.include?("Your agent key: launched-child") && child_prompt.include?("parent agent key: launched-root"),
             "expected the real delegated harness launch to receive its trusted parent context")
    ensure
      root&.retire_for_archive! if root&.running?
      child&.retire_for_archive! if child&.running?
      previous_codex_bin ? ENV["TYCHO_CODEX_BIN"] = previous_codex_bin : ENV.delete("TYCHO_CODEX_BIN")
      previous_capture_dir ? ENV["TYCHO_TEST_CONTEXT_CAPTURE_DIR"] = previous_capture_dir : ENV.delete("TYCHO_TEST_CONTEXT_CAPTURE_DIR")
    end
  end

  def assert_summary_sections_guidance_reaches_every_harness_run
    %w[codex claude opencode pi].each do |harness|
      cold = HQ::ManagedAgent.new(
        key: "#{harness}-summary-guidance-cold",
        name: "#{harness.capitalize} Summary Guidance Cold",
        project_key: "demo",
        template_key: "custom",
        workspace: Dir.tmpdir,
        prompt: "Complete a substantive review.",
        agent: harness
      )
      assert_summary_sections_guidance(cold.send(:build_command).then { |value| value[:stdin_data] || value.fetch(:command).last }, harness, "cold")

      resumed = HQ::ManagedAgent.new(
        key: "#{harness}-summary-guidance-resumed",
        name: "#{harness.capitalize} Summary Guidance Resumed",
        project_key: "demo",
        template_key: "custom",
        workspace: Dir.tmpdir,
        prompt: "Original prompt.",
        agent: harness,
        session_id: "#{harness}-summary-guidance-session",
        session_bootstrapped: true,
        runs: [
          HQ::ManagedAgent::AgentRun.new(
            started_at: Time.now - 60,
            finished_at: Time.now - 30,
            exit_code: 0,
            status: "success"
          )
        ]
      )
      resumed.add_user_message!("Continue the substantive review.")
      assert_summary_sections_guidance(resumed.send(:build_command).then { |value| value[:stdin_data] || value.fetch(:command).last }, harness, "resumed")
    end
  end

  def assert_queue_work_contract_reaches_every_harness
    Dir.mktmpdir("hq-queue-work-harness-test") do |dir|
      %w[codex claude opencode pi].each do |harness|
        agent = HQ::ManagedAgent.new(
          key: "#{harness}-queue-work", name: "#{harness} QueueWork", project_key: "web",
          template_key: "custom", workspace: dir, prompt: "Coordinate work", agent: harness,
          log_path: File.join(dir, "#{harness}.raw.log")
        )
        agent.enqueue_prompt!(prompt: "Delegated agent reports:\n{\"type\":\"delegated_agent_reports\",\"reports\":[]}",
                              source: "delegation_callback", id: "#{harness}-report")
        agent.enqueue_prompt!(prompt: "Apply the required user instruction", source: "user", id: "#{harness}-user")
        batch = agent.open_queue_work_batch!
        prompt = agent.send(:prompt_for_execution, response_style: "", include_hidden_guidance: false)
        assert(prompt.start_with?("[TYCHO QUEUE WORK CONTRACT — REQUIRED]") &&
               prompt.include?(%Q{"batch_id":"#{batch['id']}"}) &&
               prompt.include?(%Q{"entry_ids":["#{harness}-report","#{harness}-user"]}) &&
               prompt.index("Apply the required user instruction") < prompt.index("Delegated agent reports:"),
               "expected #{harness} to receive the same instructions-first canonical QueueWork contract")
      end
    end
  end

  def assert_summary_sections_guidance(prompt, harness, phase)
    assert(prompt.include?("Always provide a non-empty `summary`"),
           "expected #{phase} #{harness} prompt to require the compact summary")
    assert(prompt.include?("Set `summary_sections` to `null` for simple runs"),
           "expected #{phase} #{harness} prompt to define the null case")
    assert(prompt.include?("For substantive runs such as investigations, reviews, builds, or plans"),
           "expected #{phase} #{harness} prompt to define when rich sections are useful")
    assert(prompt.include?("Markdown `text` blocks") &&
           prompt.include?(HQ::ManagedAgent::SUMMARY_SECTIONS_EXAMPLE),
           "expected #{phase} #{harness} prompt to include Markdown list encoding guidance")
  end

  def assert_agent_result_schema_describes_summary
    schema_path = File.expand_path("../config/schemas/agent_result.json", __dir__)
    schema = JSON.parse(File.read(schema_path))
    description = schema.dig("properties", "summary", "description").to_s
    statuses = schema.dig("properties", "status", "enum")
    status_description = schema.dig("properties", "status", "description").to_s

    assert(description.include?("Remote UI Summary page"),
           "agent result schema should describe how to write the summary field")
    assert(statuses.include?("no_action_needed"),
           "canonical agent result schema should allow no_action_needed")
    assert(status_description.include?("observational or recurring check") &&
           status_description.include?("quiet outcome"),
           "canonical status schema should define no-action semantics and consequences")
    sections = schema.dig("properties", "summary_sections")
    assert(schema.fetch("required").include?("summary_sections") && sections.fetch("type") == %w[array null],
           "agent result schema should require nullable structured summary sections")
    assert(sections.dig("items", "required") == %w[type text url attachment] &&
           sections.dig("items", "properties", "type", "enum") == %w[text link attachment],
           "agent result schema should require ordered rich summary blocks")
    sections_description = sections.fetch("description")
    assert(sections_description.include?("Set summary_sections to null for simple runs") &&
           sections_description.include?("For substantive runs such as investigations, reviews, builds, or plans") &&
           sections_description.include?("Example Markdown list block"),
           "agent result schema should explain when and how to produce rich summary blocks")

    old_schema_path = replace_constant(HQ, :AGENT_RESULT_SCHEMA, schema_path)
    agent = HQ::ManagedAgent.new(
      key: "schema-statuses",
      name: "Schema Statuses",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "System prompt",
      agent: "claude"
    )
    claude_schema = JSON.parse(agent.send(:canonical_result_schema_json))
    assert(claude_schema == schema,
           "Claude should receive the same canonical result schema as Codex")
  ensure
    replace_constant(HQ, :AGENT_RESULT_SCHEMA, old_schema_path) if old_schema_path
  end

  def assert_harness_structured_output_contracts
    schema = JSON.parse(File.read(HQ::AGENT_RESULT_SCHEMA))
    claude = HQ::ManagedAgent.new(
      key: "claude-output-contract",
      name: "Claude Output Contract",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "System prompt",
      agent: "claude"
    )
    command = claude.send(:build_command).fetch(:command)
    claude_schema = JSON.parse(command.fetch(command.index("--json-schema") + 1))
    assert(claude_schema == schema,
           "Claude command should pass the canonical Codex schema without compatibility fields")

    codex = HQ::ManagedAgent.new(
      key: "codex-output-contract",
      name: "Codex Output Contract",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "System prompt",
      agent: "codex"
    )
    codex_prompt = codex.send(:prompt_for_execution, response_style: nil)
    assert(!codex_prompt.include?("TYCHO STRUCTURED OUTPUT:"),
           "Codex should continue relying on its native output schema")

    opencode = HQ::ManagedAgent.new(
      key: "opencode-output-contract",
      name: "OpenCode Output Contract",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "System prompt",
      agent: "opencode"
    )
    opencode_prompt = opencode.send(:prompt_for_execution, response_style: nil)
    assert(opencode_prompt.include?("TYCHO STRUCTURED OUTPUT:"),
           "cold OpenCode prompt should include structured-output guidance")
    assert(opencode_prompt.include?(JSON.generate(schema)),
           "cold OpenCode prompt should include the exact canonical schema")
    visible_prompt = opencode.send(
      :prompt_for_execution,
      response_style: nil,
      include_hidden_guidance: false
    )
    assert(!visible_prompt.include?("TYCHO STRUCTURED OUTPUT:"),
           "OpenCode schema guidance should be omitted from the raw prompt header parsed by both UIs")
    assert(!opencode.send(:composed_prompt).include?("TYCHO STRUCTURED OUTPUT:"),
           "OpenCode schema guidance should remain outside persistent prompt memory")
    memory = JSON.generate(opencode.send(:memory_store).events)
    assert(!memory.include?("TYCHO STRUCTURED OUTPUT:"),
           "OpenCode schema guidance should remain hidden from TUI and Remote UI history")

    pi = HQ::ManagedAgent.new(
      key: "pi-output-contract",
      name: "Pi Output Contract",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "System prompt",
      agent: "pi"
    )
    pi_prompt = pi.send(:prompt_for_execution, response_style: nil)
    assert(pi_prompt.include?("TYCHO STRUCTURED OUTPUT:") && pi_prompt.include?(JSON.generate(schema)),
           "cold Pi prompts should receive execution-only canonical schema guidance")
    assert(pi.send(:structured_output_correction_supported?),
           "Pi should use native-session structured-output correction")
    assert(!pi.send(:prompt_for_execution, response_style: nil, include_hidden_guidance: false)
              .include?("TYCHO STRUCTURED OUTPUT:"),
           "Pi schema guidance should stay out of visible prompt history")

    resumed = HQ::ManagedAgent.new(
      key: "opencode-output-contract-resumed",
      name: "OpenCode Output Contract Resumed",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "System prompt",
      agent: "opencode",
      session_id: "opencode-session",
      runs: [
        HQ::ManagedAgent::AgentRun.new(
          started_at: Time.now - 60,
          finished_at: Time.now - 30,
          exit_code: 0,
          status: "success"
        )
      ]
    )
    resumed_prompt = resumed.send(:prompt_for_execution, response_style: nil)
    assert(!resumed_prompt.include?("TYCHO STRUCTURED OUTPUT:"),
           "resumed OpenCode sessions should rely on the schema sent in their initial prompt")
  end

  def assert_no_action_status_conflicts_are_normalized
    normalizer = HQ::AgentResultNormalizer.new(workspace: Dir.tmpdir)

    no_op = normalizer.normalize_structured_result(
      "status" => "no_action_needed",
      "summary" => "Checked open pull requests. No new or changed PR needs review."
    )
    assert(no_op["status"] == "no_action_needed",
           "legitimate observational no-op checks should retain no_action_needed")

    completed_work = normalizer.normalize_structured_result(
      "status" => "no_action_needed",
      "summary" => "Implemented the requested prompt changes and committed the result."
    )
    assert(completed_work["status"] == "success",
           "no-action results that explicitly report completed work should normalize to success")

    inquiry = normalizer.normalize_structured_result(
      "status" => "no_action_needed",
      "summary" => "Need operator confirmation before continuing.",
      "inquiry" => {
        "message" => "Proceed with deployment?",
        "fields" => [
          {
            "key" => "proceed",
            "label" => "Proceed",
            "description" => nil,
            "input_type" => "boolean",
            "required" => true,
            "options" => nil
          }
        ]
      }
    )
    assert(inquiry["status"] == "input_required",
           "no-action results with a structured inquiry should normalize to input_required")
  end

  def assert_agent_updates_replace_the_prior_base_prompt
    Dir.mktmpdir("hq-managed-agent-prompt-replacement-test") do |dir|
      created_at = Time.now
      agent = HQ::ManagedAgent.new(
        key: "prompt-replacement",
        name: "Prompt Replacement",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "Original base prompt",
        agent: "codex",
        log_path: File.join(dir, "prompt-replacement.raw.log"),
        messages: [
          HQ::ManagedAgent::AgentMessage.new(
            role: "system",
            content: "Project:\n- Key: demo\n- Name: Demo\n- Path: #{dir}",
            created_at:
          ),
          HQ::ManagedAgent::AgentMessage.new(role: "system", content: "Original base prompt", created_at:)
        ]
      )

      agent.update!(
        name: agent.name,
        template_key: agent.template_key,
        workspace: agent.workspace,
        prompt: "Replacement base prompt",
        sandbox_mode: agent.sandbox_mode,
        agent: agent.agent,
        model: agent.model,
        reasoning_effort: agent.reasoning_effort
      )

      prompt = agent.send(:composed_prompt)
      assert(prompt.include?("Project:\n- Key: demo"),
             "agent update should preserve project context")
      assert(!prompt.include?("Original base prompt"),
             "agent update should remove the prior base prompt from cold replay")
      assert(prompt.scan("Replacement base prompt").length == 1,
             "agent update should retain exactly one replacement base prompt")

      agent.update!(
        name: agent.name,
        template_key: agent.template_key,
        workspace: agent.workspace,
        prompt: "Final base prompt",
        sandbox_mode: agent.sandbox_mode,
        agent: agent.agent,
        model: agent.model,
        reasoning_effort: agent.reasoning_effort
      )
      next_prompt = agent.send(:composed_prompt)
      assert(!next_prompt.include?("Original base prompt") && !next_prompt.include?("Replacement base prompt"),
             "repeated agent updates should retire every prior active base prompt")
      assert(next_prompt.scan("Final base prompt").length == 1,
             "repeated agent updates should retain exactly one final base prompt")
    end
  end

  def assert_initial_user_message_attachments_seed_memory
    Dir.mktmpdir("hq-managed-agent-attachment-seed-test") do |dir|
      File.write(File.join(dir, "seeded-notes.md"), "# Seeded notes\n")
      attachment = {
        "kind" => "document",
        "title" => "seeded-notes.md",
        "url" => File.join(dir, "seeded-notes.md")
      }
      agent = HQ::ManagedAgent.new(
        key: "seeded-attachments",
        name: "Seeded Attachments",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "System prompt",
        agent: "codex",
        log_path: File.join(dir, "seeded.raw.log"),
        messages: [
          HQ::ManagedAgent::AgentMessage.new(role: "system", content: "System prompt", created_at: Time.now),
          HQ::ManagedAgent::AgentMessage.new(
            role: "user",
            content: "Read the uploaded notes.",
            created_at: Time.now,
            metadata: { "attachments" => [attachment] }
          )
        ]
      )

      event = HQ::AgentMemory.new(agent).events.find { |item| item["type"] == "user_message" }
      assert(event.dig("metadata", "attachments", 0, "title") == "seeded-notes.md",
             "expected seeded user message attachments to persist in memory")
    end
  end

  def assert_agent_runner_warns_when_command_cannot_execute
    Dir.mktmpdir("hq-agent-runner-test") do |dir|
      status_path = File.join(dir, "runner.status")
      missing_command = File.join(dir, "missing-agent-command")
      agent = HQ::ManagedAgent.new(
        key: "runner",
        name: "Runner",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "System prompt",
        agent: "codex",
        log_path: File.join(dir, "runner.raw.log")
      )

      output = IO.popen(
        { "TYCHO_STATUS_PATH" => status_path, "TYCHO_AGENT_KEY" => agent.key },
        [RbConfig.ruby, "--disable-gems", HQ::ManagedAgent::CLI_EXECUTABLE_PATH,
         "agent-runner", agent.key, "--", missing_command],
        err: %i[child out],
        &:read
      )

      assert($?.exitstatus == 127, "expected runner to exit 127 for missing command")
      assert(File.read(status_path) == "127", "expected runner status file to record 127")
      assert(output.include?("failed to execute #{missing_command.inspect}"),
             "expected missing command warning in runner output")
    end
  end

  def assert_deleted_ruby_executable_resolves_current_path_or_actionable_recovery
    Dir.mktmpdir("hq-current-ruby-test") do |dir|
      replacement = File.join(dir, "ruby")
      FileUtils.ln_s(RbConfig.ruby, replacement)
      original_ruby = RbConfig.method(:ruby)
      original_path = ENV["PATH"]
      RbConfig.define_singleton_method(:ruby) { "/deleted/ruby-4.0.7/bin/ruby" }
      ENV["PATH"] = dir
      agent = HQ::ManagedAgent.new(
        key: "ruby-resolution-agent", name: "Ruby Resolution", project_key: "demo", template_key: "custom",
        workspace: dir, prompt: "Work", agent: "codex", log_path: File.join(dir, "raw.log")
      )

      assert(agent.send(:current_ruby_executable) == replacement,
             "expected a deleted daemon Ruby path to resolve the current PATH executable at launch time")
      ENV["PATH"] = ""
      error = begin
        agent.send(:current_ruby_executable)
        nil
      rescue Errno::ENOENT => e
        e
      end
      assert(error&.message&.include?("restart Tycho before retrying the queue"),
             "expected missing replacement Ruby guidance to give an actionable retry recovery")
    ensure
      RbConfig.define_singleton_method(:ruby, original_ruby) if original_ruby
      ENV["PATH"] = original_path
    end
  end

  def assert_poll_stops_stale_unstructured_output
    with_stale_output_agent("Waiting for interactive setup") do |agent|
      pid = agent.pid
      agent.poll!
      wait_for_process_exit(pid)

      assert(!agent.running?, "expected stale unstructured output to be stopped")
      assert(agent.status == "stopped",
             "expected stale unstructured output to finalize as stopped, got #{agent.status.inspect}")
      assert(agent.last_exit_code == 143,
             "expected stopped process to preserve its SIGTERM exit status, got #{agent.last_exit_code.inspect}")
      assert(agent.latest_inquiry.nil?, "expected automatic stop not to synthesize an inquiry")
      assert(agent.last_summary.include?("no structured agent output"),
             "expected the automatic stop summary to explain the missing JSON output")
    end
  end

  def assert_poll_preserves_stale_structured_output
    with_stale_output_agent('{"type":"system","session_id":"structured-session"}') do |agent|
      agent.poll!

      assert(agent.running?, "expected a process with structured output to keep running")
    end
  end

  def with_stale_output_agent(output)
    old_harnesses = HQ.custom_harnesses
    Dir.mktmpdir("hq-direct-output-timeout-test") do |dir|
      harness = File.join(dir, "direct-output-harness")
      File.write(harness, <<~SH)
        #!/bin/sh
        echo '#{output}'
        sleep 30
      SH
      File.chmod(0o755, harness)
      HQ.custom_harnesses = [
        HQ::HarnessConfig.new(
          key: "direct-output",
          adapter: "claude",
          execution_command: [harness]
        )
      ]
      agent = HQ::ManagedAgent.new(
        key: "direct-output-agent",
        name: "Direct Output Agent",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "System prompt",
        agent: "direct-output",
        response_style: false,
        log_path: File.join(dir, "direct-output.raw.log")
      )

      agent.start!
      deadline = Time.now + 5
      sleep 0.05 until File.exist?(agent.raw_log_path) &&
                       File.read(agent.raw_log_path).include?(output) ||
                       Time.now >= deadline
      stale_at = Time.now - HQ::ManagedAgent::DIRECT_OUTPUT_IDLE_TIMEOUT_SECONDS - 5
      File.utime(stale_at, stale_at, agent.raw_log_path)
      yield agent
    ensure
      agent&.retire_for_archive! if agent&.running?
    end
  ensure
    HQ.custom_harnesses = old_harnesses
  end

  def wait_for_process_exit(pid, timeout: 2.0)
    return unless pid

    deadline = Time.now + timeout
    while process_alive?(pid) && Time.now < deadline
      sleep 0.05
    end
  end

  def process_alive?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH, Errno::EPERM
    false
  end

  def process_group_alive?(pid)
    Process.kill(0, -pid)
    true
  rescue Errno::ESRCH, Errno::EPERM
    false
  end

  def assert_external_process_environment_removes_ruby_loader_state
    agent = HQ::ManagedAgent.new(
      key: "env-agent",
      name: "Env Agent",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.pwd,
      prompt: "System prompt",
      agent: "claude"
    )

    env = agent.send(
      :external_process_environment,
      "BUNDLE_GEMFILE" => "/custom/Gemfile",
      "CUSTOM" => "1",
      "TYCHO_GITHUB_TOKEN" => "must-not-reach-agent",
      "TYCHO_REMOTE_TOKEN" => "must-not-reach-agent"
    )

    assert(env["BUNDLE_BIN_PATH"].nil?, "expected Bundler bin path to be cleared for harnesses")
    assert(env.key?("BUNDLER_SETUP") && env["BUNDLER_SETUP"].nil?,
           "expected Bundler setup hook to be cleared for harnesses")
    assert(env["RUBYOPT"].nil?, "expected Ruby loader options to be cleared for harnesses")
    assert(env["GEM_HOME"].nil?, "expected Ruby gem home to be cleared for harnesses")
    assert(env["BUNDLE_GEMFILE"] == "/custom/Gemfile", "expected explicit harness env to remain authoritative")
    assert(env["CUSTOM"] == "1", "expected explicit harness env to be preserved")
    assert(env.key?("TYCHO_GITHUB_TOKEN") && env["TYCHO_GITHUB_TOKEN"].nil?,
           "expected the legacy GitHub token to be removed from harnesses")
    assert(env.key?("TYCHO_REMOTE_TOKEN") && env["TYCHO_REMOTE_TOKEN"].nil?,
           "expected the Remote API bearer token to be removed from harnesses")

    runner_output = IO.popen(
      agent.send(:external_process_environment, {}),
      [
        RbConfig.ruby,
        "--disable-gems",
        "-I", File.expand_path("../lib", __dir__),
        "-r", "hq/domain/agent_correction_runner",
        "-e", 'STDOUT.write("runner-loaded")'
      ],
      err: %i[child out],
      &:read
    )
    assert($?.success? && runner_output == "runner-loaded",
           "expected sanitized environment to execute the correction runner, got #{runner_output.inspect}")
  end

  def assert_non_correction_start_clears_inherited_native_ack_delegation
    previous_flag = ENV["TYCHO_NATIVE_ACK_DELEGATED"]
    previous_opencode_bin = ENV["TYCHO_OPENCODE_BIN"]
    Dir.mktmpdir("hq-native-ack-environment-test") do |dir|
      capture_path = File.join(dir, "native-environment.txt")
      harness = File.join(dir, "opencode")
      File.write(harness, <<~RUBY)
        #!/usr/bin/env ruby
        File.write(#{capture_path.inspect}, ENV.key?("TYCHO_NATIVE_ACK_DELEGATED") ? "inherited" : "unset")
      RUBY
      FileUtils.chmod(0o755, harness)
      ENV["TYCHO_NATIVE_ACK_DELEGATED"] = "1"
      ENV["TYCHO_OPENCODE_BIN"] = harness
      agent = HQ::ManagedAgent.new(
        key: "native-ack-environment", name: "Native Ack Environment", project_key: "demo",
        template_key: "custom", workspace: dir, prompt: "System prompt", agent: "opencode",
        response_style: false, log_path: File.join(dir, "native-ack.raw.log")
      )

      agent.define_singleton_method(:structured_output_correction_supported?) { false }
      agent.start!
      deadline = Time.now + 5
      sleep 0.01 while agent.running? && Time.now < deadline
      agent.poll!

      assert(File.read(capture_path) == "unset" && agent.last_run.metadata["native_start_acknowledged"] == true &&
             agent.last_run.exit_code == 0,
             "expected a non-correction launch to clear the inherited delegated-ack flag and acknowledge native start")
    end
  ensure
    previous_flag ? ENV["TYCHO_NATIVE_ACK_DELEGATED"] = previous_flag : ENV.delete("TYCHO_NATIVE_ACK_DELEGATED")
    previous_opencode_bin ? ENV["TYCHO_OPENCODE_BIN"] = previous_opencode_bin : ENV.delete("TYCHO_OPENCODE_BIN")
  end

  def assert_internal_runners_ignore_incompatible_json_gems
    old_harnesses = HQ.custom_harnesses
    Dir.mktmpdir("hq-incompatible-json-test") do |dir|
      gem_home = File.join(dir, "gems")
      { "json" => "raise LoadError, \"linked to incompatible libruby - json/ext/parser.bundle\"",
        "runner_probe" => "RUNNER_PROBE = \"harness gems loaded\"" }.each do |name, source|
        library = File.join(gem_home, "gems", "#{name}-999.0.0", "lib")
        FileUtils.mkdir_p(library)
        FileUtils.mkdir_p(File.join(gem_home, "specifications"))
        File.write(File.join(library, "#{name}.rb"), source)
        File.write(File.join(gem_home, "specifications", "#{name}-999.0.0.gemspec"), <<~RUBY)
          Gem::Specification.new do |spec|
            spec.name = #{name.inspect}
            spec.version = "999.0.0"
            spec.summary = "Runner isolation regression fixture"
            spec.authors = ["Tycho test"]
            spec.files = ["lib/#{name}.rb"]
            spec.require_paths = ["lib"]
          end
        RUBY
      end

      env = { "GEM_HOME" => gem_home, "GEM_PATH" => gem_home }
      output = IO.popen(
        HQ::HarnessExecution.environment(env),
        [RbConfig.ruby, "-rjson", "-e", "exit 0"], err: %i[child out], &:read
      )
      assert(!$?.success? && output.include?("linked to incompatible libruby"),
             "expected fixture to reproduce the incompatible JSON LoadError, got #{output.inspect}")

      event = JSON.generate(
        "type" => "assistant", "session_id" => "isolated-json-session",
        "message" => { "role" => "assistant", "content" => [
          { "type" => "tool_use", "name" => "StructuredOutput", "input" => {
            "status" => "success", "summary" => "Harness gems loaded through both isolated runners.",
            "summary_sections_json" => "null", "inquiry_json" => "null",
            "attachments_json" => "null", "memory_handoff" => nil
          } }
        ] }
      )
      harness = File.join(dir, "harness.rb")
      File.write(harness, <<~RUBY)
        require "runner_probe"
        abort "harness lost RubyGems" unless defined?(Gem) && RUNNER_PROBE == "harness gems loaded"
        abort "server credentials leaked" if ENV["TYCHO_GITHUB_TOKEN"] || ENV["TYCHO_REMOTE_TOKEN"]
        STDOUT.puts(#{event.inspect})
      RUBY
      HQ.custom_harnesses = [HQ::HarnessConfig.new(
        key: "isolated-json", adapter: "claude",
        execution_command: ["env", "GEM_HOME=#{gem_home}", "GEM_PATH=#{gem_home}", RbConfig.ruby, harness]
      )]
      agent = HQ::ManagedAgent.new(
        key: "isolated-json-agent", name: "Isolated JSON", project_key: "demo", template_key: "custom",
        workspace: dir, prompt: "Test runner isolation", agent: "isolated-json",
        log_path: File.join(dir, "agent.raw.log")
      )
      agent.start!
      50.times do
        break unless agent.running?

        sleep 0.1
        agent.poll!
      end
      agent.poll!
      log = File.read(agent.log_path)
      assert(agent.last_exit_code == 0, "expected both runners to ignore incompatible JSON, log: #{log}")
      assert(agent.structured_result&.fetch("status") == "success",
             "expected correction runner to validate harness output")
      assert(agent.messages.any? { |message| message.content.include?("Harness gems loaded") },
             "expected stream recorder to persist harness output")
    end
  ensure
    HQ.custom_harnesses = old_harnesses if defined?(old_harnesses)
  end

  def assert_start_spawns_harness_through_validation_runner
    old_harnesses = HQ.custom_harnesses
    Dir.mktmpdir("hq-direct-harness-test") do |dir|
      harness = File.join(dir, "direct-harness")
      File.write(harness, <<~SH)
        #!/bin/sh
        IFS= read -r prompt_line
        if [ "$prompt_line" != "SYSTEM:" ]; then
          echo "managed child did not receive the composed prompt on stdin"
          exit 42
        fi
        printf '%s\n' '{"type":"assistant","session_id":"validation-session","message":{"role":"assistant","content":[{"type":"tool_use","name":"StructuredOutput","input":{"status":"success","summary":"Validated through runner.","summary_sections_json":"null","inquiry_json":"null","attachments_json":"null","memory_handoff":null}}]}}'
        exit 0
      SH
      File.chmod(0o755, harness)
      HQ.custom_harnesses = [
        HQ::HarnessConfig.new(
          key: "direct-wrapper",
          adapter: "claude",
          execution_command: ["env", "FOO=bar", harness]
        )
      ]
      agent = HQ::ManagedAgent.new(
        key: "direct-wrapper-agent",
        name: "Direct Wrapper Agent",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "System prompt",
        agent: "direct-wrapper",
        log_path: File.join(dir, "direct.raw.log")
      )

      agent.start!
      30.times do
        break unless agent.running?

        sleep 0.1
        agent.poll!
      end
      agent.poll!

      log = File.read(agent.log_path)
      run = agent.last_run
      restored_run = HQ::ManagedAgent::AgentRun.from_hash(run.to_hash)
      assert(agent.last_exit_code == 0, "expected validated harness to exit cleanly, log: #{log}")
      assert(log.include?("Validated through runner."), "expected validation runner to stream harness output")
      assert(run.log_start_offset.is_a?(Integer) && run.log_start_offset.positive?,
             "expected the run to record its raw-log byte offset")
      assert(restored_run.log_start_offset == run.log_start_offset,
             "expected the raw-log byte offset to persist with the run")

      agent.define_singleton_method(:read_log_tail_lines) do |**|
        raise "offset reads should not scan the accumulated raw log"
      end
      run_lines = agent.send(:current_run_log_lines)
      assert(run_lines.any? { |line| line.include?("Validated through runner.") },
             "expected the persisted byte offset to read the completed run directly")
    end
  ensure
    HQ.custom_harnesses = old_harnesses if defined?(old_harnesses)
  end

  def assert_running_harness_persists_assistant_messages_incrementally
    old_harnesses = HQ.custom_harnesses
    Dir.mktmpdir("hq-incremental-harness-test") do |dir|
      harness = File.join(dir, "incremental-harness")
      progress = JSON.generate(
        "type" => "assistant",
        "session_id" => "incremental-session",
        "message" => {
          "role" => "assistant",
          "content" => [{ "type" => "text", "text" => "Incremental progress." }]
        }
      )
      result = JSON.generate(
        "type" => "assistant",
        "session_id" => "incremental-session",
        "message" => {
          "role" => "assistant",
          "content" => [{
            "type" => "tool_use",
            "name" => "StructuredOutput",
            "input" => {
              "status" => "success",
              "summary" => "Incremental final.",
              "summary_sections_json" => "null",
              "inquiry_json" => "null",
              "attachments_json" => "null",
              "memory_handoff" => nil
            }
          }]
        }
      )
      File.write(harness, <<~SH)
        #!/bin/sh
        printf '%s\n' '#{progress}'
        sleep 1
        printf '%s\n' '#{result}'
      SH
      File.chmod(0o755, harness)
      HQ.custom_harnesses = [
        HQ::HarnessConfig.new(
          key: "incremental-wrapper",
          adapter: "claude",
          execution_command: [harness]
        )
      ]
      agent = HQ::ManagedAgent.new(
        key: "incremental-wrapper-agent",
        name: "Incremental Wrapper Agent",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "System prompt",
        agent: "incremental-wrapper",
        log_path: File.join(dir, "incremental.raw.log")
      )

      agent.start!
      deadline = Time.now + 3
      memory = HQ::AgentMemory.new(agent)
      until memory.events.any? { |event| event["content"] == "Incremental progress." } || Time.now >= deadline
        sleep 0.02
      end

      assert(agent.running?,
             "expected harness to remain running after the progress event; events=#{memory.events.inspect}; " \
             "raw=#{File.read(agent.raw_log_path).inspect}")
      progress_event = memory.events.find { |event| event["content"] == "Incremental progress." }
      assert(progress_event, "expected progress to persist before finalization")
      assert(progress_event["run_id"] == agent.last_run.run_id, "expected progress to belong to the active run")
      live_blocks = HQ::AgentChatLog.new(agent).chat_blocks
      assert(live_blocks.count { |block| block.content == "Incremental progress." } == 1,
             "expected sequenced memory to suppress duplicate raw-tail rendering")

      deadline = Time.now + 5
      while agent.running? && Time.now < deadline
        sleep 0.05
        agent.poll!
      end
      agent.poll!
      progress_events = memory.events.select { |event| event["content"] == "Incremental progress." }
      assert(progress_events.length == 1, "expected finalization replay not to duplicate progress")
    end
  ensure
    HQ.custom_harnesses = old_harnesses if defined?(old_harnesses)
  end

  def assert_started_agent_persists_status_after_launcher_exits
    old_harnesses = HQ.custom_harnesses
    [[0, "succeeded"], [23, "failed"]].each do |exit_code, expected_status|
      Dir.mktmpdir("hq-detached-agent-status-test") do |dir|
        harness = File.join(dir, "detached-harness")
        manifest_path = File.join(dir, "agent.json")
        result_status = exit_code.zero? ? "success" : "failed"
        payload = JSON.generate(
          "type" => "assistant",
          "session_id" => "detached-session",
          "message" => {
            "role" => "assistant",
            "content" => [{
              "type" => "tool_use",
              "name" => "StructuredOutput",
              "input" => {
                "status" => result_status,
                "summary" => "Detached run completed.",
                "summary_sections_json" => "null",
                "inquiry_json" => "null",
                "attachments_json" => "null",
                "memory_handoff" => nil
              }
            }]
          }
        )
        File.write(harness, <<~SH)
          #!/bin/sh
          sleep 0.5
          printf '%s\n' '#{payload}'
          exit #{exit_code}
        SH
        File.chmod(0o755, harness)
        HQ.custom_harnesses = [
          HQ::HarnessConfig.new(
            key: "detached-wrapper",
            adapter: "claude",
            execution_command: [harness]
          )
        ]

        launcher_pid = fork do
          agent = HQ::ManagedAgent.new(
            key: "detached-wrapper-agent",
            name: "Detached Wrapper Agent",
            project_key: "demo",
            template_key: "custom",
            workspace: dir,
            prompt: "System prompt",
            agent: "detached-wrapper",
            log_path: File.join(dir, "detached.raw.log")
          )
          agent.start!
          File.write(manifest_path, JSON.generate(agent.to_hash))
          exit!(0)
        end
        Process.wait(launcher_pid)

        agent = HQ::ManagedAgent.from_hash(JSON.parse(File.read(manifest_path)))
        status_path = agent.send(:status_file_path)
        50.times do
          break if agent.send(:valid_status_file?, status_path)

          sleep 0.1
        end
        persisted_exit_code = Integer(File.read(status_path), 10) if File.file?(status_path)
        agent.poll!

        log = File.read(agent.log_path)
        assert(persisted_exit_code == exit_code,
               "expected detached exit #{exit_code} to publish atomically, log: #{log}")
        assert(agent.last_exit_code == exit_code,
               "expected the detached managed child to preserve exit code #{exit_code}")
        assert(agent.status == expected_status,
               "expected detached managed child status #{expected_status}, got #{agent.status.inspect}")
        assert(agent.last_summary == "Detached run completed.",
               "expected the detached managed child to preserve its structured summary")
      end
    end
  ensure
    HQ.custom_harnesses = old_harnesses if defined?(old_harnesses)
  end

  def assert_incomplete_status_files_are_not_completion
    Dir.mktmpdir("hq-incomplete-status-test") do |dir|
      agent = HQ::ManagedAgent.new(
        key: "incomplete-status-agent",
        name: "Incomplete Status Agent",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "System prompt",
        log_path: File.join(dir, "incomplete.raw.log")
      )
      status_path = agent.send(:status_file_path)

      ["", "not-an-exit-code"].each do |contents|
        File.write(status_path, contents)
        assert(!agent.send(:completed_status_available?),
               "expected #{contents.inspect} not to mark the agent complete")
        assert(agent.send(:read_exit_code).nil?, "expected #{contents.inspect} not to parse as exit code 0")
        assert(File.exist?(status_path), "expected an incomplete status file to remain available for replacement")
      end
    end
  end

  def assert_stop_kills_term_ignoring_harness_before_restart
    old_harnesses = HQ.custom_harnesses
    Dir.mktmpdir("hq-term-ignoring-harness-test") do |dir|
      harness = File.join(dir, "term-ignoring-harness")
      child_pid_path = File.join(dir, "child.pid")
      File.write(harness, <<~SH)
        #!/bin/sh
        trap '' TERM
        echo $$ > '#{child_pid_path}'
        sleep 30
      SH
      File.chmod(0o755, harness)
      HQ.custom_harnesses = [
        HQ::HarnessConfig.new(
          key: "term-ignoring-wrapper",
          adapter: "claude",
          execution_command: [harness]
        )
      ]
      agent = HQ::ManagedAgent.new(
        key: "term-ignoring-agent",
        name: "Term Ignoring Agent",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "System prompt",
        agent: "term-ignoring-wrapper",
        log_path: File.join(dir, "term-ignoring.raw.log")
      )
      agent.start!
      wrapper_pid = agent.pid
      deadline = Time.now + 5
      sleep 0.05 until File.file?(child_pid_path) || Time.now >= deadline
      child_pid = Integer(File.read(child_pid_path), 10)

      agent.stop!
      wait_for_process_exit(child_pid)

      assert(!agent.send(:process_group_alive?, wrapper_pid),
             "expected TERM-to-KILL escalation to remove the complete managed process group")
      assert(!process_alive?(child_pid), "expected the TERM-ignoring harness to be killed")
      assert(agent.status == "stopped", "expected the stopped run to finalize before restart")
      assert(agent.pid.nil?, "expected stop to clear the completed process id before returning")
      assert(agent.last_run.status == "stopped", "expected stop to finalize the persisted run before returning")

      agent.start!
      assert(agent.pid != wrapper_pid, "expected restart to use a new process-group leader")
      assert(!process_group_alive?(wrapper_pid), "expected no old harness group to overlap the restarted run")
    ensure
      agent&.retire_for_archive!(timeout: 0.1) if agent&.running?
      Process.kill("KILL", -wrapper_pid) if wrapper_pid && process_group_alive?(wrapper_pid)
    end
  ensure
    HQ.custom_harnesses = old_harnesses if defined?(old_harnesses)
  end

  def assert_stop_finalizes_when_group_exits_before_signal
    Dir.mktmpdir("hq-stop-exit-race-test") do |dir|
      dead_pid = spawn(RbConfig.ruby, "-e", "exit 0")
      Process.wait(dead_pid)
      started_at = Time.now - 1
      log_path = File.join(dir, "stop-exit-race.raw.log")
      File.write(log_path, "=== process output ===\n")
      run = HQ::ManagedAgent::AgentRun.new(
        started_at: started_at,
        status: "running",
        log_path: log_path,
        command: "finished-before-stop"
      )
      agent = HQ::ManagedAgent.new(
        key: "stop-exit-race-agent",
        name: "Stop Exit Race Agent",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "System prompt",
        pid: dead_pid,
        started_at: started_at,
        log_path: log_path,
        runs: [run]
      )
      File.write(agent.send(:status_file_path), "143")
      original_running = agent.method(:running?)
      running_checks = 0
      agent.define_singleton_method(:running?) do
        running_checks += 1
        running_checks == 1 ? true : original_running.call
      end

      agent.stop!

      assert(agent.pid.nil?, "expected an ESRCH stop race to clear pid through finalization")
      assert(agent.last_exit_code == 143, "expected an ESRCH stop race to consume the published status")
      assert(agent.status == "stopped", "expected an ESRCH stop race to finalize as stopped")
      assert(agent.last_run.status == "stopped", "expected an ESRCH stop race to finalize its run")
    end
  end

  def assert_start_records_missing_harness_without_spawning
    old_logs_dir = nil
    Dir.mktmpdir("hq-missing-harness-test") do |dir|
      logs_dir = File.join(dir, "agents")
      FileUtils.mkdir_p(logs_dir)
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, logs_dir)

      missing_command = File.join(dir, "missing-codex")
      log_path = File.join(logs_dir, "missing.raw.log")
      agent = HQ::ManagedAgent.new(
        key: "missing",
        name: "Missing",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "System prompt",
        agent: "codex",
        log_path: log_path
      )
      agent.define_singleton_method(:build_command) { { command: [missing_command, "exec"] } }
      agent.define_singleton_method(:spawn) { raise "missing harness should be caught before spawn" }

      result = agent.start!

      assert(result == false, "expected missing harness start to return false")
      assert(agent.pid.nil?, "expected missing harness start not to assign a pid")
      assert(agent.last_run&.status == "failed", "expected missing harness start to record a failed run")
      assert(agent.last_exit_code == 127, "expected missing harness start to use exit code 127")
      assert(agent.status == "failed", "expected missing harness start to leave the agent failed")
      log = File.read(log_path)
      assert(log.include?("start failed"), "expected missing harness log to record start failure")
      assert(log.include?("executable not found: #{missing_command}"),
             "expected missing harness log to name the missing executable")
    end
  ensure
    replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
  end

  def assert_model_and_reasoning_effort_persist_and_update
    agent = HQ::ManagedAgent.new(
      key: "model-agent",
      name: "Model Agent",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "System prompt",
      model: "gpt-5.1-codex-max",
      reasoning_effort: "HIGH"
    )

    data = agent.to_hash
    assert(data["model"] == "gpt-5.1-codex-max", "expected model to persist")
    assert(data["reasoning_effort"] == "high", "expected reasoning effort to normalize and persist")

    restored = HQ::ManagedAgent.from_hash(data)
    assert(restored.model == "gpt-5.1-codex-max", "expected model to restore")
    assert(restored.reasoning_effort == "high", "expected reasoning effort to restore")

    restored.update!(
      name: "Updated Model Agent",
      template_key: "reviewer",
      workspace: Dir.tmpdir,
      prompt: "Updated prompt",
      model: "",
      reasoning_effort: ""
    )

    assert(restored.model.nil?, "expected blank model update to clear the agent model")
    assert(restored.reasoning_effort.nil?, "expected blank reasoning effort update to clear the agent effort")
    assert(!restored.to_hash.key?("model"), "expected cleared model to be omitted from persisted hash")
    assert(!restored.to_hash.key?("reasoning_effort"), "expected cleared effort to be omitted from persisted hash")
  end

  def assert_legacy_run_commands_backfill_model_and_reasoning_effort
    session_id = "019e8b77-6fe8-7f02-bb5e-3d35902e1f4d"
    data = {
      "key" => "legacy-model-agent",
      "name" => "Legacy Model Agent",
      "project_key" => "demo",
      "template_key" => "custom",
      "workspace" => Dir.tmpdir,
      "prompt" => "System prompt",
      "agent" => "codex",
      "session_id" => session_id,
      "runs" => [
        {
          "command" => Shellwords.join([
            "/opt/homebrew/bin/codex", "exec", "--model", "gpt-5.5",
            "-c", "model_reasoning_effort=\"xhigh\"", "--json", "--", "Initial prompt"
          ])
        },
        {
          "command" => Shellwords.join([
            "/opt/homebrew/bin/codex", "exec", "resume", "--json",
            session_id, "--", "Follow-up prompt"
          ])
        }
      ]
    }

    restored = HQ::ManagedAgent.from_hash(data)
    assert(restored.model == "gpt-5.5", "expected legacy run command to backfill model")
    assert(restored.reasoning_effort == "xhigh", "expected legacy run command to backfill reasoning effort")
    assert(restored.to_hash["model"] == "gpt-5.5", "expected backfilled model to persist")
    assert(restored.to_hash["reasoning_effort"] == "xhigh", "expected backfilled effort to persist")

    resume_command = restored.send(:build_command)[:command]
    assert(argument_after(resume_command, "--model") == "gpt-5.5",
           "expected backfilled Codex resume command to include --model")
    assert(argument_after(resume_command, "-c") == "model_reasoning_effort=\"xhigh\"",
           "expected backfilled Codex resume command to include model_reasoning_effort")
    assert(argument_after(resume_command, "--output-schema") == restored.send(:command_result_schema_path),
           "expected Codex resume command to enforce the structured result schema")

    explicit = HQ::ManagedAgent.from_hash(data.merge("model" => "gpt-5.1", "reasoning_effort" => "medium"))
    assert(explicit.model == "gpt-5.1", "expected explicit persisted model to beat command backfill")
    assert(explicit.reasoning_effort == "medium", "expected explicit persisted effort to beat command backfill")
  end

  def assert_model_and_reasoning_effort_arguments_apply_to_harnesses
    codex = HQ::ManagedAgent.new(
      key: "codex-model-agent",
      name: "Codex Model Agent",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "System prompt",
      agent: "codex",
      sandbox_mode: "read-only",
      model: "gpt-5.1-codex-max",
      reasoning_effort: "xhigh"
    )
    codex_command = codex.send(:build_command)[:command]
    assert(argument_after(codex_command, "--model") == "gpt-5.1-codex-max",
           "expected Codex command to include --model")
    assert(argument_after(codex_command, "-c") == "model_reasoning_effort=\"xhigh\"",
           "expected Codex command to include model_reasoning_effort config")
    assert(argument_after(codex_command, "--sandbox") == "read-only" && !codex_command.include?("--full-auto"),
           "expected Codex command to use the current sandbox flag without removed --full-auto")

    claude = HQ::ManagedAgent.new(
      key: "claude-model-agent",
      name: "Claude Model Agent",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "System prompt",
      agent: "claude",
      model: "sonnet",
      reasoning_effort: "max"
    )
    claude_command = claude.send(:build_command)[:command]
    assert(argument_after(claude_command, "--model") == "sonnet",
           "expected Claude command to include --model")
    assert(argument_after(claude_command, "--effort") == "max",
           "expected Claude command to include --effort")

    opencode = HQ::ManagedAgent.new(
      key: "opencode-model-agent",
      name: "OpenCode Model Agent",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "System prompt",
      agent: "opencode",
      model: "anthropic/claude-sonnet-4",
      reasoning_effort: "high"
    )
    opencode_command = opencode.send(:build_command)[:command]
    assert(File.basename(opencode_command[0]) == "opencode" && opencode_command[1..3] == ["run", "--format", "json"],
           "expected OpenCode command to use opencode run --format json")
    assert(argument_after(opencode_command, "--dir") == Dir.tmpdir,
           "expected OpenCode command to include --dir")
    assert(argument_after(opencode_command, "--model") == "anthropic/claude-sonnet-4",
           "expected OpenCode command to include --model")
    assert(argument_after(opencode_command, "--variant") == "high",
           "expected OpenCode command to include --variant")
    assert(opencode_command.include?("--auto"),
           "expected OpenCode full-access command to include current automatic permission flag")
    assert(!opencode_command.include?("--dangerously-skip-permissions"),
           "expected OpenCode command to omit the removed permission flag")
    interactive_opencode = opencode.send(:command_builder, prompt: "").interactive.fetch(:command)
    assert(interactive_opencode.include?("--auto"),
           "expected interactive OpenCode full-access command to use current automatic permission flag")

    resumed = HQ::ManagedAgent.from_hash(opencode.to_hash.merge(
      "session_id" => "opencode-session-1",
      "session_bootstrapped" => true,
      "runs" => [{ "finished_at" => Time.now.iso8601, "status" => "succeeded" }]
    ))
    resumed_command = resumed.send(:build_command)[:command]
    assert(argument_after(resumed_command, "--session") == "opencode-session-1",
           "expected OpenCode resume command to include --session")

    pi = HQ::ManagedAgent.new(
      key: "pi-model-agent",
      name: "Pi Model Agent",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "System prompt",
      agent: "pi",
      model: "openai-codex/gpt-5.4",
      reasoning_effort: "xhigh"
    )
    pi_command = pi.send(:build_command)[:command]
    assert(pi_command.any? { |part| File.basename(part) == "pi" } && argument_after(pi_command, "--mode") == "rpc",
           "expected Pi command to use documented RPC mode")
    assert(argument_after(pi_command, "--model") == "openai-codex/gpt-5.4",
           "expected Pi command to include --model")
    assert(argument_after(pi_command, "--thinking") == "xhigh",
           "expected Pi command to include --thinking")
    assert(!pi_command.include?("--tools"),
           "expected danger-full-access Pi runs to keep the native tool set")

    restricted_pi = HQ::ManagedAgent.new(
      key: "pi-restricted-agent",
      name: "Pi Restricted Agent",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "System prompt",
      agent: "pi",
      sandbox_mode: "read-only"
    )
    restricted_command = restricted_pi.send(:build_command)[:command]
    assert(argument_after(restricted_command, "--tools") == "read,grep,find,ls",
           "expected restricted Pi modes not to silently retain write and bash tools")

    workspace_write_pi = HQ::ManagedAgent.new(
      key: "pi-workspace-write-agent",
      name: "Pi Workspace Write Agent",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "System prompt",
      agent: "pi",
      sandbox_mode: "workspace-write"
    )
    workspace_write_command = workspace_write_pi.send(:build_command)[:command]
    assert(argument_after(workspace_write_command, "--tools") == "read,grep,find,ls",
           "expected workspace-write Pi runs to keep the conservative tool allowlist until a verified sandbox boundary exists")

    resumed_pi = HQ::ManagedAgent.from_hash(pi.to_hash.merge(
      "session_id" => "00000000-1111-4222-8333-444444444444",
      "session_bootstrapped" => true,
      "runs" => [{ "finished_at" => Time.now.iso8601, "status" => "succeeded" }]
    ))
    resumed_pi_command = resumed_pi.send(:build_command)[:command]
    assert(argument_after(resumed_pi_command, "--session") == "00000000-1111-4222-8333-444444444444",
           "expected Pi resume command to include the native session ID")
    assert(resumed_pi.send(:native_resume?), "expected persisted Pi sessions to resume natively")

    old_harnesses = HQ.custom_harnesses
    HQ.custom_harnesses = [
      HQ::HarnessConfig.new(
        key: "claude-wrapper",
        adapter: "claude",
        execution_command: "claude-wrapper --model sonnet"
      )
    ]
    wrapper = HQ::ManagedAgent.new(
      key: "wrapper-model-agent",
      name: "Wrapper Model Agent",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "System prompt",
      agent: "claude-wrapper",
      model: "opus",
      reasoning_effort: "high"
    )
    wrapper_command = wrapper.send(:build_command)[:command]
    assert(wrapper_command.each_cons(2).select { |left, _right| left == "--model" }.map(&:last) == %w[sonnet opus],
           "expected custom Claude-compatible wrapper to keep its prefix model and append agent-level override")
    assert(argument_after(wrapper_command, "--effort") == "high",
           "expected custom Claude-compatible wrapper to include --effort")

    HQ.custom_harnesses = [
      HQ::HarnessConfig.new(
        key: "env-wrapper",
        adapter: "claude",
        execution_command: ["env", "AWS_REGION=us-east-1", "CLAUDE_CODE_USE_BEDROCK=1", "claude-wrapper"]
      )
    ]
    env_wrapper = HQ::ManagedAgent.new(
      key: "env-wrapper-agent",
      name: "Env Wrapper Agent",
      project_key: "demo",
      template_key: "custom",
      workspace: Dir.tmpdir,
      prompt: "System prompt",
      agent: "env-wrapper",
      model: "sonnet"
    )
    env_execution = env_wrapper.send(:build_command)
    assert(env_execution[:command].first == "claude-wrapper",
           "expected custom harness env prefix to be removed from command")
    assert(env_execution[:env] == { "AWS_REGION" => "us-east-1", "CLAUDE_CODE_USE_BEDROCK" => "1" },
           "expected custom harness env prefix to become child process environment")
  ensure
    HQ.custom_harnesses = old_harnesses if defined?(old_harnesses)
  end

  def assert_custom_harness_profiles_reuse_adapter_contracts
    previous = HQ.custom_harnesses
    profiles = %w[codex claude opencode pi].map do |adapter|
      HQ::HarnessConfig.new(
        key: "#{adapter}-wrapper",
        adapter: adapter,
        execution_command: [
          "env", "TYCHO_CUSTOM_PROFILE=#{adapter}", "TYCHO_REMOTE_TOKEN=profile-secret",
          "#{adapter}-wrapper", "--profile", "fixture"
        ]
      )
    end
    fixtures = {
      "codex" => ["fixtures/parser/codex/custom_profile.jsonl", "custom-codex-session", "Custom Codex profile fixture."],
      "claude" => ["fixtures/parser/claude/structuredoutput.jsonl", "00000000-0000-4000-8000-000000000001", "Reviewed demo change. Parser fixtures use synthetic data only. Report written to /tmp/hq-public-review.md and opened for user."],
      "opencode" => ["fixtures/parser/opencode/structured.jsonl", "ses_fixture_structured", "STRUCTURED_OK"],
      "pi" => ["fixtures/parser/pi/structured.jsonl", "00000000-1111-4222-8333-444444444444", "PI_FIXTURE_OK"]
    }
    HQ.custom_harnesses = profiles

    Dir.mktmpdir("hq-custom-harness-profile-test") do |dir|
      profiles.each do |profile|
        adapter = profile.adapter
        fixture_path, expected_session_id, expected_summary = fixtures.fetch(adapter)
        fixture_lines = File.readlines(File.expand_path(fixture_path, __dir__))
        prefix = profile.resolved_execution.fetch(:command)
        expected_environment = { "TYCHO_CUSTOM_PROFILE" => adapter }
        started_at = Time.utc(2026, 9, 7, 10, 0)
        log_path = File.join(dir, "#{adapter}.raw.log")
        File.write(log_path, "=== [2026-09-07 10:00:00] start ===\n#{fixture_lines.join}")
        run = HQ::ManagedAgent::AgentRun.new(
          started_at:,
          finished_at: started_at + 60,
          status: "succeeded",
          log_path:,
          log_start_offset: 0,
          agent: profile.key
        )
        agent = HQ::ManagedAgent.new(
          key: "#{adapter}-profile-agent",
          name: "#{adapter} profile agent",
          project_key: "demo",
          template_key: "custom",
          workspace: dir,
          prompt: "System prompt",
          agent: profile.key,
          model: "fixture-model",
          reasoning_effort: "high",
          started_at:,
          finished_at: started_at + 60,
          log_path:,
          runs: [run]
        )
        execution = agent.send(:build_command)
        command = execution.fetch(:command)
        command = command.drop(3) if adapter == "pi"

        assert(command.first(prefix.length) == prefix,
               "expected #{adapter} custom profile to prefix its native command")
        assert(execution.fetch(:env) == expected_environment,
               "expected #{adapter} custom profile env prefix to reach its native command")
        assert(argument_after(command, "--model") == "fixture-model",
               "expected #{adapter} custom profile to reuse native model flags")
        case adapter
        when "codex"
          assert(command[prefix.length, 2] == ["exec", "--model"],
                 "expected custom Codex cold command to use codex exec")
          assert(command.include?("--json") && command.include?("--output-schema"),
                 "expected custom Codex profile to keep JSON and schema output")
          assert(argument_after(command, "-c") == "model_reasoning_effort=\"high\"" &&
                 command.include?("--dangerously-bypass-approvals-and-sandbox"),
                 "expected custom Codex profile to keep native effort and permission flags")
        when "claude"
          assert(command.include?("--print") && argument_after(command, "--output-format") == "stream-json",
                 "expected custom Claude profile to keep stream-json output")
          assert(command.include?("--json-schema"), "expected custom Claude profile to keep schema output")
          assert(argument_after(command, "--effort") == "high" && command.include?("--dangerously-skip-permissions"),
                 "expected custom Claude profile to keep native effort and permission flags")
        when "opencode"
          assert(command[prefix.length, 3] == ["run", "--format", "json"],
                 "expected custom OpenCode cold command to use opencode run JSON mode")
          assert(agent.send(:prompt_for_execution, response_style: nil).include?("TYCHO STRUCTURED OUTPUT:"),
                 "expected custom OpenCode profile to reuse hidden structured guidance")
          assert(argument_after(command, "--variant") == "high" && command.include?("--auto"),
                 "expected custom OpenCode profile to keep native effort and permission flags")
        when "pi"
          assert(command[prefix.length, 2] == ["--mode", "rpc"],
                 "expected custom Pi cold command to use Pi RPC mode")
          assert(agent.send(:prompt_for_execution, response_style: nil).include?("TYCHO STRUCTURED OUTPUT:"),
                 "expected custom Pi profile to reuse hidden structured guidance")
          assert(argument_after(command, "--thinking") == "high" && !command.include?("--tools"),
                 "expected custom Pi profile to keep native thinking and full-access behavior")
        end

        agent.send(:capture_session_id!)
        structured = HQ::AgentStructuredResult.from_log_lines(fixture_lines)
        assert(agent.session_id == expected_session_id,
               "expected #{adapter} profile to capture its native session ID from fixture output")
        assert(structured && structured["summary"] == expected_summary,
               "expected #{adapter} profile to extract structured fixture output")

        resumed = HQ::ManagedAgent.from_hash(
          agent.to_hash.merge(
            "session_id" => expected_session_id,
            "session_bootstrapped" => true,
            "runs" => [{ "finished_at" => Time.now.iso8601, "status" => "succeeded" }]
          )
        )
        resumed_command = resumed.send(:build_command).fetch(:command)
        interactive = resumed.interactive_command
        assert(resumed.send(:native_resume?), "expected #{adapter} profile to preserve native session continuity")
        assert(interactive.fetch(:env) == expected_environment,
               "expected #{adapter} interactive command to retain its profile environment")
        case adapter
        when "codex"
          assert(resumed_command[prefix.length, 2] == %w[exec resume] && resumed_command.include?(expected_session_id),
                 "expected custom Codex profile to resume natively")
          assert(interactive.fetch(:command).last(2) == ["resume", expected_session_id],
                 "expected custom Codex interactive command to resume natively")
        when "claude"
          assert(argument_after(resumed_command, "--resume") == expected_session_id,
                 "expected custom Claude profile to resume natively")
          assert(argument_after(interactive.fetch(:command), "--resume") == expected_session_id,
                 "expected custom Claude interactive command to resume natively")
        when "opencode", "pi"
          assert(argument_after(resumed_command, "--session") == expected_session_id,
                 "expected custom #{adapter} profile to resume natively")
          assert(argument_after(interactive.fetch(:command), "--session") == expected_session_id,
                 "expected custom #{adapter} interactive command to resume natively")
        end

        if %w[codex claude opencode pi].include?(adapter)
          launch = resumed.send(:structured_output_runner_launch, resumed_command, execution.fetch(:env))
          runner_config = JSON.parse(launch.fetch(:stdin_data))
          assert(runner_config["harness_adapter"] == adapter,
                 "expected #{adapter} profile correction to use the declared adapter")
          assert(runner_config["initial_command"].each_cons(prefix.length).include?(prefix) &&
                 runner_config["correction_command"].each_cons(prefix.length).include?(prefix),
                 "expected #{adapter} profile corrections to keep the configured prefix")
          sanitized = resumed.send(
            :external_process_environment,
            launch.fetch(:env).merge(
              "BUNDLE_GEMFILE" => "profile-bundle",
              "TYCHO_GITHUB_TOKEN" => "secret",
              "TYCHO_REMOTE_TOKEN" => "secret"
            )
          )
          assert(sanitized["TYCHO_CUSTOM_PROFILE"] == adapter &&
                 sanitized["BUNDLE_GEMFILE"] == "profile-bundle" &&
                 sanitized["TYCHO_GITHUB_TOKEN"].nil? && sanitized["TYCHO_REMOTE_TOKEN"].nil?,
                 "expected #{adapter} profile env to keep declared overrides without leaking server credentials")
        end
      end
    end
  ensure
    HQ.custom_harnesses = previous if defined?(previous)
  end

  def assert_opencode_schema_guidance_hidden_from_logs
    old_opencode_bin = ENV["TYCHO_OPENCODE_BIN"]
    old_capture_path = ENV["TYCHO_TEST_OPENCODE_PROMPT_CAPTURE"]
    Dir.mktmpdir("hq-opencode-schema-guidance-test") do |dir|
      harness = File.join(dir, "opencode")
      capture_path = File.join(dir, "prompt.txt")
      File.write(harness, <<~RUBY)
        #!/usr/bin/env ruby
        File.binwrite(ENV.fetch("TYCHO_TEST_OPENCODE_PROMPT_CAPTURE"), STDIN.read)
      RUBY
      File.chmod(0o755, harness)
      ENV["TYCHO_OPENCODE_BIN"] = harness
      ENV["TYCHO_TEST_OPENCODE_PROMPT_CAPTURE"] = capture_path

      agent = HQ::ManagedAgent.new(
        key: "opencode-hidden-schema",
        name: "OpenCode Hidden Schema",
        project_key: "demo",
        template_key: "custom",
        workspace: dir,
        prompt: "System prompt",
        agent: "opencode",
        response_style: false,
        log_path: File.join(dir, "opencode.raw.log")
      )
      agent.start!
      deadline = Time.now + 5
      sleep 0.05 until File.file?(capture_path) || Time.now >= deadline

      assert(File.file?(capture_path), "expected fake OpenCode harness to capture its execution prompt")
      assert(File.read(capture_path).include?("TYCHO STRUCTURED OUTPUT:"),
             "expected OpenCode child process to receive hidden schema guidance")
      prompt_header = File.read(agent.raw_log_path).split(HQ::ManagedAgent::PROCESS_OUTPUT_MARKER, 2).first
      assert(!prompt_header.include?("TYCHO STRUCTURED OUTPUT:"),
             "expected raw prompt header parsed by both UIs to omit hidden schema guidance")
    ensure
      agent&.retire_for_archive! if agent&.running?
    end
  ensure
    if old_opencode_bin
      ENV["TYCHO_OPENCODE_BIN"] = old_opencode_bin
    else
      ENV.delete("TYCHO_OPENCODE_BIN")
    end
    if old_capture_path
      ENV["TYCHO_TEST_OPENCODE_PROMPT_CAPTURE"] = old_capture_path
    else
      ENV.delete("TYCHO_TEST_OPENCODE_PROMPT_CAPTURE")
    end
  end

  def argument_after(command, flag)
    index = command.index(flag)
    index ? command[index + 1] : nil
  end

  def assert_spawn_failure_clears_stale_result_and_persists_run
    Dir.mktmpdir("hq-spawn-failure") do |dir|
      executable = File.join(dir, "codex")
      File.write(executable, "#!/bin/sh\nexit 0\n")
      FileUtils.chmod(0o755, executable)
      previous_codex_bin = ENV["TYCHO_CODEX_BIN"]
      ENV["TYCHO_CODEX_BIN"] = executable
      agent = HQ::ManagedAgent.new(key: "spawn-failure", name: "Spawn", project_key: "p", template_key: "t", workspace: dir, prompt: "x", log_path: File.join(dir, "spawn.log"))
      metrics_store = HQ::UsageMetrics::Store.new(path: File.join(dir, "usage_metrics.json"))
      agent.usage_metrics_store = metrics_store
      agent.structured_result = { "status" => "success", "summary" => "stale" }
      agent.summary = "stale"
      agent.define_singleton_method(:spawn) { |_env, *_args, **_options| raise Errno::EAGAIN, "forced spawn failure" }
      begin
        agent.start!
        raise "expected forced spawn failure"
      rescue Errno::EAGAIN
        true
      end
      run = agent.last_run
      assert(run.status == "failed" && run.finished_at && run.metadata["spawn_error"], "expected persisted failed run after spawn exception")
      assert(agent.structured_result.nil? && agent.last_summary != "stale", "expected spawn exception to clear stale result state")
      assert(metrics_store.runs.count { |record| record["run_id"] == run.run_id } == 1, "expected spawn failure usage metric exactly once")
    ensure
      previous_codex_bin ? ENV["TYCHO_CODEX_BIN"] = previous_codex_bin : ENV.delete("TYCHO_CODEX_BIN")
    end
  end

  def assert_store_spawn_failure_persists_failed_run
    Dir.mktmpdir("hq-store-spawn-failure") do |dir|
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "agents.json"))
      executable = File.join(dir, "codex")
      File.write(executable, "#!/bin/sh\nexit 0\n")
      FileUtils.chmod(0o755, executable)
      previous_codex_bin = ENV["TYCHO_CODEX_BIN"]
      ENV["TYCHO_CODEX_BIN"] = executable
      original_spawn = HQ::ManagedAgent.instance_method(:spawn)
      HQ::ManagedAgent.define_method(:spawn) { |_env, *_args, **_options| raise Errno::EAGAIN, "forced store spawn failure" }
      agent = HQ::ManagedAgent.new(key: "store-spawn", name: "Store", project_key: "p", template_key: "t", workspace: dir, prompt: "x", log_path: File.join(dir, "store.log"))
      agent.structured_result = { "status" => "success", "summary" => "stale" }
      store = HQ::AgentStore.new([])
      store.save([agent])
      begin
        store.start_agent!(agent.key)
        raise "expected forced store spawn failure"
      rescue Errno::EAGAIN
        true
      end
      reloaded = store.load.fetch(0)
      run = reloaded.last_run
      assert(run.status == "failed" && run.finished_at && run.metadata["spawn_error"], "expected AgentStore reload to retain failed spawn run")
      assert(reloaded.structured_result.nil?, "expected durable spawn failure to clear stale success result")
    ensure
      HQ::ManagedAgent.define_method(:spawn, original_spawn) if original_spawn
      previous_codex_bin ? ENV["TYCHO_CODEX_BIN"] = previous_codex_bin : ENV.delete("TYCHO_CODEX_BIN")
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
    end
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

ManagedAgentTest.run! if $PROGRAM_NAME == __FILE__
