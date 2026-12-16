# frozen_string_literal: true

require_relative "support/push_safety"

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "time"
require "tmpdir"

require_relative "../lib/hq/cli_command"
require_relative "../lib/hq/domain/schedule_daemon_supervisor"
require_relative "../lib/hq/domain/scheduler"

ROOT = File.expand_path("..", __dir__)

module SchedulerTest
  module_function

  def run!
    with_stubbed_agent_start do
      assert_schedule_archive_keeps_history_and_blocks_execution
      assert_archive_preserves_stopped_target_and_schedule_holds
      assert_schedule_registry_validates_scope_and_prompt_paths
      assert_schedule_execution_overrides_round_trip_and_apply
      assert_schedule_store_tracks_daemon_state
      assert_schedule_daemon_banner_labels_metadata_by_state
      assert_scheduler_run_reuses_schedule_agent_session
      assert_startup_preserves_schedule_and_stopped_target_intent
      assert_resume_acknowledges_exact_stopped_target_after_reload
      assert_automatic_acceptance_rechecks_stopped_run_under_agent_lock
      assert_scheduler_adopts_existing_session_and_expires_loop
      assert_archived_schedule_session_promotes_prompt_to_schedule
      assert_scheduler_stops_interactive_scheduled_agent_until_resume
      assert_schedule_session_refresh_starts_fresh_agent
      assert_context_pressure_replacements_preserve_schedule_connection
      assert_adopted_context_pressure_replacements_preserve_schedule_context
      assert_schedule_state_writes_serialize_with_target_replacement
      assert_schedule_registry_update_serializes_with_target_replacement
      assert_transfer_failure_reloads_schedule_registry_for_retry
      assert_context_pressure_replacement_rejects_stale_or_unsafe_sources
      assert_schedule_list_uses_current_agent_run_count
      assert_refresh_stops_running_session
      assert_refresh_refuses_queued_work
      assert_refresh_failure_keeps_replacement_recoverable
      assert_expired_refresh_preserves_current_session
      assert_schedule_waits_for_human_input
      assert_schedule_auto_resumes_only_after_awaiting_input_reply
      assert_scheduler_persist_keeps_unrelated_concurrent_agent_updates
      assert_new_schedule_creation_preserves_concurrent_archive
    end
    assert_schedule_daemon_supervisor_spawns_external_daemon
    assert_bin_schedule_list_lists_configured_schedules
    assert_bin_hq_schedule_daemon_runs_once
    assert_bin_hq_schedule_resume_updates_next_run
    assert_no_action_scheduled_agent_stays_quiet
    assert_partial_scheduled_agent_continues_and_keeps_status
    assert_failed_scheduled_agent_stops_and_notifies
    puts "scheduler_test: ok"
  end

  def assert_startup_preserves_schedule_and_stopped_target_intent
    ["paused", "stopped", "legacy-paused", "legacy-stopped", "stopped-target", "stopped-after-resume", "idle", "succeeded", "partial"].each do |scenario|
      with_temp_runtime do |dir|
        now = Time.new(2026, 11, 11, 9, 0, 0, "+00:00")
        registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
          schedules:
            - key: startup
              cron: "* * * * *"
              target:
                type: agent
                project_key: web
                agent_key: startup-target
                message: "Run scheduled work."
        YAML
        project = HQ::Project.new(registry.projects.fetch(0))
        stopped_target = scenario.start_with?("stopped-")
        agent = HQ::ManagedAgent.new(
          key: "startup-target", name: "Startup target", project_key: "web", template_key: "scheduled",
          workspace: project.path, prompt: "Scheduled context", agent: "codex",
          started_at: scenario == "idle" ? nil : now - 120,
          finished_at: scenario == "idle" ? nil : now - 60,
          last_exit_code: scenario == "idle" ? nil : stopped_target ? 143 : 0,
          structured_result: scenario == "partial" ? { "status" => "partial" } : nil
        )
        agent.associate_schedule!("startup")
        HQ::AgentStore.new([project]).save([agent])
        state_hash = {
          "key" => "startup", "status" => "scheduled", "enabled" => true,
          "last_status" => "succeeded", "last_target_key" => agent.key,
          "next_due_at" => (now - 3600).iso8601
        }
        if %w[paused stopped].include?(scenario)
          state_hash.merge!("status" => scenario, "enabled" => false)
        elsif scenario.start_with?("legacy-")
          state_hash.delete("status")
          state_hash["enabled"] = false
          state_hash["last_status"] = "stopped" if scenario == "legacy-stopped"
        end
        state_hash["resumed_at"] = (now - 90).iso8601 if scenario == "stopped-after-resume"
        File.write(HQ::SCHEDULES_STATE_FILE, JSON.generate([state_hash]))
        if stopped_target
          env = {
            "TYCHO_CONFIG_PATH" => registry.path, "TYCHO_SCHEDULES_PATH" => schedule_path,
            "TYCHO_SCHEDULES_STATE_PATH" => HQ::SCHEDULES_STATE_FILE,
            "TYCHO_SCHEDULER_DAEMON_PATH" => File.join(dir, "daemon.json"),
            "TYCHO_LOGS_ROOT" => File.join(dir, "logs")
          }
          # Use the same persisted target for the actual daemon entry point.
          FileUtils.mkdir_p(File.join(dir, "logs"))
          FileUtils.cp(HQ::AGENTS_FILE, File.join(dir, "logs", "managed_agents.json"))
          FileUtils.cp(HQ::QueueStore.path, File.join(dir, "logs", "queues.json"))
          out, err, status = Open3.capture3(env, RbConfig.ruby, "bin/tycho", "schedule", "daemon",
                                          "--once", "--dry-run", chdir: ROOT)
          assert(status.success?, "expected isolated startup to succeed: #{err}")
          assert(out.include?("started=0 skipped=1"), "expected daemon to hold stopped target: #{out}")
        end
        held = !%w[idle succeeded partial].include?(scenario)

        # A new scheduler instance is the daemon's startup path and every later tick.
        2.times do |tick|
          result = build_scheduler(registry, schedule_path).tick(now: now + tick)
          assert(result[:started] == (held || tick.positive? ? 0 : 1),
                 "expected startup to preserve #{scenario} intent, got #{result.inspect}")
        end
        persisted = HQ::ScheduleStore.new.load.fetch("startup")
        if held
          expected_status = scenario.include?("paused") ? "paused" : "stopped"
          assert(persisted.status == expected_status, "expected #{scenario} status to survive restart")
          assert(read_agents.fetch(0).run_count.zero?, "expected held target never to start")
        end
        next unless stopped_target

        scheduler = build_scheduler(registry, schedule_path)
        scheduler.resume("startup", now: now + 10)
        assert(scheduler.tick(now: now + 11)[:started].zero?, "expected resume to wait for next due time")
        assert(build_scheduler(registry, schedule_path).tick(now: now + 60)[:started] == 1,
               "expected explicit resume to permit the stopped target at its next due time")
        scheduler.pause("startup", now: now + 61)
        assert(scheduler.run_now("startup", now: now + 62)[:status] == :started,
               "expected explicit manual Run to remain available on a held schedule")
      end
    end
  end

  def assert_resume_acknowledges_exact_stopped_target_after_reload
    [[false, false], [true, false], [false, true], [true, true]].each do |later_stop, legacy_run|
      with_temp_runtime do |dir|
        now = Time.new(2026, 11, 11, 9, 0, 0, "+00:00")
        registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
          schedules:
            - key: resume-before-hold
              cron: "* * * * *"
              target:
                type: agent
                project_key: web
                agent_key: resume-target
                message: "Run scheduled work."
        YAML
        project = HQ::Project.new(registry.projects.fetch(0))
        agent = HQ::ManagedAgent.new(
          key: "resume-target", name: "Resume target", project_key: "web", template_key: "scheduled",
          workspace: project.path, prompt: "Scheduled context", agent: "codex",
          started_at: now - 120, finished_at: now - 60, last_exit_code: 143,
          runs: [HQ::ManagedAgent::AgentRun.new(
            started_at: now - 120, finished_at: now - 60, exit_code: 143, status: "stopped",
            run_id: legacy_run ? nil : "first-stop", log_path: File.join(HQ::AGENT_LOGS_DIR, "resume.raw.log"), command: "test"
          )]
        )
        agent.associate_schedule!("resume-before-hold")
        agent_store = HQ::AgentStore.new([project])
        agent_store.save([agent])
        store = HQ::ScheduleStore.new
        store.save("resume-before-hold" => HQ::ScheduleState.new(
          key: "resume-before-hold", status: later_stop ? "stopped" : "scheduled", last_status: "succeeded",
          last_target_key: agent.key, next_due_at: now + 60
        ))

        build_scheduler(registry, schedule_path).resume("resume-before-hold", now: now + 0.2)
        acknowledged = store.load.fetch("resume-before-hold")
        assert(acknowledged.acknowledged_target_stop["agent_key"] == agent.key,
               "expected explicit Resume to persist the current stopped target")
        assert(!acknowledged.acknowledged_target_stop["run_id"].to_s.empty?,
               "expected native and legacy run identities to survive reload")
        if later_stop
          # A new run stops after Resume, within the same serialized second.
          agent_store.update_agent!(agent.key) do |target|
            target.instance_variable_set(:@started_at, now + 0.4)
            target.instance_variable_set(:@finished_at, now + 0.8)
            target.instance_variable_get(:@runs) << HQ::ManagedAgent::AgentRun.new(
              started_at: now + 0.4, finished_at: now + 0.8, exit_code: 143, status: "stopped",
              run_id: "later-stop", log_path: target.raw_log_path, command: "test"
            )
          end
          reloaded = agent_store.load.fetch(0)
          resumed = store.load.fetch("resume-before-hold")
          assert(resumed.resumed_at == reloaded.finished_at,
                 "expected the exact same-second timestamp collision after serialization")
        end
        result = build_scheduler(registry, schedule_path).tick(now: now + 60, dry_run: true)
        assert(result[:started] == (later_stop ? 0 : 1),
               "expected reloaded Resume to acknowledge only the current stop (later_stop=#{later_stop}): #{result}")
        assert(result[:skipped] == (later_stop ? 1 : 0), "expected a later stop to hold automatic work")
      end
    end
  end

  def assert_automatic_acceptance_rechecks_stopped_run_under_agent_lock
    [false, true].each do |delayed|
      with_temp_runtime do |dir|
        now = Time.new(2026, 11, 11, 9, 0, 0, "+00:00")
        registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
          schedules:
            - key: stop-race
              cron: "* * * * *"
              target:
                type: agent
                project_key: web
                agent_key: race-target
                message: "Run scheduled work."
        YAML
        project = HQ::Project.new(registry.projects.fetch(0))
        agent = HQ::ManagedAgent.new(
          key: "race-target", name: "Race target", project_key: "web", template_key: "scheduled",
          workspace: project.path, prompt: "Scheduled context", agent: "codex",
          started_at: now - 120, finished_at: now - 60, last_exit_code: 143,
          runs: [HQ::ManagedAgent::AgentRun.new(
            started_at: now - 120, finished_at: now - 60, exit_code: 143, status: "stopped",
            run_id: "old-stop", log_path: File.join(HQ::AGENT_LOGS_DIR, "race.raw.log"), command: "test"
          )]
        )
        agent.associate_schedule!("stop-race")
        agent_store = HQ::AgentStore.new([project])
        agent_store.save([agent])
        HQ::ScheduleStore.new.save("stop-race" => HQ::ScheduleState.new(
          key: "stop-race", status: "scheduled", last_status: "succeeded",
          last_target_key: agent.key, next_due_at: now + 60
        ))
        build_scheduler(registry, schedule_path).resume("stop-race", now:)
        scheduler = build_scheduler(registry, schedule_path)
        dispatch_store = scheduler.instance_variable_get(:@agent_store)
        dispatch = dispatch_store.method(:dispatch_scheduled_message!)
        injected = false
        dispatch_store.define_singleton_method(:dispatch_scheduled_message!) do |*args, **kwargs|
          unless injected
            injected = true
            agent_store.update_agent!(agent.key) do |target|
              if delayed
                target.enqueue_prompt!(prompt: "Preserve delayed user work", id: "delayed-user-work",
                                       not_before: Time.now + 3600)
              end
              target.instance_variable_set(:@started_at, now + 10)
              target.instance_variable_set(:@finished_at, now + 20)
              target.instance_variable_get(:@runs) << HQ::ManagedAgent::AgentRun.new(
                started_at: now + 10, finished_at: now + 20, exit_code: 143, status: "stopped",
                run_id: "new-stop", log_path: target.raw_log_path, command: "test"
              )
            end
          end
          dispatch.call(*args, **kwargs)
        end

        result = scheduler.tick(now: now + 60)
        assert(injected, "expected the newer stop to commit after the scheduler snapshot")
        assert(result[:started].zero? && result[:skipped] == 1,
               "expected locked automatic acceptance to hold the newer stop: #{result}")
        current = agent_store.load.fetch(0)
        assert(current.run_count == 2 && current.last_run.run_id == "new-stop", "expected no third start")
        queued_ids = current.prompt_queue.map { |entry| entry["id"] }
        assert(queued_ids == (delayed ? ["delayed-user-work"] : []),
               "expected rejection to preserve existing delayed work without adding scheduled work")
        scheduled_messages = HQ::AgentMemory.new(current).events.select do |event|
          event["type"] == "user_message" && event.dig("metadata", "scheduled_prompt")
        end
        assert(scheduled_messages.empty?, "expected rejection before scheduled message acceptance")
        held = HQ::ScheduleStore.new.load.fetch("stop-race")
        assert(held.stopped? && held.stopped_reason == "agent_stopped", "expected a persisted hold")
        assert(scheduler.run_now("stop-race", now: now + 61)[:status] == :started,
               "expected explicit manual Run to bypass the automatic acknowledgement gate")
        assert(agent_store.load.fetch(0).run_count == 3, "expected only manual Run to start the third run")
      end
    end
  end

  def assert_schedule_archive_keeps_history_and_blocks_execution
    with_temp_runtime do |dir|
      registry, path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: old-work
            cron: "* * * * *"
            target:
              type: agent
              project_key: web
              message: "Old work"
      YAML
      scheduler = build_scheduler(registry, path)
      now = Time.now
      result = scheduler.run_now("old-work", now:)
      target = result.fetch(:agent)
      target.define_singleton_method(:running?) { true }
      scheduler.define_singleton_method(:load_agents) { |**| [target] }
      before = File.read(path)
      begin
        scheduler.archive("old-work", now:)
        raise "expected running target refusal"
      rescue HQ::ScheduleRegistry::Error => e
        assert(e.message.include?("running"), "expected clear running target error")
      end
      assert(File.read(path) == before, "running target refusal must preserve config")
      target.define_singleton_method(:running?) { false }
      history = scheduler.store.load.fetch("old-work").to_hash
      payload = scheduler.archive("old-work", now:)
      assert(payload[:archived] && payload[:status] == "archived", "expected archived payload")
      assert(scheduler.list.empty?, "expected default hiding")
      assert(scheduler.list(include_archived: true).size == 1, "expected archive inclusion")
      assert(File.read(path).include?("Old work"), "expected config preservation")
      state = scheduler.store.load.fetch("old-work")
      %w[run_count last_target_key last_started_at last_status].each do |field|
        assert(state.to_hash[field] == history[field], "expected preserved history #{field}")
      end
      [:run_now, :resume, :resume_and_run_now, :refresh_session].each do |action|
        begin
          scheduler.public_send(action, "old-work", now:)
          raise "expected archived schedule refusal for #{action}"
        rescue HQ::ScheduleRegistry::Error => e
          assert(e.message.include?("archived"), "expected archive refusal")
        end
      end
      scheduler.tick(now: now + 120)
      assert(scheduler.store.load.fetch("old-work").run_count == state.run_count, "archived schedule must never dispatch")
      cold = build_scheduler(registry, path)
      assert(cold.list.empty?, "expected archive to survive reload")
      assert(cold.list(include_archived: true).first[:archived], "expected persisted archive marker")
    end
  end

  def assert_archive_preserves_stopped_target_and_schedule_holds
    %w[paused stopped acknowledged awaiting_input].each do |mode|
      with_temp_runtime do |dir|
        now = Time.new(2026, 11, 12, 9, 0, 0, "+00:00")
        registry, path = write_registry_and_schedule(dir, <<~YAML)
          schedules:
            - key: archive-held
              cron: "* * * * *"
              target:
                type: agent
                project_key: web
                agent_key: archive-target
                message: "Preserve scheduled work."
        YAML
        project = HQ::Project.new(registry.projects.fetch(0))
        target = HQ::ManagedAgent.new(
          key: "archive-target", name: "Archive target", project_key: "web", template_key: "scheduled",
          workspace: project.path, prompt: "Preserve context", agent: "codex", schedule_key: "archive-held",
          started_at: now - 120, finished_at: now - 60, last_exit_code: 143,
          runs: [HQ::ManagedAgent::AgentRun.new(
            started_at: now - 120, finished_at: now - 60, exit_code: 143, status: "stopped",
            run_id: "held-stop", log_path: File.join(HQ::AGENT_LOGS_DIR, "archive-held.raw.log"), command: "test"
          )]
        )
        target.enqueue_prompt!(prompt: "Preserve delayed work", id: "delayed-work", not_before: Time.now + 3600)
        agent_store = HQ::AgentStore.new([project])
        agent_store.save([target])
        store = HQ::ScheduleStore.new
        state = HQ::ScheduleState.new(
          key: "archive-held", status: "scheduled", last_status: "succeeded",
          last_target_key: target.key, run_count: 1, next_due_at: now + 60
        )
        state.mark_paused!(now:) if mode == "paused"
        state.mark_stopped!(now:, reason: mode == "awaiting_input" ? "awaiting_input" : "agent_stopped") if %w[stopped awaiting_input].include?(mode)
        store.save("archive-held" => state)
        scheduler = build_scheduler(registry, path)
        scheduler.resume("archive-held", now:) if mode == "acknowledged"
        stops = scheduler.user_message_resume_targets(target.key)
        before = store.load.fetch("archive-held").to_hash
        scheduler.archive("archive-held", now: now + 1)

        cold = build_scheduler(registry, path)
        assert(cold.list.empty?, "expected archived #{mode} schedule to be hidden")
        assert(cold.list(include_archived: true).first[:archived], "expected archived history to remain visible")
        assert(cold.tick(now: now + 120)[:started].zero?, "expected archive to override #{mode} dispatch intent")
        assert(cold.resume_after_user_message(target.key).empty?, "expected archive to block automatic reply resume")
        assert(cold.resume_after_user_message(target.key, effect_id: "archive-reply", stops:).empty?,
               "expected archive to block replayed reply resume")
        [:run_now, :resume, :resume_and_run_now, :refresh_session].each do |action|
          assert_raises(HQ::ScheduleRegistry::Error, "expected archive to refuse #{action}") do
            cold.public_send(action, "archive-held", now: now + 121)
          end
        end
        assert(!cold.reconcile_archived_agent!(target.key, archived_agent: target),
               "expected session archive reconciliation not to reactivate an archived schedule")
        after = store.load.fetch("archive-held")
        assert(after.stopped? && after.stopped_reason == "archived" && after.next_due_at.nil?,
               "expected archive hold to survive ticks, Resume, and session reconciliation")
        %w[last_target_key run_count last_status acknowledged_target_stop].each do |field|
          assert(after.to_hash[field] == before[field], "expected archive to preserve #{mode} history #{field}")
        end
        current = agent_store.load.fetch(0)
        assert(current.run_count == 1 && current.last_run.run_id == "held-stop", "expected no archived target restart")
        assert(current.prompt_queue.map { |entry| entry["id"] } == ["delayed-work"], "expected delayed work to remain intact")
      end
    end
  end

  def assert_scheduler_adopts_existing_session_and_expires_loop
    with_temp_runtime do |dir|
      now = Time.new(2026, 7, 16, 14, 0, 0, "+07:00")
      ends_at = now + 3_600
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: review-loop
            name: Review loop
            cron: "*/10 * * * *"
            timezone: local
            ends_at: "#{ends_at.iso8601}"
            target:
              type: agent
              project_key: web
              agent_key: web-agent-existing
              name: Existing review session
              system_message: "Schedule basic context."
              message: "Check for PR reviews."
      YAML
      project = HQ::Project.new(registry.projects.fetch(0))
      agent = HQ::ManagedAgent.new(
        key: "web-agent-existing",
        name: "Existing review session",
        project_key: "web",
        template_key: "custom",
        workspace: project.path,
        prompt: "Original session prompt.",
        agent: "codex"
      )
      agent.ensure_schedule_context_prompt!("Schedule basic context.", created_at: now)
      agent.associate_schedule!("review-loop")
      HQ::AgentStore.new([project]).save([agent])

      scheduler = build_scheduler(registry, schedule_path)
      started = scheduler.run_now("review-loop", now: now)
      assert(started.fetch(:agent).key == agent.key, "expected loop to adopt the existing session")
      assert(started.dig(:schedule, :ends_at) == ends_at.iso8601, "expected loop expiry in schedule payload")

      loaded = read_agents.fetch(0)
      assert(loaded.schedule_key == "review-loop", "expected adopted session to retain its schedule association")
      events = HQ::AgentMemory.new(loaded).events
      schedule_context = events.find do |event|
        event["type"] == "system_prompt" && event.dig("metadata", "prompt_role") == "schedule"
      end
      assert(schedule_context&.fetch("content") == "Schedule basic context.",
             "expected the normal schedule context before the first loop run")
      assert(File.read(loaded.raw_log_path).include?("Schedule basic context."),
             "expected the first adopted-session run prompt to include schedule context")
      scheduled_message = events.find do |event|
        event["type"] == "user_message" && event.dig("metadata", "scheduled_prompt") == true
      end
      assert(scheduled_message&.fetch("content") == "Check for PR reviews.",
             "expected the loop prompt to be recorded as a scheduled run")

      scheduler.tick(now: ends_at + 1)
      expired = HQ::ScheduleStore.new.load.fetch("review-loop")
      assert(expired.stopped?, "expected an ended loop schedule to stop")
      assert(expired.last_status == "expired", "expected an ended loop to record expiry")
      assert(expired.next_due_at.nil?, "expected an ended loop to clear its next run")
    end
  end

  def assert_scheduler_persist_keeps_unrelated_concurrent_agent_updates
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, "schedules: []\n", suffix: "concurrent")
      project = HQ::Project.new(registry.projects.fetch(0))
      first = HQ::ManagedAgent.new(key: "scheduler-one", name: "Scheduler one", project_key: "web",
                                   template_key: "custom", workspace: project.path, prompt: "One", agent: "codex")
      second = HQ::ManagedAgent.new(key: "scheduler-two", name: "Scheduler two", project_key: "web",
                                    template_key: "custom", workspace: project.path, prompt: "Two", agent: "codex")
      agent_store = HQ::AgentStore.new([project])
      agent_store.save([first, second])
      stale = agent_store.load
      agent_store.update_agent!(second.key) { |agent| agent.add_user_message!("Concurrent prompt") }

      build_scheduler(registry, schedule_path).send(:persist, stale, {}, dry_run: false)
      current = agent_store.load.find { |agent| agent.key == second.key }
      assert(HQ::AgentMemory.new(current).conversation_messages.any? { |message| message[:content] == "Concurrent prompt" },
             "expected scheduler state persistence to keep an unrelated concurrent prompt")
    end
  end

  def assert_new_schedule_creation_preserves_concurrent_archive
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML, suffix: "new-session-race")
        schedules:
          - key: fresh-session
            cron: "0 9 * * *"
            target:
              type: agent
              project_key: web
              name: Fresh scheduled session
              message: "Run scheduled work."
      YAML
      project = HQ::Project.new(registry.projects.fetch(0))
      unrelated = HQ::ManagedAgent.new(
        key: "unrelated-archive-race", name: "Unrelated archive race", project_key: "web",
        template_key: "custom", workspace: project.path, prompt: "Unrelated", agent: "codex"
      )
      base_store = HQ::AgentStore.new([project])
      base_store.save([unrelated])
      interleaving_store = HQ::AgentStore.new([project])
      original_create = interleaving_store.method(:create_and_dispatch_scheduled!)
      interleaved = false
      interleaving_store.define_singleton_method(:create_and_dispatch_scheduled!) do |*args, **kwargs, &block|
        unless interleaved
          interleaved = true
          HQ::AgentStore.new([project]).archive_agent!(unrelated.key)
        end
        original_create.call(*args, **kwargs, &block)
      end

      scheduler = build_scheduler(registry, schedule_path)
      scheduler.instance_variable_set(:@agent_store, interleaving_store)
      result = scheduler.run_now("fresh-session")
      active = base_store.load
      archived = HQ::AgentArchiveStore.new(root: HQ::AGENT_ARCHIVE_DIR).find(unrelated.key)
      assert(result[:status] == :started && active.any? { |agent| agent.key == result.fetch(:agent).key },
             "expected no-target schedule creation to persist its new session")
      assert(active.none? { |agent| agent.key == unrelated.key } && archived,
             "expected no-target schedule creation not to restore a concurrently archived agent")
    end
  end

  def assert_schedule_registry_validates_scope_and_prompt_paths
    Dir.mktmpdir("hq-scheduler-registry-test") do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              message: "Run maintenance."
      YAML
      schedules = HQ::ScheduleRegistry.new(path: schedule_path, projects: registry.projects.map { |config| HQ::Project.new(config) }).schedules
      assert(schedules.length == 1, "expected valid inline schedule")

      _registry, invalid_target = write_registry_and_schedule(dir, <<~YAML, suffix: "invalid-target")
        schedules:
          - key: bad
            cron: "0 9 * * *"
            target:
              type: shell
              project_key: web
              message: "Nope."
      YAML
      assert_raises(HQ::ScheduleRegistry::Error, "expected shell target to be rejected") do
        HQ::ScheduleRegistry.new(path: invalid_target, projects: registry.projects.map { |config| HQ::Project.new(config) }).schedules
      end

      _registry, invalid_file = write_registry_and_schedule(dir, <<~YAML, suffix: "invalid-file")
        schedules:
          - key: bad-file
            cron: "0 9 * * *"
            target:
              type: agent
              project_key: web
              message_file: "../secret.md"
      YAML
      assert_raises(HQ::ScheduleRegistry::Error, "expected message_file outside schedules/ to be rejected") do
        HQ::ScheduleRegistry.new(path: invalid_file, projects: registry.projects.map { |config| HQ::Project.new(config) }).schedules
      end
    end
  end

  def assert_schedule_execution_overrides_round_trip_and_apply
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: override
            cron: "0 9 * * *"
            target:
              type: agent
              project_key: web
              agent: claude
              model: claude-opus-5
              reasoning_effort: high
              message: "Run with overrides."
      YAML
      projects = registry.projects.map { |config| HQ::Project.new(config) }
      schedules = HQ::ScheduleRegistry.new(path: schedule_path, projects: projects).schedules
      schedule = schedules.fetch(0)
      assert(schedule.execution_overrides == { agent: "claude", model: "claude-opus-5", reasoning_effort: "high" },
             "expected schedule execution override round trip")

      scheduler = build_scheduler(registry, schedule_path)
      started = scheduler.run_now("override", now: Time.new(2026, 7, 16, 9, 0, 0, "+07:00"))
      agent = started.fetch(:agent)
      assert(agent.agent == "claude" && agent.model == "claude-opus-5" && agent.reasoning_effort == "high",
             "expected scheduled session to use target execution overrides")

      invalid = HQ::ScheduleRegistry.new(
        path: schedule_path,
        projects: projects,
        harness_catalogs: { "claude" => HQ::HarnessCatalogConfig.new(key: "claude", models: ["claude-opus-5"], reasoning_efforts: ["high"]) }
      )
      assert_raises(HQ::ScheduleRegistry::Error, "expected configured harness catalog to reject an invalid override") do
        invalid.update("override", "model" => "not-in-catalog")
      end
    end
  end

  def assert_schedule_store_tracks_daemon_state
    with_temp_runtime do
      store = HQ::ScheduleStore.new
      now = Time.now
      store.record_daemon_start!(pid: Process.pid, mode: "daemon", interval: 30, dry_run: false, now: now)
      state = store.daemon_state(now: now + 1)
      assert(state.status == "running", "expected live daemon state")
      assert(state.pid == Process.pid, "expected daemon pid")

      store.record_daemon_tick_finished!({ started: 1, skipped: 0 }, now: now + 2)
      state = store.daemon_state(now: now + 3)
      assert(state.last_result[:started] == 1 || state.last_result["started"] == 1,
             "expected daemon last result")

      state = store.daemon_state(now: now + 300)
      assert(state.status == "stale", "expected stale daemon state")

      store.record_daemon_stop!(signal: "TERM", now: now + 301)
      state = store.daemon_state(now: now + 302)
      assert(state.status == "stopped", "expected stopped daemon state")

      store = HQ::ScheduleStore.new(process_detector: -> { 1234 })
      state = store.daemon_state(now: now + 303)
      assert(state.status == "untracked", "expected running process without heartbeat to be untracked")
      assert(state.pid == 1234, "expected detected daemon pid")
    end
  end

  def assert_schedule_daemon_banner_labels_metadata_by_state
    with_temp_runtime do |dir|
      now = Time.new(2026, 9, 1, 7, 18, 0, "+07:00")
      tick = (now + 1).iso8601
      daemon_path = File.join(dir, "banner-daemon.json")
      store = HQ::ScheduleStore.new(daemon_path: daemon_path, process_detector: -> { nil })
      store.record_daemon_start!(pid: Process.pid, mode: "daemon", interval: 30, dry_run: false, now: now)
      store.record_daemon_tick_finished!({}, now: now + 1)

      running = HQ::CLICommand.schedule_daemon_line(store.daemon_state(now: now + 2).to_hash)
      assert(running == "Daemon: running  pid=#{Process.pid}  last_tick=#{tick}  mode=daemon",
             "expected persisted running state to render current daemon metadata")

      stale = HQ::CLICommand.schedule_daemon_line(store.daemon_state(now: now + 300).to_hash)
      assert(stale == "Daemon: stale  pid=#{Process.pid}  last_tick=#{tick} (heartbeat overdue)  mode=daemon",
             "expected persisted stale state to render an explicitly overdue heartbeat")

      dead_pid = Process.spawn(RbConfig.ruby, "-e", "exit")
      Process.wait(dead_pid)
      stopped_store = HQ::ScheduleStore.new(
        daemon_path: File.join(dir, "stopped-banner-daemon.json"), process_detector: -> { nil }
      )
      stopped_store.record_daemon_start!(pid: dead_pid, mode: "daemon", interval: 30, dry_run: false, now: now)
      stopped_store.record_daemon_tick_finished!({}, now: now + 1)
      stopped = HQ::CLICommand.schedule_daemon_line(stopped_store.daemon_state(now: now + 2).to_hash)
      assert(stopped == "Daemon: stopped  previous=pid=#{dead_pid} last_tick=#{tick} mode=daemon (historical)",
             "expected a persisted dead process record to render all daemon metadata as historical")

      untracked_store = HQ::ScheduleStore.new(
        daemon_path: File.join(dir, "missing-banner-daemon.json"), process_detector: -> { 67_890 }
      )
      untracked = HQ::CLICommand.schedule_daemon_line(untracked_store.daemon_state(now: now + 2).to_hash)
      assert(untracked == "Daemon: untracked  pid=67890 (detected process; no heartbeat state)",
             "expected detected state without a heartbeat to render unknown tick freshness")

      empty_store = HQ::ScheduleStore.new(
        daemon_path: File.join(dir, "empty-banner-daemon.json"), process_detector: -> { nil }
      )
      empty = HQ::CLICommand.schedule_daemon_line(empty_store.daemon_state(now: now + 2).to_hash)
      assert(empty == "Daemon: stopped", "expected a missing daemon record to stay compact")
    end
  end

  def assert_scheduler_run_reuses_schedule_agent_session
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              name: Weekday maintenance
              system_message: "Stable schedule system context."
              message: "Run maintenance."
      YAML
      scheduler = build_scheduler(registry, schedule_path)
      first = scheduler.run_now("weekday")
      raise "expected schedule to start, got #{first.inspect}" unless first[:agent]

      first_agent = first.fetch(:agent)

      agents = read_agents
      assert(agents.map(&:key) == [first_agent.key], "expected first scheduled agent to be active")
      assert(first_agent.name == "Weekday maintenance",
             "expected scheduled agent name to avoid a text prefix or numeric suffix")
      assert(first_agent.schedule_key == "weekday",
             "expected scheduled agent to retain its owning schedule key")
      assert(agents.first.schedule_key == "weekday",
             "expected the owning schedule key to persist with the agent")
      persisted = JSON.parse(File.read(HQ::AGENTS_FILE)).first
      persisted.delete("schedule_key")
      File.write(HQ::AGENTS_FILE, JSON.pretty_generate([persisted]))
      backfilled = HQ::AgentStore.new(registry.projects.map { |config| HQ::Project.new(config) }).load.first
      assert(backfilled.schedule_key == "weekday",
             "expected legacy scheduled agents to backfill their owning schedule key")
      assert(HQ::ManagedAgent.display_name_for("[Scheduled] Weekday maintenance", scheduled: true) == "Weekday maintenance",
             "expected scheduled display names to strip the legacy text prefix")
      assert(File.exist?(first_agent.raw_log_path), "expected stubbed agent start to write a raw log")
      memory = File.read(first_agent.memory_path)
      assert(memory.include?("Run maintenance."), "expected scheduled message to be written to agent memory")
      assert(memory.include?("Stable schedule system context."),
             "expected scheduled agent memory to include the configured schedule system prompt")
      refute(memory.include?(HQ::ManagedPromptCatalog.render("run_output")),
             "expected stored scheduled message to avoid duplicating the final attachment checklist")
      raw_log = File.read(first_agent.raw_log_path)
      assert(raw_log.include?(HQ::ManagedPromptCatalog.render("run_output")),
             "expected execution prompt to include the final attachment checklist")

      second = scheduler.run_now("weekday")
      raise "expected second schedule run to start, got #{second.inspect}" unless second[:agent]

      second_agent = second.fetch(:agent)
      agents = read_agents
      assert(second_agent.key == first_agent.key, "expected second run to reuse the schedule-owned agent")
      assert(agents.map(&:key) == [first_agent.key], "expected one active scheduled agent")
      assert(second_agent.name == "Weekday maintenance",
             "expected scheduled agent name to stay suffix-free")
      assert(second_agent.run_count == 2, "expected reused scheduled agent to record a second run")
      archived = Dir.glob(File.join(HQ::AGENT_ARCHIVE_DIR, "**", File.basename(first_agent.raw_log_path)))
      assert(archived.empty?, "expected repeating schedules to preserve the persistent session")
    end
  end

  def assert_archived_schedule_session_promotes_prompt_to_schedule
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              name: Weekday maintenance
              message: "Run maintenance."
      YAML
      scheduler = build_scheduler(registry, schedule_path)
      first = scheduler.run_now("weekday")
      first_agent = first.fetch(:agent)
      custom_system_message = "Operator adjusted scheduled system context."
      first_agent.update!(
        name: first_agent.name,
        template_key: first_agent.template_key,
        workspace: first_agent.workspace,
        prompt: custom_system_message,
        sandbox_mode: first_agent.sandbox_mode,
        agent: first_agent.agent,
        model: first_agent.model,
        reasoning_effort: first_agent.reasoning_effort
      )
      projects = registry.projects.map { |config| HQ::Project.new(config) }
      HQ::AgentStore.new(projects).save([first_agent])

      first_agent.archive_logs!
      assert(scheduler.reconcile_archived_agent!(first_agent.key, archived_agent: first_agent),
             "expected archive reconciliation to update the scheduled state")
      HQ::AgentStore.new(projects).save([])

      persisted = YAML.safe_load_file(schedule_path)
      target = persisted.fetch("schedules").fetch(0).fetch("target")
      assert(target.fetch("system_message") == custom_system_message,
             "expected archived session system prompt to be persisted on the schedule")

      second = build_scheduler(registry, schedule_path).run_now("weekday")
      second_agent = second.fetch(:agent)
      memory = File.read(second_agent.memory_path)
      assert(memory.include?(custom_system_message),
             "expected recreated scheduled session to use the persisted system message")
    end
  end

  def assert_scheduler_stops_interactive_scheduled_agent_until_resume
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              name: Weekday maintenance
              message: "Run maintenance."
      YAML
      scheduler = build_scheduler(registry, schedule_path)
      first = scheduler.run_now("weekday")
      first_agent = first.fetch(:agent)

      store = HQ::ScheduleStore.new
      states = store.load
      state = states.fetch("weekday")
      state.last_status = "succeeded"
      state.last_finished_at = first_agent.finished_at
      state.next_due_at = Time.now - 60
      store.save(states)

      first_agent.add_user_message!("Can you explain that result?")
      projects = registry.projects.map { |config| HQ::Project.new(config) }
      HQ::AgentStore.new(projects).save([first_agent])
      loaded = HQ::AgentStore.new(projects).load
      assert(loaded.length == 1, "expected interactive agent to reload from agent store")
      assert(!loaded.first.latest_user_message_after(
        state.last_started_at,
        ignored_metadata: { "scheduled_prompt" => true },
        inclusive: true
      ).to_s.empty?,
             "expected interactive user message after schedule start")

      result = scheduler.tick
      assert(result[:skipped] == 1, "expected interactive scheduled session to skip the due run, got #{result.inspect}")
      state = store.load.fetch("weekday")
      assert(state.stopped?, "expected interactive scheduled session to stop the schedule")
      assert(state.last_status == "skipped", "expected schedule state to record a skipped run")
      assert(state.last_error == "interactive", "expected skip reason to be interactive")
      agents = read_agents
      assert(agents.map(&:key) == [first_agent.key], "expected interactive scheduled agent to remain active")
      assert(File.exist?(first_agent.raw_log_path), "expected interactive scheduled logs to remain in place")

      resume_at = Time.at((Time.now + 30).to_i)
      stopped_tick = scheduler.tick(now: resume_at)
      assert(stopped_tick[:started] == 0, "expected stopped schedule not to start on a scheduler tick")

      resumed = scheduler.resume("weekday", now: resume_at)
      state = store.load.fetch("weekday")
      assert(resumed[:status] == :resumed, "expected resume to re-enable the schedule")
      assert(state.scheduled?, "expected resume to schedule future runs again")
      assert(state.next_due_at && state.next_due_at > resume_at,
             "expected resume to wait until the next schedule, got #{state.next_due_at&.iso8601}")
      assert(state.last_status == "skipped", "expected resume to preserve last-run diagnostics")
      assert(state.last_error == "interactive", "expected resume to preserve the interactive skip reason")
      assert(state.last_target_key == first_agent.key, "expected resume to retain the schedule session")
      assert(state.resumed_at, "expected resume to record an interaction boundary")
      agents = read_agents
      assert(agents.map(&:key) == [first_agent.key], "expected resume to keep the persistent schedule agent")
      archived = Dir.glob(File.join(HQ::AGENT_ARCHIVE_DIR, "**", File.basename(first_agent.raw_log_path)))
      assert(archived.empty?, "expected resume not to archive the persistent schedule session")
    end
  end

  def assert_schedule_session_refresh_starts_fresh_agent
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              name: Weekday maintenance
              message: "Run maintenance."
      YAML
      scheduler = build_scheduler(registry, schedule_path)
      first = scheduler.run_now("weekday")
      original = first.fetch(:agent)
      scheduler.run_now("weekday")

      refreshed = scheduler.refresh_session("weekday")
      replacement = refreshed.fetch(:agent)
      state = HQ::ScheduleStore.new.load.fetch("weekday")

      assert(replacement.key != original.key, "expected refresh to create a fresh scheduled session")
      assert(state.previous_target_key == original.key, "expected refresh to retain the archived session key")
      assert(state.last_target_key == replacement.key, "expected refresh to target the fresh session")
      assert(state.run_count == 1, "expected refresh to reset the current session run count")
      assert(read_agents.map(&:key) == [replacement.key], "expected the previous scheduled session to be archived")
      archived = Dir.glob(File.join(HQ::AGENT_ARCHIVE_DIR, "**", File.basename(original.raw_log_path)))
      assert(!archived.empty?, "expected refresh to archive the previous session logs")

      state.mark_stopped!
      HQ::ScheduleStore.new.save("weekday" => state)
      resumed = scheduler.resume_and_run_now("weekday")
      assert(resumed.fetch(:agent).key == replacement.key, "expected resume and run to preserve the current session")
      assert(HQ::ScheduleStore.new.load.fetch("weekday").run_count == 2,
             "expected resume and run to create one additional run")
    end
  end

  def assert_schedule_list_uses_current_agent_run_count
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              name: Weekday maintenance
              message: "Run maintenance."
      YAML
      scheduler = build_scheduler(registry, schedule_path)
      first = scheduler.run_now("weekday")
      agent_store = HQ::AgentStore.new(registry.projects.map { |config| HQ::Project.new(config) })
      agent_store.start_agent!(first.fetch(:agent).key)

      row = scheduler.list.find { |schedule| schedule[:key] == "weekday" }
      assert(row[:run_count] == 1, "expected schedule bookkeeping to retain scheduled-only runs")
      assert(row[:session_run_count] == 2, "expected the list to include a manual follow-up run in the current session")

      adopted = HQ::ManagedAgent.new(
        key: "adopted-session", name: "Adopted session", project_key: "web", template_key: "custom",
        workspace: File.join(dir, "workspace"), prompt: "Continue the existing work.", agent: "codex"
      )
      adopted.start!
      adopted.start!
      adopted.associate_schedule!("weekday")
      agent_store.save([adopted])
      state = HQ::ScheduleStore.new.load.fetch("weekday")
      state.last_target_key = adopted.key
      HQ::ScheduleStore.new.save("weekday" => state)

      row = scheduler.list.find { |schedule| schedule[:key] == "weekday" }
      assert(row[:session_run_count] == 2, "expected the list to use an adopted session's actual run count")
    end
  end

  def assert_context_pressure_replacements_preserve_schedule_connection
    [false, true].each do |handoff|
      with_temp_runtime do |dir|
        now = Time.at(Time.now.to_i)
        state_name = handoff ? "stopped" : "paused"
        registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
          schedules:
            - key: warning-loop
              name: Warning loop
              cron: "*/17 * * * *"
              timezone: local
              target:
                type: agent
                project_key: web
                agent_key: scheduled-source
                name: Scheduled source
                agent: codex
                model: gpt-test
                reasoning_effort: high
                system_message: "Keep this schedule context."
                message: "Run the next scheduled check."
        YAML
        project = HQ::Project.new(registry.projects.fetch(0))
        source = HQ::ManagedAgent.new(
          key: "scheduled-source", name: "Scheduled source", project_key: "web", template_key: "scheduled",
          workspace: project.path, prompt: "Keep this schedule context.", agent: "codex", model: "gpt-test",
          reasoning_effort: "high", schedule_key: "warning-loop"
        )
        HQ::AgentStore.new([project]).save([source])
        state = HQ::ScheduleStore.new.state_for({}, "warning-loop")
        state.last_target_kind = "agent"
        state.last_target_key = source.key
        state.previous_target_key = "older-session"
        state.next_due_at = now + 600
        state.last_due_at = now - 420
        state.run_count = 7
        state.skip_count = 2
        handoff ? state.mark_stopped!(now:, reason: "awaiting_input") : state.mark_paused!(now:)
        HQ::ScheduleStore.new.save("warning-loop" => state)

        agent_store = HQ::AgentStore.new([project])
        target = agent_store.clone_agent(source, existing_agents: [source])
        scheduler = build_scheduler(registry, schedule_path)
        result = scheduler.replace_session_target!(source_key: source.key, target: target) do |current, replacement|
          HQ::ContextHandoff.prepare!(current, replacement, schedule_replacement: true) if handoff
        end
        replacement = result.fetch(:agent)
        persisted = read_agents.to_h { |agent| [agent.key, agent] }
        replaced_state = HQ::ScheduleStore.new.load.fetch("warning-loop")
        stored_schedule = YAML.safe_load_file(schedule_path).fetch("schedules").fetch(0)

        assert(persisted.fetch(source.key).schedule_key.nil?, "expected #{state_name} source history to detach")
        assert(persisted.fetch(replacement.key).schedule_key == "warning-loop",
               "expected #{state_name} replacement to own the schedule")
        assert(replaced_state.status == state_name && replaced_state.next_due_at == now + 600,
               "expected #{state_name} status and timing to remain unchanged")
        assert(replaced_state.run_count == 7 && replaced_state.skip_count == 2,
               "expected #{state_name} schedule counters to remain unchanged")
        assert(replaced_state.previous_target_key == source.key && replaced_state.last_target_key == replacement.key,
               "expected truthful source and replacement schedule history")
        assert(stored_schedule.dig("target", "agent_key") == replacement.key,
               "expected authoritative loop target configuration to move to the replacement")
        assert(stored_schedule.dig("target", "model") == "gpt-test" &&
               stored_schedule.dig("target", "reasoning_effort") == "high" &&
               stored_schedule["cron"] == "*/17 * * * *",
               "expected schedule execution configuration to remain unchanged")
        handoff_events = HQ::AgentMemory.new(persisted.fetch(replacement.key)).events.select do |event|
          event.dig("metadata", "context_handoff") == true
        end
        assert(handoff_events.empty? != handoff, "expected only Start with Handoff to add handoff memory")
        if handoff
          assert(handoff_events.fetch(0).fetch("content").include?("schedule connection moves to this replacement agent"),
                 "expected the handoff to describe transferred schedule ownership truthfully")
        end

        future = scheduler.resume_and_run_now("warning-loop", now: now + 30)
        assert(future.fetch(:agent).key == replacement.key,
               "expected the next scheduled run to use the replacement session")
        assert(HQ::ScheduleStore.new.load.fetch("warning-loop").run_count == 8,
               "expected one future scheduled run without a duplicate session")
        assert(read_agents.count { |agent| agent.schedule_key == "warning-loop" } == 1,
               "expected exactly one schedule-connected session")

        scheduler.restore_context_replacement_source!(source_key: source.key, replacement_key: replacement.key)
        restored = read_agents.to_h { |agent| [agent.key, agent] }
        restored_state = HQ::ScheduleStore.new.load.fetch("warning-loop")
        restored_config = YAML.safe_load_file(schedule_path).fetch("schedules").fetch(0)
        assert(restored.fetch(source.key).schedule_key == "warning-loop" && restored.fetch(replacement.key).schedule_key.nil?,
               "expected archive-rejection recovery to return schedule ownership to the active source")
        assert(restored_state.last_target_key == source.key && restored_state.previous_target_key == replacement.key,
               "expected archive-rejection recovery to retain truthful schedule ownership history")
        assert(restored_config.dig("target", "agent_key") == source.key,
               "expected archive-rejection recovery to restore the future schedule target")
      end
    end
  end

  def assert_adopted_context_pressure_replacements_preserve_schedule_context
    [nil, "Use the custom recurring contract."].product([false, true]).each do |system_message, handoff|
      with_temp_runtime do |dir|
        system_line = system_message ? "        system_message: #{system_message.inspect}\n" : ""
        registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
          schedules:
            - key: adopted-loop
              name: Adopted loop
              cron: "*/13 * * * *"
              target:
                type: agent
                project_key: web
                agent_key: adopted-source
                name: Adopted source
        #{system_line}        message: "Continue the adopted loop."
        YAML
        project = HQ::Project.new(registry.projects.fetch(0))
        source = HQ::ManagedAgent.new(
          key: "adopted-source", name: "Adopted source", project_key: "web", template_key: "custom",
          workspace: project.path, prompt: "Original unrelated session contract.", agent: "codex"
        )
        agent_store = HQ::AgentStore.new([project])
        expected_context = HQ::AgentStore.schedule_system_prompt(
          schedule_key: "adopted-loop", name: "Adopted loop", system_message:
        )
        agent_store.ensure_project_context_prompt!(source, project)
        agent_store.adopt_schedule!(
          source,
          schedule_key: "adopted-loop",
          name: "Adopted loop",
          system_message:
        )
        agent_store.save([source])
        state = HQ::ScheduleStore.new.state_for({}, "adopted-loop")
        state.last_target_kind = "agent"
        state.last_target_key = source.key
        HQ::ScheduleStore.new.save("adopted-loop" => state)

        target = agent_store.clone_agent(source, existing_agents: [source])
        scheduler = build_scheduler(registry, schedule_path)
        result = scheduler.replace_session_target!(source_key: source.key, target:) do |current, replacement|
          HQ::ContextHandoff.prepare!(current, replacement, schedule_replacement: true) if handoff
        end
        replacement = result.fetch(:agent)
        schedule_events = HQ::AgentMemory.new(replacement).events.select do |event|
          event.dig("metadata", "prompt_role") == "schedule"
        end

        assert(replacement.prompt == "Original unrelated session contract.",
               "expected adopted replacement to retain its original base prompt")
        assert(schedule_events.any? { |event| event.fetch("content") == expected_context },
               "expected #{handoff ? 'handoff' : 'fresh'} replacement to retain the " \
               "#{system_message ? 'custom' : 'default'} adopted schedule contract")
      end
    end
  end

  def assert_schedule_state_writes_serialize_with_target_replacement
    %i[pause resume not_due_tick finish_tick].each do |operation|
      with_temp_runtime do |dir|
        now = Time.at(Time.now.to_i)
        registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
          schedules:
            - key: serialized-loop
              name: Serialized loop
              cron: "*/11 * * * *"
              target:
                type: agent
                project_key: web
                agent_key: serialized-source
                name: Serialized source
                message: "Run serialized work."
        YAML
        project = HQ::Project.new(registry.projects.fetch(0))
        source = HQ::ManagedAgent.new(
          key: "serialized-source", name: "Serialized source", project_key: "web", template_key: "custom",
          workspace: project.path, prompt: "Original session.", agent: "codex", schedule_key: "serialized-loop"
        )
        source.start! if operation == :finish_tick
        agent_store = HQ::AgentStore.new([project])
        agent_store.save([source])
        store = BlockingSaveScheduleStore.new
        state = store.state_for({}, "serialized-loop")
        state.last_target_kind = "agent"
        state.last_target_key = source.key
        state.next_due_at = nil if operation == :not_due_tick
        state.next_due_at = now + 600 unless operation == :not_due_tick
        state.last_status = "started" if operation == :finish_tick
        state.mark_paused!(now:) if operation == :resume
        store.save("serialized-loop" => state)
        scheduler = build_scheduler(registry, schedule_path, store:)
        target = agent_store.clone_agent(source, existing_agents: [source])
        store.arm_blocking_save!

        operation_result = Queue.new
        operation_thread = Thread.new do
          operation_result << begin
            case operation
            when :pause then scheduler.pause("serialized-loop", now:)
            when :resume then scheduler.resume("serialized-loop", now:)
            else scheduler.tick(now:)
            end
          rescue StandardError => e
            e
          end
        end
        store.wait_until_save_blocked!

        replacement_result = Queue.new
        replacement_thread = Thread.new do
          Thread.current[:schedule_replacement_test] = true
          replacement_result << begin
            scheduler.replace_session_target!(source_key: source.key, target:)
          rescue StandardError => e
            e
          end
        end
        store.wait_until_replacement_attempted!
        begin
          replacement_result.pop(true)
          raise "expected #{operation} target replacement to wait for the active state write"
        rescue ThreadError
          nil
        end

        store.release_save!
        operation_thread.join
        replacement_thread.join
        operation_value = operation_result.pop
        replacement_value = replacement_result.pop
        raise operation_value if operation_value.is_a?(StandardError)
        raise replacement_value if replacement_value.is_a?(StandardError)

        replacement = replacement_value.fetch(:agent)
        persisted = store.load.fetch("serialized-loop")
        stored_schedule = YAML.safe_load_file(schedule_path).fetch("schedules").fetch(0)
        assert(persisted.last_target_key == replacement.key,
               "expected #{operation} state save not to restore the detached source target")
        assert(stored_schedule.dig("target", "agent_key") == replacement.key,
               "expected #{operation} YAML and runtime targets to agree")
        assert(read_agents.count { |agent| agent.schedule_key == "serialized-loop" } == 1,
               "expected #{operation} interleaving to retain one schedule owner")
        assert(persisted.paused?, "expected pause state to survive replacement") if operation == :pause
        assert(persisted.scheduled?, "expected resume state to survive replacement") if operation == :resume
        if operation == :not_due_tick
          assert(persisted.next_due_at && persisted.next_due_at > now,
                 "expected not-due tick timing to survive replacement")
        end
        if operation == :finish_tick
          assert(persisted.last_status == "succeeded" && persisted.last_finished_at,
                 "expected completion state to survive replacement")
        end
      end
    end
  end

  def assert_schedule_registry_update_serializes_with_target_replacement
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: config-loop
            name: Original loop
            cron: "*/11 * * * *"
            target:
              type: agent
              project_key: web
              agent_key: config-source
              name: Config source
              system_message: "Original recurring contract."
              message: "Run configured work."
      YAML
      project = HQ::Project.new(registry.projects.fetch(0))
      source = HQ::ManagedAgent.new(
        key: "config-source", name: "Config source", project_key: "web", template_key: "custom",
        workspace: project.path, prompt: "Original session.", agent: "codex", schedule_key: "config-loop"
      )
      agent_store = HQ::AgentStore.new([project])
      agent_store.save([source])
      store = BlockingSaveScheduleStore.new
      state = store.state_for({}, "config-loop")
      state.last_target_kind = "agent"
      state.last_target_key = source.key
      store.save("config-loop" => state)
      schedule_registry = BlockingUpdateScheduleRegistry.new(path: schedule_path, projects: [project], store:)
      scheduler = HQ::Scheduler.new(registry:, schedule_registry:, store:, web_push_notifier: FakeNotifier.new)
      target = agent_store.clone_agent(source, existing_agents: [source])
      schedule_registry.arm_update_load!

      update_result = Queue.new
      update_thread = Thread.new do
        Thread.current[:schedule_update_test] = true
        update_result << begin
          schedule_registry.update(
            "config-loop",
            "name" => "Updated loop",
            "cron" => "*/7 * * * *",
            "system_message" => "Updated recurring contract."
          )
        rescue StandardError => e
          e
        end
      end
      schedule_registry.wait_until_update_loaded!

      replacement_result = Queue.new
      replacement_thread = Thread.new do
        Thread.current[:schedule_replacement_test] = true
        replacement_result << begin
          scheduler.replace_session_target!(source_key: source.key, target:)
        rescue StandardError => e
          e
        end
      end
      store.wait_until_replacement_attempted!
      begin
        replacement_result.pop(true)
        raise "expected target replacement to wait while schedule update holds the shared lock"
      rescue ThreadError
        nil
      end

      schedule_registry.release_update!
      update_thread.join
      replacement_thread.join
      updated = update_result.pop
      replaced = replacement_result.pop
      raise updated if updated.is_a?(StandardError)
      raise replaced if replaced.is_a?(StandardError)

      replacement = replaced.fetch(:agent)
      stored_schedule = YAML.safe_load_file(schedule_path).fetch("schedules").fetch(0)
      persisted_state = store.load.fetch("config-loop")
      schedule_context = HQ::AgentMemory.new(replacement).events.find do |event|
        event.dig("metadata", "prompt_role") == "schedule"
      end
      assert(stored_schedule.dig("target", "agent_key") == replacement.key &&
             persisted_state.last_target_key == replacement.key,
             "expected serialized config update and transfer to retain one replacement target")
      assert(stored_schedule.fetch("name") == "Updated loop" && stored_schedule.fetch("cron") == "*/7 * * * *" &&
             stored_schedule.dig("target", "system_message") == "Updated recurring contract.",
             "expected transfer to preserve the current direct schedule update")
      assert(schedule_context&.fetch("content") == "Updated recurring contract.",
             "expected transfer to adopt the current updated recurring contract")
      assert(read_agents.count { |agent| agent.schedule_key == "config-loop" } == 1,
             "expected the direct update interleaving to retain one schedule owner")
    end
  end

  def assert_transfer_failure_reloads_schedule_registry_for_retry
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: retry-loop
            name: Retry loop
            cron: "*/9 * * * *"
            target:
              type: agent
              project_key: web
              agent_key: retry-source
              name: Retry source
              message: "Run retry work."
      YAML
      project = HQ::Project.new(registry.projects.fetch(0))
      source = HQ::ManagedAgent.new(
        key: "retry-source", name: "Retry source", project_key: "web", template_key: "custom",
        workspace: project.path, prompt: "Original session.", agent: "codex", schedule_key: "retry-loop"
      )
      agent_store = HQ::AgentStore.new([project])
      agent_store.save([source])
      store = FailingSaveScheduleStore.new
      state = store.state_for({}, "retry-loop")
      state.last_target_kind = "agent"
      state.last_target_key = source.key
      store.save("retry-loop" => state)
      schedule_registry = HQ::ScheduleRegistry.new(path: schedule_path, projects: [project], store:)
      scheduler = HQ::Scheduler.new(registry:, schedule_registry:, store:, web_push_notifier: FakeNotifier.new)
      failed_target = agent_store.clone_agent(source, existing_agents: [source])
      store.fail_next_save!

      assert_raises(IOError, "expected injected schedule-state persistence failure") do
        scheduler.replace_session_target!(source_key: source.key, target: failed_target)
      end
      disk_target = YAML.safe_load_file(schedule_path).dig("schedules", 0, "target", "agent_key")
      cached_target = schedule_registry.find("retry-loop").agent_key
      persisted_state = store.load.fetch("retry-loop")
      assert(disk_target == source.key && cached_target == source.key && persisted_state.last_target_key == source.key,
             "expected failed transfer rollback to restore disk, state, and reused registry cache")

      current_source = read_agents.find { |agent| agent.key == source.key }
      retry_target = agent_store.clone_agent(current_source, existing_agents: read_agents)
      retried = scheduler.replace_session_target!(source_key: source.key, target: retry_target)
      replacement = retried.fetch(:agent)
      assert(schedule_registry.find("retry-loop").agent_key == replacement.key &&
             store.load.fetch("retry-loop").last_target_key == replacement.key,
             "expected the same scheduler and registry object to retry after rollback")
      assert(read_agents.count { |agent| agent.schedule_key == "retry-loop" } == 1,
             "expected retry after rollback to retain one schedule owner")
    end
  end

  def assert_context_pressure_replacement_rejects_stale_or_unsafe_sources
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: guarded
            cron: "0 9 * * *"
            target:
              type: agent
              project_key: web
              name: Guarded schedule
              message: "Run safely."
      YAML
      project = HQ::Project.new(registry.projects.fetch(0))
      source = HQ::ManagedAgent.new(
        key: "guarded-source", name: "Guarded source", project_key: "web", template_key: "scheduled",
        workspace: project.path, prompt: "Guarded schedule", agent: "codex", schedule_key: "guarded"
      )
      agent_store = HQ::AgentStore.new([project])
      agent_store.save([source])
      state = HQ::ScheduleStore.new.state_for({}, "guarded")
      state.last_target_key = "newer-target"
      HQ::ScheduleStore.new.save("guarded" => state)
      target = agent_store.clone_agent(source, existing_agents: [source])
      FileUtils.mkdir_p(File.dirname(source.pull_request_catalog_path))
      File.write(source.pull_request_catalog_path, JSON.pretty_generate("references" => [{ "id" => "pr-1" }]))
      scheduler = build_scheduler(registry, schedule_path)
      assert_no_target_artifacts = lambda do |reason|
        assert(!File.exist?(target.memory_path),
               "expected #{reason} rejection not to leave project or handoff memory")
        assert(!File.exist?(target.pull_request_catalog_path),
               "expected #{reason} rejection not to leave a copied pull-request catalog")
      end

      assert_raises(HQ::AgentStore::StaleScheduleTarget,
                    "expected a concurrent target replacement to reject the stale action") do
        scheduler.replace_session_target!(source_key: source.key, target:) do |current, replacement|
          HQ::ContextHandoff.prepare!(current, replacement, schedule_replacement: true)
        end
      end
      assert(read_agents.map(&:key) == [source.key] && read_agents.fetch(0).schedule_key == "guarded",
             "expected stale replacement rejection to preserve the source and omit the clone")
      assert_no_target_artifacts.call("stale target")

      state.last_target_key = source.key
      HQ::ScheduleStore.new.save("guarded" => state)
      source.enqueue_prompt!(prompt: "Do not lose this queued request")
      agent_store.save([source])
      assert_raises(ArgumentError, "expected queued work to block schedule replacement") do
        scheduler.replace_session_target!(source_key: source.key, target:) do |current, replacement|
          HQ::ContextHandoff.prepare!(current, replacement, schedule_replacement: true)
        end
      end
      assert(read_agents.fetch(0).queued_prompts.length == 1,
             "expected rejected replacement to retain queued work")
      assert_no_target_artifacts.call("queued work")

      source = read_agents.fetch(0)
      source.instance_variable_set(:@prompt_queue, [])
      source.instance_variable_set(:@structured_result, {
                                     "status" => "input_required",
                                     "summary" => "Need input",
                                     "inquiry" => { "message" => "Choose a safe option", "fields" => [] }
                                   })
      agent_store.save([source])
      assert_raises(ArgumentError, "expected an unresolved inquiry to block schedule replacement") do
        scheduler.replace_session_target!(source_key: source.key, target:) do |current, replacement|
          HQ::ContextHandoff.prepare!(current, replacement, schedule_replacement: true)
        end
      end
      assert_no_target_artifacts.call("unresolved inquiry")

      source.instance_variable_set(:@structured_result, nil)
      agent_store.save([source])
      assert_raises(RuntimeError, "expected transfer preparation failure to roll back replacement artifacts") do
        scheduler.replace_session_target!(source_key: source.key, target:) do |current, replacement|
          HQ::ContextHandoff.prepare!(current, replacement, schedule_replacement: true)
          raise "stop after replacement artifacts"
        end
      end
      assert_no_target_artifacts.call("transaction rollback")
      assert(read_agents.fetch(0).schedule_key == "guarded" &&
             HQ::ScheduleStore.new.load.fetch("guarded").last_target_key == source.key,
             "expected transfer preparation rollback to preserve authoritative source ownership")

      scheduler.schedule_registry.delete("guarded")
      assert_raises(ArgumentError, "expected an absent schedule to block replacement") do
        scheduler.replace_session_target!(source_key: source.key, target:) do |current, replacement|
          HQ::ContextHandoff.prepare!(current, replacement, schedule_replacement: true)
        end
      end
      assert(read_agents.fetch(0).schedule_key == "guarded",
             "expected an absent schedule rejection to preserve the source identity")
      assert_no_target_artifacts.call("missing schedule")
    end
  end

  def assert_refresh_stops_running_session
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              name: Weekday maintenance
              message: "Run maintenance."
      YAML
      scheduler = build_scheduler(registry, schedule_path)
      original = scheduler.run_now("weekday").fetch(:agent)
      pid = Process.spawn("sleep", "30", pgroup: true)
      original.instance_variable_set(:@pid, pid)
      original.instance_variable_set(:@finished_at, nil)
      original.send(:monitor_agent_process, pid, original.send(:run_status_file_path, original.last_run.run_id))
      HQ::AgentStore.new(registry.projects.map { |config| HQ::Project.new(config) }).save([original])

      refreshed = scheduler.refresh_session("weekday")
      pid = nil
      assert(refreshed.fetch(:agent).key != original.key, "expected refresh to replace a running session")
      assert(HQ::AgentStore.new(registry.projects.map { |config| HQ::Project.new(config) }).load.none? { |agent| agent.key == original.key },
             "expected refresh to stop and archive the running session")
    ensure
      begin
        Process.kill("TERM", pid) if pid && HQ::ProcessLiveness.alive?(pid)
        Process.wait(pid) if pid
      rescue Errno::ECHILD
        nil
      end
    end
  end

  def assert_refresh_failure_keeps_replacement_recoverable
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              name: Weekday maintenance
              message: "Run maintenance."
      YAML
      scheduler = build_scheduler(registry, schedule_path)
      original = scheduler.run_now("weekday").fetch(:agent)

      with_stubbed_agent_start_error("replacement start failed") do
        failed = scheduler.refresh_session("weekday")
        state = HQ::ScheduleStore.new.load.fetch("weekday")
        replacement = read_agents.fetch(0)
        assert(failed[:status] == :failed, "expected refresh to report replacement startup failure")
        assert(replacement.schedule_key == "weekday", "expected the replacement to remain a schedule session")
        assert(state.last_target_key == replacement.key, "expected failed replacement to remain discoverable")
        assert(state.stopped?, "expected failed replacement to leave the schedule stopped")
        assert(state.previous_target_key == original.key, "expected refresh to preserve the archived session key")
      end

      recovered = scheduler.resume_and_run_now("weekday")
      assert(recovered.fetch(:agent).key == HQ::ScheduleStore.new.load.fetch("weekday").last_target_key,
             "expected the failed replacement to be recoverable through resume and run")
    end
  end

  def assert_refresh_refuses_queued_work
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              name: Weekday maintenance
              message: "Run maintenance."
      YAML
      scheduler = build_scheduler(registry, schedule_path)
      original = scheduler.run_now("weekday").fetch(:agent)
      original.enqueue_prompt!(prompt: "preserve queued scheduled work")
      HQ::AgentStore.new(registry.projects.map { |config| HQ::Project.new(config) }).save([original])

      assert_raises(HQ::Scheduler::RefreshError, "expected refresh to refuse queued work") do
        scheduler.refresh_session("weekday")
      end
      retained = read_agents.fetch(0)
      assert(retained.key == original.key && retained.pending_prompts?,
             "expected failed refresh to preserve the scheduled session and its queue")
    end
  end

  def assert_expired_refresh_preserves_current_session
    with_temp_runtime do |dir|
      now = Time.new(2026, 7, 16, 14, 0, 0, "+07:00")
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            ends_at: "#{(now - 60).iso8601}"
            target:
              type: agent
              project_key: web
              name: Weekday maintenance
              message: "Run maintenance."
      YAML
      scheduler = build_scheduler(registry, schedule_path)
      original = HQ::ManagedAgent.new(
        key: "expired-session", name: "Expired session", project_key: "web", template_key: "custom",
        workspace: File.join(dir, "workspace"), prompt: "Keep this session.", agent: "codex"
      )
      original.associate_schedule!("weekday")
      HQ::AgentStore.new(registry.projects.map { |config| HQ::Project.new(config) }).save([original])
      state = HQ::ScheduleStore.new.state_for({}, "weekday")
      state.last_target_key = original.key
      HQ::ScheduleStore.new.save("weekday" => state)

      assert_raises(HQ::ScheduleRegistry::Error, "expected expired refresh to fail before lifecycle changes") do
        scheduler.refresh_session("weekday", now:)
      end
      retained = read_agents.fetch(0)
      assert(retained.key == original.key && retained.schedule_key == "weekday",
             "expected expired refresh to leave the current scheduled session unchanged")
    end
  end

  def assert_schedule_waits_for_human_input
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              name: Weekday maintenance
              message: "Run maintenance."
      YAML
      scheduler = build_scheduler(registry, schedule_path)
      first = scheduler.run_now("weekday")
      agent = first.fetch(:agent)
      agent.structured_result = {
        "status" => "input_required",
        "summary" => "Need operator input.",
        "inquiry" => {
          "message" => "Which branch should be checked?",
          "fields" => []
        }
      }
      agent.last_run.status = "input_required"
      projects = registry.projects.map { |config| HQ::Project.new(config) }
      HQ::AgentStore.new(projects).save([agent])

      scheduler.tick(now: Time.now + 60)
      state = HQ::ScheduleStore.new.load.fetch("weekday")
      assert(state.stopped?, "expected input-required schedule to stop until the operator resumes")
      assert(state.last_status == "awaiting-input", "expected schedule to preserve the agent attention status")
      assert(state.last_target_key == agent.key, "expected schedule to keep the input-required session linked")
      assert(read_agents.map(&:key) == [agent.key], "expected input-required session to remain active")
    end
  end

  def assert_schedule_auto_resumes_only_after_awaiting_input_reply
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              name: Weekday maintenance
              message: "Run maintenance."
      YAML
      scheduler = build_scheduler(registry, schedule_path)
      started = scheduler.run_now("weekday")
      agent = started.fetch(:agent)
      state = HQ::ScheduleStore.new.load.fetch("weekday")
      state.mark_stopped!(reason: "awaiting_input")
      HQ::ScheduleStore.new.save("weekday" => state)

      resumed = scheduler.resume_after_user_message(agent.key)
      state = HQ::ScheduleStore.new.load.fetch("weekday")
      assert(resumed.map { |item| item[:key] } == ["weekday"], "expected the awaiting-input schedule to resume")
      assert(state.scheduled? && state.last_resume_reason == "user_message",
             "expected auto-resume provenance to be visible in schedule state")

      state.mark_paused!
      HQ::ScheduleStore.new.save("weekday" => state)
      assert(scheduler.resume_after_user_message(agent.key).empty?, "expected manual pause to remain paused")

      state = HQ::ScheduleStore.new.load.fetch("weekday")
      state.mark_stopped!(reason: "failure")
      HQ::ScheduleStore.new.save("weekday" => state)
      assert(scheduler.resume_after_user_message(agent.key).empty?, "expected unrelated stopped state to remain stopped")
    end
  end

  def assert_bin_schedule_list_lists_configured_schedules
    Dir.mktmpdir("hq-scheduler-bin-test") do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              message: "Run maintenance."
      YAML
      env = {
        "TYCHO_CONFIG_PATH" => registry.path,
        "TYCHO_SCHEDULES_PATH" => schedule_path,
        "TYCHO_SCHEDULES_STATE_PATH" => File.join(dir, "schedules.json"),
        "TYCHO_SCHEDULER_DAEMON_PATH" => File.join(dir, "scheduler_daemon.json"),
        "TYCHO_DISABLE_SCHEDULE_PROCESS_DETECTION" => "1",
        "TYCHO_LOGS_ROOT" => File.join(dir, "logs")
      }
      dead_pid = Process.spawn(RbConfig.ruby, "-e", "exit")
      Process.wait(dead_pid)
      File.write(env.fetch("TYCHO_SCHEDULER_DAEMON_PATH"), JSON.generate(
        pid: dead_pid,
        mode: "daemon",
        started_at: "2026-09-01T07:00:00+07:00",
        last_tick_finished_at: "2026-09-01T07:18:01+07:00"
      ))
      out, err, status = Open3.capture3(env, RbConfig.ruby, "bin/schedule", "list", chdir: ROOT)
      assert(status.success?, "expected bin/schedule list to succeed, err: #{err}")
      expected_banner = "Daemon: stopped  previous=pid=#{dead_pid} " \
                        "last_tick=2026-09-01T07:18:01+07:00 mode=daemon (historical)"
      assert(out.lines.first&.chomp == expected_banner,
             "expected schedule list to render persisted stopped metadata as historical, got #{out.lines.first.inspect}")
      assert(out.include?("weekday"), "expected bin/schedule list output to include schedule key")
      assert(out.include?("web"), "expected bin/schedule list output to include project key")
      out, err, status = Open3.capture3(env, RbConfig.ruby, "bin/tycho", "schedule", "archive", "weekday", "--json", chdir: ROOT)
      assert(status.success? && JSON.parse(out).dig("schedule", "archived"), "expected local archive JSON: #{err}")
      out, err, status = Open3.capture3(env, RbConfig.ruby, "bin/tycho", "schedule", "list", "--json", chdir: ROOT)
      assert(status.success? && JSON.parse(out).fetch("schedules").empty?, "expected local default hiding: #{err}")
      out, err, status = Open3.capture3(env, RbConfig.ruby, "bin/tycho", "schedule", "list", "--include-archived", "--json", chdir: ROOT)
      assert(status.success? && JSON.parse(out).fetch("schedules").first.fetch("archived"), "expected local archive inclusion: #{err}")

    end
  end

  def assert_bin_hq_schedule_daemon_runs_once
    Dir.mktmpdir("hq-scheduler-daemon-bin-test") do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              message: "Run maintenance."
      YAML
      env = {
        "TYCHO_CONFIG_PATH" => registry.path,
        "TYCHO_SCHEDULES_PATH" => schedule_path,
        "TYCHO_SCHEDULES_STATE_PATH" => File.join(dir, "schedules.json"),
        "TYCHO_SCHEDULER_DAEMON_PATH" => File.join(dir, "scheduler_daemon.json"),
        "TYCHO_LOGS_ROOT" => File.join(dir, "logs")
      }
      out, err, status = Open3.capture3(env, RbConfig.ruby, "bin/tycho", "schedule", "daemon", "--once", "--dry-run", chdir: ROOT)
      assert(status.success?, "expected bin/tycho schedule daemon --once --dry-run to succeed, err: #{err}")
      assert(out.include?("schedules: started="), "expected scheduler daemon output, got #{out.inspect}")
    end
  end

  def assert_bin_hq_schedule_resume_updates_next_run
    Dir.mktmpdir("hq-scheduler-resume-bin-test") do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "* * * * *"
            target:
              type: agent
              project_key: web
              message: "Run maintenance."
      YAML
      state_path = File.join(dir, "schedules.json")
      File.write(state_path, JSON.pretty_generate([
        {
          "key" => "weekday",
          "enabled" => false,
          "paused_at" => "2026-01-01T00:00:00+00:00",
          "next_due_at" => "2000-01-01T00:00:00+00:00"
        }
      ]))
      env = {
        "TYCHO_CONFIG_PATH" => registry.path,
        "TYCHO_SCHEDULES_PATH" => schedule_path,
        "TYCHO_SCHEDULES_STATE_PATH" => state_path,
        "TYCHO_LOGS_ROOT" => File.join(dir, "logs")
      }
      command_started_at = Time.now
      out, err, status = Open3.capture3(env, RbConfig.ruby, "bin/tycho", "schedule", "resume", "weekday", chdir: ROOT)
      assert(status.success?, "expected bin/tycho schedule resume to succeed, err: #{err}")
      assert(out.include?("Resumed weekday."), "expected resume output, got #{out.inspect}")

      state = JSON.parse(File.read(state_path)).first
      next_due_at = Time.parse(state.fetch("next_due_at"))
      assert(state.fetch("status") == "scheduled", "expected resume to mark the schedule scheduled")
      assert(state.fetch("enabled") == true, "expected resume to enable the schedule")
      assert(!state.key?("paused_at"), "expected resume to clear paused_at")
      assert(next_due_at > command_started_at,
             "expected resume to recompute next_due_at, got #{next_due_at.iso8601}")
    end
  end

  def assert_no_action_scheduled_agent_stays_quiet
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              message: "Review pull requests."
      YAML
      projects = registry.projects.map { |config| HQ::Project.new(config) }
      completed = HQ::ManagedAgent.new(
        key: "web-agent-1",
        name: "PR review",
        project_key: "web",
        template_key: "scheduled",
        workspace: File.join(dir, "workspace"),
        prompt: "",
        started_at: Time.now - 120,
        finished_at: Time.now - 60,
        last_exit_code: 0,
        structured_result: {
          "status" => "no_action_needed",
          "summary" => "Checked open pull requests. No review action needed."
        },
        runs: [
          HQ::ManagedAgent::AgentRun.new(
            started_at: Time.now - 120,
            finished_at: Time.now - 60,
            exit_code: 0,
            status: "no_action_needed",
            log_path: File.join(HQ::AGENT_LOGS_DIR, "no-action.raw.log"),
            command: "test"
          )
        ]
      )
      HQ::AgentStore.new(projects).save([completed])

      store = HQ::ScheduleStore.new
      store.save(
        "weekday" => HQ::ScheduleState.new(
          key: "weekday",
          enabled: true,
          last_status: "started",
          last_target_kind: "agent",
          last_target_key: completed.key,
          next_due_at: Time.now + 3600,
          failure_started_at: Time.now - 300
        )
      )
      notifier = FakeNotifier.new
      scheduler = build_scheduler(registry, schedule_path, web_push_notifier: notifier)
      scheduler.tick
      state = store.load.fetch("weekday")

      assert(state.scheduled?, "expected no-action schedule to stay scheduled")
      assert(state.last_status == "no_action_needed", "expected schedule state to record no-action outcome")
      assert(state.last_error.nil?, "expected no-action outcome to clear schedule errors")
      assert(state.failure_started_at.nil?, "expected no-action outcome to clear failure tracking")
      assert(notifier.payloads.empty?, "expected no-action outcome to avoid schedule push notifications")
    end
  end

  def assert_partial_scheduled_agent_continues_and_keeps_status
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              message: "Run maintenance."
      YAML
      projects = registry.projects.map { |config| HQ::Project.new(config) }
      completed = HQ::ManagedAgent.new(
        key: "web-agent-1", name: "Partial schedule", project_key: "web", template_key: "scheduled",
        workspace: File.join(dir, "workspace"), prompt: "", started_at: Time.now - 120,
        finished_at: Time.now - 60, last_exit_code: 0,
        structured_result: { "status" => "partial", "summary" => "Some maintenance completed." },
        runs: [HQ::ManagedAgent::AgentRun.new(
          started_at: Time.now - 120, finished_at: Time.now - 60, exit_code: 0, status: "partial",
          log_path: File.join(HQ::AGENT_LOGS_DIR, "partial.raw.log"), command: "test"
        )]
      )
      HQ::AgentStore.new(projects).save([completed])

      store = HQ::ScheduleStore.new
      store.save(
        "weekday" => HQ::ScheduleState.new(
          key: "weekday", status: "scheduled", enabled: true, last_status: "started",
          last_target_kind: "agent", last_target_key: completed.key, next_due_at: Time.now + 3600,
          failure_started_at: Time.now - 300
        )
      )
      notifier = FakeNotifier.new
      scheduler = build_scheduler(registry, schedule_path, web_push_notifier: notifier)
      scheduler.tick
      state = store.load.fetch("weekday")

      assert(state.scheduled? && state.last_status == "partial" && state.last_error.nil?,
             "expected partial schedule outcome to keep its label and remain scheduled")
      assert(state.failure_started_at.nil? && state.recovery_notified_at,
             "expected partial schedule outcome to use success-like recovery state")
      assert(notifier.payloads.any? { |payload| payload[:title] == "Partial" } &&
             notifier.payloads.none? { |payload| payload[:title] == "Failed" },
             "expected partial schedule outcome to keep its truthful notification label")

      later = HQ::AgentStore.new(projects).load.find { |agent| agent.key == completed.key }
      later.structured_result = { "status" => "success", "summary" => "Later maintenance completed." }
      later.instance_variable_set(:@finished_at, Time.now)
      later.last_run.status = "success"
      later.last_run.finished_at = Time.now
      HQ::AgentStore.new(projects).save([later])
      state.last_status = "started"
      store.save("weekday" => state)

      scheduler.tick
      later_state = store.load.fetch("weekday")
      assert(later_state.scheduled? && later_state.last_status == "succeeded" && later_state.last_error.nil?,
             "expected a later successful scheduled run to reconcile after partial")
    end
  end

  def assert_failed_scheduled_agent_stops_and_notifies
    with_temp_runtime do |dir|
      registry, schedule_path = write_registry_and_schedule(dir, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              message: "Run maintenance."
      YAML
      projects = registry.projects.map { |config| HQ::Project.new(config) }
      failed = HQ::ManagedAgent.new(
        key: "web-agent-1",
        name: "Failed schedule",
        project_key: "web",
        template_key: "scheduled",
        workspace: File.join(dir, "workspace"),
        prompt: "",
        started_at: Time.now - 120,
        finished_at: Time.now - 60,
        last_exit_code: 1,
        runs: [
          HQ::ManagedAgent::AgentRun.new(
            started_at: Time.now - 120,
            finished_at: Time.now - 60,
            exit_code: 1,
            status: "failed",
            log_path: File.join(HQ::AGENT_LOGS_DIR, "failed.raw.log"),
            command: "test"
          )
        ]
      )
      HQ::AgentStore.new(projects).save([failed])

      store = HQ::ScheduleStore.new
      store.save(
        "weekday" => HQ::ScheduleState.new(
          key: "weekday",
          enabled: true,
          last_status: "started",
          last_target_kind: "agent",
          last_target_key: failed.key,
          next_due_at: Time.now + 3600
        )
      )
      notifier = FakeNotifier.new
      scheduler = build_scheduler(registry, schedule_path, web_push_notifier: notifier)
      scheduler.tick
      state = store.load.fetch("weekday")

      assert(state.stopped?, "expected failed scheduled agent to stop the schedule")
      assert(state.last_status == "failed", "expected schedule state to record failed status")
      assert(notifier.payloads.any? { |payload| payload[:title] == "Failed" },
             "expected failure to send a web push payload")
    end
  end

  def assert_schedule_daemon_supervisor_spawns_external_daemon
    with_temp_runtime do |dir|
      spawned = []
      detached = []
      killed = []
      alive = true
      supervisor = HQ::ScheduleDaemonSupervisor.new(
        log_path: File.join(dir, "scheduler_daemon.log"),
        spawner: lambda do |*args, **opts|
          spawned << [args, opts]
          12_345
        end,
        detacher: ->(pid) { detached << pid },
        killer: ->(signal, pid) { killed << [signal, pid]; alive = false },
        liveness: ->(_pid) { alive },
        sleeper: ->(_seconds) {},
        working_directory: dir
      )

      started = supervisor.start!(interval: 17, dry_run: true)
      command = spawned.fetch(0).fetch(0)
      opts = spawned.fetch(0).fetch(1)
      assert(started.fetch(:pid) == 12_345, "expected supervisor to report spawned daemon pid")
      assert(command.include?("schedule") && command.include?("daemon"),
             "expected supervisor to spawn the scheduler daemon command, got #{command.inspect}")
      assert(command.include?("--interval") && command.include?("17") && command.include?("--dry-run"),
             "expected supervisor to pass daemon options, got #{command.inspect}")
      assert(opts[:pgroup] == true, "expected scheduler daemon to run in its own process group")
      assert(opts[:chdir] == dir, "expected scheduler daemon to use durable working directory")
      assert(detached == [12_345], "expected supervisor to detach the daemon")
      assert(File.exist?(File.join(dir, "scheduler_daemon.log")), "expected daemon log file to be created")

      store = HQ::ScheduleStore.new
      store.record_daemon_start!(pid: 12_345, mode: "daemon", interval: 17, dry_run: true)
      stopped = supervisor.stop!
      assert(stopped.fetch(:stopped), "expected supervisor stop to observe exited daemon")
      assert(killed == [["TERM", 12_345]], "expected supervisor to terminate the daemon pid")

      alive = false
      new_executable = File.join(dir, "bin", "tycho")
      restarted = supervisor.start!(interval: 31, command: [new_executable, "schedule", "daemon"])
      replacement_command = spawned.fetch(1).fetch(0)
      assert(restarted.fetch(:pid) == 12_345, "expected supervisor to start replacement daemon")
      assert(replacement_command.first == new_executable,
             "expected replacement scheduler to launch the newly resolved executable")
      assert(replacement_command.include?("31"), "expected replacement scheduler interval to be retained")

      preserved_store = Struct.new(:state) do
        def daemon_state
          state
        end

        def record_daemon_stop!(**)
          self.state = HQ::ScheduleDaemonState.new(status: "stopped")
        end
      end.new(HQ::ScheduleDaemonState.new(status: "running", pid: 54_321, interval: 47, dry_run: true))
      preserved_spawns = []
      preserved_alive = true
      preserving_supervisor = HQ::ScheduleDaemonSupervisor.new(
        store: preserved_store,
        log_path: File.join(dir, "preserved_scheduler_daemon.log"),
        working_directory: dir,
        spawner: ->(*args, **opts) { preserved_spawns << [args, opts]; 54_322 },
        detacher: ->(_pid) {},
        killer: ->(_signal, _pid) { preserved_alive = false },
        liveness: ->(_pid) { preserved_alive },
        sleeper: ->(_seconds) {}
      )
      preserved = preserving_supervisor.restart_if_running!(command: [new_executable, "schedule", "daemon"])
      preserved_command = preserved_spawns.fetch(0).fetch(0)
      assert(preserved[:daemon][:interval] == 47 && preserved[:daemon][:dry_run],
             "expected scheduler restart payload to preserve live interval and dry-run mode")
      assert(preserved_command.include?("47") && preserved_command.include?("--dry-run"),
             "expected replacement scheduler command to preserve live interval and dry-run mode")

      store.record_daemon_stop!
      absent = supervisor.restart_if_running!(command: [new_executable, "schedule", "daemon"])
      assert(!absent.fetch(:restarted), "expected absent scheduler restart to be a no-op")
      assert(absent.fetch(:detail) == "Scheduler daemon is not running", "expected absent scheduler detail")
    end
  end

  def build_scheduler(registry, schedule_path, web_push_notifier: FakeNotifier.new, store: HQ::ScheduleStore.new)
    projects = registry.projects.map { |config| HQ::Project.new(config) }
    HQ::Scheduler.new(
      registry: registry,
      schedule_registry: HQ::ScheduleRegistry.new(path: schedule_path, projects: projects, store:),
      store:,
      push_notification_store: HQ::PushNotificationStore.new,
      web_push_notifier: web_push_notifier
    )
  end

  def write_registry_and_schedule(dir, schedule_content, suffix: "main")
    config_dir = File.join(dir, "config")
    FileUtils.mkdir_p(config_dir)
    workspace = File.join(dir, "workspace")
    FileUtils.mkdir_p(workspace)
    config_path = File.join(config_dir, "hq.yml")
    File.write(config_path, <<~YAML)
      projects:
        - key: web
          name: Web
          path: #{workspace}
          agent: codex
    YAML
    schedule_path = File.join(config_dir, "schedules-#{suffix}.yml")
    File.write(schedule_path, schedule_content)
    [HQ::Registry.new(path: config_path), schedule_path]
  end

  def with_temp_runtime
    Dir.mktmpdir("hq-scheduler-runtime-test") do |dir|
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, File.join(dir, "agents"))
      old_archive_dir = replace_constant(HQ, :AGENT_ARCHIVE_DIR, File.join(dir, "agents", "archive"))
      old_state_file = replace_constant(HQ, :SCHEDULES_STATE_FILE, File.join(dir, "schedules.json"))
      old_daemon_file = replace_constant(HQ, :SCHEDULER_DAEMON_FILE, File.join(dir, "scheduler_daemon.json"))
      old_push_file = replace_constant(HQ, :PUSH_NOTIFICATIONS_FILE, File.join(dir, "push_notifications.json"))
      old_process_detection = ENV["TYCHO_DISABLE_SCHEDULE_PROCESS_DETECTION"]
      ENV["TYCHO_DISABLE_SCHEDULE_PROCESS_DETECTION"] = "1"

      FileUtils.mkdir_p(HQ::AGENT_LOGS_DIR)
      FileUtils.mkdir_p(HQ::AGENT_ARCHIVE_DIR)
      yield dir
    ensure
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
      replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
      replace_constant(HQ, :AGENT_ARCHIVE_DIR, old_archive_dir) if old_archive_dir
      replace_constant(HQ, :SCHEDULES_STATE_FILE, old_state_file) if old_state_file
      replace_constant(HQ, :SCHEDULER_DAEMON_FILE, old_daemon_file) if old_daemon_file
      replace_constant(HQ, :PUSH_NOTIFICATIONS_FILE, old_push_file) if old_push_file
      if old_process_detection
        ENV["TYCHO_DISABLE_SCHEDULE_PROCESS_DETECTION"] = old_process_detection
      else
        ENV.delete("TYCHO_DISABLE_SCHEDULE_PROCESS_DETECTION")
      end
    end
  end

  def read_agents
    JSON.parse(File.read(HQ::AGENTS_FILE)).map { |hash| HQ::ManagedAgent.from_hash(hash) }
  end

  def with_stubbed_agent_start
    original = HQ::ManagedAgent.instance_method(:start!)
    HQ::ManagedAgent.define_method(:start!) do
      now = Time.now
      FileUtils.mkdir_p(File.dirname(raw_log_path))
      File.open(raw_log_path, "a") do |file|
        file.puts "scheduled test run"
        file.puts "prompt=#{send(:prompt_for_execution)}"
      end
      @started_at = now
      @finished_at = now
      @last_exit_code = 0
      @pid = nil
      @runs << HQ::ManagedAgent::AgentRun.new(
        started_at: now,
        finished_at: now,
        exit_code: 0,
        status: "succeeded",
        log_path: raw_log_path,
        command: "stubbed"
      )
      self
    end
    yield
  ensure
    HQ::ManagedAgent.define_method(:start!, original)
  end

  def with_stubbed_agent_start_error(message)
    original = HQ::ManagedAgent.instance_method(:start!)
    HQ::ManagedAgent.define_method(:start!) { raise message }
    yield
  ensure
    HQ::ManagedAgent.define_method(:start!, original)
  end

  def replace_constant(mod, name, value)
    old = mod.const_get(name) if mod.const_defined?(name, false)
    mod.send(:remove_const, name) if mod.const_defined?(name, false)
    mod.const_set(name, value)
    old
  end

  def assert(condition, message)
    raise message unless condition
  end

  def refute(condition, message)
    raise message if condition
  end

  def assert_raises(error_class, message)
    yield
  rescue error_class
    true
  else
    raise message
  end

  class FakeNotifier
    attr_reader :payloads

    def initialize
      @payloads = []
    end

    def send_payload!(payload, **)
      @payloads << payload
      { sent: 1, failed: 0, attempted: 1 }
    end
  end

  class BlockingSaveScheduleStore < HQ::ScheduleStore
    def initialize
      super
      @save_blocked = Queue.new
      @save_release = Queue.new
      @replacement_attempted = Queue.new
      @block_next_save = false
    end

    def with_lock(&)
      @replacement_attempted << true if Thread.current[:schedule_replacement_test]
      super
    end

    def save(states)
      if @block_next_save
        @block_next_save = false
        @save_blocked << true
        @save_release.pop
      end
      super
    end

    def arm_blocking_save!
      @block_next_save = true
    end

    def wait_until_save_blocked!
      @save_blocked.pop
    end

    def wait_until_replacement_attempted!
      @replacement_attempted.pop
    end

    def release_save!
      @save_release << true
    end
  end

  class BlockingUpdateScheduleRegistry < HQ::ScheduleRegistry
    def initialize(**)
      super
      @update_loaded = Queue.new
      @update_release = Queue.new
      @block_update_load = false
    end

    def arm_update_load!
      @block_update_load = true
    end

    def wait_until_update_loaded!
      @update_loaded.pop
    end

    def release_update!
      @update_release << true
    end

    private

    def schedule_entries(data)
      entries = super
      if @block_update_load && Thread.current[:schedule_update_test]
        @block_update_load = false
        @update_loaded << true
        @update_release.pop
      end
      entries
    end
  end

  class FailingSaveScheduleStore < HQ::ScheduleStore
    def initialize
      super
      @fail_next_save = false
    end

    def fail_next_save!
      @fail_next_save = true
    end

    def save(states)
      if @fail_next_save
        @fail_next_save = false
        raise IOError, "injected schedule-state persistence failure"
      end

      super
    end
  end
end

SchedulerTest.run! if $PROGRAM_NAME == __FILE__
