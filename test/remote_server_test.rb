# frozen_string_literal: true

require_relative "support/push_safety"

require_relative "support/remote_fixture"
require "tmpdir"
require "timeout"
require "fileutils"
require "stringio"
require "rbconfig"
require "base64"
require "digest"
require "open3"
require "yaml"
require "net/http"
require "socket"

require_relative "../lib/hq/remote_server"
require_relative "../lib/hq/serve_command"

module RemoteServerTest
  module_function

  def run!
    assert_remote_agent_focus
    assert_remote_agent_focus_legacy_batches
    assert_remote_manual_project_creation
    assert_remote_agent_lifecycle
    assert_remote_creation_retries
    assert_creation_with_legacy_archives
    assert_creation_with_damaged_archive_queues
    assert_legacy_archive_timestamp_boundaries
    assert_creation_receipt_requires_complete_archive_scan
    assert_accepted_creation_retry_stays_uncertain
    assert_creation_receipt_preserves_hidden_archive_visibility
    assert_slow_request_does_not_block_activity
    assert_store_lock_hold_is_recorded_on_failure
    assert_remote_responses_include_server_timing_stages
    assert_slow_requests_log_stage_split
    assert_write_http_omits_server_timing_outside_a_request
    assert_stalled_clients_time_out_without_blocking_requests
    assert_client_worker_cap_recovers_after_stalled_clients
    assert_connection_limits_and_recovery
    assert_header_deadline_is_separate_from_body_and_response
    assert_connection_limit_configuration
    assert_shutdown_closes_stalled_client_sockets
    assert_remote_agent_delegation_lifecycle
    assert_detail_resolves_only_referenced_archives
    assert_remote_conversation_keeps_agent_system_context_out_of_memory
    assert_remote_conversation_persists_installed_tycho_skill_context
    assert_remote_user_message_auto_resumes_awaiting_schedule
    assert_remote_agent_response_style_selection_is_independent
    assert_remote_archive_reconciles_scheduled_agent_state
    assert_remote_agent_bulk_archive
    assert_archive_confirmation_is_bound_to_current_work
    assert_bulk_archive_rejects_changed_descendant_scope
    assert_archive_scope_preview_and_validation
    assert_guarded_bulk_archive_stops_and_aborts_selected_work
    assert_partial_archive_failure_preserves_stopped_work
    assert_partial_archive_failure_preserves_parent_queue
    assert_remote_schedule_session_archive_routes
    assert_remote_agent_clone_archives_source_with_editable_name
    assert_remote_context_pressure_clone_replaces_schedule_target
    assert_remote_context_pressure_clone_failure_preserves_source
    assert_remote_archive_rejection_compensates_independently
    assert_remote_context_replacement_rejects_unsafe_source
    assert_remote_context_replacement_retains_unsafe_source
    assert_remote_context_replacement_archives_confirmed_inquiry
    assert_remote_context_replacement_commits_after_incidental_failure
    assert_context_replacement_follow_ups_continue_after_each_failure
    assert_remote_context_replacement_archive_race_recovers_handoff
    assert_remote_agent_payload_has_revision
    assert_remote_queue_processing_status
    assert_queue_processor_poll_requires_successful_store_pass
    assert_remote_agent_payload_distinguishes_running_history_from_never_run
    assert_remote_agent_activity_snapshot
    assert_remote_agent_payload_has_cost_snapshot
    assert_remote_memory_handoffs
    assert_remote_metrics_query_and_backfill_routes
    assert_remote_harness_model_catalog_route
    assert_remote_inquiry_payload_has_stable_id_and_guarded_answer
    assert_remote_inquiry_dismiss_restore_and_retirement_lifecycle
    assert_remote_agent_payload_includes_attachments
    assert_attachment_reads_skip_lifecycle_lock
    assert_agent_list_reads_skip_lifecycle_lock
    assert_attachment_reads_exclude_restored_retired_owner
    assert_json_attachment_download_preserves_raw_bytes
    assert_attachment_download_uses_original_filename
    assert_remote_agent_pull_request_diff_payload
    assert_remote_review_queue_comments
    assert_agent_pull_request_listing_avoids_eager_metadata_requests
    assert_concurrent_pull_request_diff_refreshes_are_coalesced
    assert_remote_prompt_accepts_pull_request_context
    assert_remote_prompt_accepts_uploaded_attachments
    assert_remote_prompt_uploads_follow_atomic_acceptance
    assert_remote_queue_read_preserves_canonical_attachments
    assert_remote_prompt_start_accepts_dash_prefixed_message
    assert_remote_agent_conversation_includes_run_summary
    assert_remote_summary_errors_follow_stream_events_to_run_scoped_blocks
    assert_remote_summary_preserves_persisted_idle_stop_reason
    assert_remote_conversation_snapshot_windows_large_transcripts
    assert_remote_conversation_tail_is_bounded_by_bytes
    assert_archived_conversation_cache_ignores_active_store_changes
    assert_archived_agent_list_reads_queue_store_once
    assert_archived_context_pressure_index_reuses_and_invalidates_telemetry
    assert_archived_context_pressure_index_reuses_rollout_result
    assert_conversation_blocks_cache_survives_requests_and_tracks_agent_files
    assert_conversation_cache_is_bounded_and_single_flight
    assert_conversation_cache_does_not_serve_stale_delegation_references
    assert_conversation_reads_resolve_nested_delegated_action_references
    assert_remote_agent_debug_endpoints
    assert_remote_project_payloads_include_status_and_detail
    assert_remote_project_reads_use_cached_git_metadata
    assert_remote_project_git_refresh_keeps_last_good_metadata
    assert_remote_project_metadata_refreshes_on_demand
    assert_remote_project_partial_git_failure_keeps_last_good_metadata
    assert_remote_project_unborn_branch_reports_no_commit
    assert_remote_project_hung_git_refresh_is_bounded
    assert_remote_server_accepts_requests_while_git_hangs
    assert_closed_project_request_does_not_enqueue_git
    assert_remote_project_first_failed_read_is_unknown
    assert_warm_schedule_setup_and_project_reads_do_bounded_work
    assert_remote_project_reload_does_not_refresh_metadata
    assert_remote_project_git_diff_payload
    assert_remote_project_workspace_routes
    assert_remote_project_update_route_edits_metadata
    assert_remote_agent_model_and_effort_payloads
    assert_remote_hidden_settings_filter_projects_and_agents
    assert_remote_response_style_settings
    assert_remote_session_loop_settings
    assert_remote_quick_agent_settings
    assert_remote_skill_installation_requires_confirmation
    assert_remote_schedule_routes
    assert_remote_setup_payload_includes_readiness
    assert_remote_update_is_local_and_homebrew_gated
    assert_remote_harness_catalogs_are_configurable
    assert_remote_harness_auth_check_persists_snapshot
    assert_remote_setup_refreshes_harness_catalogs
    assert_remote_setup_uses_shared_executable_resolution
    assert_remote_setup_finds_mise_shims_outside_inherited_path
    assert_remote_setup_handles_utf8_harness_output_under_ascii_external
    assert_remote_welcome_onboarding_creates_project
    assert_remote_welcome_onboarding_exposes_agent_cli_guides
    assert_remote_setup_warns_when_public_url_has_no_token
    assert_remote_server_restart_route_schedules_restart
    assert_remote_broker_lists_configured_servers
    assert_remote_resource_catalog_combines_and_retains_peer_resources
    assert_remote_broker_updates_homebrew_peer
    assert_remote_broker_proxies_configured_server_requests
    assert_remote_broker_logs_recoverable_activity_5xx
    assert_remote_broker_proxies_loopback_peer_requests
    assert_remote_server_persists_added_servers
    assert_remote_server_allows_tailnet_ad_hoc_servers
    assert_server_detects_unauthenticated_non_loopback_bind
    assert_serve_command_accepts_daemon_mode
    assert_remote_push_subscription_lifecycle
    assert_remote_agent_push_notifications
    assert_cached_agent_reads_skip_agent_load
    assert_agent_state_revision_survives_concurrent_content_write
    assert_agent_get_after_unrelated_write_skips_maintenance
    assert_agent_read_snapshot_atomic_commits
    assert_queue_failure_notification_lifecycle
    assert_remote_search_index_includes_agents_and_projects
    assert_remote_skills_payload_uses_discovery
    assert_remote_ui_routes_load_without_auth
    assert_write_http_keeps_keyword_body_compatibility
    assert_server_prints_public_url
    assert_server_prints_startup_messages
    assert_server_prints_public_url_qr
    assert_server_daemonizes_after_startup_to_log
    assert_server_prints_request_logs
    puts "remote_server_test: ok"
  end

  def assert_remote_queue_read_preserves_canonical_attachments
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      attachment_path = File.join(workspace, "shared.txt")
      File.write(attachment_path, "shared attachment")
      registry = registry_for_project(dir, workspace)
      now = Time.now
      pid = Process.spawn(RbConfig.ruby, "-e", "sleep 60", pgroup: true, out: File::NULL, err: File::NULL)
      agent = HQ::ManagedAgent.new(
        key: "remote-queue-attachments", name: "Remote queue attachments", project_key: "web",
        template_key: "custom", workspace:, prompt: "Work", agent: "codex", pid:, started_at: now,
        runs: [HQ::ManagedAgent::AgentRun.new(started_at: now, status: "running",
                                              log_path: File.join(HQ::AGENT_LOGS_DIR, "remote-queue.raw.log"))],
        log_path: File.join(HQ::AGENT_LOGS_DIR, "remote-queue.raw.log")
      )
      first_link = {
        "type" => "link", "title" => "Shared URL", "url" => "https://example.test/shared",
        "description" => "Delegated link", "source" => "delegate"
      }
      second_link = first_link.merge("description" => "User link", "source" => "user")
      first_file = {
        "type" => "file", "title" => "Shared file", "path" => attachment_path,
        "description" => "Delegated file", "source" => "delegate"
      }
      second_file = first_file.merge("description" => "User file", "source" => "user")
      agent.enqueue_prompt!(
        prompt: "Delegated input", source: "delegation_callback",
        attachments: [first_link, first_link.dup, first_file, first_file.dup]
      )
      agent.enqueue_prompt!(
        prompt: "User input", source: "user",
        attachments: [second_link, second_link.dup, second_file, second_file.dup]
      )
      HQ::AgentStore.new(registry.projects).save([agent])

      service = HQ::RemoteService.new(registry:)
      server = HQ::RemoteServer.new(registry:, token: "", output: StringIO.new)
      post_queue_route = lambda do |path, body|
        result = server.send(:route, service, "POST", path, body)
        wire = StringIO.new
        server.send(:write_http, wire, result.fetch(:status), result.fetch(:body),
                    **result.slice(:content_type, :headers, :raw_body))
        headers, json = wire.string.split("\r\n\r\n", 2)
        assert(headers.start_with?("HTTP/1.1 200 ") && headers.include?("\r\nContent-Type: application/json\r\n"),
               "expected #{path} to return HTTP 200 JSON")
        JSON.parse(json)
      end

      response = post_queue_route.call("/agents/#{agent.key}/prompt-queue/read", {})
      attachments = response.fetch("attachments")
      entries = response["entries"]
      assert(entries.is_a?(Array), "expected mixed queue entries at the top level of the read response")
      assert(entries.map { |entry| entry.values_at("source", "state") } ==
             [["delegation_callback", "in_progress"], ["user", "in_progress"]],
             "expected Remote queue reads to return structured FIFO entries")
      assert(attachments.map { |attachment| attachment["description"] } ==
             ["Delegated link", "Delegated file", "User link", "User file"],
             "expected Remote queue reads to preserve distinct metadata and dedupe exact records")
      read_block = service.conversation(agent.key).find { |block| block.dig(:metadata, "queue_read") == true }
      assert(read_block && read_block.dig(:metadata, "attachments") == attachments &&
             read_block.dig(:metadata, "prompt_queue_entries") == entries,
             "expected Remote output and the Read queue Conversation block to share canonical details")

      # Keep the transitioning queue-read block visible in the ordinary 50-block
      # first-paint tail, but outside the former 20-block digest sample. Queue-work state is
      # rendered in this block, so polling must still observe its update.
      memory = HQ::AgentMemory.new(agent)
      25.times { |index| memory.append_assistant_message!("Later message #{index}") }
      visible_tail = service.conversation_snapshot(agent.key).fetch(:conversation)
      queue_read_tail_offset = visible_tail.reverse.find_index { |block| block.dig(:metadata, "queue_read") == true }
      assert(queue_read_tail_offset && queue_read_tail_offset >= 20 &&
             queue_read_tail_offset < HQ::RemoteService::CONVERSATION_TAIL_DEFAULT_LIMIT,
             "expected the queue-read block to be visible in the 50-block tail outside the newest 20 blocks")
      initial_metadata = service.conversation_metadata(agent.key)

      batch_id = response.fetch("batch").fetch("batch_id")
      completion_path = "/agents/#{agent.key}/queue-work/#{batch_id}/complete"
      report_id = entries.fetch(0).fetch("id")
      user_id = entries.fetch(1).fetch("id")
      user_disposition = { "entry_id" => user_id, "outcome" => "completed" }
      report_disposition = { "entry_id" => report_id, "outcome" => "incorporated" }
      incomplete = post_queue_route.call(
        completion_path, "dispositions" => [user_disposition]
      )
      assert(incomplete["unresolved_entry_ids"] == [report_id],
             "expected the remaining delegated entry ID at the top level of the partial completion response")
      assert(incomplete.dig("batch", "state") == "in_progress",
             "expected incomplete Remote dispositions to leave the batch open")
      completed = post_queue_route.call(
        completion_path, "dispositions" => [report_disposition]
      )
      expected_dispositions = { user_id => user_disposition, report_id => report_disposition }
      assert(completed.dig("batch", "dispositions") == expected_dispositions,
             "expected the successful completion response to include both mixed batch dispositions")
      resolved_block = service.conversation(agent.key).find { |block| block.dig(:metadata, "queue_read") == true }
      resolved_metadata = service.conversation_metadata(agent.key)
      assert(completed.fetch("accepted") && completed.dig("batch", "state") == "resolved" &&
             resolved_block.dig(:metadata, "queue_work_state") == "resolved" &&
             resolved_block.dig(:metadata, "queue_work_dispositions") == completed.dig("batch", "dispositions"),
             "expected Remote completion and Conversation to project the same resolved batch")
      assert(initial_metadata[:block_count] == resolved_metadata[:block_count] &&
             initial_metadata[:digest] != resolved_metadata[:digest],
             "expected queue-work metadata changes on an existing block to change the metadata poll digest and trigger a refresh")
    ensure
      if pid
        Process.kill("TERM", -pid)
        Process.wait(pid)
      end
    end
  end

  def assert_remote_user_message_auto_resumes_awaiting_schedule
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      File.write(HQ::SCHEDULES_FILE, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              name: Weekday maintenance
              agent_key: scheduled-agent
              message: "Run maintenance."
      YAML
      service = HQ::RemoteService.new(registry: registry)
      agent = service.create_agent(
        "project_key" => "web", "name" => "Scheduled agent", "prompt" => "Maintain", "agent" => "codex"
      )
      stored = service.send(:load_all_agents).find { |item| item.key == agent[:key] }
      stored.associate_schedule!("weekday")
      service.send(:save_agent, stored)

      state = HQ::ScheduleStore.new.state_for({}, "weekday")
      state.last_target_key = agent[:key]
      state.mark_stopped!(reason: "awaiting_input")
      HQ::ScheduleStore.new.save("weekday" => state)

      response = service.submit_prompt(agent[:key], "prompt" => "Use main.", "start" => false)
      assert(response.dig(:resumed_schedules, 0, :key) == "weekday",
             "expected a user message to report the resumed schedule")
      resumed = HQ::ScheduleStore.new.load.fetch("weekday")
      assert(resumed.scheduled? && resumed.last_resume_reason == "user_message",
             "expected user message to resume only the recorded awaiting-input stop")

      resumed.mark_paused!
      HQ::ScheduleStore.new.save("weekday" => resumed)
      parent = service.create_agent(
        "project_key" => "web", "name" => "Parent", "prompt" => "Coordinate", "agent" => "codex"
      )
      service.submit_prompt(agent[:key], "prompt" => "Parent follow-up", "parent_agent_key" => parent[:key], "start" => false)
      assert(HQ::ScheduleStore.new.load.fetch("weekday").paused?,
             "expected delegated parent messages not to override a deliberate manual pause")
    end
  end

  def assert_remote_agent_delegation_lifecycle
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      parent = service.create_agent(
        "project_key" => "web", "name" => "Parent <script>", "prompt" => "Coordinate", "agent" => "codex"
      )
      other_parent = service.create_agent(
        "project_key" => "web", "name" => "Other parent", "prompt" => "Do not own child", "agent" => "codex"
      )
      child = service.create_agent(
        "project_key" => "web", "name" => "Child", "prompt" => "Work", "agent" => "codex",
        "parent_agent_key" => parent[:key]
      )

      assert(child.dig(:delegation, :parent, :agent_key) == parent[:key], "expected child started-by reference")
      assert(child.dig(:delegation, :parent, :connected), "expected delegation callbacks to start connected")
      assert(child.dig(:delegation, :parent, :owner) == "parent" &&
             child.dig(:delegation, :parent, :ownership_generation) == 1,
             "expected an explicit parent key to create delegated ownership")
      parent_payload = service.agent(parent[:key])
      assert(parent_payload.dig(:delegation, :children, 0, :agent_key) == child[:key],
             "expected parent delegated-agents reference")

      disconnected = HQ::RemoteServer.new.send(
        :route, service, "PATCH", "/agents/#{child[:key]}/delegation", { "connected" => false }, nil
      )
      assert(disconnected.dig(:body, :agent, :delegation, :parent, :connected) == false,
             "expected child detail to expose a soft-disconnected parent")
      disconnected_parent = service.agent(parent[:key])
      assert(disconnected_parent.dig(:delegation, :children, 0, :connected) == false,
             "expected parent detail to expose the disconnected child")
      reconnected = service.update_agent_delegation(child[:key], "connected" => true)
      assert(reconnected.dig(:agent, :delegation, :parent, :connected),
             "expected soft-disconnected delegation to reconnect")
      conversation = service.conversation(parent[:key])
      event = conversation.find { |block| block[:kind] == "delegation_event" }
      assert(event.nil?, "expected create-only to add neither Created nor Started to Conversation")
      parent_record = service.instance_variable_get(:@agent_store).load.find { |agent| agent.key == parent[:key] }
      creation = HQ::AgentMemory.new(parent_record).events.find { |item| item.dig("metadata", "event") == "agent_created" }
      assert(creation.dig("metadata", "agent_reference", "agent_key") == child[:key],
             "expected the creation audit record to retain the child reference")

      repeated = service.submit_prompt(child[:key], "prompt" => "Continue", "parent_agent_key" => parent[:key])
      assert(repeated[:agent].dig(:delegation, :parent, :agent_key) == parent[:key],
             "expected idempotent message attachment")
      assert(repeated[:agent].dig(:delegation, :parent, :owner) == "parent" &&
             repeated[:agent].dig(:delegation, :parent, :ownership_generation) == 1,
             "expected a repeated parent declaration to preserve delegation")
      signed_prompt = repeated[:conversation].find { |block| block[:content] == "Continue" }
      assert(signed_prompt&.dig(:metadata, "message_author", "type") == "agent" &&
             signed_prompt.dig(:metadata, "message_author", "agent_key") == parent[:key] &&
             signed_prompt.dig(:metadata, "message_author", "name") == "Parent <script>",
             "expected a parent-declared prompt to persist its agent signature")
      sent_event = service.conversation(parent[:key]).find do |block|
        block.dig(:metadata, "event") == "agent_message_sent" && block.dig(:metadata, "message") == "Continue"
      end
      assert(sent_event&.dig(:metadata, "delivery_status") == "accepted" &&
             sent_event.dig(:metadata, "agent_reference", "agent_key") == child[:key],
             "expected an accepted parent send to record a typed parent Conversation event")

      retry_attrs = {
        "prompt" => "Retry-safe\nplain <script>message</script>",
        "parent_agent_key" => parent[:key], "client_request_id" => "550e8400-e29b-41d4-a716-446655440001"
      }
      service.submit_prompt(child[:key], retry_attrs)
      service.submit_prompt(child[:key], retry_attrs)
      retry_events = service.conversation(parent[:key]).select do |block|
        block.dig(:metadata, "message") == retry_attrs.fetch("prompt")
      end
      assert(retry_events.length == 1 && retry_events.first.dig(:metadata, "delivery_status") == "accepted",
             "expected an accepted send retry to keep one durable plain-text Conversation event")

      second_child = service.create_agent(
        "project_key" => "web", "name" => "Second child", "prompt" => "Work", "agent" => "codex",
        "parent_agent_key" => parent[:key]
      )
      shared_retry = {
        "prompt" => "Shared request id", "parent_agent_key" => parent[:key],
        "client_request_id" => "550e8400-e29b-41d4-a716-446655440002"
      }
      2.times { service.submit_prompt(child[:key], shared_retry) }
      2.times { service.submit_prompt(second_child[:key], shared_retry) }
      shared_events = service.conversation(parent[:key]).select do |block|
        block.dig(:metadata, "message") == shared_retry.fetch("prompt")
      end
      assert(shared_events.length == 2 && shared_events.map { |block| block.dig(:metadata, "agent_reference", "agent_key") }.sort ==
             [child[:key], second_child[:key]].sort &&
             shared_events.all? { |block| block.dig(:metadata, "delivery_status") == "accepted" },
             "expected one accepted parent event for each child sharing a retry request ID")

      taken_over = service.submit_prompt(child[:key], "prompt" => "I will handle this directly")
      assert(taken_over[:agent].dig(:delegation, :parent, :owner) == "user" &&
             taken_over[:agent].dig(:delegation, :parent, :ownership_generation) == 2,
             "expected a direct user prompt to take over the delegated child")
      direct_prompt = taken_over[:conversation].find { |block| block[:content] == "I will handle this directly" }
      assert(!direct_prompt&.dig(:metadata, "message_author"),
             "expected a direct user prompt to remain unsigned")

      reclaimed = service.submit_prompt(
        child[:key], "prompt" => "Resume delegated work", "parent_agent_key" => parent[:key]
      )
      assert(reclaimed[:agent].dig(:delegation, :parent, :owner) == "parent" &&
             reclaimed[:agent].dig(:delegation, :parent, :ownership_generation) == 3,
             "expected a later parent prompt to restore delegation")

      child_actor = HQ::DelegationActor.parent_actor(child[:key])
      begin
        service.submit_prompt(parent[:key], { "prompt" => "Upward prompt" }, actor: child_actor)
        raise "expected upward prompt rejection"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 403, "expected ancestor prompts to be forbidden")
      end
      begin
        service.submit_prompt(parent[:key], "prompt" => "No", "parent_agent_key" => parent[:key])
        raise "expected self-parent rejection"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409, "expected self-parent conflict")
      end

      archived = service.archive_agent(child[:key])
      archived_payload = service.agent(child[:key])
      assert(archived[:archived] && archived_payload[:archived], "expected archived child detail navigation")
      assert(!archived_payload[:archived_at].to_s.empty?, "expected immutable archive time in detail")
      assert(archived_payload.dig(:delegation, :parent, :agent_key) == parent[:key],
             "expected archived child to retain parent link")
      begin
        service.submit_prompt(child[:key], { "prompt" => "Late archived arrival", "client_request_id" => "late-arrival" })
        raise "expected archived arrival to remain terminal"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409 && e.message == HQ::ManagedAgent::ARCHIVE_ABORT_MESSAGE,
               "expected archived arrival to return the exact abort result")
      end
      archived_conversation = service.conversation(child[:key])
      assert(archived_conversation.any? { |event| event[:content] == "Late archived arrival" } &&
             archived_conversation.any? { |event| event[:content] == HQ::ManagedAgent::ARCHIVE_ABORT_MESSAGE },
             "expected archived arrival evidence without a harness start")
      begin
        service.submit_prompt(
          child[:key], "prompt" => "Unauthorized archived arrival", "parent_agent_key" => other_parent[:key]
        )
        raise "expected archived parent authority rejection"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 403 && e.message.include?("not authorized"),
               "expected normal parent authority checks before archived evidence")
      end
      assert(service.conversation(child[:key]).none? { |event| event[:content] == "Unauthorized archived arrival" },
             "expected rejected archived parent input to leave no evidence")
      begin
        service.submit_prompt(child[:key], {
          "prompt" => "Late archived arrival", "client_request_id" => "550e8400-e29b-41d4-a716-446655440000"
        })
        raise "expected archived UUID arrival to remain terminal"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409 && e.message == HQ::ManagedAgent::ARCHIVE_ABORT_MESSAGE,
               "expected exact archived UUID abort")
      end
      begin
        service.submit_prompt(child[:key], {
          "prompt" => "Late archived arrival", "client_request_id" => "550e8400-e29b-41d4-a716-446655440000"
        })
        raise "expected repeated archived UUID arrival to remain terminal"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409 && e.message == HQ::ManagedAgent::ARCHIVE_ABORT_MESSAGE,
               "expected idempotent archived UUID abort")
      end
      uuid_events = service.conversation(child[:key]).count { |event| event[:content] == "Late archived arrival" }
      assert(uuid_events == 2, "expected duplicate archived UUID arrival to retain one durable event")

      archive_index = service.archived_agents("page" => "1", "per_page" => "1", "q" => "Child")
      assert(archive_index.dig(:pagination, :total) == 1 && archive_index.dig(:pagination, :page) == 1,
             "expected paginated archived-agent discovery")
      project_archive_index = service.archived_agents("q" => "Web")
      assert(project_archive_index.dig(:pagination, :total) == 1,
             "expected archive query to search project display names")
      metadata_cache = service.instance_variable_get(:@project_metadata_cache)
      assert(service.archived_agents("q" => "feature/cache-only").dig(:pagination, :total).zero?,
             "expected no branch match for a cold project")
      cached_project = service.instance_variable_get(:@projects).first
      cached_project.define_singleton_method(:refresh_metadata!) do
        { branch: "feature/cache-only", commit_hash: "abc1234", dirty_files: 0 }
      end
      metadata_cache.refresh(cached_project)
      branch_search = HQ::RemoteService.new(registry: registry, project_metadata_cache: metadata_cache)
      branch_search.instance_variable_get(:@projects).each do |project|
        project.define_singleton_method(:refresh_metadata!) { raise "archive search must not run Git" }
      end
      assert(branch_search.archived_agents("q" => "feature/cache-only").dig(:pagination, :total) == 1,
             "expected archived search to match the last observed branch without Git")
      indexed = archive_index.fetch(:agents).fetch(0)
      assert(indexed[:key] == child[:key] && indexed[:archived] && indexed[:archived_at],
             "expected read-only archived identity in the archive index")
      assert(indexed.dig(:delegation, :parent, :agent_key) == parent[:key],
             "expected archive discovery to preserve delegation context")

      request = Struct.new(:query_params).new({ "page" => "1", "per_page" => "100" })
      routed = HQ::RemoteServer.new.send(:route, service, "GET", "/agents/archived", {}, request)
      assert(routed.dig(:body, :agents, 0, :key) == child[:key], "expected archived-agent API route")

      begin
        service.start_agent(child[:key])
        raise "expected archived mutation rejection"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409 && e.message.include?("read-only"),
               "expected archived mutations to report an explicit read-only conflict")
      end

      begin
        service.archived_agents("per_page" => "101")
        raise "expected archive page limit rejection"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 400, "expected invalid archive pagination to return 400")
      end
      begin
        service.archived_agents("page" => "9" * 100)
        raise "expected huge archive page rejection"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 400, "expected huge archive pages to return 400")
      end

      service.archive_agent(parent[:key])
      first_page = service.archived_agents("page" => "1", "per_page" => "1")
      second_page = service.archived_agents("page" => "2", "per_page" => "1")
      assert(first_page.dig(:pagination, :total) == 2 && first_page.dig(:pagination, :next_page) == 2 &&
             second_page.dig(:pagination, :next_page).nil? &&
             first_page.dig(:agents, 0, :key) != second_page.dig(:agents, 0, :key),
             "expected stable multi-page archive ordering")
    end
  end

  def assert_remote_conversation_keeps_agent_system_context_out_of_memory
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      service = HQ::RemoteService.new(registry: registry_for_project(dir, workspace))
      root = service.create_agent(
        "project_key" => "web", "name" => "Context root", "prompt" => "Coordinate", "agent" => "codex"
      )
      child = service.create_agent(
        "project_key" => "web", "name" => "Context child", "prompt" => "Work", "agent" => "codex",
        "parent_agent_key" => root[:key]
      )

      { root[:key] => "No parent agent is recorded", child[:key] => "parent agent key: #{root[:key]}" }.each do |key, parent_state|
        conversation = service.conversation(key)
        contexts = conversation.select do |block|
          block[:kind] == "message" && block[:role] == "system" &&
            block[:content].include?("Tycho managed-agent context (trusted):")
        end
        assert(contexts.empty?, "expected Remote UI conversation for #{key} to omit injected Tycho context")

        agent = service.send(:load_all_agents).find { |candidate| candidate.key == key }
        prompt = agent.send(:prompt_for_execution, response_style: "", include_hidden_guidance: false)
        assert(prompt.scan("Tycho managed-agent context (trusted):").length == 1 &&
               prompt.include?("Your agent key: #{key}") && prompt.include?(parent_state),
               "expected #{key} harness prompt to include the correct trusted identity once")
        service.conversation(key)
        reloaded = service.conversation(key).count do |block|
          block[:role] == "system" && block[:content].include?("Tycho managed-agent context (trusted):")
        end
        assert(reloaded.zero?, "expected repeated Remote UI loads to keep #{key} context out of conversation history")
      end
    end
  end

  def assert_remote_conversation_persists_installed_tycho_skill_context
    with_remote_temp_store do |dir|
      home = File.join(dir, "skills-home")
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(home)
      write_project_workspace(workspace)
      server = HQ::RemoteServer.new
      previous_skills_home = ENV["TYCHO_SKILLS_HOME"]
      ENV["TYCHO_SKILLS_HOME"] = home
      begin
        service = HQ::RemoteService.new(registry: registry_for_project(dir, workspace))
        server.send(:route, service, "POST", "/skills/codex/install", { "confirmed" => true }, nil)
        root = service.create_agent(
          "project_key" => "web", "name" => "Installed root", "prompt" => "Coordinate", "agent" => "codex"
        )
        child = service.create_agent(
          "project_key" => "web", "name" => "Installed child", "prompt" => "Work", "agent" => "codex",
          "parent_agent_key" => root[:key]
        )

        [root, child].each do |agent|
          history_contexts = service.conversation(agent[:key]).select do |block|
            block[:role] == "system" && block[:content].include?("Tycho managed-agent context (trusted):")
          end
          assert(history_contexts.empty?, "expected installed-skill context to stay out of #{agent[:key]} conversation history")
          stored_agent = service.send(:load_all_agents).find { |candidate| candidate.key == agent[:key] }
          prompt = stored_agent.send(:prompt_for_execution, response_style: "", include_hidden_guidance: false)
          assert(prompt.scan("The Tycho skill is installed and usable").length == 1,
                 "expected installed Tycho skill to appear once in #{agent[:key]} execution context")
        end
      ensure
        ENV["TYCHO_SKILLS_HOME"] = previous_skills_home
      end
    end
  end

  def assert_remote_memory_handoffs
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      File.write(registry.path, File.read(registry.path).sub("group: Core", "group: Personal"))
      registry.load!
      service = HQ::RemoteService.new(registry: registry)
      created = service.create_agent("project_key" => "web", "name" => "Memory", "prompt" => "Capture", "agent" => "codex")
      store = HQ::AgentStore.new(registry.projects.map { |config| HQ::Project.new(config) })
      agent = store.load.find { |item| item.key == created[:key] }
      agent.runs << HQ::ManagedAgent::AgentRun.new(
        run_id: "run-memory-1", status: "success", finished_at: Time.parse("2026-08-26 10:00:00 UTC"),
        metadata: {
          "memory_handoff" => {
            "outcome" => "Captured handoff", "decisions" => [], "continuing_context" => "", "references" => []
          }
        }
      )
      store.save([agent])

      payload = service.memory_handoffs
      assert(payload[:projects] == { "web" => "Personal" }, "expected live eligible group provenance")
      assert(payload[:runs].first.dig(:metadata, :memory_handoff, "outcome") == "Captured handoff",
             "expected successful persisted handoff in source feed")
      response = HQ::RemoteServer.new.send(:route, service, "GET", "/memory-handoffs", {}, nil)
      assert(response.dig(:body, :runs, 0, :run_id) == "run-memory-1", "expected API handoff retrieval")
    end
  end

  def assert_slow_request_does_not_block_activity
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      release = Queue.new
      slow_started = Queue.new
      server = HQ::RemoteServer.new(host: "127.0.0.1", port: 0, registry: registry, token: "", output: StringIO.new)
      server.define_singleton_method(:route) do |service, method, path, body, request = nil|
        if path == "/slow-test"
          slow_started << true
          release.pop
          return { status: 200, body: { slow: true } }
        end
        super(service, method, path, body, request)
      end
      thread, port = RemoteFixture.start(server)
      begin
        slow = Thread.new { Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/slow-test")) }
        reached = slow_started.pop(timeout: 5)
        assert(reached, "expected the slow request to reach the server: #{slow.join(1) ? slow.value.code : "pending"}")
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        fast = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/servers/activity"))
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        assert(fast.code == "200" && elapsed < 2, "expected /servers/activity to answer while a slow request is pending")
        assert(slow.alive?, "expected the slow request to still be pending")
        release << true
        assert(slow.value.code == "200", "expected the slow request to finish after release")
      ensure
        release << true
        server.shutdown
        assert(thread.join(10), "expected server to shut down cleanly")
      end
    end
  end

  def assert_store_lock_hold_is_recorded_on_failure
    with_remote_temp_store do
      timing = HQ::RequestTiming.start
      begin
        HQ::AgentStore.new([]).send(:with_exclusive_lock) { raise ArgumentError, "fixture" }
      rescue ArgumentError
        nil
      end
      assert(timing.stages_ms.key?("store_lock_wait"), "expected lock wait on failure")
      assert(timing.stages_ms.key?("store_lock_hold"), "expected lock hold on failure")
      File.open("#{HQ::AGENTS_FILE}.lock", File::RDWR) do |file|
        assert(file.flock(File::LOCK_EX | File::LOCK_NB), "expected lock release after failure")
        file.flock(File::LOCK_UN)
      end
    ensure
      HQ::RequestTiming.clear
    end
  end

  def assert_remote_responses_include_server_timing_stages
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      created = HQ::RemoteService.new(registry: registry).create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Timed agent",
        "prompt" => "Work.", "agent" => "codex"
      )
      log = StringIO.new
      with_timed_remote_server(registry, log: log, slow_request_ms: 60_000) do |port|
        response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/agents/#{created[:key]}/conversation"))
        assert(response.code == "200", "expected the conversation request to succeed, got #{response.code}")
        stages = server_timing_metrics(response["Server-Timing"])
        assert(%w[agent_load block_build json_encode total].all? { |name| stages.key?(name) },
               "expected load, build, encode and total stages, got #{response["Server-Timing"].inspect}")
        assert(stages["total"] >= stages["agent_load"] + stages["block_build"] + stages["json_encode"] - 1,
               "expected total to cover the exclusive stages: #{stages}")

        reading = Net::HTTP.start("127.0.0.1", port) do |http|
          http.put("/agents/#{created[:key]}/reading", "{}", "Content-Type" => "application/json")
        end
        assert(reading.code == "200", "expected the reading request to succeed, got #{reading.code}")
        reading_stages = server_timing_metrics(reading["Server-Timing"])
        assert(reading_stages.key?("agent_load") && reading_stages.key?("total"),
               "expected the reading path to report the cached agent lookup, got #{reading["Server-Timing"].inspect}")

        tail = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/agents/#{created[:key]}/conversation?limit=50"))
        assert(tail.code == "200" && server_timing_metrics(tail["Server-Timing"]).key?("block_build"),
               "expected the first-paint tail request to report block_build, got #{tail["Server-Timing"].inspect}")

        cached = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/servers/activity"))
        assert(server_timing_metrics(cached["Server-Timing"]).key?("total"),
               "expected cached reads to report a total, got #{cached["Server-Timing"].inspect}")
        diagnostic = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/diagnostics/serve"))
        data = JSON.parse(diagnostic.body)
        assert(data["worker_limit"] == 32 && data["active_worker_slots"].between?(1, 32), "expected worker counts")
        assert(data["accepted_sockets"] >= 5, "expected accepted sockets")
        sample = data["samples"].find { |item| item["route"] == "GET /agents/:id/conversation" }
        assert(sample && sample["response_bytes"].positive? && sample["write_ms"] >= 0, "expected completed write measurements")
        assert(!diagnostic.body.include?(created[:key]), "diagnostics must not contain agent keys")
        assert(%w[admission route].all? { |name| stages.key?(name) }, "expected admission and route timing")
        assert(!log.string.include?("slow "), "expected no slow-request line below the threshold: #{log.string}")
      end
    end
  end

  def assert_slow_requests_log_stage_split
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      log = StringIO.new
      output = StringIO.new
      with_timed_remote_server(registry, log: log, output: output, slow_request_ms: 80) do |port, server|
        server.define_singleton_method(:route) do |service, method, path, body, request = nil|
          if path == "/slow-timing-test"
            HQ::RequestTiming.measure("agent_load") { sleep 0.15 }
            return { status: 200, body: { slow: true } }
          end
          super(service, method, path, body, request)
        end
        slow = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/slow-timing-test"))
        fast = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/servers/activity"))
        assert(slow.code == "200" && fast.code == "200", "expected both requests to succeed")
        assert(server_timing_metrics(slow["Server-Timing"])["agent_load"] >= 140,
               "expected the header to carry the slow stage, got #{slow["Server-Timing"].inspect}")
        slow_lines = log.string.lines.grep(/slow GET \/slow-timing-test 200 /)
        assert(slow_lines.length == 1, "expected one slow-request log line, got #{log.string.inspect}")
        assert(slow_lines.first.include?("WARN") && slow_lines.first.match?(/agent_load=1\d\d\.\dms json_encode=/),
               "expected a warning with the stage split, got #{slow_lines.first.inspect}")
        assert(output.string.include?("slow GET /slow-timing-test"), "expected the daemon output to include the line")
        assert(!log.string.include?("slow GET /servers/activity"), "expected fast requests not to be reported as slow")
      end
    end
  end

  def assert_write_http_omits_server_timing_outside_a_request
    server = HQ::RemoteServer.new(logger: Logger.new(StringIO.new), output: StringIO.new)
    HQ::RequestTiming.clear
    client = StringIO.new
    server.send(:write_http, client, 200, ok: true)
    assert(!client.string.include?("Server-Timing"), "expected no Server-Timing header without request timing")
  end

  def with_timed_remote_server(registry, log:, slow_request_ms:, output: StringIO.new)
    logger = Logger.new(log, formatter: proc { |severity, _time, progname, message| "#{severity} #{progname}: #{message}\n" })
    server = HQ::RemoteServer.new(host: "127.0.0.1", port: 0, registry: registry, token: "", logger: logger,
                                  output: output, slow_request_ms: slow_request_ms)
    thread, port = RemoteFixture.start(server)
    begin
      yield port, server
    ensure
      server.shutdown
      assert(thread.join(10), "expected server to shut down cleanly")
    end
  end

  def server_timing_metrics(header)
    assert(header, "expected a Server-Timing header")
    header.split(", ").to_h do |metric|
      name, duration = metric.split(";dur=")
      [name, Float(duration)]
    end
  end

  def with_running_remote_server(read_timeout: nil, max_workers: nil, **options)
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      server = HQ::RemoteServer.new(host: "127.0.0.1", port: 0, registry: registry, token: "", output: StringIO.new, **options)
      server.instance_variable_set(:@client_header_timeout, read_timeout) if read_timeout
      server.instance_variable_set(:@client_read_timeout, read_timeout) if read_timeout
      server.instance_variable_set(:@max_client_workers, max_workers) if max_workers
      readiness_workers = Queue.new
      server.define_singleton_method(:handle_client) do |client, **client_options|
        readiness_workers << Thread.current
        super(client, **client_options)
      end
      thread, port = RemoteFixture.start(server)
      begin
        TCPSocket.new("127.0.0.1", port).close
        # TCP close does not wait for the server worker to release its address slot.
        # Observe admission first, then join that worker before opening test sockets.
        readiness_worker = readiness_workers.pop(timeout: 5)
        assert(readiness_worker && readiness_worker.join(5), "expected readiness worker to finish")
        server.instance_variable_get(:@client_workers_mutex).synchronize do
          assert(server.instance_variable_get(:@client_addresses).empty?, "expected no readiness address slots")
        end
        yield server, port
      ensure
        server.shutdown
        assert(thread.join(10), "expected server to shut down cleanly")
      end
    end
  end

  def assert_stalled_clients_time_out_without_blocking_requests
    with_running_remote_server(read_timeout: 0.5) do |_server, port|
      silent = TCPSocket.new("127.0.0.1", port)
      truncated = TCPSocket.new("127.0.0.1", port)
      truncated.write("POST /agents HTTP/1.1\r\nContent-Length: 100\r\n\r\n{")
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      fast = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/servers/activity"))
      assert(fast.code == "200", "expected /servers/activity to answer while clients are stalled")
      assert(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started < 0.4,
             "expected stalled clients not to delay other requests")
      [silent, truncated].each do |socket|
        assert(IO.select([socket], nil, nil, 5), "expected the server to answer a stalled client")
        response = socket.read
        assert(response.start_with?("HTTP/1.1 408"), "expected 408 for a stalled client, got #{response[0, 20].inspect}")
        socket.close
      end
    end
  end

  def assert_client_worker_cap_recovers_after_stalled_clients
    with_running_remote_server(read_timeout: 1, max_workers: 2) do |server, port|
      stalled = Array.new(2) { TCPSocket.new("127.0.0.1", port) }
      sleep 0.2
      assert(server.instance_variable_get(:@client_workers).size == 2, "expected the worker cap to be reached")
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      response = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/servers/activity"))
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      assert(response.code == "200", "expected a request queued at the cap to be served after stalled clients time out")
      assert(elapsed >= 0.5, "expected the request to wait while the cap was full")
      admission = server_timing_metrics(response["Server-Timing"])["admission"]
      assert(admission >= 400, "expected accepted socket admission wait, got #{admission}")

      stalled.each(&:close)
    end
  end

  def assert_connection_limits_and_recovery
    with_running_remote_server(header_timeout: 2) do |server, port|
      sockets = []
      begin
        24.times do
          socket = TCPSocket.new("127.0.0.1", port)
          socket.write("GET /ui HTTP/1.1\r\nHost: localhost\r\n")
          sockets << socket
        end
        extra = TCPSocket.new("127.0.0.1", port)
        sockets << extra
        assert(IO.select([extra], nil, nil, 1), "expected prompt rejection before header deadline")
        response = extra.read
        assert(response.start_with?("HTTP/1.1 429 Too Many Requests"), "expected address limit status")
        assert(response.include?("Retry-After: 1") && response.include?("Too many open connections"),
               "expected clear retry guidance")
        assert(server.instance_variable_get(:@client_workers).size == 24, "expected eight free worker slots")

        mapped, mapped_reader = Socket.pair(:UNIX, :STREAM, 0)
        mapped.define_singleton_method(:peeraddr) { |_lookup| ["AF_INET6", 0, "", "::ffff:127.0.0.1"] }
        server.send(:spawn_client_worker, mapped)
        assert(mapped_reader.read.start_with?("HTTP/1.1 429"), "expected mapped IPv4 to share its address limit")
        mapped_reader.close

        # Simulate a different accepted transport peer without OS loopback aliases.
        accepted, reader = Socket.pair(:UNIX, :STREAM, 0)
        accepted.define_singleton_method(:peeraddr) { |_lookup| ["AF_INET6", 0, "", "::ffff:192.0.2.1"] }
        reader.write("GET /ui HTTP/1.1\r\n\r\n")
        server.send(:spawn_client_worker, accepted)
        assert(IO.select([reader], nil, nil, 1), "expected another address to use a reserved slot")
        assert(reader.read.start_with?("HTTP/1.1 200"), "expected another address to remain available")
        reader.close

        sockets.each { |socket| socket.close unless socket.closed? }
        server.send(:drain_client_workers)
        recovered = Net::HTTP.get_response(URI("http://127.0.0.1:#{port}/diagnostics/serve"))
        data = JSON.parse(recovered.body)
        assert(recovered.code == "200", "expected capacity release after EOF")
        assert(data["rejected_connections"] == 2 && data["connections_per_address"] == 24,
               "expected diagnostic rejection count and configured limit")
        assert(server.instance_variable_get(:@client_addresses).size <= 1, "expected address entries to be released")
      ensure
        sockets.each { |socket| socket.close unless socket.closed? }
        reader&.close unless reader&.closed?
        mapped_reader&.close unless mapped_reader&.closed?
      end
    end
  end

  def assert_header_deadline_is_separate_from_body_and_response
    server = HQ::RemoteServer.new(header_timeout: 0.1, output: StringIO.new)
    server.instance_variable_set(:@client_read_timeout, 1)
    server.define_singleton_method(:route_ui) do |_path|
      # A response may remain open beyond the header deadline.
      IO.select(nil, nil, nil, 0.2)
      { status: 200, body: "y" * (2 * 1024 * 1024) + "complete", content_type: "text/plain" }
    end
    accepted, client = Socket.pair(:UNIX, :STREAM, 0)
    worker = Thread.new { server.send(:handle_client, accepted) }
    body = "x" * (2 * 1024 * 1024)
    client.write("GET /ui HTTP/1.1\r\nContent-Length: #{body.bytesize}\r\n\r\n")
    IO.select(nil, nil, nil, 0.2)
    client.write(body)
    assert(IO.select([client], nil, nil, 3), "expected upload response")
    IO.select(nil, nil, nil, 0.2)
    assert(worker.alive?, "expected response write to remain open beyond header deadline")
    assert(client.read.end_with?("complete"), "expected body and response to outlive header deadline")
    assert(worker.join(3), "expected upload worker to finish")
    client.close

    accepted, client = Socket.pair(:UNIX, :STREAM, 0)
    worker = Thread.new { server.send(:handle_client, accepted) }
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    client.write("GET /ui HTTP/1.1\r\n")
    IO.select(nil, nil, nil, 0.06)
    client.write("Host: localhost\r\n")
    assert(IO.select([client], nil, nil, 0.3), "expected total header deadline despite progress")
    assert(client.read.start_with?("HTTP/1.1 408"), "expected header timeout status")
    assert(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started < 0.35, "expected short total header deadline")
    assert(worker.join(1), "expected timed-out worker to finish")
  ensure
    client&.close unless client&.closed?
    accepted&.close unless accepted&.closed?
    worker&.join(3)
  end

  def assert_connection_limit_configuration
    with_env_values("TYCHO_REMOTE_HEADER_TIMEOUT" => "0.8", "TYCHO_REMOTE_CONNECTIONS_PER_ADDRESS" => "28") do
      configured = HQ::RemoteServer.new
      assert(configured.instance_variable_get(:@client_header_timeout) == 0.8, "expected header environment override")
      assert(configured.instance_variable_get(:@connections_per_address) == 28, "expected address environment override")
    end
    server = HQ::RemoteServer.new(header_timeout: "0.75", connections_per_address: "31")
    assert(server.instance_variable_get(:@client_header_timeout) == 0.75, "expected fractional header seconds")
    assert(server.instance_variable_get(:@connections_per_address) == 31, "expected shared-address override")
    [{ header_timeout: 0 }, { header_timeout: Float::INFINITY }, { header_timeout: "bad" },
     { connections_per_address: 0 }, { connections_per_address: 32 }, { connections_per_address: "2.5" }].each do |options|
      begin
        HQ::RemoteServer.new(**options)
        raise "expected invalid connection configuration to fail: #{options}"
      rescue ArgumentError
        nil
      end
    end
  end

  def assert_shutdown_closes_stalled_client_sockets
    with_running_remote_server(read_timeout: 60) do |_server, port|
      stalled = TCPSocket.new("127.0.0.1", port)
      sleep 0.2
      assert(stalled, "stalled client connected")
    end
  end

  def assert_remote_agent_activity_snapshot
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      snapshot = HQ::AgentActivitySnapshot.new
      service = HQ::RemoteService.new(registry: registry, agent_activity_snapshot: snapshot)
      agent = service.create_agent(
        "project_key" => "web", "name" => "Activity agent", "prompt" => "Observe", "agent" => "codex"
      )
      child = service.create_agent(
        "project_key" => "web", "name" => "Activity child", "prompt" => "Delegate", "agent" => "codex",
        "parent_agent_key" => agent[:key]
      )
      stored_agents = HQ::AgentStore.new([]).load
      stored = stored_agents.find { |candidate| candidate.key == agent[:key] }
      stored.mark_unread!
      HQ::AgentStore.new([]).save(stored_agents)
      service.dispatch_agent_push_notifications!

      server = HQ::RemoteServer.new(agent_activity_snapshot: snapshot)
      response = server.send(:route, service, "GET", "/servers/activity", {}, nil)
      activity = response.fetch(:body)
      local = activity.fetch(:servers).find { |entry| entry[:key] == "local" }
      parent_activity = local.fetch(:agents).find { |entry| entry[:key] == agent[:key] }
      child_activity = local.fetch(:agents).find { |entry| entry[:key] == child[:key] }
      assert(activity[:unread_count] == 1, "expected aggregate activity unread count")
      assert(local[:ready] && parent_activity[:name] == "Activity agent",
             "expected the activity endpoint to expose the shared local snapshot")
      assert(parent_activity[:unread], "expected activity to include unread state")
      assert(parent_activity.dig(:delegation, :children, 0, :agent_key) == child[:key] &&
             child_activity.dig(:delegation, :parent, :agent_key) == agent[:key],
             "expected activity to include compact delegation topology")
      assert(!parent_activity.key?(:prompt), "expected activity to omit full agent detail")
    end
  end

  def assert_remote_agent_payload_has_cost_snapshot
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      agent = HQ::ManagedAgent.new(
        key: "cost-payload-agent",
        name: "Cost payload",
        project_key: "demo",
        template_key: "custom",
        workspace: workspace,
        prompt: "Prompt",
        agent: "claude",
        cost_snapshot: {
          "currency" => "USD",
          "amount_usd" => 2.5,
          "coverage" => "complete",
          "session_id" => "cost-session"
        }
      )

      payload = service.send(:agent_payload, agent)
      assert(payload.dig(:cost_snapshot, "amount_usd") == 2.5,
             "expected remote agent payloads to expose the persisted cost snapshot")
    end
  end

  def assert_remote_metrics_query_and_backfill_routes
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      store = HQ::UsageMetrics::Store.new(path: HQ::USAGE_METRICS_FILE)
      store.upsert(
        "run_id" => "remote-metric-run",
        "agent_key" => "demo-agent-1",
        "project_key" => "demo",
        "group" => "work",
        "harness" => "claude",
        "harness_adapter" => "claude",
        "configured_model" => "configured-model",
        "observed_models" => ["observed-model"],
        "native_session_id" => "remote-session",
        "session_key" => "claude:remote-session",
        "started_at" => Time.utc(2026, 7, 6, 10).iso8601,
        "status" => "succeeded",
        "tokens" => { "input_tokens" => 10, "cached_input_tokens" => 0, "output_tokens" => 2 },
        "estimated_cost" => {
          "amount_usd" => 1.25,
          "currency" => "USD",
          "semantics" => "estimate_not_invoice",
          "source" => "claude_reported_estimate"
        },
        "completeness" => { "overall" => "complete", "unknown_reasons" => [] },
        "provenance" => { "source" => "fixture", "event_count" => 0 }
      )
      service = HQ::RemoteService.new(registry: registry)
      server = HQ::RemoteServer.new

      query = server.send(:route, service, "GET", "/metrics", {}, nil)
      assert(query.dig(:body, "summary", "run_starts") == 1, "expected Remote API metrics query")
      assert(query.dig(:body, "summary", "known_estimated_cost_usd") == 1.25,
             "expected Remote API cost summary")
      backfill = server.send(:route, service, "POST", "/metrics/backfill", { "durable_only" => true }, nil)
      assert(backfill.dig(:body, "status") == "success", "expected Remote API backfill route")
    end
  end

  def assert_remote_quick_agent_settings
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      config = YAML.safe_load_file(registry.path)
      config["projects"] += [
        { "key" => "zulu", "name" => "Zulu", "path" => workspace },
        { "key" => "alpha-b", "name" => "alpha", "path" => workspace },
        { "key" => "alpha-a", "name" => "Alpha", "path" => workspace },
        { "key" => "hidden", "name" => "Hidden", "path" => workspace, "hidden" => true },
        { "key" => "unavailable", "name" => "Missing", "path" => File.join(dir, "missing") }
      ]
      File.write(registry.path, YAML.dump(config))
      registry.load!
      service = HQ::RemoteService.new(registry: registry)
      server = HQ::RemoteServer.new
      defaults = server.send(:route, service, "GET", "/settings/quick-agent", {}, nil).dig(:body, :quick_agent)
      assert(defaults[:default_project_key].nil? && defaults[:effective_project_key] == "web",
             "expected no preference to preserve original first-project behavior")
      assert(defaults[:projects].map { |project| project[:key] } == %w[alpha-a alpha-b web zulu],
             "expected visible available choices sorted by case-insensitive name then key")
      service.define_singleton_method(:harness_readiness) { raise "Quick options must not discover harnesses" }
      service.define_singleton_method(:tool_readiness) { raise "Quick options must not discover tools" }
      service.define_singleton_method(:setup) { raise "Quick options must not load Settings" }
      options = server.send(:route, service, "GET", "/quick-agent/options", {}, nil).fetch(:body)
      assert(options[:quick_agent] == defaults, "Quick options must use actual local eligibility and saved defaults")
      assert(options[:projects].map { |project| project[:key] }.sort == %w[alpha-a alpha-b web zulu],
             "Quick options must exclude hidden and missing workspaces")
      web_options = options[:projects].find { |project| project[:key] == "web" }
      assert(web_options[:agent] == service.project("web")[:agent] &&
             web_options[:agent_template_summaries] == service.project("web")[:agent_template_summaries],
             "Quick options must preserve real project and template defaults")
      assert(options[:harnesses].map { |harness| harness[:name] } == HQ.harness_keys,
             "Quick options must include configured custom harnesses")
      options[:harnesses].each do |harness|
        assert(harness[:model_suggestions] == HQ::HarnessCatalog.for_listing(harness[:name], registry: registry)[:model_suggestions],
               "Quick options must use shared offline model catalogs")
      end
      assert(!JSON.generate(options).include?("auth_snapshot"), "Quick options must omit provider auth metadata")
      updated = server.send(:route, service, "PATCH", "/settings/quick-agent", { "default_project_key" => "alpha-b" }, nil)
      assert(updated.dig(:body, :quick_agent, :effective_project_key) == "alpha-b", "expected saved global default")
      persisted = YAML.safe_load_file(registry.path)
      assert(persisted["projects"] == config["projects"] && persisted["custom_harnesses"] == config["custom_harnesses"],
             "expected preference save to preserve unrelated config")
      reloaded = HQ::Registry.new(path: registry.path, system_prompts_path: registry.system_prompts_path)
      service = HQ::RemoteService.new(registry: reloaded)
      assert(service.setup_summary.dig(:config, :quick_agent_settings, :default_project_key) == "alpha-b",
             "expected persisted preference after registry/service reload")
      before = File.read(registry.path)
      ["unknown", "hidden", "unavailable", 42, [], {}].each do |invalid|
        begin
          service.update_quick_agent_settings("default_project_key" => invalid)
          raise "expected invalid preference rejection: #{invalid.inspect}"
        rescue HQ::RemoteServer::Error => error
          assert(error.status == 400, "expected invalid preference response")
        end
        assert(File.read(registry.path) == before, "invalid preference modified config")
      end
      explicit = service.create_agent("project_key" => "web", "quick_agent" => true, "prompt" => "Use the chosen project")
      assert(explicit[:project_key] == "web", "explicit project must override saved default")
      implicit = service.create_agent("quick_agent" => true, "prompt" => "Use the global default")
      assert(implicit[:project_key] == "alpha-b", "expected server-owned Quick Agent default")
      %w[hidden unavailable unknown].each do |key|
        count = service.agents.length
        begin
          service.create_agent("project_key" => key, "quick_agent" => true, "prompt" => "Must not create")
          raise "expected invalid Quick Agent project rejection"
        rescue HQ::RemoteServer::Error => error
          assert(error.status == 400, "expected project boundary rejection")
        end
        assert(service.agents.length == count, "invalid Quick Agent request created an agent")
      end
      %w[hidden unavailable removed].each do |key|
        data = YAML.safe_load_file(registry.path)
        data["quick_agent"]["default_project_key"] = key
        File.write(registry.path, YAML.dump(data))
        reloaded.load!
        fallback = service.quick_agent_settings
        assert(fallback[:default_project_key] == key && fallback[:effective_project_key] == "web",
               "expected a safe fallback for an unavailable saved project")
      end
      data = YAML.safe_load_file(registry.path)
      data["quick_agent"]["default_project_key"] = "alpha-b"
      data["projects"].reject! { |project| project["key"] == "alpha-b" }
      File.write(registry.path, YAML.dump(data))
      reloaded.load!
      assert(service.quick_agent_settings[:effective_project_key] == "web", "removed saved project must fall back safely")
      cleared = service.update_quick_agent_settings("default_project_key" => "")
      assert(cleared[:default_project_key].nil? && cleared[:effective_project_key] == "web", "expected cleared preference")
      data = YAML.safe_load_file(registry.path)
      data["projects"].each { |project| project["path"] = File.join(dir, "not-available") }
      File.write(registry.path, YAML.dump(data))
      reloaded.load!
      assert(service.quick_agent_settings[:effective_project_key].nil?, "expected no fallback when every project is unavailable")
      begin
        service.create_agent("quick_agent" => true, "prompt" => "No valid project")
        raise "expected no-project Quick Agent rejection"
      rescue HQ::RemoteServer::Error => error
        assert(error.status == 400, "expected a safe error when no valid project remains")
      end
    end
  end

  def assert_remote_harness_model_catalog_route
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      server = HQ::RemoteServer.new
      discovered = [
        { value: "codex-default", label: "Codex Default" },
        { value: "codex-extra", label: "Codex Extra" }
      ]
      calls = []
      lookup = lambda do |name, registry:, discover: false|
        calls << [name, discover]
        { model_suggestions: discover ? discovered : [] }
      end

      original_lookup = HQ::HarnessCatalog.method(:for_listing)
      HQ::HarnessCatalog.define_singleton_method(:for_listing, &lookup)
      response = server.send(:route, service, "GET", "/harnesses/codex/catalog", {}, nil)
      assert(response.dig(:body, :model_suggestions) == discovered,
             "expected the selected harness catalog to include discovered models")
      assert(calls == [["codex", true]], "expected selected-harness discovery only")
    ensure
      HQ::HarnessCatalog.define_singleton_method(:for_listing, original_lookup) if original_lookup
    end
  end

  def assert_remote_session_loop_settings
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      server = HQ::RemoteServer.new

      fetched = server.send(:route, service, "GET", "/settings/session-loops", {}, nil)
      assert(fetched.dig(:body, :session_loops, :interval_minutes) == 10,
             "expected session loop settings route to expose defaults")

      updated = server.send(:route, service, "PATCH", "/settings/session-loops", {
                              "interval_minutes" => 12,
                              "end_time" => "19:45",
                              "prompt_templates" => [
                                {
                                  "key" => "review-watch",
                                  "name" => "Review watch",
                                  "prompt" => "Check for actionable PR feedback."
                                },
                                {
                                  "key" => "release-watch",
                                  "name" => "Release watch",
                                  "prompt" => "Check release readiness.\nReport blockers only."
                                }
                              ]
                            }, nil)
      assert(updated.dig(:body, :session_loops, :interval_minutes) == 12,
             "expected session loop settings update route")
      assert(service.setup.dig(:config, :session_loop_settings, :end_time) == "19:45",
             "expected setup payload to expose saved session loop settings")
      persisted = YAML.safe_load_file(registry.path)
      assert(persisted.dig("session_loops", "prompt_templates", 0, "prompt") ==
             "Check for actionable PR feedback.",
             "expected session loop settings to persist in hq.yml")
      assert(persisted.dig("session_loops", "prompt_templates", 1, "prompt") ==
             "Check release readiness.\nReport blockers only.",
             "expected session loop settings to persist each template prompt independently")

      defaults_updated = server.send(:route, service, "PATCH", "/settings/session-loops/defaults", {
                                       "interval_minutes" => 20,
                                       "end_time" => "20:00"
                                     }, nil)
      assert(defaults_updated.dig(:body, :session_loops, :prompt_templates, 0, :key) == "review-watch",
             "expected loop defaults to preserve prompt templates")

      templates_updated = server.send(:route, service, "PATCH", "/settings/session-loops/prompt-templates", {
                                        "prompt_templates" => [
                                          { "name" => "Check deploy", "prompt" => "Check deploy readiness." }
                                        ]
                                      }, nil)
      assert(templates_updated.dig(:body, :session_loops, :interval_minutes) == 20,
             "expected prompt template updates to preserve loop defaults")
    end
  end

  def assert_remote_skill_installation_requires_confirmation
    with_remote_temp_store do |dir|
      home = File.join(dir, "home")
      source = File.join(dir, "source")
      skill_dir = File.join(source, "tycho")
      manifest = File.join(dir, "skill-assets.json")
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p([home, skill_dir])
      File.write(File.join(skill_dir, "SKILL.md"), "---\nname: tycho\ndescription: Test Tycho\n---\n")
      checksum = Digest::SHA256.file(File.join(skill_dir, "SKILL.md")).hexdigest
      File.write(manifest, JSON.generate({
        source: "https://example.test/tycho-skills",
        version: "test-1",
        verification: "Invoke tycho",
        skills: [{ name: "tycho", files: { "SKILL.md" => checksum } }]
      }))
      write_project_workspace(workspace)
      installer = HQ::SkillInstaller.new(home: home, source_root: source, manifest_path: manifest)
      service = HQ::RemoteService.new(registry: registry_for_project(dir, workspace), skill_installer: installer)
      server = HQ::RemoteServer.new

      previous_skills_home = ENV["TYCHO_SKILLS_HOME"]
      ENV["TYCHO_SKILLS_HOME"] = home
      begin
        environment_service = HQ::RemoteService.new(registry: registry_for_project(dir, workspace))
        environment_target = environment_service.skill_installation.dig(:harnesses, 0, :target_path)
        assert(environment_target == File.join(home, ".agents", "skills"),
               "expected TYCHO_SKILLS_HOME to isolate default skill installation")
      ensure
        ENV["TYCHO_SKILLS_HOME"] = previous_skills_home
      end

      fetched = server.send(:route, service, "GET", "/skills", {}, nil)
      harnesses = fetched.dig(:body, :skill_installation, :harnesses)
      assert(harnesses.map { |item| item[:harness] } == %w[
        codex claude opencode pi agy dsh claude-wrapper codex-wrapper opencode-wrapper pi-wrapper
      ], "expected Remote skills status for built-ins and configured profiles")
      supported = harnesses.reject { |item| item[:harness] == "dsh" }
      assert(supported.all? { |item| item[:status] == "missing" }, "expected supported isolated homes to start missing")
      dsh = harnesses.find { |item| item[:harness] == "dsh" }
      assert(dsh[:status] == "error" && dsh.dig(:error, :category) == "compatibility" && !dsh.dig(:actions, :install), "expected native dsh skill installation to stay unsupported")
      agy = harnesses.find { |item| item[:harness] == "agy" }
      assert(agy[:target_path] == File.join(home, ".gemini", "config", "skills"),
             "expected agy skill installation to target its documented global skill directory")
      codex_profile = harnesses.find { |item| item[:harness] == "codex-wrapper" }
      assert(codex_profile[:adapter] == "codex" && codex_profile[:target_path] == File.join(home, ".agents", "skills"),
             "expected custom skill profile to use its declared adapter root")

      begin
        server.send(:route, service, "POST", "/skills/codex/install", {}, nil)
        raise "expected skill mutation without confirmation to fail"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 400 && e.message.include?("Confirm"), "expected explicit mutation intent")
      end

      installed = server.send(:route, service, "POST", "/skills/codex-wrapper/install", { "confirmed" => true }, nil)
      result = installed.dig(:body, :result)
      assert(result[:changed_skills] == ["tycho"], "expected Remote skill action to report exact changes")
      assert(result.dig(:harness, :harness) == "codex-wrapper" && result.dig(:harness, :adapter) == "codex",
             "expected Remote skill action to preserve custom profile identity")
      assert(result.dig(:harness, :target_path) == File.join(home, ".agents", "skills"),
             "expected Remote custom Codex install to use the isolated official path")
      assert(service.setup.dig(:skill_installation, :harnesses, 0, :status) == "installed",
             "expected setup to expose current skill status")
    end
  end

  def assert_creation_receipt_preserves_hidden_archive_visibility
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      attrs = { "project_key" => "web", "prompt" => "Private archived prompt", "name" => "Private archive",
                "client_request_id" => "client-hidden-archive" }
      created = service.create_agent(attrs)
      service.update_hidden_setting("scope" => "project", "key" => "web", "hidden" => true)
      service.archive_agent(created[:key])
      service.update_hidden_setting("scope" => "project", "key" => "web", "hidden" => false)
      assert(service.archived_agents.dig(:pagination, :total) == 0, "expected normal archive discovery to stay hidden")
      begin
        leaked = service.create_agent(attrs)
        raise "receipt leaked hidden payload: #{leaked.slice(:key, :name, :prompt)}"
      rescue HQ::RemoteService::Error => e
        assert(e.status == 404, "expected unreadable receipt target to be unavailable")
        assert(!JSON.generate([e.message, e.details]).include?("Private"), "expected no private payload in error")
      end
      server = HQ::RemoteServer.new(host: "127.0.0.1", port: 0, registry: registry, token: "", output: StringIO.new)
      thread, port = RemoteFixture.start(server)
      begin
        response = Net::HTTP.post(URI("http://127.0.0.1:#{port}/agents"), JSON.generate(attrs), "Content-Type" => "application/json")
        assert(response.code == "404", "expected HTTP receipt retry to remain unavailable")
        assert(!response.body.include?("Private") && !response.body.include?(created[:key]), "expected no private HTTP payload")
        assert(!JSON.parse(response.body).key?("agent"), "expected no hidden agent response")
      ensure
        server.shutdown
        assert(thread.join(10), "expected fixture server to stop")
      end
      assert(HQ::AgentStore.new(registry.projects).load.empty?, "expected retry not to create an active replacement")
      assert(HQ::AgentArchiveStore.new.all.length == 1, "expected exactly one retained archive")
    end
  end

  def assert_creation_with_legacy_archives
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      legacy = File.join(HQ::AGENT_ARCHIVE_DIR, "20260807-221259-web-agent-legacy")
      FileUtils.mkdir_p(legacy)
      File.write(File.join(legacy, "web-agent-legacy.raw.log"), "Legacy log without a manifest")
      File.utime(Time.utc(2026, 8, 7), Time.utc(2026, 8, 7), legacy)
      with_stubbed_agent_start do
        [false, true].each do |start|
          attrs = { "project_key" => "web", "prompt" => "Legacy archive creation", "start" => start,
                    "client_request_id" => "client-legacy-archive-#{start}" }
          accepted = service.create_agent(attrs)
          assert(accepted[:run_count] == (start ? 1 : 0), "expected the requested launch count")
          retried = HQ::RemoteService.new(registry: registry).create_agent(attrs)
          assert(retried[:key] == accepted[:key], "expected active receipt replay without a duplicate")
          service.archive_agent(accepted[:key])
          archived = HQ::RemoteService.new(registry: registry).create_agent(attrs)
          assert(archived[:key] == accepted[:key] && archived[:archived], "expected archived receipt replay beside legacy logs")
          assert(archived[:run_count] == (start ? 1 : 0), "expected no second launch on archived replay")
        end
        # Missing current receipts and damaged old manifests remain uncertain.
        [
          ["20261031-000000-web-agent-missing", nil, nil],
          ["20260807-000000-web-agent-recent-metadata", nil, nil],
          ["20260807-000000-web-agent-corrupt", "{}", nil],
          ["20260807-000000-web-agent-backup", nil, "agent_manifest.json.bak"],
          ["unknown-archive", nil],
          ["20260799-000000-web-agent-invalid-date", nil],
          ["20260813-000000-web-agent-corrupt", "{}"]
        ].each_with_index do |(name, manifest, artifact), index|
          directory = File.join(HQ::AGENT_ARCHIVE_DIR, name)
          FileUtils.mkdir_p(directory)
          File.write(File.join(directory, "agent_manifest.json"), manifest) if manifest
          File.write(File.join(directory, artifact), "{}") if artifact
          File.utime(Time.utc(2020), Time.utc(2020), directory) unless name.end_with?("recent-metadata")
          begin
            service.create_agent("project_key" => "web", "prompt" => "Uncertain receipt", "client_request_id" => "client-missing-#{index}")
            raise "expected uncertain receipt to block creation"
          rescue HQ::RemoteService::Error => e
            assert(e.status == 503 && !e.details&.dig(:creation_rejected), "expected uncertain receipt to remain blocked")
          ensure
            FileUtils.remove_entry(directory)
          end
        end
      end
      target = File.join(dir, "historical-target")
      FileUtils.mkdir_p(target)
      File.utime(Time.utc(2020), Time.utc(2020), target)
      link = File.join(HQ::AGENT_ARCHIVE_DIR, "20260807-000000-web-agent-link")
      File.symlink(target, link)
      begin
        service.create_agent("project_key" => "web", "prompt" => "Symlink must stay uncertain", "client_request_id" => "client-symlink")
        raise "expected symbolic archive directory to block creation"
      rescue HQ::RemoteService::Error => e
        assert(e.status == 503 && !e.details&.dig(:creation_rejected), "expected symbolic directory to remain uncertain")
      ensure
        File.unlink(link)
      end
      begin
        File.chmod(0, legacy)
        service.create_agent("project_key" => "web", "prompt" => "Inaccessible legacy archive", "client_request_id" => "client-legacy-permission")
        raise "expected inaccessible legacy archive to block creation"
      rescue HQ::RemoteService::Error => e
        assert(e.status == 503 && !e.details&.dig(:creation_rejected), "expected legacy access failure to remain uncertain")
      ensure
        File.chmod(0700, legacy)
      end
      assert(File.read(File.join(legacy, "web-agent-legacy.raw.log")) == "Legacy log without a manifest", "expected legacy logs preserved")
    end
  end

  def assert_legacy_archive_timestamp_boundaries
    cases = {
      "20260230-000000" => false,
      "20260229-000000" => false,
      "20260431-000000" => false,
      "20260807-235960" => false,
      "20260813-235960" => false,
      "20260807-240000" => false,
      "20260807-236000" => false,
      "20260808-000000" => true,
      "20260809-115049" => true,
      "20260813-221259" => true,
      "20260814-000000" => true,
      "20261028-235959" => true,
      "20261029-000000" => false,
      "20261031-000000" => false,
      "20240229-000000" => true,
      "20260807-235959" => true
    }
    cases.each do |timestamp, supported|
      with_remote_temp_store do |dir|
        workspace = File.join(dir, "workspace")
        FileUtils.mkdir_p(workspace)
        registry = registry_for(dir, workspace)
        service = HQ::RemoteService.new(registry: registry)
        with_stubbed_agent_start do
          original_attrs = { "project_key" => "web", "prompt" => "Original accepted request", "start" => true,
                             "client_request_id" => "client-original" }
          original = service.create_agent(original_attrs)
          service.archive_agent(original[:key])
          directory = File.join(HQ::AGENT_ARCHIVE_DIR, "#{timestamp}-web-agent-history")
          FileUtils.mkdir_p(directory)
          File.write(File.join(directory, "history.raw.log"), "Historical log")
          # Old metadata must not hide parser normalization in invalid-date cases.
          File.utime(Time.utc(2020), Time.utc(2020), directory)
          [false, true].each do |start|
            attrs = { "project_key" => "web", "prompt" => "Check historical receipt", "start" => start,
                      "client_request_id" => "client-boundary-#{start}" }
            if supported
              accepted = service.create_agent(attrs)
              assert(accepted.dig(:creation_archive_health, :missing_manifests) == 1, "expected truthful missing-history warning: #{timestamp}")
              assert(accepted.dig(:creation_archive_health, :status) == "history_unavailable", "expected separate archive health state")
              replayed = HQ::RemoteService.new(registry: registry).create_agent(attrs)
              assert(replayed[:key] == accepted[:key] && replayed[:run_count] == (start ? 1 : 0), "expected valid historical boundary replay: #{timestamp}")
              service.archive_agent(accepted[:key])
              archived = HQ::RemoteService.new(registry: registry).create_agent(attrs)
              assert(archived[:key] == accepted[:key] && archived[:archived] && archived[:run_count] == (start ? 1 : 0), "expected archived replay without a second launch: #{timestamp}")
            else
              [attrs, original_attrs].each do |request|
                begin
                  HQ::RemoteService.new(registry: registry).create_agent(request)
                  raise "expected uncertain historical receipt: #{timestamp}"
                rescue HQ::RemoteService::Error => e
                  assert(e.status == 503 && !e.details&.dig(:creation_rejected), "expected uncertain 503 without replacement permission: #{timestamp}")
                end
              end
              assert(HQ::AgentStore.new(registry.projects).load.empty?, "expected no replacement agent: #{timestamp}")
              record = HQ::AgentArchiveStore.new.find(original[:key])
              assert(record.agent.run_count == 1, "expected no second launch: #{timestamp}")
            end
          end
        end
      end
    end
    puts "legacy timestamp boundaries: ok"
  end

  def assert_creation_with_damaged_archive_queues
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      attrs = { "project_key" => "web", "prompt" => "Project New Agent",
                "client_request_id" => "client-project-archive-queue" }
      accepted = service.create_agent(attrs)
      service.archive_agent(accepted[:key])
      healthy = HQ::AgentArchiveStore.new.find(accepted[:key])
      damaged_dir = File.join(HQ::AGENT_ARCHIVE_DIR, "20261111-090459-unrelated")
      FileUtils.mkdir_p(damaged_dir)
      damaged_path = File.join(damaged_dir, "agent_manifest.json")
      damaged = JSON.parse(File.read(healthy.manifest_path)).merge(
        "key" => "unrelated", "queue_ref" => "unrelated", "queue_generation" => "missing-generation",
        "creation_request" => { "id" => "other-request", "fingerprint" => "other-fingerprint" }
      )
      File.write(damaged_path, JSON.generate(damaged))
      queues = JSON.parse(File.read(HQ::QueueStore.path))
      queues["agents"]["retained-work"] = {
        "generation" => "retained-generation",
        "prompt_queue" => [{ "id" => "pending", "prompt" => "Pending work", "source" => "user" }],
        "queue_work" => { "version" => 1, "batches" => [{
          "id" => "completed-batch", "state" => "resolved", "delivery_count" => 1,
          "entries" => [{ "id" => "completed", "prompt" => "Completed work", "source" => "user" }],
          "dispositions" => { "completed" => { "outcome" => "completed" } }
        }] }
      }
      HQ::FileStore.write_json(HQ::QueueStore.path, queues)
      queue_before = File.binread(HQ::QueueStore.path)
      manifest_before = File.binread(damaged_path)
      replay = HQ::RemoteService.new(registry: registry).create_agent(attrs)
      assert(replay[:key] == accepted[:key] && replay[:archived], "expected exact archived replay beside a damaged unrelated queue")
      begin
        service.create_agent(attrs.merge("prompt" => "Changed options"))
        raise "expected duplicate conflict"
      rescue HQ::RemoteService::Error => e
        assert(e.status == 409, "expected archived duplicate conflict beside damaged queue")
      end
      assert(File.binread(HQ::QueueStore.path) == queue_before, "expected replay and conflict to leave queue generations and work unchanged")
      created = service.create_agent(attrs.merge("client_request_id" => "client-fresh-project-request"))
      assert(created[:project_key] == "web" && created[:key] != accepted[:key], "expected fresh Project context creation beside damaged archived queue")
      queue_after_creation = JSON.parse(File.read(HQ::QueueStore.path))
      original_queues = JSON.parse(queue_before)
      assert(queue_after_creation["agents"].reject { |key, _| key == created[:key] } == original_queues["agents"],
             "expected new creation to preserve every existing queue record")
      assert(!queue_after_creation["agents"].key?("unrelated") && File.binread(damaged_path) == manifest_before,
             "expected no invented queue record or archive repair")
      damaged["creation_request"] = JSON.parse(File.read(healthy.manifest_path))["creation_request"]
      File.write(damaged_path, JSON.generate(damaged))
      begin
        service.create_agent(attrs)
        raise "expected multiple archived receipts to fail closed"
      rescue HQ::RemoteService::Error => e
        assert(e.status == 503, "expected duplicate archived receipt identity to remain uncertain")
      end
      assert(File.binread(HQ::QueueStore.path) == JSON.pretty_generate(queue_after_creation),
             "expected duplicate archived receipt lookup to preserve queue records")
      # A matching archive still requires complete hydration; unknown queue history
      # must never be projected as an empty queue or accepted as a fresh request.
      FileUtils.rm_rf(healthy.directory)
      protected_paths = [HQ::QueueStore.path, HQ::AGENTS_FILE, damaged_path]
      before = protected_paths.to_h { |path| [path, File.binread(path)] }
      begin
        service.create_agent(attrs)
        raise "expected damaged matching receipt to fail closed"
      rescue HQ::RemoteService::Error => e
        assert(e.status == 503 && !e.details&.dig(:creation_rejected), "expected uncertain matching archive to remain blocked")
      end
      assert(before.all? { |path, bytes| File.binread(path) == bytes }, "expected failed lookup to leave durable state unchanged")
      [{}, { "id" => "other-request" }, "invalid"].each do |receipt|
        damaged["creation_request"] = receipt
        File.write(damaged_path, JSON.generate(damaged))
        begin
          service.create_agent(attrs.merge("client_request_id" => "client-uncertain-manifest"))
          raise "expected malformed receipt to fail closed"
        rescue HQ::RemoteService::Error => e
          assert(e.status == 503, "expected malformed receipt to preserve uncertainty")
        end
        assert(File.binread(HQ::QueueStore.path) == before[HQ::QueueStore.path] &&
               File.binread(HQ::AGENTS_FILE) == before[HQ::AGENTS_FILE], "expected malformed receipt to leave queue and agent state unchanged")
      end
    end
  end

  def assert_creation_receipt_requires_complete_archive_scan
    observations = []
    [false, true].each do |backup|
      [false, true].each do |invalid|
        with_remote_temp_store do |dir|
          workspace = File.join(dir, "workspace")
          FileUtils.mkdir_p(workspace)
          registry = registry_for(dir, workspace)
          service = HQ::RemoteService.new(registry: registry)
          attrs = { "project_key" => "web", "prompt" => "Private archived receipt prompt", "start" => true,
                    "client_request_id" => "client-cold-archive-retry" }
          with_stubbed_agent_start do
            accepted = service.create_agent(attrs)
            service.archive_agent(accepted[:key])
            record = HQ::AgentArchiveStore.new.find(accepted[:key])
            manifest = record.manifest_path
            paths = [manifest]
            if backup
              FileUtils.cp(manifest, "#{manifest}.bak")
              paths << "#{manifest}.bak"
            end
            paths.each { |path| File.chmod(0, path) }
            retry_attrs = invalid ? attrs.merge("prompt" => "   ") : attrs
            server = HQ::RemoteServer.new(host: "127.0.0.1", port: 0, registry: registry, token: "", output: StringIO.new)
            thread, port = RemoteFixture.start(server)
            begin
              HQ::AgentArchiveStore.cache_mutex.synchronize { HQ::AgentArchiveStore.snapshot_cache.clear }
              response = Net::HTTP.post(URI("http://127.0.0.1:#{port}/agents"), JSON.generate(retry_attrs), "Content-Type" => "application/json")
              body = JSON.parse(response.body)
              observations << { backup: backup, invalid: invalid, status: response.code.to_i, run_count: body.dig("agent", "run_count"),
                                rejected: body.dig("details", "creation_rejected"), active: HQ::AgentStore.new(registry.projects).load.length }
              # Also exercise a fresh production service with a cold cache.
              HQ::AgentArchiveStore.cache_mutex.synchronize { HQ::AgentArchiveStore.snapshot_cache.clear }
              begin
                HQ::RemoteService.new(registry: registry).create_agent(retry_attrs)
                observations.last[:service_uncertain] = false
              rescue HQ::RemoteService::Error => e
                observations.last[:service_uncertain] = e.status == 503 && !e.details&.dig(:creation_rejected)
              end
              observations.last[:private_payload] = response.body.include?(accepted[:key]) || response.body.include?(attrs["prompt"])
            ensure
              paths.each { |path| File.chmod(0600, path) }
              server.shutdown
              assert(thread.join(10), "expected cold archive server to stop")
            end
            HQ::AgentArchiveStore.cache_mutex.synchronize { HQ::AgentArchiveStore.snapshot_cache.clear }
            restored = HQ::RemoteService.new(registry: registry).create_agent(attrs)
            observations.last[:original_recovered] = restored[:key] == accepted[:key] && restored[:archived] && restored[:run_count] == 1
            if backup
              begin
                File.chmod(0, manifest)
                from_backup = HQ::RemoteService.new(registry: registry).create_agent(attrs)
                assert(from_backup[:key] == accepted[:key] && from_backup[:run_count] == 1, "expected readable backup to recover the original receipt")
              ensure
                File.chmod(0600, manifest)
              end
            end
            begin
              File.chmod(0, HQ::AGENT_ARCHIVE_DIR)
              service.create_agent(attrs)
              raise "expected archive enumeration failure"
            rescue HQ::RemoteService::Error => e
              assert(e.status == 503 && !e.details&.dig(:creation_rejected), "expected failed archive enumeration to remain uncertain")
            ensure
              File.chmod(0700, HQ::AGENT_ARCHIVE_DIR)
            end
            begin
              service.create_agent(attrs.merge("prompt" => "Changed request"))
              raise "expected readable archive fingerprint conflict"
            rescue HQ::RemoteService::Error => e
              assert(e.status == 409 && !e.details&.dig(:creation_rejected), "expected readable fingerprint conflict without safe rejection")
            end
          end
        end
      end
    end
    puts "cold archive receipt observations: #{JSON.generate(observations)}"
    assert(observations.all? { |o| o[:status] == 503 && !o[:rejected] && o[:active].zero? && o[:service_uncertain] && !o[:private_payload] && o[:original_recovered] },
           "incomplete archive scans must remain uncertain without duplicate creation or private payload")
  end

  def assert_accepted_creation_retry_stays_uncertain
    classifications = []
    [false, true].each do |quick|
      with_remote_temp_store do |dir|
        workspace = File.join(dir, "workspace")
        FileUtils.mkdir_p(workspace)
        registry = registry_for(dir, workspace)
        service = HQ::RemoteService.new(registry: registry)
        attrs = { "project_key" => "web", "prompt" => "Private accepted request",
                  "client_request_id" => "client-accepted-unavailable", "start" => true }
        attrs["quick_agent"] = true if quick
        with_stubbed_agent_start do
          # The client loses this successful response. Only the durable store knows acceptance.
          accepted = service.create_agent(attrs)
          server = HQ::RemoteServer.new(host: "127.0.0.1", port: 0, registry: registry, token: "", output: StringIO.new)
          thread, port = RemoteFixture.start(server)
          begin
            if quick
              FileUtils.mv(workspace, "#{workspace}-unavailable")
            else
              service.update_hidden_setting("scope" => "project", "key" => "web", "hidden" => true)
            end
            [attrs, attrs.merge("prompt" => "Changed private request")].each do |retry_attrs|
              response = Net::HTTP.post(URI("http://127.0.0.1:#{port}/agents"), JSON.generate(retry_attrs), "Content-Type" => "application/json")
              body = JSON.parse(response.body)
              classifications << [quick ? "quick-unavailable" : "project-hidden", body.dig("details", "creation_rejected")]
              assert(response.code.to_i >= 400, "expected unavailable retry to fail")
              assert(!response.body.include?("Private") && !response.body.include?(accepted[:key]) && !body.key?("agent"), "expected no private target payload")
            end
          ensure
            FileUtils.mv("#{workspace}-unavailable", workspace) if File.exist?("#{workspace}-unavailable")
            service.update_hidden_setting("scope" => "project", "key" => "web", "hidden" => false) unless quick
            server.shutdown
            assert(thread.join(10), "expected retry fixture server to stop")
          end
          recovered = 2.times.map { Thread.new { HQ::RemoteService.new(registry: registry).create_agent(attrs) } }.map(&:value)
          assert(recovered.all? { |agent| agent[:key] == accepted[:key] && agent[:run_count] == 1 }, "expected same target and one native start after concurrent recovery")
          assert(service.agents.length == 1, "expected no duplicate accepted request")
          begin
            service.create_agent(attrs.merge("prompt" => "Changed private request"))
            raise "expected fingerprint conflict after restoration"
          rescue HQ::RemoteService::Error => e
            assert(e.status == 409 && !e.details&.dig(:creation_rejected), "expected changed fingerprint to remain unsafe to replace")
          end
        end
      end
    end
    puts "accepted retry classifications: #{JSON.generate(classifications)}"
    assert(classifications.none? { |_flow, rejected| rejected }, "accepted unavailable retry must never permit replacement")
  end

  def assert_remote_creation_retries
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      attrs = { "project_key" => "web", "prompt" => "Keep this exact request.",
                "client_request_id" => "client-creation-retry", "start" => true }
      begin
        service.create_agent(attrs.merge("client_request_id" => "invalid request id"))
        raise "expected invalid creation ID to fail"
      rescue HQ::RemoteService::Error => e
        assert(e.status == 400 && service.agents.empty?, "expected invalid ID to fail before persistence")
      end
      begin
        service.create_agent(attrs.merge("prompt" => "   ", "client_request_id" => "client-blank-prompt"))
        raise "expected empty prompt rejection"
      rescue HQ::RemoteService::Error => e
        assert(e.status == 400 && e.details[:creation_rejected], "expected definite validation rejection before save")
        assert(service.agents.empty?, "expected rejected prompt not to persist an agent")
      end
      with_stubbed_agent_start do
        created = service.create_agent(attrs)
        # A fresh service has no in-memory receipt; retry must use the store.
        retried = HQ::RemoteService.new(registry: registry).create_agent(attrs)
        assert(retried[:key] == created[:key], "expected retry to return the same persisted agent")
        assert(retried[:run_count] == 1, "expected retry not to start a second run")
        assert(service.agents.length == 1, "expected one agent after retry")
        begin
          service.create_agent(attrs.merge("prompt" => "Different request"))
          raise "expected changed retry to fail"
        rescue HQ::RemoteService::Error => e
          assert(e.status == 409, "expected conflicting request ID to return 409")
        end
      end
      only_attrs = attrs.merge("client_request_id" => "client-create-only", "start" => false)
      only = service.create_agent(only_attrs)
      assert(only[:run_count] == 0, "expected Create only not to run")
      service.archive_agent(only[:key])
      archived = service.create_agent(only_attrs)
      assert(archived[:key] == only[:key] && archived[:archived], "expected archived retry not to recreate the agent")

      concurrent_attrs = only_attrs.merge("client_request_id" => "client-concurrent-create")
      results = 2.times.map { Thread.new { HQ::RemoteService.new(registry: registry).create_agent(concurrent_attrs) } }.map(&:value)
      assert(results.map { |result| result[:key] }.uniq.length == 1, "expected concurrent retry to create once")
      failing_attrs = attrs.merge("client_request_id" => "client-start-failure")
      with_stubbed_agent_start_error("Fixture native start failed") do
        begin
          service.create_agent(failing_attrs)
          raise "expected fixture startup failure"
        rescue RuntimeError => e
          assert(e.message.include?("Fixture native start failed"), "expected startup error")
        end
      end
      recovered = service.create_agent(failing_attrs)
      saved_error_attrs = attrs.merge("client_request_id" => "client-saved-error", "prompt" => "Saved before startup error")
      with_stubbed_agent_start_error(HQ::RemoteService::Error.new("Launch rejected after save", status: 400)) do
        begin
          service.create_agent(saved_error_attrs)
          raise "expected launch error"
        rescue HQ::RemoteService::Error => e
          assert(e.status == 400 && !e.details&.dig(:creation_rejected), "expected saved creation error to remain uncertain")
        end
      end
      saved = service.create_agent(saved_error_attrs)
      assert(saved[:run_count] == 0, "expected retry not to start a saved agent after a launch error")
      assert(recovered[:prompt] == attrs["prompt"], "expected retry to retain the accepted prompt")
      assert(service.agents.count { |agent| agent[:prompt] == attrs["prompt"] } == 3, "expected no duplicate after startup failure")
    end
  end

  def assert_remote_agent_lifecycle
    Dir.mktmpdir("hq-remote-test") do |dir|
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
      old_delegations_file = replace_constant(HQ, :DELEGATIONS_FILE, File.join(dir, "agent_delegations.json"))
      old_server_identity_file = replace_constant(HQ, :SERVER_IDENTITY_FILE, File.join(dir, "server_identity.json"))
      old_usage_metrics_file = replace_constant(HQ, :USAGE_METRICS_FILE, File.join(dir, "usage_metrics.json"))
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, File.join(dir, "agents"))
      old_archive_dir = replace_constant(HQ, :AGENT_ARCHIVE_DIR, File.join(dir, "agents", "archive"))

      FileUtils.mkdir_p(HQ::AGENT_LOGS_DIR)
      FileUtils.mkdir_p(HQ::AGENT_ARCHIVE_DIR)
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)

      created = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Remote Agent",
        "prompt" => "Work remotely.",
        "agent" => "codex"
      )
      assert(created[:key].match?(/\Aweb-agent-\d{8}-\d{6}-\d{6}(?:-[0-9a-f]{6})?\z/),
             "expected created agent key to use a collision-resistant timestamp")
      assert(created[:name] == "Remote Agent", "expected custom agent name")
      assert(created[:status] == "idle", "expected new agent to be idle")

      unnamed = service.create_agent("project_key" => "web", "template_key" => "custom",
                                     "name" => "", "prompt" => "Use an automatic name.")
      assert(unnamed[:name].match?(/\AWeb custom \d+\z/), "expected blank name to keep the generated template name")
      default_record = service.instance_variable_get(:@agent_store).load.find { |agent| agent.key == unnamed[:key] }
      assert(default_record.to_hash["auto_name_default"] == unnamed[:name], "expected exact default provenance")
      explicit = service.create_agent("project_key" => "web", "template_key" => "custom",
                                      "name" => "Web custom 3", "prompt" => "Keep the explicit name.")
      explicit_record = service.instance_variable_get(:@agent_store).load.find { |agent| agent.key == explicit[:key] }
      assert(explicit_record.to_hash["auto_name_default"].nil?, "expected even a default-shaped explicit name to remain manual")

      service.archive_agent(unnamed[:key])
      service.archive_agent(explicit[:key])

      submitted = service.submit_prompt(created[:key], "prompt" => "Read the code first.")
      assert(submitted[:conversation].any? { |message| message[:role] == "user" && message[:content] == "Read the code first." },
             "expected submitted prompt to appear in conversation")

      updated = service.update_agent(created[:key], "name" => "Remote Agent Edited", "prompt" => "Updated prompt.")
      assert(updated[:name] == "Remote Agent Edited", "expected update to change name")
      assert(updated[:prompt] == "Updated prompt.", "expected update to change prompt")

      archived = service.archive_agent(created[:key])
      assert(archived[:archived], "expected archive response")
      assert(service.agents.empty?, "expected archived agent to be removed from active list")
    ensure
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
      replace_constant(HQ, :DELEGATIONS_FILE, old_delegations_file) if old_delegations_file
      replace_constant(HQ, :SERVER_IDENTITY_FILE, old_server_identity_file) if old_server_identity_file
      replace_constant(HQ, :USAGE_METRICS_FILE, old_usage_metrics_file) if old_usage_metrics_file
      replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
      replace_constant(HQ, :AGENT_ARCHIVE_DIR, old_archive_dir) if old_archive_dir
    end
  end

  def assert_remote_agent_response_style_selection_is_independent
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      response_style_path = File.join(dir, "config", "response_style.md")
      FileUtils.mkdir_p(File.dirname(response_style_path))
      File.write(response_style_path, "Use the global response style.\n")

      with_env_values("TYCHO_RESPONSE_STYLE_PATH" => response_style_path) do
        service = HQ::RemoteService.new(registry: registry_for_project(dir, workspace))
        created = service.create_agent(
          "project_key" => "web",
          "template_key" => "custom",
          "response_style_mode" => "disabled",
          "name" => "Independent Style Agent",
          "prompt" => "Use the custom prompt template.",
          "agent" => "codex"
        )
        assert(created[:template_key] == "custom", "expected the prompt template to remain custom")
        assert(created[:response_style] == false && created[:response_style_source] == "disabled",
               "expected response style selection to be independent from the custom prompt template")

        updated = service.update_agent(created[:key], "response_style_mode" => "global")
        assert(updated[:response_style].nil? && updated[:response_style_source] == "global",
               "expected a style-only edit to switch the agent back to the global response style")

        defaulted = service.create_agent(
          "project_key" => "web", "name" => "Free-text Agent", "prompt" => "Use this free-text prompt.", "agent" => "codex"
        )
        assert(defaulted[:template_key] == "custom",
               "expected Remote API creation without a template selection to preserve the Custom default")
      end
    end
  end

  def assert_remote_archive_reconciles_scheduled_agent_state
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      File.write(HQ::SCHEDULES_FILE, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              message: "Run maintenance."
      YAML
      service = HQ::RemoteService.new(registry: registry)
      archive_reconciles_status = lambda do |agent_key:, status:, enabled:, paused_at: nil, expected_system_message: nil|
        state = HQ::ScheduleState.new(
          key: "weekday",
          status: status,
          enabled: enabled,
          paused_at: paused_at,
          last_status: "skipped",
          last_error: "interactive",
          last_target_kind: "agent",
          last_target_key: agent_key,
          next_due_at: Time.now + 3600,
          run_count: 1,
          skip_count: 1
        )
        HQ::ScheduleStore.new.save("weekday" => state)

        archived = service.archive_agent(agent_key)
        assert(archived[:schedule_reconciled], "expected Remote archive to reconcile schedule state")
        updated = HQ::ScheduleStore.new.load.fetch("weekday")
        assert(updated.scheduled?, "expected Remote archive to re-schedule the schedule from #{status.inspect}")
        assert(updated.enabled == true, "expected Remote archive to re-enable schedule")
        assert(updated.paused_at.nil?, "expected Remote archive to clear paused schedule state")
        assert(updated.last_error == "interactive", "expected Remote archive to preserve stop reason")
        assert(updated.last_target_key.nil?, "expected Remote archive to clear stale target")
        assert(updated.previous_target_key == agent_key, "expected Remote archive to keep previous target")
        if expected_system_message
          config = YAML.safe_load_file(HQ::SCHEDULES_FILE)
          system_message = config.dig("schedules", 0, "target", "system_message")
          assert(system_message == expected_system_message,
                 "expected Remote archive to persist the scheduled session system message")
        end
      end

      stopped_agent = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Scheduled Stopped Agent",
        "prompt" => "Work remotely.",
        "agent" => "codex"
      )
      archive_reconciles_status.call(
        agent_key: stopped_agent[:key],
        status: "stopped",
        enabled: true,
        expected_system_message: "Work remotely."
      )

      paused_agent = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Scheduled Paused Agent",
        "prompt" => "Work remotely.",
        "agent" => "codex"
      )
      archive_reconciles_status.call(
        agent_key: paused_agent[:key],
        status: "paused",
        enabled: false,
        paused_at: Time.now
      )
    end
  end

  def assert_remote_agent_bulk_archive
    running_pid = nil
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      server = HQ::RemoteServer.new

      archive_one = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Archive One",
        "prompt" => "Archive this.",
        "agent" => "codex"
      )
      archive_two = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Archive Two",
        "prompt" => "Archive this too.",
        "agent" => "codex"
      )
      running = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Running Agent",
        "prompt" => "Keep running.",
        "agent" => "codex"
      )
      [archive_one, archive_two, running].each { |agent| File.write(agent[:log_path], "#{agent[:name]}\n") }

      running_pid = Process.spawn(RbConfig.ruby, "-e", "sleep 30", pgroup: true, out: File::NULL, err: File::NULL)
      stored = JSON.parse(File.read(HQ::AGENTS_FILE))
      stored.each do |agent|
        next unless agent["key"] == running[:key]

        agent["pid"] = running_pid
        agent["started_at"] = Time.now.iso8601
      end
      File.write(HQ::AGENTS_FILE, JSON.pretty_generate(stored))

      response = server.send(
        :route,
        service,
        "POST",
        "/agents/archive",
        { "keys" => [archive_one[:key], running[:key], "missing-agent", archive_two[:key], archive_one[:key]] },
        nil
      )

      archived_keys = response.dig(:body, :archived).map { |item| item[:agent_key] }
      assert(archived_keys == [archive_one[:key], running[:key], archive_two[:key]],
             "expected bulk archive to stop and archive each unique target")
      assert(response.dig(:body, :skipped).empty?, "expected bulk archive to stop active agents instead of skipping them")
      assert(response.dig(:body, :failed).map { |item| item[:agent_key] } == ["missing-agent"],
             "expected bulk archive to report missing agents")
      assert(service.agents.empty?, "expected bulk archive to remove every selected agent from active state")
      assert(response.dig(:body, :archived).all? { |item| item[:archive_path].nil? || Dir.exist?(item[:archive_path]) },
             "expected archived agents to report archive destinations when logs existed")
    ensure
      if running_pid
        begin
          Process.kill("TERM", -running_pid)
          Process.wait(running_pid)
        rescue Errno::ESRCH, Errno::EPERM, Errno::ECHILD
          nil
        end
      end
    end
  end

  def assert_archive_confirmation_is_bound_to_current_work
    running_pid = nil
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry:)
      parent = service.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Guarded parent",
        "prompt" => "Synthetic archive race.", "agent" => "codex"
      )
      child = service.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Guarded delegate",
        "prompt" => "Synthetic archive race.", "agent" => "codex", "parent_agent_key" => parent[:key]
      )
      expected = {
        parent[:key] => service.agent(parent[:key])[:archive_work_token],
        child[:key] => service.agent(child[:key])[:archive_work_token]
      }
      running_pid = Process.spawn(RbConfig.ruby, "-e", "sleep 30", pgroup: true, out: File::NULL, err: File::NULL)
      records = JSON.parse(File.read(HQ::AGENTS_FILE))
      records.each do |record|
        next unless record["key"] == child[:key]

        record["pid"] = running_pid
        record["started_at"] = Time.now.iso8601
        record["runs"] << {
          "started_at" => Time.now.iso8601,
          "finished_at" => Time.now.iso8601,
          "exit_code" => 0,
          "status" => "success",
          "log_path" => record["log_path"],
          "command" => "synthetic",
          "run_id" => "synthetic-new-run"
        }
      end
      File.write(HQ::AGENTS_FILE, JSON.pretty_generate(records))

      error = begin
        HQ::RemoteServer.new.send(
          :route, service, "POST", "/agents/archive",
          { "keys" => [parent[:key], child[:key]], "expected_work_states" => expected }, nil
        )
        nil
      rescue HQ::RemoteServer::Error => exception
        exception
      end
      assert(error && error.status == 409 && error.details[:work_changed] == true,
             "expected the store lock to reject a delegate run that changed after confirmation")
      assert(error.details[:agent_keys] == [child[:key]],
             "expected the conflict to identify the delegate whose run changed")
      active = service.agents.map { |agent| agent[:key] }
      assert(active.include?(parent[:key]) && active.include?(child[:key]),
             "a work-state conflict must leave every selected agent active")
    ensure
      if running_pid
        begin
          Process.kill("TERM", -running_pid)
          Process.wait(running_pid)
        rescue Errno::ESRCH, Errno::EPERM, Errno::ECHILD
          nil
        end
      end
    end
  end

  def assert_bulk_archive_rejects_changed_descendant_scope
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry:)
      server = HQ::RemoteServer.new
      create = lambda do |name, parent = nil|
        attrs = { "project_key" => "web", "template_key" => "custom", "name" => name,
                  "prompt" => "Synthetic descendant scope race.", "agent" => "codex" }
        attrs["parent_agent_key"] = parent[:key] if parent
        service.create_agent(attrs)
      end
      preview = lambda do |roots|
        body = server.send(:route, service, "POST", "/agents/archive/preview", { "keys" => roots }, nil).fetch(:body)
        { "keys" => body.fetch(:scope).fetch(:member_keys),
          "expected_descendant_scope" => JSON.parse(JSON.generate(body.fetch(:scope))),
          "expected_work_states" => body.fetch(:agents).to_h { |agent| [agent[:key], agent[:archive_work_token]] } }
      end
      conflict = lambda do |payload|
        error = begin
          server.send(:route, service, "POST", "/agents/archive", payload, nil)
          nil
        rescue HQ::RemoteServer::Error => exception
          exception
        end
        assert(error && error.status == 409 && error.details[:scope_changed] == true,
               "a changed descendant set must require fresh confirmation, not archive a stale selection")
      end
      parent = create.call("Scope parent")
      original = preview.call([parent[:key], parent[:key]])
      child = create.call("Late child", parent)
      assert(service.agent(parent[:key])[:archive_work_token] == original.fetch("expected_work_states").fetch(parent[:key]),
             "adding a descendant must reproduce the race without changing the parent work token")
      conflict.call(original)
      assert(service.agents.map { |agent| agent[:key] }.sort == [parent[:key], child[:key]].sort,
             "the original conflict must leave the entire tree active")

      overlapping = preview.call([parent[:key], child[:key], parent[:key]])
      assert(overlapping.fetch("keys").sort == [parent[:key], child[:key]].sort,
             "the preview must deduplicate overlapping roots and descendants")
      store = service.instance_variable_get(:@agent_store)
      archive = store.method(:archive_agents!)
      grandchild = nil
      # Inject a real writer after RemoteService reads its agents, immediately
      # before AgentStore acquires its archive lock. A service-only guard misses it.
      other_service = HQ::RemoteService.new(registry:)
      store.define_singleton_method(:archive_agents!) do |*args, **kwargs, &block|
        grandchild = other_service.create_agent(
          "project_key" => "web", "template_key" => "custom", "name" => "Late grandchild",
          "prompt" => "Synthetic lock-boundary race.", "agent" => "codex", "parent_agent_key" => child[:key]
        )
        archive.call(*args, **kwargs, &block)
      end
      begin
        conflict.call(overlapping)
      ensure
        store.singleton_class.remove_method(:archive_agents!)
      end
      keys = [parent[:key], child[:key], grandchild[:key]].sort
      assert(service.agents.map { |agent| agent[:key] }.sort == keys && HQ::AgentArchiveStore.new.all.empty?,
             "the lock-boundary conflict must not stop or archive any confirmed or new target")

      fresh = preview.call([parent[:key], child[:key]])
      assert(fresh.fetch("keys").sort == keys, "a fresh preview must include the newly added grandchild")
      fresh["keys"] += [parent[:key], child[:key]]
      result = service.archive_agents(fresh)
      assert(result[:archive_count] == 3 && result[:archived].map { |item| item[:agent_key] }.sort == keys,
             "a fresh confirmed retry must archive each overlapping target exactly once")
      assert(service.agents.empty?, "the successful retry must archive the entire confirmed tree")
      conflict.call(fresh)
    end
  end

  def assert_archive_scope_preview_and_validation
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      service = HQ::RemoteService.new(registry: registry_for_project(dir, workspace))
      create = lambda do |parent = nil|
        attrs = { "project_key" => "web", "template_key" => "custom", "prompt" => "Synthetic scope validation.", "agent" => "codex" }
        attrs["parent_agent_key"] = parent[:key] if parent
        service.create_agent(attrs)
      end
      parent = create.call
      child = create.call(parent)
      grandchild = create.call(child)
      unrelated = create.call
      snapshot = service.preview_archive_agents("keys" => [parent[:key]])
      expected = snapshot[:agents].to_h { |agent| [agent[:key], agent[:archive_work_token]] }
      scope = JSON.parse(JSON.generate(snapshot[:scope]))
      [false, {}, { "root_keys" => [parent[:key]], "member_keys" => "invalid" },
       { "root_keys" => [unrelated[:key]], "member_keys" => [parent[:key]] }].each do |invalid|
        error = begin
          service.archive_agents("keys" => [parent[:key]], "expected_work_states" => { parent[:key] => expected.fetch(parent[:key]) },
                                 "expected_descendant_scope" => invalid)
          nil
        rescue HQ::RemoteServer::Error => exception
          exception
        end
        assert(error&.status == 400, "invalid descendant-scope confirmation must fail before mutation")
      end
      service.archive_agent(child[:key])
      error = begin
        service.archive_agents("keys" => expected.keys, "expected_work_states" => expected, "expected_descendant_scope" => scope)
        nil
      rescue HQ::RemoteServer::Error => exception
        exception
      end
      assert(error&.status == 409 && error.details[:scope_changed], "a removed descendant must also require new confirmation")
      fresh = service.preview_archive_agents("keys" => [parent[:key], grandchild[:key]])
      assert(fresh[:scope][:member_keys].sort == [parent[:key], grandchild[:key]].sort,
             "active descendants through archived intermediate nodes must remain in the preview")
      assert(service.agents.map { |agent| agent[:key] }.sort == [parent[:key], grandchild[:key], unrelated[:key]].sort,
             "preview and refused requests must not archive or expand into unrelated agents")
    end
  end

  def assert_guarded_bulk_archive_stops_and_aborts_selected_work
    running_pid = nil
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      service = HQ::RemoteService.new(registry: registry_for_project(dir, workspace))
      parent = service.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Archive workflow parent",
        "prompt" => "Synthetic archive lifecycle.", "agent" => "codex"
      )
      running = service.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Archive workflow running delegate",
        "prompt" => "Synthetic running work.", "agent" => "codex", "parent_agent_key" => parent[:key]
      )
      queued = service.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Archive workflow queued delegate",
        "prompt" => "Synthetic queued work.", "agent" => "codex", "parent_agent_key" => parent[:key]
      )
      [parent, running, queued].each { |agent| File.write(agent[:log_path], "#{agent[:name]}\n") }
      store = HQ::AgentStore.new(service.instance_variable_get(:@projects))
      store.update_agent!(queued[:key]) do |agent|
        agent.enqueue_prompt!(id: "archive-queued-work", prompt: "Synthetic queued request", source: "user")
      end
      running_pid = Process.spawn(RbConfig.ruby, "-e", "sleep 30", pgroup: true, out: File::NULL, err: File::NULL)
      records = JSON.parse(File.read(HQ::AGENTS_FILE))
      records.each do |record|
        next unless record["key"] == running[:key]

        record["pid"] = running_pid
        record["started_at"] = Time.now.iso8601
        record["runs"] << {
          "started_at" => Time.now.iso8601, "finished_at" => nil, "exit_code" => nil,
          "status" => "running", "log_path" => record["log_path"], "command" => "synthetic",
          "run_id" => "synthetic-running-archive"
        }
      end
      File.write(HQ::AGENTS_FILE, JSON.pretty_generate(records))
      keys = [parent[:key], running[:key], queued[:key]]
      expected = keys.to_h { |key| [key, service.agent(key)[:archive_work_token]] }
      response = HQ::RemoteServer.new.send(
        :route, service, "POST", "/agents/archive",
        { "keys" => keys, "expected_work_states" => expected }, nil
      )
      assert(response.dig(:body, :archived).map { |item| item[:agent_key] } == keys,
             "expected one confirmed archive to stop and archive every selected agent")
      assert(service.agents.empty?, "expected all selected agents to leave active state")
      assert(Process.waitpid(running_pid, Process::WNOHANG) == running_pid,
             "expected the running delegate process to stop before archive")
      queued_archive = HQ::AgentArchiveStore.new(root: HQ::AGENT_ARCHIVE_DIR).find(queued[:key])&.agent
      queued_events = File.readlines(queued_archive.memory_path, chomp: true).reject(&:empty?).map { |line| JSON.parse(line) }
      queued_event = queued_events.find { |event| event["content"] == "Synthetic queued request" }
      assert(queued_event && queued_event.dig("metadata", "archived_without_run") == true &&
               queued_event.dig("metadata", "queue_work_abort_message") == HQ::ManagedAgent::ARCHIVE_ABORT_MESSAGE,
             "expected pending delegate work to be recorded as aborted in archive history")
    ensure
      if running_pid
        begin
          Process.kill("TERM", -running_pid)
          Process.wait(running_pid)
        rescue Errno::ESRCH, Errno::EPERM, Errno::ECHILD
          nil
        end
      end
    end
  end

  def assert_partial_archive_failure_preserves_stopped_work
    running_pid = nil
    original_archive_logs = HQ::ManagedAgent.instance_method(:archive_logs!)
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      service = HQ::RemoteService.new(registry: registry_for_project(dir, workspace))
      parent = service.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Partial archive parent",
        "prompt" => "Synthetic partial archive.", "agent" => "codex"
      )
      running = service.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Partial archive running delegate",
        "prompt" => "Synthetic run must stay stopped.", "agent" => "codex", "parent_agent_key" => parent[:key]
      )
      [parent, running].each { |agent| File.write(agent[:log_path], "#{agent[:name]}\n") }
      store = HQ::AgentStore.new(service.instance_variable_get(:@projects))
      store.update_agent!(running[:key]) do |agent|
        agent.enqueue_prompt!(id: "partial-archive-queued", prompt: "Synthetic queued work", source: "user")
      end
      assert(store.load.find { |agent| agent.key == running[:key] }.queued_prompts.any? { |entry| entry["prompt"] == "Synthetic queued work" },
             "expected the synthetic pending work to be saved before archive")
      running_pid = Process.spawn(RbConfig.ruby, "-e", "sleep 30", pgroup: true, out: File::NULL, err: File::NULL)
      records = JSON.parse(File.read(HQ::AGENTS_FILE))
      records.each do |record|
        next unless record["key"] == running[:key]

        record["pid"] = running_pid
        record["started_at"] = Time.now.iso8601
        record["runs"] << {
          "started_at" => Time.now.iso8601, "finished_at" => nil, "exit_code" => nil,
          "status" => "running", "log_path" => record["log_path"], "command" => "synthetic",
          "run_id" => "synthetic-partial-archive-run"
        }
      end
      File.write(HQ::AGENTS_FILE, JSON.pretty_generate(records))
      keys = [parent[:key], running[:key]]
      expected = keys.to_h { |key| [key, service.agent(key)[:archive_work_token]] }
      HQ::ManagedAgent.define_method(:archive_logs!) do |root = HQ::AGENT_ARCHIVE_DIR|
        raise IOError, "Synthetic archive disk failure" if key == running[:key]

        original_archive_logs.bind_call(self, root)
      end
      error = begin
        HQ::RemoteServer.new.send(
          :route, service, "POST", "/agents/archive",
          { "keys" => keys, "expected_work_states" => expected }, nil
        )
        nil
      rescue HQ::RemoteServer::Error => exception
        exception
      end
      assert(error && error.status == 500 && error.details[:archive_partial] == true,
             "expected a failed group archive to report its partial stop outcome")
      assert(error.details[:stopped_agent_keys] == [running[:key]],
             "expected the response to identify the delegate that stopped before archive failed")
      active_keys = service.agents.map { |agent| agent[:key] }
      assert((keys - active_keys).empty?, "expected rollback to leave every selected agent active")
      detail = service.agent(running[:key])
      assert(detail[:running] == false && detail[:status] == "stopped" && detail[:last_result] == "stopped" &&
               detail[:finished_at] && detail[:last_exit_code] == 143,
             "expected the saved run summary to stay stopped after archive rollback: #{detail.slice(:running, :status, :last_result, :finished_at, :last_exit_code)}")
      assert(detail.dig(:prompt_queue, "pending_count") == 0,
             "expected confirmed pending work to leave the queue after the stop")
      events = File.readlines(running[:memory_path], chomp: true).reject(&:empty?).map { |line| JSON.parse(line) }
      queued_event = events.find { |event| event["content"] == "Synthetic queued work" }
      assert(queued_event && queued_event.dig("metadata", "archived_without_run") == true &&
               queued_event.dig("metadata", "queue_work_abort_message") == HQ::ManagedAgent::ARCHIVE_ABORT_MESSAGE,
             "expected queued work to retain its aborted disposition after archive rollback: #{queued_event.inspect}; #{events.inspect}")
    ensure
      HQ::ManagedAgent.define_method(:archive_logs!, original_archive_logs)
    end
  ensure
    if running_pid
      begin
        Process.kill("TERM", -running_pid)
        Process.wait(running_pid)
      rescue Errno::ESRCH, Errno::EPERM, Errno::ECHILD
        nil
      end
    end
  end

  def assert_partial_archive_failure_preserves_parent_queue
    running_pid = nil
    original_archive_logs = HQ::ManagedAgent.instance_method(:archive_logs!)
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      service = HQ::RemoteService.new(registry: registry_for_project(dir, workspace))
      parent = service.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Queued parent",
        "prompt" => "Synthetic parent work must remain queued.", "agent" => "codex"
      )
      running = service.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Running child",
        "prompt" => "Synthetic child run.", "agent" => "codex", "parent_agent_key" => parent[:key]
      )
      [parent, running].each { |agent| File.write(agent[:log_path], "#{agent[:name]}\n") }
      store = HQ::AgentStore.new(service.instance_variable_get(:@projects))
      store.update_agent!(parent[:key]) do |agent|
        agent.enqueue_prompt!(id: "parent-batch-entry-one", prompt: "Keep batch entry one", source: "user")
        agent.enqueue_prompt!(id: "parent-batch-entry-two", prompt: "Keep batch entry two", source: "user")
        agent.open_queue_work_batch!
        agent.enqueue_prompt!(id: "parent-ordinary-queued-prompt", prompt: "Keep ordinary queued work", source: "user")
      end
      parent_before = service.agent(parent[:key])
      running_pid = Process.spawn(RbConfig.ruby, "-e", "sleep 30", pgroup: true, out: File::NULL, err: File::NULL)
      records = JSON.parse(File.read(HQ::AGENTS_FILE))
      records.each do |record|
        next unless record["key"] == running[:key]

        record["pid"] = running_pid
        record["started_at"] = Time.now.iso8601
        record["runs"] << {
          "started_at" => Time.now.iso8601, "finished_at" => nil, "exit_code" => nil,
          "status" => "running", "log_path" => record["log_path"], "command" => "synthetic",
          "run_id" => "synthetic-parent-queue-partial-run"
        }
      end
      File.write(HQ::AGENTS_FILE, JSON.pretty_generate(records))
      keys = [parent[:key], running[:key]]
      expected = keys.to_h { |key| [key, service.agent(key)[:archive_work_token]] }
      HQ::ManagedAgent.define_method(:archive_logs!) do |root = HQ::AGENT_ARCHIVE_DIR|
        raise IOError, "Synthetic child archive disk failure" if key == running[:key]

        original_archive_logs.bind_call(self, root)
      end
      error = begin
        HQ::RemoteServer.new.send(
          :route, service, "POST", "/agents/archive",
          { "keys" => keys, "expected_work_states" => expected }, nil
        )
        nil
      rescue HQ::RemoteServer::Error => exception
        exception
      end
      assert(error && error.status == 500 && error.details[:archive_partial] == true,
             "expected the synthetic child archive to fail after its stop")
      active_keys = service.agents.map { |agent| agent[:key] }
      assert((keys - active_keys).empty?, "expected failed group archive to keep parent and child active")
      parent_detail = service.agent(parent[:key])
      assert(parent_detail.dig(:prompt_queue, "pending_count") == 3,
             "expected ordinary parent queued work to remain pending after child archive failure: #{parent_detail[:prompt_queue].inspect}")
      parent_agent = store.load.find { |agent| agent.key == parent[:key] }
      restored_batch = parent_agent.active_queue_work
      assert(restored_batch && restored_batch["state"] == "open" &&
               HQ::QueueWork.unresolved_ids(restored_batch).sort == %w[parent-batch-entry-one parent-batch-entry-two],
             "expected the full parent batch to remain unresolved after child archive failure: #{restored_batch.inspect}")
      ordinary_entry = parent_agent.queued_prompts.find { |entry| entry["id"] == "parent-ordinary-queued-prompt" }
      assert(ordinary_entry && ordinary_entry["state"] == "queued",
             "expected ordinary queued prompt behavior to remain unchanged")
      assert(parent_detail[:last_result] == parent_before[:last_result] && parent_detail[:finished_at] == parent_before[:finished_at],
             "expected parent run outcome to remain unchanged")
      parent_events = File.readlines(parent[:memory_path], chomp: true).reject(&:empty?).map { |line| JSON.parse(line) }
      aborted_early = parent_events.find do |event|
        %w[Keep\ batch\ entry\ one Keep\ batch\ entry\ two Keep\ ordinary\ queued\ work].include?(event["content"]) &&
          event.dig("metadata", "archived_without_run") == true
      end
      assert(aborted_early.nil?, "expected parent queue history not to show abort before archive completed: #{aborted_early.inspect}")

      HQ::ManagedAgent.define_method(:archive_logs!, original_archive_logs)
      retry_expected = keys.to_h { |key| [key, service.agent(key)[:archive_work_token]] }
      result = service.archive_agents("keys" => keys, "expected_work_states" => retry_expected)
      assert(result[:archive_count] == 2, "expected retry to archive parent and child")
      archived_parent = HQ::AgentArchiveStore.new(root: HQ::AGENT_ARCHIVE_DIR).find(parent[:key])&.agent
      archived_events = File.readlines(archived_parent.memory_path, chomp: true).reject(&:empty?).map { |line| JSON.parse(line) }
      expected_queue_contents = ["Keep batch entry one", "Keep batch entry two", "Keep ordinary queued work"]
      archived_queue_events = archived_events.select { |event| expected_queue_contents.include?(event["content"]) }
      assert(archived_parent.queued_prompts.empty? && archived_queue_events.length == expected_queue_contents.length &&
               archived_queue_events.all? do |event|
                 event.dig("metadata", "archived_without_run") == true &&
                   event.dig("metadata", "queue_work_abort_message") == HQ::ManagedAgent::ARCHIVE_ABORT_MESSAGE
               end,
             "expected retry to archive the full batch and ordinary queue with canonical abort history: #{archived_queue_events.inspect}")
    ensure
      HQ::ManagedAgent.define_method(:archive_logs!, original_archive_logs)
    end
  ensure
    if running_pid
      begin
        Process.kill("TERM", -running_pid)
        Process.wait(running_pid)
      rescue Errno::ESRCH, Errno::EPERM, Errno::ECHILD
        nil
      end
    end
  end

  def assert_remote_schedule_session_archive_routes
    running_pid = nil
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      File.write(HQ::SCHEDULES_FILE, <<~YAML)
        schedules:
          - key: individual
            name: Individual archive
            cron: "0 9 * * *"
            target:
              type: agent
              project_key: web
              message: "Run individual work."
          - key: bulk-idle
            name: Bulk idle archive
            cron: "0 10 * * *"
            target:
              type: agent
              project_key: web
              message: "Run bulk idle work."
          - key: running
            name: Running archive
            cron: "0 11 * * *"
            target:
              type: agent
              project_key: web
              message: "Run active work."
          - key: empty
            name: Empty archive
            cron: "0 12 * * *"
            target:
              type: agent
              project_key: web
              message: "Run empty work."
      YAML
      service = HQ::RemoteService.new(registry: registry)
      server = HQ::RemoteServer.new

      started = {}
      with_stubbed_agent_start do
        %w[individual bulk-idle running].each do |key|
          response = server.send(:route, service, "POST", "/schedules/#{key}/run", {}, nil)
          started[key] = response.dig(:body, :agent, :key)
        end
      end

      individual = server.send(:route, service, "POST", "/schedules/individual/archive-session", {}, nil)
      assert(individual.dig(:body, :archived), "expected individual schedule session archive")
      assert(individual.dig(:body, :agent_key) == started["individual"],
             "expected individual archive to target only its current session")
      assert(service.schedules.map { |schedule| schedule[:key] }.include?("individual"),
             "expected individual archive to keep the schedule configured")
      individual_state = HQ::ScheduleStore.new.load.fetch("individual")
      assert(individual_state.scheduled? && individual_state.last_target_key.nil?,
             "expected individual archive to clear the session without disabling the schedule")

      repeated = server.send(:route, service, "POST", "/schedules/individual/archive-session", {}, nil)
      assert(!repeated.dig(:body, :archived) && repeated.dig(:body, :reason) == "no_session",
             "expected repeated individual archive to be an idempotent no-op")

      running_pid = Process.spawn(RbConfig.ruby, "-e", "sleep 30", pgroup: true, out: File::NULL, err: File::NULL)
      stored = JSON.parse(File.read(HQ::AGENTS_FILE))
      stored.each do |agent|
        next unless agent["key"] == started["running"]

        agent["pid"] = running_pid
        agent["started_at"] = Time.now.iso8601
      end
      File.write(HQ::AGENTS_FILE, JSON.pretty_generate(stored))

      running_archive = server.send(:route, service, "POST", "/schedules/running/archive-session", {}, nil)
      assert(running_archive.dig(:body, :archived) && running_archive.dig(:body, :agent_key) == started["running"],
             "expected running schedule archive to stop and archive its session")

      bulk = server.send(:route, service, "POST", "/schedules/archive-sessions", {}, nil)
      assert(bulk.dig(:body, :archived).map { |item| item[:schedule_key] } == ["bulk-idle"],
             "expected bulk archive to archive its remaining current session")
      skipped = bulk.dig(:body, :skipped).to_h { |item| [item[:schedule_key], item[:reason]] }
      assert(skipped == { "individual" => "no_session", "running" => "no_session", "empty" => "no_session" },
             "expected bulk archive to report sessions that are already archived")
      assert(bulk.dig(:body, :failed).empty?, "expected bulk archive to avoid false failures")
      configured = YAML.safe_load_file(HQ::SCHEDULES_FILE).fetch("schedules").map { |item| item.fetch("key") }
      assert(configured == %w[individual bulk-idle running empty],
             "expected bulk session archive to preserve every schedule definition")
      active_keys = service.agents.map { |agent| agent[:key] }
      assert(active_keys.empty?, "expected no archived schedule session to remain active")
    ensure
      if running_pid
        begin
          Process.kill("TERM", -running_pid)
          Process.wait(running_pid)
        rescue Errno::ESRCH, Errno::EPERM, Errno::ECHILD
          nil
        end
      end
    end
  end

  def assert_remote_agent_clone_archives_source_with_editable_name
    Dir.mktmpdir("hq-remote-test") do |dir|
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, File.join(dir, "agents"))
      old_archive_dir = replace_constant(HQ, :AGENT_ARCHIVE_DIR, File.join(dir, "agents", "archive"))

      FileUtils.mkdir_p(HQ::AGENT_LOGS_DIR)
      FileUtils.mkdir_p(HQ::AGENT_ARCHIVE_DIR)
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)

      source = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Remote Agent",
        "prompt" => "Work remotely.",
        "agent" => "codex"
      )
      File.write(source[:log_path], "source log\n")

      default_clone = service.clone_agent(source[:key], {})
      assert(default_clone[:agent][:name] == source[:name], "expected default clone name to match source without copy suffix")
      service.archive_agent(default_clone[:agent][:key])

      handoff_clone = service.clone_agent(source[:key], "context_handoff" => true)
      handoff_agent = service.send(:load_all_agents).find { |agent| agent.key == handoff_clone.dig(:agent, :key) }
      handoff_messages = File.readlines(handoff_agent.memory_path, chomp: true).map { |line| JSON.parse(line) }
      handoff_event = handoff_messages.find { |event| event.dig("metadata", "context_handoff") == true }
      assert(handoff_event&.fetch("content", "")&.include?(source[:key]),
             "expected a durable source-agent handoff message")
      assert(handoff_event.fetch("content").include?("Operational state remains on the source agent"),
             "expected ordinary clone handoff to preserve active-source instructions")
      assert(service.agents.any? { |agent| agent[:key] == source[:key] },
             "expected handoff cloning to preserve the source and its operational state")
      service.archive_agent(handoff_clone.dig(:agent, :key))

      store = service.instance_variable_get(:@agent_store)
      original_save = store.method(:save_unlocked)
      store.define_singleton_method(:save_unlocked) do |agents, **options|
        raise IOError, "Injected archive commit failure" unless agents.any? { |agent| agent.key == source[:key] }

        original_save.call(agents, **options)
      end
      begin
        service.clone_agent(source[:key], "archive_source" => true)
        raise "expected archive commit failure"
      rescue IOError => e
        assert(e.message == "Injected archive commit failure", "expected injected archive failure")
      ensure
        store.singleton_class.send(:remove_method, :save_unlocked)
      end
      assert(service.agents.map { |agent| agent[:key] } == [source[:key]],
             "expected failed clone-and-archive to leave only the source for safe retry")
      assert(File.read(source[:log_path]) == "source log\n", "expected archive rollback to retain source evidence")

      original_archive = store.method(:archive_context_replacement_source!)
      store.define_singleton_method(:archive_context_replacement_source!) do |key, **options|
        update_agent!(key) do |agent|
          agent.enqueue_prompt!(id: "late-user-work", prompt: "Keep late user work", source: "user", not_before: Time.now + 3600)
        end
        original_archive.call(key, **options)
      end
      begin
        service.clone_agent(source[:key], "archive_source" => true)
        raise "expected late queued work to block archive"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409, "expected archive safety to be checked again under the commit lock")
      ensure
        store.singleton_class.send(:remove_method, :archive_context_replacement_source!)
      end
      assert(service.agents.map { |agent| agent[:key] } == [source[:key]],
             "expected late user work to block archive without publishing a clone")
      retained = store.load.find { |agent| agent.key == source[:key] }
      assert(retained.queued_prompts.any? { |entry| entry["prompt"] == "Keep late user work" },
             "expected late user work to stay on the source")
      store.update_agent!(source[:key]) { |agent| agent.delete_queued_prompt!("late-user-work") }

      store.update_agent!(source[:key]) do |agent|
        agent.enqueue_prompt!(prompt: "Preserve unrun callback evidence", source: "delegation_callback", not_before: Time.now + 3600)
      end

      cloned = service.clone_agent(
        source[:key],
        "name" => "Replacement Agent",
        "archive_source" => true
      )

      assert(cloned[:archived], "expected clone flow to archive the source agent")
      assert(cloned[:source_agent_key] == source[:key], "expected clone response to identify source")
      assert(cloned[:agent][:key] != source[:key], "expected cloned agent to have a fresh key")
      assert(cloned[:agent][:name] == "Replacement Agent", "expected clone form name override")
      assert(service.agents.map { |agent| agent[:key] } == [cloned[:agent][:key]],
             "expected source to be removed after clone-and-archive")
      assert(Dir.exist?(cloned[:archive_path]), "expected source logs to be archived")
      archived = service.agent(source[:key])
      assert(archived[:archived], "expected the source detail to remain archived")
      assert(Dir.glob(File.join(cloned[:archive_path], "*.memory.jsonl")).any? { |path| File.read(path).include?("Preserve unrun callback evidence") },
             "expected combined archive to preserve callback evidence")
      assert(cloned[:agent][:prompt_queue_count].to_i.zero? && cloned[:agent][:session_id].nil?,
             "expected independent clone without the source queue or native session")
      begin
        service.clone_agent(source[:key], "archive_source" => true)
        raise "expected a retry against the archived source to be rejected"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409, "expected a committed archive retry to be read-only")
      end
      assert(service.agents.map { |agent| agent[:key] } == [cloned[:agent][:key]],
             "expected a repeated combined action not to create a duplicate clone")
    ensure
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
      replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
      replace_constant(HQ, :AGENT_ARCHIVE_DIR, old_archive_dir) if old_archive_dir
    end
  end

  def assert_remote_context_pressure_clone_replaces_schedule_target
    [false, true].each do |handoff|
      Dir.mktmpdir("hq-remote-schedule-clone-test") do |dir|
        old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
        old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, File.join(dir, "agents"))
        old_archive_dir = replace_constant(HQ, :AGENT_ARCHIVE_DIR, File.join(dir, "agents", "archive"))
        old_schedules_file = replace_constant(HQ, :SCHEDULES_FILE, File.join(dir, "schedules.yml"))
        old_schedule_state = replace_constant(HQ, :SCHEDULES_STATE_FILE, File.join(dir, "schedules.json"))

        FileUtils.mkdir_p(HQ::AGENT_LOGS_DIR)
        FileUtils.mkdir_p(HQ::AGENT_ARCHIVE_DIR)
        workspace = File.join(dir, "workspace")
        FileUtils.mkdir_p(workspace)
        registry = registry_for(dir, workspace)
        service = HQ::RemoteService.new(registry: registry)
        source_payload = service.create_agent(
          "project_key" => "web",
          "template_key" => "custom",
          "name" => "Scheduled warning",
          "prompt" => "Keep schedule context.",
          "agent" => "codex"
        )
        source = service.send(:load_all_agents).find { |agent| agent.key == source_payload[:key] }
        source.associate_schedule!("warning-loop")
        HQ::AgentStore.new(registry.projects.map { |config| HQ::Project.new(config) }).save([source])
        File.write(HQ::SCHEDULES_FILE, <<~YAML)
          schedules:
            - key: warning-loop
              cron: "*/19 * * * *"
              target:
                type: agent
                project_key: web
                agent_key: #{source.key}
                name: Scheduled warning
                message: "Run the next check."
        YAML
        state = HQ::ScheduleStore.new.state_for({}, "warning-loop")
        state.last_target_key = source.key
        state.last_target_kind = "agent"
        state.mark_paused!
        HQ::ScheduleStore.new.save("warning-loop" => state)

        mismatched_error = begin
          service.clone_agent(
            source.key,
            "replace_schedule_target" => true,
            "expected_schedule_key" => "different-loop",
            "context_handoff" => true,
            "start" => true
          )
          nil
        rescue HQ::RemoteServer::Error => e
          e
        end
        assert(mismatched_error&.status == 409 && service.send(:load_all_agents).length == 1,
               "expected mismatched Remote replacement intent to return HTTP 409 without cloning")

        response = service.clone_agent(
          source.key,
          "replace_schedule_target" => true,
          "expected_schedule_key" => "warning-loop",
          "context_handoff" => handoff,
          "archive_source" => true
        )
        replacement_key = response.dig(:agent, :key)
        agents = service.send(:load_all_agents).to_h { |agent| [agent.key, agent] }
        stored_state = HQ::ScheduleStore.new.load.fetch("warning-loop")
        stored_config = YAML.safe_load_file(HQ::SCHEDULES_FILE).fetch("schedules").fetch(0)
        handoff_events = HQ::AgentMemory.new(agents.fetch(replacement_key)).events.select do |event|
          event.dig("metadata", "context_handoff") == true
        end

        assert(response.dig(:schedule_replacement, :last_target_key) == replacement_key,
               "expected Remote context clone to report the schedule replacement")
        assert(!agents.key?(source.key) && agents.fetch(replacement_key).schedule_key == "warning-loop",
               "expected Remote context clone to archive the source after moving schedule identity")
        assert(stored_state.paused? && stored_state.previous_target_key == source.key &&
               stored_state.last_target_key == replacement_key,
               "expected Remote context clone to preserve schedule state and target history")
        assert(stored_config.dig("target", "agent_key") == replacement_key,
               "expected Remote context clone to persist the future loop target")
        assert(handoff_events.empty? != handoff,
               "expected only the Remote Start with Handoff mode to add handoff memory")
        if handoff
          handoff_text = handoff_events.fetch(0).fetch("content")
          assert(handoff_text.include?("will be archived after this replacement starts") &&
                   handoff_text.include?("archived source history") &&
                   !handoff_text.include?("Review the source agent before"),
                 "expected archived replacement handoff to describe archived history accurately")
        end

        artifact_snapshot = Dir.glob(File.join(HQ::AGENT_LOGS_DIR, "**", "*"), File::FNM_DOTMATCH).sort
        stale_error = begin
          service.clone_agent(
            source.key,
            "replace_schedule_target" => true,
            "expected_schedule_key" => "warning-loop",
            "context_handoff" => true,
            "start" => true
          )
          nil
        rescue HQ::RemoteServer::Error => e
          e
        end
        assert(stale_error&.status == 409,
               "expected an archived replacement source to reject a repeated request")
        assert(service.send(:load_all_agents).length == 1,
               "expected repeated replacement request not to create an unscheduled clone")
        artifact_after = Dir.glob(File.join(HQ::AGENT_LOGS_DIR, "**", "*"), File::FNM_DOTMATCH).sort
        assert(artifact_after == artifact_snapshot,
               "expected stale Remote replacement rejection not to leave target artifacts: " \
               "#{(artifact_after - artifact_snapshot).inspect}")
      ensure
        replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
        replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
        replace_constant(HQ, :AGENT_ARCHIVE_DIR, old_archive_dir) if old_archive_dir
        replace_constant(HQ, :SCHEDULES_FILE, old_schedules_file) if old_schedules_file
        replace_constant(HQ, :SCHEDULES_STATE_FILE, old_schedule_state) if old_schedule_state
      end
    end
  end

  def assert_remote_context_pressure_clone_failure_preserves_source
    Dir.mktmpdir("hq-remote-context-clone-failure-test") do |dir|
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, File.join(dir, "agents"))
      old_archive_dir = replace_constant(HQ, :AGENT_ARCHIVE_DIR, File.join(dir, "agents", "archive"))
      FileUtils.mkdir_p(HQ::AGENT_LOGS_DIR)
      FileUtils.mkdir_p(HQ::AGENT_ARCHIVE_DIR)
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      service = HQ::RemoteService.new(registry: registry_for(dir, workspace))
      source = service.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Failure source",
        "prompt" => "Keep this source.", "agent" => "codex"
      )

      store = service.instance_variable_get(:@agent_store)
      store.define_singleton_method(:start_agent!) { |_key| raise ArgumentError, "simulated replacement start failure" }
      error = begin
        service.clone_agent(source[:key], "context_handoff" => true, "start" => true, "archive_source" => true)
        nil
      rescue HQ::RemoteServer::Error => e
        e
      end

      active = service.send(:load_all_agents)
      assert(error&.message == "simulated replacement start failure", "expected replacement start failure to propagate")
      assert(active.any? { |agent| agent.key == source[:key] }, "expected failed replacement to preserve the source")
      assert(active.length == 2, "expected failed replacement to retain its saved successor for recovery")
    ensure
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
      replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
      replace_constant(HQ, :AGENT_ARCHIVE_DIR, old_archive_dir) if old_archive_dir
    end
  end

  def assert_remote_archive_rejection_compensates_independently
    Dir.mktmpdir("hq-remote-context-recovery-test") do |dir|
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, File.join(dir, "agents"))
      FileUtils.mkdir_p(HQ::AGENT_LOGS_DIR)
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      service = HQ::RemoteService.new(registry: registry_for(dir, workspace))
      source_payload = service.create_agent("project_key" => "web", "template_key" => "custom", "name" => "Source", "prompt" => "Keep.", "agent" => "codex")
      source = service.send(:load_all_agents).find { |agent| agent.key == source_payload[:key] }
      target = service.instance_variable_get(:@agent_store).clone_agent(source, existing_agents: [source])
      service.instance_variable_get(:@agent_store).save([source, target])
      store = service.instance_variable_get(:@agent_store)

      original_record = HQ::ContextHandoff.method(:record_archive_rejection!)
      stopped = []
      HQ::ContextHandoff.define_singleton_method(:record_archive_rejection!) { |*_args| raise "correction failure" }
      store.define_singleton_method(:stop_context_replacement!) { |key| stopped << key }
      service.send(:recover_context_replacement_archive_rejection!, source, target)
      recovered = service.send(:load_all_agents).find { |agent| agent.key == target.key }
      assert(stopped == [target.key], "expected correction failure not to prevent replacement stop")
      assert(recovered.context_replacement_recovery.fetch("errors").values.join.include?("correction failure"),
             "expected correction failure to persist actionable recovery state")

      HQ::ContextHandoff.define_singleton_method(:record_archive_rejection!, original_record)
      store.define_singleton_method(:stop_context_replacement!) { |_key| raise "stop failure" }
      service.send(:recover_context_replacement_archive_rejection!, source, target)
      recovered = service.send(:load_all_agents).find { |agent| agent.key == target.key }
      events = HQ::AgentMemory.new(recovered).events
      assert(events.any? { |event| event.dig("metadata", "context_handoff_archive_rejected") },
             "expected stop failure not to prevent durable correction")
      assert(recovered.context_replacement_recovery.fetch("errors").values.join.include?("stop failure"),
             "expected stop failure to persist actionable recovery state")
    ensure
      HQ::ContextHandoff.define_singleton_method(:record_archive_rejection!, original_record) if defined?(original_record) && original_record
      store.singleton_class.send(:remove_method, :stop_context_replacement!) if store&.singleton_class&.method_defined?(:stop_context_replacement!)
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
      replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
    end
  end

  def assert_remote_context_replacement_rejects_unsafe_source
    {
      "ordinary queue" => ->(agent) { agent.enqueue_prompt!(prompt: "User work", source: "user") },
      "mixed queue" => ->(agent) { agent.enqueue_prompt!(prompt: "Callback", source: "delegation_callback"); agent.enqueue_prompt!(prompt: "User work", source: "user") },
      "inquiry" => ->(agent) { agent.send(:memory_store).append_inquiry_request!({ "message" => "Choose", "fields" => [] }, inquiry_id: "unsafe") }
    }.each do |name, prepare|
      Dir.mktmpdir("hq-remote-context-unsafe-#{name.tr(" ", "-")}") do |dir|
        old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
        old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, File.join(dir, "agents"))
        old_archive_dir = replace_constant(HQ, :AGENT_ARCHIVE_DIR, File.join(dir, "agents", "archive"))
        FileUtils.mkdir_p(HQ::AGENT_LOGS_DIR)
        FileUtils.mkdir_p(HQ::AGENT_ARCHIVE_DIR)
        workspace = File.join(dir, "workspace")
        FileUtils.mkdir_p(workspace)
        service = HQ::RemoteService.new(registry: registry_for(dir, workspace))
        created = service.create_agent("project_key" => "web", "template_key" => "custom", "name" => name, "prompt" => "Keep.", "agent" => "codex")
        source = service.send(:load_all_agents).find { |agent| agent.key == created[:key] }
        prepare.call(source)
        service.instance_variable_get(:@agent_store).save([source])
        error = begin
          service.clone_agent(source.key, "archive_source" => true, "context_handoff" => true, "start" => true)
          nil
        rescue HQ::RemoteServer::Error => e
          e
        end
        active = service.send(:load_all_agents)
        assert(error&.status == 409, "expected #{name} to reject context replacement")
        assert(active.map(&:key) == [source.key], "expected #{name} source and work to stay active")
      ensure
        replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
        replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
        replace_constant(HQ, :AGENT_ARCHIVE_DIR, old_archive_dir) if old_archive_dir
      end
    end
  end

  def assert_remote_context_replacement_retains_unsafe_source
    Dir.mktmpdir("hq-remote-context-retained-source") do |dir|
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, File.join(dir, "agents"))
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(HQ::AGENT_LOGS_DIR)
      FileUtils.mkdir_p(workspace)
      service = HQ::RemoteService.new(registry: registry_for(dir, workspace))
      created = service.create_agent("project_key" => "web", "template_key" => "custom", "name" => "Inquiry source",
                                     "prompt" => "Keep this answer and queue.", "agent" => "codex")
      store = service.instance_variable_get(:@agent_store)
      source = service.send(:load_all_agents).find { |agent| agent.key == created[:key] }
      source.send(:memory_store).append_inquiry_request!({ "message" => "Choose", "fields" => [] }, inquiry_id: "retain")
      source.enqueue_prompt!(prompt: "Queued user work", source: "user")
      store.save([source])

      result = service.clone_agent(source.key, "archive_source" => false, "context_handoff" => true, "start" => true)
      agents = service.send(:load_all_agents)
      retained = agents.find { |agent| agent.key == source.key }
      replacement = agents.find { |agent| agent.key == result.dig(:agent, :key) }
      assert(!result[:archived] && retained.inquiry_blocking_prompt_queue? && retained.pending_prompts?,
             "expected answer-mode recovery to preserve the source inquiry and queue")
      assert(replacement && replacement.run_count == 1,
             "expected handoff recovery to start a separate replacement")
      handoff = HQ::AgentMemory.new(replacement).events.find { |event| event.dig("metadata", "context_handoff") }
      assert(handoff.fetch("content").include?("Operational state remains on the source agent") &&
             !handoff.fetch("content").include?("will be archived"),
             "expected retained-source handoff to describe the source accurately")
    ensure
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
      replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
    end
  end

  def assert_remote_context_replacement_archives_confirmed_inquiry
    Dir.mktmpdir("hq-remote-context-confirmed-inquiry") do |dir|
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, File.join(dir, "agents"))
      old_archive_dir = replace_constant(HQ, :AGENT_ARCHIVE_DIR, File.join(dir, "agents", "archive"))
      FileUtils.mkdir_p(HQ::AGENT_LOGS_DIR)
      FileUtils.mkdir_p(HQ::AGENT_ARCHIVE_DIR)
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      service = HQ::RemoteService.new(registry: registry_for(dir, workspace))
      created = service.create_agent("project_key" => "web", "template_key" => "custom", "name" => "Inquiry source",
                                     "prompt" => "Keep.", "agent" => "codex")
      source = service.send(:load_all_agents).find { |agent| agent.key == created[:key] }
      source.send(:memory_store).append_inquiry_request!({ "message" => "Choose", "fields" => [] }, inquiry_id: "confirmed")
      source.enqueue_prompt!(prompt: "Delegated callback", source: "delegation_callback")
      service.instance_variable_get(:@agent_store).save([source])
      stale_token = source.archive_work_token
      source.enqueue_prompt!(prompt: "Later delegated callback", source: "delegation_callback")
      service.instance_variable_get(:@agent_store).save([source])

      stale_error = begin
        service.clone_agent(
          source.key,
          "archive_source" => true,
          "archive_unresolved_inquiry" => true,
          "expected_work_token" => stale_token
        )
        nil
      rescue HQ::RemoteServer::Error => e
        e
      end
      assert(stale_error&.status == 409 && service.send(:load_all_agents).map(&:key) == [source.key],
             "expected stale inquiry confirmation to preserve the source and avoid a clone")
      assert(stale_error.message.include?("Review the current inquiry and queue"),
             "expected stale inquiry confirmation to tell the operator how to retry")
      [
        { "start" => true },
        { "replace_schedule_target" => true, "expected_schedule_key" => "unsupported" },
        { "context_handoff" => true }
      ].each do |unsupported|
        error = begin
          service.clone_agent(
            source.key,
            unsupported.merge(
              "archive_source" => true,
              "archive_unresolved_inquiry" => true,
              "expected_work_token" => source.archive_work_token
            )
          )
          nil
        rescue HQ::RemoteServer::Error => e
          e
        end
        assert(error&.status == 409 && error.message.include?("only available for Clone and archive") &&
               service.send(:load_all_agents).map(&:key) == [source.key],
               "expected unsupported inquiry archive confirmation to avoid clone side effects")
      end
      source = service.send(:load_all_agents).find { |agent| agent.key == source.key }

      result = service.clone_agent(
        source.key,
        "archive_source" => true,
        "archive_unresolved_inquiry" => true,
        "expected_work_token" => source.archive_work_token
      )

      archived = service.agent(source.key)
      assert(result[:archived] && result.dig(:agent, :key) != source.key,
             "expected confirmed inquiry replacement to archive the source and create a clone")
      assert(archived[:archived] && !archived[:awaiting_input],
             "expected the archived source inquiry to be cancelled")
      events = Dir.glob(File.join(result[:archive_path], "*.memory.jsonl")).flat_map do |path|
        File.readlines(path, chomp: true).map { |line| JSON.parse(line) }
      end
      assert(events.any? { |event| event["type"] == "inquiry_cancelled" },
             "expected confirmed inquiry archive history to record cancellation")
    ensure
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
      replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
      replace_constant(HQ, :AGENT_ARCHIVE_DIR, old_archive_dir) if old_archive_dir
    end
  end

  def assert_remote_context_replacement_commits_after_incidental_failure
    Dir.mktmpdir("hq-remote-context-post-archive-test") do |dir|
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, File.join(dir, "agents"))
      old_archive_dir = replace_constant(HQ, :AGENT_ARCHIVE_DIR, File.join(dir, "agents", "archive"))
      FileUtils.mkdir_p(HQ::AGENT_LOGS_DIR)
      FileUtils.mkdir_p(HQ::AGENT_ARCHIVE_DIR)
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      service = HQ::RemoteService.new(registry: registry_for(dir, workspace))
      source = service.create_agent("project_key" => "web", "template_key" => "custom", "name" => "Post archive", "prompt" => "Keep.", "agent" => "codex")
      service.instance_variable_get(:@push_notification_store).define_singleton_method(:reconcile_agent!) { |*_args| raise "notification failure" }
      result = service.clone_agent(source[:key], "archive_source" => true)
      assert(result[:archived] && service.send(:load_all_agents).map(&:key) == [result.dig(:agent, :key)],
             "expected incidental post-archive failure to keep committed replacement success")
    ensure
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
      replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
      replace_constant(HQ, :AGENT_ARCHIVE_DIR, old_archive_dir) if old_archive_dir
    end
  end

  def assert_context_replacement_follow_ups_continue_after_each_failure
    %i[remove push schedule upsert hook].each do |failure|
      calls = []
      snapshot = Object.new
      snapshot.define_singleton_method(:remove!) { |_key| calls << :remove; raise "remove failure" if failure == :remove }
      snapshot.define_singleton_method(:upsert!) { |_agent| calls << :upsert; raise "upsert failure" if failure == :upsert }
      push = Object.new
      push.define_singleton_method(:reconcile_agent!) { |*_args| calls << :push; raise "push failure" if failure == :push }
      service = HQ::RemoteService.new(registry: registry_for(Dir.mktmpdir("hq-follow-up"), Dir.mktmpdir("hq-follow-up-workspace")),
                                      agent_activity_snapshot: snapshot, push_notification_store: push)
      service.define_singleton_method(:reconcile_archived_schedule_agent) do |_source|
        calls << :schedule
        raise "schedule failure" if failure == :schedule
      end
      hooks = HQ.hooks
      hooks.define_singleton_method(:publish) do |*_args|
        calls << :hook
        raise "hook failure" if failure == :hook
      end
      source = Struct.new(:key).new("source")
      target = Struct.new(:key, :project_key, :name, :agent, :model, :reasoning_effort).new("target", "web", "Target", "codex", nil, nil)
      service.send(:publish_context_replacement!, source, target, archive_source: true)
      assert(calls == %i[remove push schedule upsert hook],
             "expected #{failure} follow-up failure not to skip later operations, got #{calls.inspect}")
    ensure
      hooks.singleton_class.send(:remove_method, :publish) if hooks&.singleton_class&.method_defined?(:publish)
    end
  end

  def assert_remote_context_replacement_archive_race_recovers_handoff
    Dir.mktmpdir("hq-remote-context-archive-race") do |dir|
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, File.join(dir, "agents"))
      old_archive_dir = replace_constant(HQ, :AGENT_ARCHIVE_DIR, File.join(dir, "agents", "archive"))
      FileUtils.mkdir_p(HQ::AGENT_ARCHIVE_DIR)
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      service = HQ::RemoteService.new(registry: registry_for(dir, workspace))
      created = service.create_agent("project_key" => "web", "template_key" => "custom", "name" => "Race source", "prompt" => "Keep.", "agent" => "codex")
      store = service.instance_variable_get(:@agent_store)
      store.define_singleton_method(:start_agent!) do |key|
        update_agent!(created[:key]) { |source| source.enqueue_prompt!(prompt: "Late user work", source: "user") }
        load.find { |agent| agent.key == key }
      end
      error = begin
        service.clone_agent(created[:key], "archive_source" => true, "context_handoff" => true, "start" => true)
        nil
      rescue HQ::RemoteServer::Error => e
        e
      end
      agents = service.send(:load_all_agents)
      source = agents.find { |agent| agent.key == created[:key] }
      replacement = agents.find { |agent| agent.key != created[:key] }
      recovery = File.read(replacement.memory_path)
      assert(error&.status == 409 && source&.pending_prompts?, "expected final archive race to preserve source work")
      assert(recovery.include?("source agent remains active") && recovery.include?("Do not continue this replacement"),
             "expected final archive race to correct the durable handoff")
    ensure
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
      replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
      replace_constant(HQ, :AGENT_ARCHIVE_DIR, old_archive_dir) if old_archive_dir
    end
  end

  def assert_queue_processor_poll_requires_successful_store_pass
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      monotonic = 1000.0
      deny_read = false
      deny_stat = false
      reconciliation_error = nil
      dispatch_error = nil
      original_dispatch = HQ::AgentStore.instance_method(:dispatch_prompt_queues!)
      original_clock = Process.method(:clock_gettime)
      original_read = HQ::FileStore.method(:read_text)
      original_stat = File.method(:stat)
      original_process = HQ::DelegationCoordinator.instance_method(:process!)
      Process.define_singleton_method(:clock_gettime) do |clock, *args|
        clock == Process::CLOCK_MONOTONIC ? monotonic : original_clock.call(clock, *args)
      end
      HQ::FileStore.define_singleton_method(:read_text) do |path|
        raise Errno::EACCES, "poll fixture cannot read agents" if deny_read && path == HQ::AGENTS_FILE

        original_read.call(path)
      end
      File.define_singleton_method(:stat) do |path, *args|
        raise Errno::EACCES, "poll fixture cannot stat agents" if deny_stat && path == HQ::AGENTS_FILE

        original_stat.call(path, *args)
      end
      HQ::DelegationCoordinator.define_method(:process!) do |agents, **options|
        raise reconciliation_error if reconciliation_error

        original_process.bind_call(self, agents, **options)
      end
      HQ::AgentStore.define_method(:dispatch_prompt_queues!) do |agents, **options|
        raise dispatch_error if dispatch_error

        original_dispatch.bind_call(self, agents, **options)
      end
      HQ::AgentStore.send(:private, :dispatch_prompt_queues!)
      server = HQ::RemoteServer.new(registry:, token: "", output: StringIO.new)
      poll = lambda do
        monotonic += HQ::RemoteServer::AGENT_PUSH_POLL_INTERVAL
        server.send(:poll_agent_push_notifications!)
        server.instance_variable_get(:@queue_processor_last_success)
      end
      File.write(HQ::AGENTS_FILE, "invalid JSON")
      assert(poll.call.nil?, "expected corrupt initial data not to fabricate a successful heartbeat")
      File.write(HQ::AGENTS_FILE, "[]")
      successful_at = poll.call
      assert(successful_at == monotonic && server.send(:queue_processor_active?),
             "expected the real production poll to certify a healthy empty store")
      deny_read = true
      assert(poll.call == successful_at, "expected unreadable primary without backup not to refresh success")
      assert(HQ::AgentStore.new(registry.projects).load_with_poll_events == [[], []],
             "expected ordinary callers to retain the existing empty fallback")
      deny_read = false
      deny_stat = true
      assert(poll.call == successful_at, "expected access failure not to certify an empty store")
      deny_stat = false
      reconciliation_error = Errno::EACCES.new("poll fixture cannot reconcile")
      assert(poll.call == successful_at, "expected rescued reconciliation failure not to refresh success")
      reconciliation_error = nil
      File.write(HQ::AGENTS_FILE, "invalid JSON")
      assert(poll.call == successful_at, "expected corrupt primary without backup not to refresh success")
      assert(!server.send(:queue_processor_active?), "expected elapsed failed passes to expire processor activity")
      File.write(HQ::FileStore.backup_path(HQ::AGENTS_FILE), "also invalid")
      assert(poll.call == successful_at, "expected an invalid backup not to certify the pass")
      File.write(HQ::FileStore.backup_path(HQ::AGENTS_FILE), "[]")
      assert(poll.call == monotonic && server.send(:queue_processor_active?),
             "expected a valid recovered backup to certify a completed pass, as normal store reads permit")
      deny_read = true
      assert(poll.call == monotonic, "expected an unreadable primary with a valid backup to complete the pass")
      successful_at = monotonic
      File.write(HQ::FileStore.backup_path(HQ::AGENTS_FILE), "invalid")
      assert(poll.call == successful_at, "expected unreadable primary and invalid backup not to refresh success")
      deny_read = false
      File.write(HQ::AGENTS_FILE, "[]")
      reconciliation_error = IOError.new("poll fixture reconciliation failed")
      assert(poll.call == successful_at, "expected propagated reconciliation failure not to refresh success")
      begin
        HQ::AgentStore.new(registry.projects).load_with_poll_events
        raise "expected ordinary caller IOError semantics to be preserved"
      rescue IOError => error
        assert(error.message == "poll fixture reconciliation failed", "expected the original store error")
      end
      reconciliation_error = nil
      dispatch_error = RuntimeError.new("poll fixture dispatch failed")
      assert(poll.call == successful_at, "expected queue dispatch failure not to refresh success")
      dispatch_error = nil
      FileUtils.rm_f(HQ::AGENTS_FILE)
      assert(poll.call == monotonic, "expected a missing store to retain healthy empty-store semantics")
    ensure
      Process.define_singleton_method(:clock_gettime, original_clock) if original_clock
      HQ::FileStore.define_singleton_method(:read_text, original_read) if original_read
      File.define_singleton_method(:stat, original_stat) if original_stat
      HQ::DelegationCoordinator.define_method(:process!, original_process) if original_process
      if original_dispatch
        HQ::AgentStore.define_method(:dispatch_prompt_queues!, original_dispatch)
        HQ::AgentStore.send(:private, :dispatch_prompt_queues!)
      end
    end
  end

  def assert_remote_queue_processing_status
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      now = Time.now
      active = true
      service = HQ::RemoteService.new(registry:, clock: -> { now }, queue_processor_active: -> { active })
      agent = HQ::ManagedAgent.new(
        key: "queue-status", name: "Queue status", project_key: "web", template_key: "custom", workspace:,
        prompt: "Prompt", runs: [HQ::ManagedAgent::AgentRun.new(status: "success")]
      )
      store = HQ::AgentStore.new(registry.projects)
      due_entry = agent.enqueue_prompt!(prompt: "Due instruction")
      store.save([agent])
      payload = -> { service.send(:prompt_queue_payload, agent).fetch("processing") }
      assert(payload.call.values_at("state", "processor", "can_start") == ["ready", "active", false],
             "expected due work to report the active processor without a start action")
      assert(payload.call["message"].include?("about 5 seconds"), "expected a check estimate, not a guaranteed launch time")
      active = false
      assert(payload.call.values_at("state", "processor", "can_start") == ["ready", "inactive", true],
             "expected inactive eligible work to use the existing queue control")
      agent.enqueue_prompt!(prompt: "Future instruction", not_before: now + 600)
      assert(!payload.call["can_start"], "expected Start queue not to override delayed entries")
      agent.define_singleton_method(:running?) { true }
      assert(payload.call["state"] == "running", "expected a running receiver gate")
      agent.define_singleton_method(:running?) { false }
      agent.define_singleton_method(:inquiry_blocking_prompt_queue?) { true }
      assert(payload.call["state"] == "inquiry", "expected an inquiry gate")
      agent.define_singleton_method(:inquiry_blocking_prompt_queue?) { false }
      busy = HQ::ManagedAgent.new(key: "busy", name: "Busy", project_key: "web", template_key: "custom", workspace:, prompt: "Busy")
      busy.define_singleton_method(:running?) { true }
      service.define_singleton_method(:cached_all_agents) { [agent, busy] }
      assert(payload.call["state"] == "ready", "expected another running agent in the workspace not to block queue processing")
      busy.define_singleton_method(:running?) { false }
      agent.define_singleton_method(:scheduled?) { true }
      agent.define_singleton_method(:schedule_key) { "queue-status-schedule" }
      HQ::ScheduleStore.new.save("queue-status-schedule" => HQ::ScheduleState.new(key: "queue-status-schedule", status: "paused"))
      assert(payload.call["state"] == "schedule", "expected paused schedules not to promise a queue time")
      agent.define_singleton_method(:scheduled?) { false }
      agent.delete_queued_prompt!(due_entry.fetch("id"))
      assert(payload.call["state"] == "delayed" && Time.parse(payload.call["not_before"]).to_i == (now + 600).to_i,
             "expected the earliest not-before time for future-only work")
      delayed_queue = service.send(:prompt_queue_payload, agent)
      assert(!delayed_queue["processing_stopped"] && delayed_queue["unprocessed_reason"].nil?,
             "expected delayed work not to be labeled stopped")
      agent.define_singleton_method(:prompt_queue_dispatch_error) { { "message" => "Failure" } }
      assert(payload.call["state"] == "failed" && !payload.call["can_start"], "expected failed dispatch to retain retry semantics")
      agent.define_singleton_method(:prompt_queue_dispatch_error) { nil }
      agent.define_singleton_method(:effective_status) { "blocked" }
      assert(payload.call["state"] == "stopped", "expected blocked work not to promise a check time")
      server = HQ::RemoteServer.new
      assert(!server.send(:queue_processor_active?), "expected no active processor before a successful poll")
      server.instance_variable_set(:@queue_processor_last_success, Process.clock_gettime(Process::CLOCK_MONOTONIC))
      assert(server.send(:queue_processor_active?), "expected a recent poll to prove the processor is active")
      server.instance_variable_set(:@queue_processor_last_success, Process.clock_gettime(Process::CLOCK_MONOTONIC) - 16)
      assert(!server.send(:queue_processor_active?), "expected stale polls not to promise automatic processing")
    end
  end

  def assert_remote_agent_focus
    require_relative "../lib/hq/cli_command"
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      agent = service.create_agent("project_key" => "web", "template_key" => "custom", "name" => "Focus fixture", "prompt" => "Synthetic only")
      key = agent[:key]
      assert(agent[:focus]["revision"] == 0, "new agent Focus must be empty")
      long_legacy_subtitle = "x" * 81
      File.write(managed_focus_path = HQ::AgentStore.new(registry.projects).load.find { |entry| entry.key == key }.focus_path,
                 JSON.generate("revision" => 0, "updated_at" => nil, "sections" => [{ "title" => "Legacy", "subtitle" => long_legacy_subtitle, "icon" => "note", "items" => [] }]))
      assert(service.agent_focus(key)["sections"][0]["subtitle"] == long_legacy_subtitle,
             "existing Focus subtitles over the new limit must remain readable")
      File.delete(managed_focus_path)
      sections = [{ "title" => "Ready for Review", "icon" => "todo_done", "items" => [
        { "title" => "Review changes", "subtitle" => "PR is ready", "attachments" => [{ "type" => "link", "title" => "PR", "url" => "https://github.com/example/web/pull/12" }] }
      ] }]
      managed = HQ::AgentStore.new(registry.projects).load.find { |entry| entry.key == key }
      File.write(File.join(workspace, "report.md"), "# Focus report\n")
      HQ::AgentMemory.new(managed).append_attachment!({ "type" => "file", "title" => "Report", "path" => "report.md" })
      sections[0]["items"][0]["attachments"] << { "type" => "file", "title" => "Read report", "path" => managed.attachments.first.fetch("path") }
      saved = service.update_agent_focus(key, "sections" => sections, "revision" => 0)
      assert(saved["revision"] == 1, "Focus revision must advance")
      assert(service.update_agent_focus(key, "sections" => sections, "revision" => 0) == saved, "exact retries must be safe")
      at_limit = [{ "title" => "g" * 40, "subtitle" => "x" * 60, "items" => [{ "title" => "i" * 40, "subtitle" => "y" * 60 }] }]
      limit_saved = service.update_agent_focus(key, "sections" => at_limit, "revision" => 1)
      assert(limit_saved["sections"][0]["subtitle"].length == 60 && limit_saved["sections"][0]["items"][0]["subtitle"].length == 60,
             "60-character Focus subtitles must be accepted")
      [false, true].each do |item|
        invalid = Marshal.load(Marshal.dump(at_limit))
        (item ? invalid[0]["items"][0] : invalid[0])["title"] += "x"
        begin
          service.update_agent_focus(key, "sections" => invalid, "revision" => 2)
          raise "41-character Focus title was accepted"
        rescue HQ::RemoteServer::Error => e
          assert(e.status == 422 && e.message.include?("40 characters"), "title limit must return 422 without truncation")
        end
      end
      legacy_sections = [
        { "title" => "Legacy section", "subtitle" => "s" * 81, "icon" => "note", "items" => [
          Marshal.load(Marshal.dump(sections[0]["items"][0])).merge("subtitle" => "i" * 85),
          { "title" => "Other item", "subtitle" => "Short item", "attachments" => [] }
        ] },
        { "title" => "Other section", "subtitle" => "Short section", "icon" => "blocked", "items" => [] }
      ]
      File.write(managed.focus_path, JSON.generate("revision" => 2, "updated_at" => Time.now.utc.iso8601(6), "sections" => legacy_sections))
      assert(service.agent_focus(key)["sections"] == legacy_sections, "legacy long section and item subtitles must remain readable")
      edited_legacy_sections = [
        { "title" => "Inserted section", "subtitle" => "Short inserted section", "icon" => "note", "items" => [] },
        legacy_sections[1],
        legacy_sections[0].merge("items" => [legacy_sections[0]["items"][1],
          { "title" => "Inserted item", "subtitle" => "Short inserted item", "attachments" => [] },
          legacy_sections[0]["items"][0]])
      ]
      saved = service.update_agent_focus(key, "sections" => edited_legacy_sections, "revision" => 2)
      assert(saved["revision"] == 3, "inserting and reordering unrelated content must advance the revision once")
      assert(saved["sections"][2]["subtitle"] == legacy_sections[0]["subtitle"] &&
             saved["sections"][2]["items"][2]["subtitle"] == legacy_sections[0]["items"][0]["subtitle"],
             "insertion and reordering must preserve legacy section and item subtitles")
      [
        [{ "title" => "New section", "subtitle" => "x" * 81, "items" => [] }],
        [{ "title" => "New section", "items" => [{ "title" => "New item", "subtitle" => "x" * 81 }] }],
        [legacy_sections[0].merge("subtitle" => "x" * 81), legacy_sections[1]],
        [legacy_sections[0].merge("items" => [legacy_sections[0]["items"][0].merge("subtitle" => "x" * 81), legacy_sections[0]["items"][1]]), legacy_sections[1]],
        edited_legacy_sections + [Marshal.load(Marshal.dump(legacy_sections[0]))],
        [legacy_sections[0].merge("items" => legacy_sections[0]["items"] + [Marshal.load(Marshal.dump(legacy_sections[0]["items"][0]))]), legacy_sections[1]]
      ].each do |invalid_sections|
        begin
          service.update_agent_focus(key, "sections" => invalid_sections, "revision" => 3)
          raise "new or changed Focus subtitle over 60 characters was accepted"
        rescue HQ::RemoteServer::Error => e
          assert(e.status == 422 && e.message.include?("60 characters"), "new or changed overlong Focus subtitle must return a clear validation error")
        end
      end
      assert(service.agent_focus(key)["revision"] == 3, "rejected subtitle edits must not change the revision")
      begin
        service.update_agent_focus(key, "sections" => [{ "title" => "Stale", "subtitle" => "z" * 81, "items" => [] }], "revision" => 2)
        raise "stale Focus write with an overlong subtitle was accepted"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409, "stale Focus writes must keep the revision conflict response")
      end
      assert(service.agent_focus(key)["revision"] == 3, "stale Focus writes must not change the revision")
      fresh = HQ::RemoteService.new(registry: registry)
      projected = fresh.agent(key)[:focus]
      assert(projected["sections"][2]["items"][2]["title"] == "Review changes", "Focus must survive service reload")
      file = projected["sections"][2]["items"][2]["attachments"].last
      assert(file["blob_path"].to_s.start_with?("/attachments/"), "Focus files must use the existing attachment endpoint")
      assert(file["title"] == "Read report", "Focus attachment title must be retained")
      begin
        service.update_agent_focus(key, "sections" => [], "revision" => 0)
        raise "stale Focus replacement accepted"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409, "stale Focus writes must conflict")
      end
      server = HQ::RemoteServer.new(host: "127.0.0.1", port: 0, token: "", registry: registry)
      response = server.send(:route, fresh, "GET", "/agents/#{key}/focus", {})
      assert(response[:body][:focus] == saved, "Focus GET route must return the saved document")
      with_env_values("TYCHO_CONFIG_PATH" => File.join(dir, "hq.yml"), "TYCHO_SYSTEM_PROMPTS_PATH" => File.join(dir, "system_prompts.yml")) do
        output = StringIO.new
        assert(HQ::CLICommand.agent_focus(key, { json: true }, out: output) == 0, "Focus CLI read must succeed")
        assert(JSON.parse(output.string) == saved, "CLI and API must share Focus")
        path = File.join(dir, "focus-input.json")
        File.write(path, "[]")
        assert(HQ::CLICommand.agent_focus(key, { file: path, revision: 3 }, out: StringIO.new) == 0, "Focus CLI replacement must succeed")
        assert(service.agent_focus(key)["sections"].empty?, "empty sections must clear Focus")
      end
      completed = [{ "title" => "Done", "icon" => "todo_done", "completed" => true, "items" => [
        { "title" => "Finished item", "completed" => true, "attachments" => [] }
      ] }]
      completed_saved = service.update_agent_focus(key, "sections" => completed, "revision" => 4)
      assert(completed_saved["revision"] == 5 && completed_saved["sections"][0]["completed"] && completed_saved["sections"][0]["items"][0]["completed"],
             "completed groups and items must persist through the revisioned API")
      begin
        service.update_agent_focus(key, "sections" => [{ "title" => "Bad state", "completed" => "yes", "items" => [] }], "revision" => 5)
        raise "invalid Focus completion state accepted"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 422, "invalid completion values must be rejected")
      end
      begin
        service.update_agent_focus(key, "sections" => [], "revision" => 4)
        raise "stale completion replacement accepted"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409, "completion changes must retain Focus revision conflicts")
      end
      with_env_values("TYCHO_CONFIG_PATH" => File.join(dir, "hq.yml"), "TYCHO_SYSTEM_PROMPTS_PATH" => File.join(dir, "system_prompts.yml")) do
        output = StringIO.new
        assert(HQ::CLICommand.agent_focus(key, { json: true }, out: output) == 0, "Focus CLI must read completed data")
        assert(JSON.parse(output.string) == completed_saved, "Focus CLI must preserve completion state")
        input = File.join(dir, "completed-focus.json")
        File.write(input, JSON.generate(completed))
        assert(HQ::CLICommand.agent_focus(key, { file: input, revision: 5 }, out: StringIO.new) == 0,
               "Focus CLI must accept completed data with the current revision")
        File.write(input, JSON.generate([{ "title" => "Conflicting edit", "items" => [] }]))
        assert(HQ::CLICommand.agent_focus(key, { file: input, revision: 4 }, out: StringIO.new, err: StringIO.new) != 0,
               "stale Focus CLI edits must retain revision conflicts")
      end
      service.archive_agent(key)
      archived = HQ::RemoteService.new(registry: registry)
      assert(archived.agent_focus(key)["revision"] == 5, "Focus must remain readable in archive history")
      begin
        archived.update_agent_focus(key, "sections" => sections, "revision" => 4)
        raise "archived Focus changed"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409, "archived Focus must be read-only")
      end
    end
  end

  def assert_remote_agent_focus_legacy_batches
    require_relative "support/focus_legacy_batch_cases"
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      created = service.create_agent("project_key" => "web", "template_key" => "custom", "name" => "Batch fixture", "prompt" => "Synthetic only")
      key = created[:key]
      managed = HQ::AgentStore.new(registry.projects).load.find { |entry| entry.key == key }
      server = HQ::RemoteServer.new(host: "127.0.0.1", port: 0, token: "", registry: registry)
      FocusLegacyBatchCases.cases.first(2).each do |fixture|
        File.write(managed.focus_path, JSON.generate("revision" => 1, "updated_at" => nil, "sections" => fixture[:before]))
        result = server.send(:route, service, "PUT", "/agents/#{key}/focus", { "revision" => 1, "sections" => fixture[:after] })
        assert(result[:status] == 200, "#{fixture[:name]}: API must accept crossed names")
        saved = result[:body][:focus]
        assert(saved["revision"] == 2 && saved["sections"] == fixture[:after], "#{fixture[:name]}: API must preserve exact legacy text")
        assert(service.agent_focus(key) == saved, "#{fixture[:name]}: API result must persist")
        changed = Marshal.load(Marshal.dump(fixture[:after]))
        changed[0]["items"][0][fixture[:field]] += "!"
        copied = Marshal.load(Marshal.dump(fixture[:after]))
        copied[0]["items"] << Marshal.load(Marshal.dump(copied[0]["items"][0]))
        [changed, copied].each do |invalid|
          before = File.binread(managed.focus_path)
          begin
            server.send(:route, service, "PUT", "/agents/#{key}/focus", { "revision" => 2, "sections" => invalid })
            raise "API accepted new or changed overlong text"
          rescue HQ::RemoteServer::Error => error
            assert(error.status == 422, "#{fixture[:name]}: invalid legacy reuse must return 422")
          end
          assert(File.binread(managed.focus_path) == before, "#{fixture[:name]}: API rejection must preserve saved bytes")
        end
      end
    end
    puts "remote_agent_focus_legacy_batches: ok"
  end

  def assert_remote_agent_payload_has_revision
    Dir.mktmpdir("hq-remote-test") do |dir|
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, File.join(dir, "agents"))
      old_archive_dir = replace_constant(HQ, :AGENT_ARCHIVE_DIR, File.join(dir, "agents", "archive"))

      FileUtils.mkdir_p(HQ::AGENT_LOGS_DIR)
      FileUtils.mkdir_p(HQ::AGENT_ARCHIVE_DIR)
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)

      created = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Remote Agent",
        "prompt" => "Work remotely.",
        "agent" => "codex"
      )

      assert(created.key?(:revision), "expected agent payload to include revision")
      assert(!created[:revision].to_s.empty?, "expected agent revision to be non-empty")
    ensure
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
      replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
      replace_constant(HQ, :AGENT_ARCHIVE_DIR, old_archive_dir) if old_archive_dir
    end
  end

  def assert_remote_agent_payload_distinguishes_running_history_from_never_run
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      running = HQ::ManagedAgent.new(
        key: "running-history-payload",
        name: "Running history payload",
        project_key: "demo",
        template_key: "custom",
        workspace: workspace,
        prompt: "Prompt",
        total_run_count: 2,
        runs: [HQ::ManagedAgent::AgentRun.new(status: "running", run_id: "current-run-2")]
      )
      running.define_singleton_method(:running?) { true }
      never_run = HQ::ManagedAgent.new(
        key: "never-run-payload",
        name: "Never run payload",
        project_key: "demo",
        template_key: "custom",
        workspace: workspace,
        prompt: "Prompt"
      )

      assert(service.send(:agent_payload, running)[:summary] == "Run in progress",
             "expected Remote UI payload to show a running summary for recorded history")
      assert(service.send(:agent_payload, running)[:current_run_id] == "current-run-2",
             "expected Remote UI payload to expose the current run boundary")
      assert(service.send(:agent_payload, never_run)[:summary] == "No runs yet",
             "expected Remote UI payload to preserve the never-run empty state")
    end
  end

  def assert_remote_inquiry_payload_has_stable_id_and_guarded_answer
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      created = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Remote Agent",
        "prompt" => "Work remotely.",
        "agent" => "codex"
      )
      agent = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
      started_at = Time.parse("2026-05-13 21:00:00 +0700")
      finished_at = started_at + 30
      inquiry = {
        "message" => "What should the agent do next?",
        "fields" => [
          {
            "key" => "next_step",
            "label" => "Next step",
            "description" => "Short instruction for the agent.",
            "input_type" => "textarea",
            "required" => true,
            "options" => nil
          }
        ]
      }
      run = HQ::ManagedAgent::AgentRun.new(
        started_at: started_at,
        finished_at: finished_at,
        status: "input_required",
        log_path: agent.raw_log_path
      )
      agent.runs << run
      agent.structured_result = {
        "status" => "input_required",
        "summary" => "Needs an answer.",
        "inquiry" => inquiry
      }
      inquiry_id = agent.send(:inquiry_identity, inquiry, run: run)
      HQ::AgentMemory.new(agent).append_inquiry_request!(inquiry, created_at: finished_at, inquiry_id: inquiry_id)
      HQ::AgentStore.new(registry.projects).save([agent])

      payload = service.agent(created[:key])
      exposed = payload[:latest_inquiry]
      assert(exposed["id"] == inquiry_id, "expected Remote inquiry payload to expose the current inquiry id")
      assert(exposed["run_count"] == 1, "expected inquiry payload to include run context")

      begin
        service.answer_inquiry(created[:key], "stale-inquiry", "answer" => "{\"next_step\":\"ship\"}")
        raise "expected stale inquiry answer to fail"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409, "expected stale inquiry answer to return conflict")
      end

      result = service.answer_inquiry(
        created[:key],
        inquiry_id,
        "answer" => JSON.pretty_generate("next_step" => "Continue with the current session."),
        "feedback" => "Prefer the smallest safe change.",
        "start" => false
      )
      assert(result[:conversation].any? { |message| message[:role] == "user" && message[:content].include?("current session") },
             "expected accepted inquiry answer to be recorded as a user message")
      inquiry_reply = result[:conversation].find do |message|
        message[:role] == "user" && message.dig(:metadata, "inquiry_response")
      end
      assert(inquiry_reply, "expected accepted inquiry answer to be marked as an inquiry response")
      parsed_inquiry_reply = JSON.parse(inquiry_reply[:content])
      assert(parsed_inquiry_reply["user_feedback"] == "Prefer the smallest safe change.",
             "expected inquiry feedback to be embedded in the structured conversation answer")
      feedback_reply = result[:conversation].find do |message|
        message[:role] == "user" && message.dig(:metadata, "inquiry_feedback")
      end
      assert(feedback_reply.nil?, "expected embedded inquiry feedback not to create a duplicate conversation message")
      assert(result[:agent][:latest_inquiry].nil?, "expected accepted inquiry answer to clear the pending inquiry")
      assert(!result[:agent][:awaiting_input],
             "expected an agent without a current inquiry not to advertise actionable awaiting input")
      response = HQ::AgentMemory.new(agent).events.reverse.find { |event| event["type"] == "inquiry_response" }
      assert(response.dig("metadata", "inquiry_id") == inquiry_id,
             "expected inquiry response memory to retain the answered inquiry id")
    end
  end

  def assert_remote_inquiry_dismiss_restore_and_retirement_lifecycle
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      client_a = HQ::RemoteService.new(registry: registry)
      client_b = HQ::RemoteService.new(registry: registry)
      created = client_a.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Inquiry Agent",
        "prompt" => "Ask before advancing.", "agent" => "codex"
      )
      agent = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
      inquiry = {
        "message" => "Choose the next step",
        "fields" => [{ "key" => "next_step", "label" => "Next step", "input_type" => "text", "required" => true }]
      }
      run = HQ::ManagedAgent::AgentRun.new(
        started_at: Time.utc(2026, 8, 29, 1), finished_at: Time.utc(2026, 8, 29, 1, 1),
        status: "input_required", log_path: agent.raw_log_path
      )
      agent.runs << run
      agent.structured_result = { "status" => "input_required", "summary" => "Needs input", "inquiry" => inquiry }
      inquiry_id = agent.send(:inquiry_identity, inquiry, run: run)
      memory = HQ::AgentMemory.new(agent)
      memory.append_assistant_message!("I need one decision before continuing.")
      memory.append_inquiry_request!(inquiry, created_at: run.finished_at, inquiry_id: inquiry_id)
      HQ::AgentStore.new(registry.projects).save([agent])

      active = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
      active.enqueue_prompt!(prompt: "Queued while inquiry is active")
      assert(!active.prompt_queue_dispatchable?, "expected an active inquiry to block queued prompt dispatch")
      history_before = client_a.conversation(created[:key])

      race_results = Queue.new
      [client_a, client_b].map do |client|
        Thread.new do
          begin
            client.dismiss_inquiry(created[:key], inquiry_id)
            race_results << :dismissed
          rescue HQ::RemoteServer::Error => e
            race_results << [e.status, e.message]
          end
        end
      end.each(&:join)
      outcomes = 2.times.map { race_results.pop }
      assert(outcomes.count(:dismissed) == 1 && outcomes.count { |outcome| outcome.is_a?(Array) && outcome.first == 409 } == 1,
             "expected concurrent dismissals to accept exactly one current-state transition: #{outcomes.inspect}")

      reloaded = client_b.agent(created[:key])
      assert(reloaded[:latest_inquiry].nil?, "expected dismissal to hide the active inquiry")
      assert(reloaded.dig(:suspended_inquiry, "id") == inquiry_id,
             "expected another client to reload the same restorable inquiry")
      suspended = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
      suspended.enqueue_prompt!(prompt: "Queued while inquiry is suspended")
      assert(!suspended.prompt_queue_dispatchable?, "expected a suspended inquiry to block queued prompt dispatch")
      assert(client_b.conversation(created[:key]) == history_before,
             "expected dismissal to preserve conversation history exactly")

      restored_route = HQ::RemoteServer.new.send(
        :route, client_b, "POST", "/agents/#{created[:key]}/inquiries/#{inquiry_id}/restore", {}, nil
      )
      assert(restored_route.dig(:body, :agent, :latest_inquiry, "id") == inquiry_id,
             "expected the restore API route to reactivate the same inquiry")
      assert(restored_route.dig(:body, :agent, :suspended_inquiry).nil?,
             "expected restore to clear the restorable payload")

      dismissed_route = HQ::RemoteServer.new.send(
        :route, client_a, "POST", "/agents/#{created[:key]}/inquiries/#{inquiry_id}/dismiss", {}, nil
      )
      assert(dismissed_route.dig(:body, :agent, :suspended_inquiry, "id") == inquiry_id,
             "expected the dismiss API route to persist restorable state")

      [nil, "another-inquiry"].each do |retire_id|
        begin
          attrs = { "prompt" => "Advance without answering", "start" => false }
          attrs["retire_inquiry_id"] = retire_id if retire_id
          client_b.submit_prompt(created[:key], attrs)
          raise "expected an unintended suspended inquiry retirement to fail"
        rescue HQ::RemoteServer::Error => e
          assert(e.status == 409, "expected stale ordinary prompt context to return conflict")
        end
      end

      retired = client_b.submit_prompt(
        created[:key],
        "prompt" => "Advance with the ordinary prompt",
        "retire_inquiry_id" => inquiry_id,
        "start" => false
      )
      assert(retired[:agent][:latest_inquiry].nil? && retired[:agent][:suspended_inquiry].nil?,
             "expected the intended ordinary prompt to retire the suspended inquiry")
      assert(retired[:conversation].first(history_before.length) == history_before,
             "expected retirement to preserve existing conversation history")
      assert(retired[:conversation].last[:content] == "Advance with the ordinary prompt",
             "expected retirement to append the ordinary prompt normally")

      after_reload = HQ::RemoteService.new(registry: registry).agent(created[:key])
      assert(after_reload[:latest_inquiry].nil? && after_reload[:suspended_inquiry].nil?,
             "expected retired inquiry state to remain retired after reload")
      events = HQ::AgentMemory.new(
        HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
      ).events
      retired_event = events.reverse.find { |event| event["type"] == "inquiry_retired" }
      assert(retired_event.dig("metadata", "inquiry_id") == inquiry_id,
             "expected retirement to record only the intended suspended inquiry id")

      begin
        client_a.restore_inquiry(created[:key], inquiry_id)
        raise "expected retired inquiry restore to fail"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409, "expected retired inquiry restore to be rejected")
      end
    end
  end

  def assert_json_attachment_download_preserves_raw_bytes
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      created = service.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Attachment Agent",
        "prompt" => "Verify attachments.", "agent" => "codex"
      )
      agent = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
      attachments_dir = File.join(workspace, "attachments")
      FileUtils.mkdir_p(attachments_dir)
      json_bytes = JSON.generate(
        "message" => "A \"quoted\" value at C:\\temp\\source",
        "unicode" => "snow 雪 and snowman ☃",
        "records" => [{ "items" => [1, { "nested" => ["array", { "object" => true }] }] }]
      ) + "\n"
      files = {
        "structured-report.json" => [json_bytes, "application/json"],
        "notes.txt" => ["plain text\\with\\slashes\n", "text/plain"],
        "records.csv" => ["name,quote\nAda,\"hello\"\n", "text/csv"],
        "archive.zip" => ["PK\x03\x04raw\\zip\x00bytes".b, "application/zip"],
        "image.png" => ["\x89PNG\r\n\x1A\nraw-image".b, "image/png"]
      }
      memory = HQ::AgentMemory.new(agent)
      files.each do |filename, (bytes, mime_type)|
        path = File.join(attachments_dir, filename)
        File.binwrite(path, bytes)
        memory.append_attachment!(
          { "kind" => "document", "title" => filename, "url" => path, "mime_type" => mime_type },
          created_at: Time.now
        )
      end

      server = HQ::RemoteServer.new(logger: Logger.new(StringIO.new), output: StringIO.new)
      files.each do |filename, (source_bytes, mime_type)|
        attachment = service.agent(created[:key])[:attachments].find { |item| item["title"] == filename }
        response = server.send(:route, service, "GET", "/attachments/#{attachment["id"]}/blob", {}, nil)
        wire = StringIO.new
        assert(response[:raw_body], "expected #{filename} blob route to mark its body as raw")
        server.send(:write_http, wire, response[:status], response[:body], content_type: response[:content_type],
                    headers: response[:headers], raw_body: response[:raw_body])
        headers, downloaded = wire.string.b.split("\r\n\r\n".b, 2)

        assert(response[:content_type] == mime_type, "expected #{filename} content type to be preserved")
        assert(downloaded == source_bytes.b, "expected #{filename} download bytes to match its source")
        assert(downloaded.bytesize == source_bytes.bytesize, "expected #{filename} download length to match its source")
        assert(Digest::SHA256.hexdigest(downloaded) == Digest::SHA256.hexdigest(source_bytes),
               "expected #{filename} download checksum to match its source")
        assert(headers.include?("Content-Length: #{source_bytes.bytesize}"),
               "expected #{filename} response length header to match its source")
      end

      json_attachment = service.agent(created[:key])[:attachments].find { |item| item["title"] == "structured-report.json" }
      json_response = service.attachment_blob(json_attachment["id"])
      assert(json_response.dig(:headers, "Content-Disposition").include?('filename="structured-report.json"'),
             "expected JSON download filename to be safely preserved")
      assert(json_response[:body].getbyte(0) == json_bytes.getbyte(0), "expected JSON download to retain its first byte")
      parsed = JSON.parse(json_response[:body])
      assert(parsed.is_a?(Hash) && parsed.dig("records", 0, "items", 1, "nested", 1, "object"),
             "expected JSON download to retain its object structure")
      assert(parsed["message"].include?("\\temp\\source") && parsed["unicode"].include?("☃"),
             "expected JSON download to retain quotes, backslashes, and Unicode")
    end
  end

  def assert_attachment_download_uses_original_filename
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      created = service.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Filename Agent",
        "prompt" => "Verify filenames.", "agent" => "codex"
      )

      result = service.submit_prompt(
        created[:key],
        "prompt" => "Store these files.",
        "attachments" => [
          {
            "filename" => "../../映像:final?.mp4",
            "title" => "Factorio Space Age",
            "mime_type" => "video/mp4",
            "content_base64" => Base64.strict_encode64("first")
          },
          {
            "filename" => "../../映像:final?.mp4",
            "title" => "Second display title",
            "mime_type" => "video/mp4",
            "content_base64" => Base64.strict_encode64("second")
          }
        ]
      )
      uploads = result[:agent][:attachments].select { |item| item["source"] == "remote_upload" }
      assert(uploads.map { |item| item["title"] }.sort == ["Factorio Space Age", "Second display title"],
             "expected display titles to stay independent from download filenames")
      assert(uploads.map { |item| item["filename"] }.uniq == ["映像_final_.mp4"],
             "expected uploaded filenames to keep Unicode while removing traversal and invalid characters")
      assert(uploads.map { |item| item["id"] }.uniq.length == 2,
             "expected duplicate original filenames to remain separate attachments")
      agent = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
      persisted = JSON.parse(File.read(agent.attachments_path)).fetch("attachments")
      assert(persisted.count { |item| item["filename"] == "映像_final_.mp4" } == 2,
             "expected original filenames to persist with duplicate uploads")

      upload = uploads.find { |item| item["title"] == "Factorio Space Age" }
      blob = service.attachment_blob(upload.fetch("id"))
      disposition = blob.dig(:headers, "Content-Disposition")
      assert(disposition.include?('filename="___final_.mp4"'),
             "expected a safe ASCII Content-Disposition fallback")
      assert(disposition.include?("filename*=UTF-8''%E6%98%A0%E5%83%8F_final_.mp4"),
             "expected Content-Disposition to preserve the UTF-8 original filename")
      assert(!disposition.include?("Factorio") && !disposition.include?("../"),
             "expected Content-Disposition not to use the display title or unsafe path segments")

      old_path = File.join(workspace, "exports", "out.mp4")
      FileUtils.mkdir_p(File.dirname(old_path))
      File.binwrite(old_path, "legacy")
      HQ::AgentMemory.new(agent).append_attachment!(
        { "type" => "file", "title" => "Human readable title", "path" => old_path },
        created_at: Time.parse("2026-10-04 12:00:00")
      )
      old_records = JSON.parse(File.read(agent.attachments_path))
      old_records.fetch("attachments").find { |item| item["title"] == "Human readable title" }.delete("filename")
      File.write(agent.attachments_path, JSON.pretty_generate(old_records))
      legacy = service.agent(created[:key])[:attachments].find { |item| item["title"] == "Human readable title" }
      assert(legacy["filename"] == "out.mp4",
             "expected old attachment records to fall back to the source path basename")
      assert(service.attachment_blob(legacy.fetch("id")).dig(:headers, "Content-Disposition").include?('filename="out.mp4"'),
             "expected old attachments to download with their source filename")
    end
  end

  def assert_agent_list_reads_skip_lifecycle_lock
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      store = HQ::AgentStore.new(registry.projects)
      agent = HQ::ManagedAgent.new(key: "list-read", name: "Read", project_key: "web",
                                   template_key: "custom", workspace: workspace, prompt: "Work.")
      retired = HQ::ManagedAgent.from_hash(agent.to_hash.merge("key" => "retired-list-read"))
      store.save([agent, retired])
      restored = JSON.parse(File.read(HQ::AGENTS_FILE))
      service = HQ::RemoteService.new(registry: registry, web_push_notifier: RecordingPushNotifier.new)
      assert(service.agents.length == 2, "expected both active records before archive")
      store.archive_agent!(retired.key, root: File.join(dir, "archive"))
      assert(service.agents.map { |item| item[:key] } == [agent.key], "warm list retained archived record")
      archived = agent.to_hash.merge("key" => "archived-list-read", "archived" => true)
      completed = agent.to_hash.merge("key" => "completed-list-read", "started_at" => Time.now.iso8601,
                                      "last_exit_code" => 0, "structured_result" => { "status" => "success" })
      HQ::FileStore.write_json(HQ::AGENTS_FILE, restored + [archived, completed])
      service.instance_variable_get(:@agent_store).define_singleton_method(:load_with_poll_events) do |**|
        raise "list read entered lifecycle maintenance"
      end
      files = lambda do
        Dir.glob(File.join(dir, "**", "*"), File::FNM_DOTMATCH).select { |path| File.file?(path) }
           .to_h { |path| [path, [File.binread(path), File.stat(path).mtime]] }
      end
      before = files.call
      locked = Queue.new
      release = Queue.new
      holder = Thread.new do
        store.send(:with_exclusive_lock) { locked << true; release.pop }
      end
      locked.pop
      begin
        reader = Thread.new { service.agents }
        assert(reader.join(1), "agent list waited for the lifecycle lock")
        payload = reader.value.to_h { |item| [item[:key], item] }
        assert(payload.keys.sort == ["completed-list-read", "list-read"], "list exposed archived or retired records")
        assert(payload[agent.key][:status] == "idle" && payload["completed-list-read"][:status] == "succeeded",
               "snapshot changed stored statuses")
        assert(files.call == before, "list read created or changed store files")
      ensure
        release << true
        holder.join
        reader&.join
      end
    end
  end

  def assert_attachment_reads_skip_lifecycle_lock
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      agent = HQ::ManagedAgent.new(key: "attachment-read", name: "Read", project_key: "web",
                                   template_key: "custom", workspace: workspace, prompt: "Work.")
      store = HQ::AgentStore.new(registry.projects)
      store.save([agent])
      path = File.join(workspace, "report.md")
      File.write(path, "# First generation\n")
      HQ::AgentMemory.new(agent).append_attachment!({ "id" => "report-attachment", "type" => "file", "path" => path, "title" => "Report" })
      service = HQ::RemoteService.new(registry: registry, web_push_notifier: RecordingPushNotifier.new,
                                      agent_list_cache: HQ::AgentListCache.new(max_age: 60))
      locked = Queue.new
      release = Queue.new
      holder = Thread.new do
        store.send(:with_exclusive_lock) { locked << true; release.pop }
      end
      locked.pop
      begin
        reader = Thread.new { service.attachment("report-attachment") }
        assert(reader.join(1), "attachment GET waited for the lifecycle lock")
        assert(reader.value["content"] == "# First generation\n", "expected fresh Markdown")
        service.instance_variable_get(:@agent_store).define_singleton_method(:load_with_poll_events) do |**|
          raise "attachment read entered lifecycle maintenance"
        end
        File.write(path, "# Changed generation\n")
        assert(service.attachment("report-attachment")["content"] == "# Changed generation\n", "read cached stale file content")
        assert(service.attachment_blob("report-attachment")[:body] == File.binread(path), "download used stale content")
        File.write(path, "x" * (HQ::RemoteService::ATTACHMENT_CONTENT_LIMIT + 1))
        large = service.attachment("report-attachment")
        assert(large["content_truncated"] && large["content"].bytesize == HQ::RemoteService::ATTACHMENT_CONTENT_LIMIT,
               "read changed the preview limit")
        File.delete(path)
        begin
          missing = service.attachment("report-attachment")
          assert(missing["content_error"], "missing file lost its error")
        rescue HQ::RemoteService::Error => error
          assert(error.status == 404, "missing file must return 404")
        end
        File.binwrite(path, "binary\x00content")
        assert(service.attachment("report-attachment")["format"] == "binary", "binary Markdown name was rendered as text")
        assert(service.attachment_blob("report-attachment")[:body] == "binary\x00content", "binary bytes changed")
        HQ::AgentMemory.new(agent).append_attachment!({ "id" => "new-attachment", "type" => "file", "path" => path, "title" => "New" })
        assert(service.attachment("new-attachment")["id"] == "new-attachment", "snapshot hid a newly added attachment")
        project = service.instance_variable_get(:@projects).first
        project.define_singleton_method(:hidden?) { true }
        begin
          service.attachment("report-attachment")
          raise "hidden project attachment remained visible"
        rescue HQ::RemoteService::Error => error
          assert(error.status == 404, "hidden attachment must return 404")
        ensure
          project.singleton_class.remove_method(:hidden?)
        end
        HQ::FileStore.write_json(HQ::AGENTS_FILE, [])
        begin
          service.attachment("report-attachment")
          raise "removed agent attachment remained visible"
        rescue HQ::RemoteService::Error => error
          assert(error.status == 404, "removed attachment must return 404")
        end
      ensure
        release << true
        holder.join
        reader&.join
      end
    end
  end

  def assert_attachment_reads_exclude_restored_retired_owner
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      agent = HQ::ManagedAgent.new(key: "retired-owner", name: "Retired", project_key: "web",
                                   template_key: "custom", workspace: workspace, prompt: "Work.")
      store = HQ::AgentStore.new(registry.projects)
      store.save([agent])
      path = File.join(workspace, "retired.md")
      File.write(path, "# Retired\n")
      HQ::AgentMemory.new(agent).append_attachment!({ "id" => "retired-attachment", "type" => "file", "path" => path, "title" => "Retired" })
      saved_record = JSON.parse(File.read(HQ::AGENTS_FILE))
      saved_attachments = File.binread(agent.attachments_path)
      service = HQ::RemoteService.new(registry: registry, web_push_notifier: RecordingPushNotifier.new,
                                      agent_list_cache: HQ::AgentListCache.new(max_age: 60))
      assert(service.attachment("retired-attachment")["id"] == "retired-attachment", "expected active owner attachment")

      # Warm snapshot first, then archive: the ledger change alone must invalidate it.
      store.archive_agent!(agent.key, root: File.join(dir, "archive"))
      %w[attachment attachment_blob].each do |reader|
        begin
          service.public_send(reader, "retired-attachment")
          raise "#{reader} served an archived owner"
        rescue HQ::RemoteService::Error => error
          assert(error.status == 404, "archived owner #{reader} must return 404")
        end
      end

      # Restore the retired primary record; the ledger still retires the key.
      FileUtils.mkdir_p(File.dirname(agent.attachments_path))
      File.binwrite(agent.attachments_path, saved_attachments)
      HQ::FileStore.write_json(HQ::AGENTS_FILE, saved_record)
      service.send(:read_all_agents)
      stat_before = File.stat(HQ::AGENTS_FILE)
      %w[attachment attachment_blob].each do |reader|
        begin
          service.public_send(reader, "retired-attachment")
          raise "#{reader} served a restored retired owner"
        rescue HQ::RemoteService::Error => error
          assert(error.status == 404, "restored retired owner #{reader} must return 404")
        end
      end
      assert(File.stat(HQ::AGENTS_FILE).mtime == stat_before.mtime && JSON.parse(File.read(HQ::AGENTS_FILE)) == saved_record,
             "attachment read must not write the store")
    end
  end

  def assert_remote_agent_payload_includes_attachments
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      created = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Remote Agent",
        "prompt" => "Work remotely.",
        "agent" => "codex"
      )
      agent = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
      memory = HQ::AgentMemory.new(agent)
      FileUtils.mkdir_p(File.join(workspace, "docs"))
      FileUtils.mkdir_p(File.join(workspace, "assets"))
      release_path = File.join(workspace, "docs/release.txt")
      File.write(release_path, "Plain release checklist\n")
      File.write(File.join(workspace, "docs/notes.md"), "# Notes\n\n- Check attachment viewer\n")
      File.write(File.join(workspace, "assets/lesson.css"), "body { color: rgb(12, 34, 56); }\n")
      File.write(File.join(workspace, "assets/lesson.js"), "document.body.dataset.lessonReady = 'true';\n")
      File.write(File.join(workspace, "docs/private.txt"), "not a preview asset\n")
      File.write(
        File.join(workspace, "docs/lesson.html"),
        <<~HTML
          <!doctype html>
          <html>
            <head>
              <title>Tycho lesson</title>
              <link rel="stylesheet" href="../assets/lesson.css">
              <script src="../assets/lesson.js"></script>
            </head>
            <body>
              <h1>Interactive lesson</h1>
              <img src="private.txt" alt="">
            </body>
          </html>
        HTML
      )
      file_uri_notes_path = File.join(workspace, "docs/file-uri-notes.md")
      File.write(file_uri_notes_path, "# File URI Notes\n\n- Render this from a file URL\n")
      ruby_path = File.join(workspace, "scripts/runner.rb")
      js_path = File.join(workspace, "web/app.js")
      extensionless_path = File.join(workspace, "docs/README")
      binary_text_path = File.join(workspace, "docs/payload.txt")
      FileUtils.mkdir_p(File.dirname(ruby_path))
      FileUtils.mkdir_p(File.dirname(js_path))
      File.write(ruby_path, "puts \"plain Ruby attachment\"\n")
      File.write(js_path, "console.log(\"plain JavaScript attachment\");\n")
      File.write(extensionless_path, "Plain extensionless attachment\n")
      File.binwrite(binary_text_path, "\x00\x01tycho-binary-payload".b)
      image_path = File.join(workspace, "tmp/screenshot.png")
      image_bytes = Base64.decode64(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/p9sAAAAASUVORK5CYII="
      )
      FileUtils.mkdir_p(File.dirname(image_path))
      File.binwrite(image_path, image_bytes)
      memory.append_attachment!(
        {
          "kind" => "link",
          "title" => "Implementation PR",
          "url" => "https://github.com/example/web/pull/123",
          "description" => "Generated implementation PR."
        },
        created_at: Time.parse("2026-04-05 17:57:00")
      )
      memory.append_attachment!(
        {
          "kind" => "document",
          "title" => "Release checklist",
          "url" => File.join(workspace, "docs/release.txt")
        },
        created_at: Time.parse("2026-04-05 17:58:00")
      )
      memory.append_attachment!(
        {
          "kind" => "document",
          "title" => "Markdown notes",
          "url" => File.join(workspace, "docs/notes.md")
        },
        created_at: Time.parse("2026-04-05 17:58:30")
      )
      memory.append_attachment!(
        {
          "kind" => "document",
          "title" => "File URI notes",
          "url" => "file://#{file_uri_notes_path}"
        },
        created_at: Time.parse("2026-04-05 17:58:45")
      )
      memory.append_attachment!(
        {
          "kind" => "document",
          "title" => "HTML lesson",
          "url" => File.join(workspace, "docs/lesson.html")
        },
        created_at: Time.parse("2026-04-05 17:58:50")
      )
      memory.append_attachment!(
        {
          "kind" => "image",
          "title" => "UI screenshot",
          "url" => image_path
        },
        created_at: Time.parse("2026-04-05 17:59:00")
      )
      memory.append_attachment!(
        {
          "kind" => "document",
          "title" => "Ruby runner",
          "url" => ruby_path
        },
        created_at: Time.parse("2026-04-05 17:59:10")
      )
      memory.append_attachment!(
        {
          "kind" => "document",
          "title" => "JavaScript app",
          "url" => js_path
        },
        created_at: Time.parse("2026-04-05 17:59:15")
      )
      memory.append_attachment!(
        {
          "kind" => "document",
          "title" => "Extensionless notes",
          "url" => extensionless_path
        },
        created_at: Time.parse("2026-04-05 17:59:20")
      )
      memory.append_attachment!(
        {
          "kind" => "document",
          "title" => "Binary text name",
          "url" => binary_text_path
        },
        created_at: Time.parse("2026-04-05 17:59:30")
      )

      payload = service.agent(created[:key])
      attachments = payload[:attachments]
      assert(attachments.map { |item| item["title"] } == [
        "Binary text name",
        "Extensionless notes",
        "JavaScript app",
        "Ruby runner",
        "UI screenshot",
        "HTML lesson",
        "File URI notes",
        "Markdown notes",
        "Release checklist",
        "Implementation PR"
      ], "expected Remote agent payload to expose newest attachments first")
      assert(attachments.map { |item| item["type"] } == %w[file file file file file file file file file link],
             "expected Remote agent payload to expose normalized file/link attachments")
      assert(attachments.all? { |item| item["id"].to_s.length == 20 },
             "expected Remote agent payload to expose stable attachment IDs")
      assert(attachments.map { |item| item["title"] }.include?("Implementation PR"),
             "expected Remote agent payload to include attachment titles")
      assert(attachments.find { |item| item["title"] == "Release checklist" }["path"] == File.join(workspace, "docs/release.txt"),
             "expected local attachments to expose normalized paths")
      assert(!attachments.find { |item| item["title"] == "File URI notes" }.key?("url"),
             "expected file:// attachments to normalize away from URL")
      assert(attachments.find { |item| item["title"] == "Implementation PR" }["description"] == "Generated implementation PR.",
             "expected Remote agent payload to include attachment descriptions")
      list_payload = service.agents.find { |item| item[:key] == created[:key] }
      assert(list_payload[:attachments].length == 10,
             "expected Remote agents list payload to include attachments for detail rendering")
      assert(!list_payload[:updated_at].to_s.empty?,
             "expected Remote agents list payload to expose last update time for compact list metadata")
      ruby_attachment = service.attachment(attachments.find { |item| item["title"] == "Ruby runner" }["id"])
      assert(ruby_attachment["format"] == "text", "expected Ruby source attachments to render as plain text")
      assert(ruby_attachment["content"].include?("plain Ruby attachment"),
             "expected Ruby source attachment viewer content")
      js_attachment = service.attachment(attachments.find { |item| item["title"] == "JavaScript app" }["id"])
      assert(js_attachment["format"] == "text", "expected JavaScript source attachments to render as plain text")
      assert(js_attachment["content"].include?("plain JavaScript attachment"),
             "expected JavaScript source attachment viewer content")
      extensionless_attachment = service.attachment(attachments.find { |item| item["title"] == "Extensionless notes" }["id"])
      assert(extensionless_attachment["format"] == "text",
             "expected extensionless plain text attachments to render as plain text")
      assert(extensionless_attachment["content"].include?("Plain extensionless attachment"),
             "expected extensionless plain text attachment viewer content")
      binary_text_attachment = service.attachment(attachments.find { |item| item["title"] == "Binary text name" }["id"])
      assert(binary_text_attachment["format"] == "binary",
             "expected binary attachments to stay download-only even with a text extension")
      assert(!binary_text_attachment.key?("content"),
             "expected binary attachments not to expose preview content")
      plain_attachment = service.attachment(attachments.find { |item| item["title"] == "Release checklist" }["id"])
      assert(plain_attachment["format"] == "text", "expected txt documents to render as plain text")
      assert(plain_attachment["content"].include?("Plain release checklist"),
             "expected plain text attachment viewer content")
      assert(!plain_attachment["content_mtime"].to_s.empty?,
             "expected file attachments to expose source freshness metadata")
      FileUtils.touch(release_path, mtime: Time.now + 120)
      newer_plain = service.agent(created[:key])[:attachments].find { |item| item["id"] == plain_attachment["id"] }
      assert(newer_plain["content_mtime"] != plain_attachment["content_mtime"],
             "expected agent attachment payloads to show when source files are newer than cached previews")
      original_release_content = File.read(release_path)
      File.write(release_path, "Updated release checklist\n")
      refreshed_plain = service.attachment(plain_attachment["id"])
      assert(refreshed_plain["content"].include?("Updated release checklist"),
             "expected a refreshed attachment payload to re-read content from its source path")
      File.write(release_path, original_release_content)
      markdown_attachment = service.attachment(attachments.find { |item| item["title"] == "Markdown notes" }["id"])
      assert(markdown_attachment["format"] == "markdown", "expected markdown documents to be marked for markdown rendering")
      assert(markdown_attachment["content"].include?("# Notes"), "expected markdown attachment content")
      file_uri_attachment = service.attachment(attachments.find { |item| item["title"] == "File URI notes" }["id"])
      assert(file_uri_attachment["format"] == "markdown",
             "expected file URI markdown documents to be marked for markdown rendering")
      assert(file_uri_attachment["content"].include?("# File URI Notes"),
             "expected file URI markdown attachment content")
      html_attachment = service.attachment(attachments.find { |item| item["title"] == "HTML lesson" }["id"])
      assert(html_attachment["format"] == "html", "expected HTML documents to be marked for sandboxed HTML rendering")
      assert(html_attachment["content"].include?("<h1>Interactive lesson</h1>"),
             "expected HTML attachment content")
      assert(html_attachment.dig("preview_assets", "../assets/lesson.css").start_with?("data:text/css;base64,"),
             "expected referenced workspace CSS to be packaged for the sandboxed preview")
      assert(html_attachment.dig("preview_assets", "../assets/lesson.js").start_with?("data:application/javascript;base64,"),
             "expected referenced workspace JavaScript to be packaged for the sandboxed preview")
      assert(!html_attachment.fetch("preview_assets").key?("private.txt"),
             "expected non-web workspace files to stay outside the HTML preview package")
      html_path = File.join(workspace, "docs/lesson.html")
      File.binwrite(html_path, "<html>" + (" " * (300_000 - 13)) + "</html>")
      html_attachment = service.attachment(attachments.find { |item| item["title"] == "HTML lesson" }["id"])
      assert(html_attachment["content"].bytesize == 300_000 && !html_attachment["content_truncated"],
             "expected HTML above the previous 250 KB boundary to preview")
      File.binwrite(html_path, "<html>" + (" " * (HQ::RemoteService::HTML_ATTACHMENT_CONTENT_LIMIT - 13)) + "</html>")
      html_attachment = service.attachment(attachments.find { |item| item["title"] == "HTML lesson" }["id"])
      assert(html_attachment["content"].bytesize == 5_000_000 && !html_attachment["content_truncated"],
             "expected HTML at the inclusive 5,000,000-byte boundary to preview")
      assert(html_attachment.key?("preview_assets"), "expected in-bound HTML to retain isolated preview asset packaging")
      File.binwrite(html_path, "<html>" + (" " * (HQ::RemoteService::HTML_ATTACHMENT_CONTENT_LIMIT - 12)) + "</html>")
      html_attachment = service.attachment(attachments.find { |item| item["title"] == "HTML lesson" }["id"])
      assert(html_attachment["content"].bytesize == 5_000_000 && html_attachment["content_truncated"],
             "expected HTML above 5,000,000 bytes to return a truncated fallback payload")
      assert(!html_attachment.key?("preview_assets"), "oversized HTML must not package preview assets")
      link_attachment = service.attachment(attachments.find { |item| item["title"] == "Implementation PR" }["id"])
      assert(!link_attachment.key?("content"), "expected link attachments to skip local file content")
      image_attachment = service.attachment(attachments.find { |item| item["title"] == "UI screenshot" }["id"])
      assert(image_attachment["format"] == "image", "expected image attachments to be marked as images")
      assert(image_attachment["blob_path"].end_with?("/blob"), "expected image attachments to expose a blob route")
      image_blob = service.attachment_blob(image_attachment["id"])
      assert(image_blob[:content_type] == "image/png", "expected image blob route to preserve image MIME type")
      assert(image_blob.dig(:headers, "Content-Disposition").include?('filename="screenshot.png"'),
             "expected image blob route to expose a download filename")
      assert(image_blob.dig(:headers, "X-Content-Type-Options") == "nosniff",
             "expected image blob route to prevent MIME sniffing")
      assert(image_blob[:body].bytes.first(8) == image_bytes.bytes.first(8),
             "expected image blob route to stream the local image bytes")
      server = HQ::RemoteServer.new(logger: Logger.new(StringIO.new), output: StringIO.new)
      routed = server.send(:route, service, "GET", "/attachments/#{plain_attachment["id"]}", {}, nil)
      assert(routed.dig(:body, :attachment, "content").include?("Plain release checklist"),
             "expected attachment content to be reachable through the Remote API route")
      routed_blob = server.send(:route, service, "GET", "/attachments/#{image_attachment["id"]}/blob", {}, nil)
      assert(routed_blob[:content_type] == "image/png",
             "expected image blobs to be reachable through the Remote API route")
      revision_before = payload[:revision].to_s
      FileUtils.touch(agent.attachments_path, mtime: Time.now + 60)
      revision_after = service.agent(created[:key])[:revision].to_s
      assert(revision_after != revision_before,
             "expected Remote agent revision to track attachment sidecar changes")
      deleted = server.send(:route, service, "DELETE", "/attachments/#{plain_attachment["id"]}", {}, nil)
      assert(deleted.dig(:body, :deleted), "expected attachment delete route to report deletion")
      remaining_titles = deleted.dig(:body, :agent, :attachments).map { |attachment| attachment["title"] }
      assert(!remaining_titles.include?("Release checklist"),
             "expected deleted attachments to disappear from the agent payload")
      begin
        service.attachment(plain_attachment["id"])
        raise "expected deleted attachment to be unavailable"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 404, "expected deleted attachment lookup to return not found")
      end
    end
  end

  def assert_remote_review_queue_comments
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      client = FakeGitHubDiffClient.new
      writes = []
      client.define_singleton_method(:post_json) do |path, body:|
        writes << [path, body]
        HQ::GitHubAPIClient::Response.new(body: { "id" => 1, "body" => body[:body] })
      end
      service = HQ::RemoteService.new(registry:, github_client: client)
      created = service.create_agent("project_key" => "web", "template_key" => "custom", "name" => "Review fixture", "prompt" => "Fixture", "agent" => "codex")
      service.add_agent_pull_request(created[:key], "url" => "https://github.com/example/web/pull/123", "catalog_revision" => 0)
      reference = service.agent_pull_requests(created[:key]).first
      server = HQ::RemoteServer.new
      path = "/agents/#{created[:key]}/pull-requests/#{reference["id"]}/comments"
      read = server.send(:route, service, "GET", path, {}, nil)
      assert(read[:body][:inline] == [] && read[:body][:discussion] == [], "expected separate GitHub sources")
      result = server.send(:route, service, "POST", path, { "kind" => "discussion", "body" => "Fixture only" }, nil)
      assert(result[:status] == 201 && result.dig(:body, :comment, "id") == 1, "expected explicit comment receipt")
      assert(writes.length == 1 && writes.first.first.end_with?("/issues/123/comments"), "expected only the explicit GitHub write")
      begin
        service.post_agent_pull_request_comment(created[:key], "unknown", "kind" => "discussion", "body" => "No")
        raise "unknown PR should fail"
      rescue HQ::RemoteService::Error => error
        assert(error.status == 404, "expected membership guard")
      end
      assert(writes.length == 1, "unknown membership must not write")
    end
  end

  def assert_remote_agent_pull_request_diff_payload
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(
        registry: registry,
        github_client: FakeUnavailableGitHubClient.new
      )
      assert(service.setup.dig(:github, :source) == "gh",
             "expected setup to expose the gh-backed PR diff readiness contract")
      server = HQ::RemoteServer.new
      created = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Remote Agent",
        "prompt" => "Work remotely.",
        "agent" => "codex"
      )
      agent = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
      memory = HQ::AgentMemory.new(agent)
      memory.append_attachment!(
        {
          "kind" => "pull_request",
          "title" => "Example PR",
          "url" => "https://github.com/example/web/pull/123",
          "description" => "Generated review."
        },
        created_at: Time.parse("2026-04-05 17:57:00")
      )
      memory.append_attachment!(
        {
          "kind" => "link",
          "title" => "Duplicate PR",
          "url" => "https://github.com/example/web/pull/123/files"
        },
        created_at: Time.parse("2026-04-05 17:58:00")
      )

      payload = service.agent_pull_requests(created[:key])
      assert(payload.length == 1, "expected duplicate PR URLs to collapse into one reference")
      reference = payload.first
      assert(reference["repository"] == "example/web", "expected GitHub repository to be parsed")
      assert(reference["number"] == 123, "expected GitHub PR number to be parsed")
      assert(reference["error"].nil?, "expected ordinary PR listing to avoid unavailable GitHub metadata")

      listing_route = server.send(:route, service, "GET", "/agents/#{created[:key]}/pull-requests", {}, nil)
      catalog_revision = listing_route.dig(:body, :catalog_revision)
      added = server.send(
        :route,
        service,
        "POST",
        "/agents/#{created[:key]}/pull-requests",
        { "url" => "https://github.com/example/other/pull/99", "catalog_revision" => catalog_revision },
        nil
      )
      manual_id = added.dig(:body, :pull_request_id)
      assert(added[:status] == 201 && added.dig(:body, :pull_requests).any? { |item| item["id"] == manual_id },
             "expected the Remote API to attach an exact manual GitHub PR target")
      begin
        service.add_agent_pull_request(
          created[:key],
          "url" => "https://github.com/example/third/pull/7",
          "catalog_revision" => catalog_revision
        )
        raise "expected stale PR catalog add to fail"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409, "expected concurrent PR catalog changes to return conflict")
      end
      begin
        service.add_agent_pull_request(
          created[:key],
          "url" => "https://github.com/example/other/pull/99?diff=split",
          "catalog_revision" => added.dig(:body, :catalog_revision)
        )
        raise "expected inexact PR target to fail"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 400, "expected inexact manual PR URLs to return bad request")
      end
      removed = server.send(
        :route,
        service,
        "DELETE",
        "/agents/#{created[:key]}/pull-requests/#{reference["id"]}",
        { "catalog_revision" => added.dig(:body, :catalog_revision) },
        nil
      )
      assert(removed.dig(:body, :removed) &&
             removed.dig(:body, :pull_requests).none? { |item| item["id"] == reference["id"] },
             "expected the Remote API to detach a PR from one agent")
      assert(agent.attachments.any? { |item| item["url"].to_s.include?("/pull/123") },
             "expected PR removal to preserve the source attachment")
      begin
        service.agent_pull_request_diff(created[:key], reference["id"])
        raise "expected removed PR references to be unavailable"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 404, "expected removed PR references to be authorization-scoped away")
      end

      service.add_agent_pull_request(
        created[:key],
        "url" => "https://github.com/example/web/pull/123",
        "catalog_revision" => removed.dig(:body, :catalog_revision)
      )
      metadata_refresh = service.refresh_agent_pull_request_metadata(created[:key])
      assert(metadata_refresh[:failed].length == 2,
             "expected explicit metadata refresh errors to cover detected and manual PR references without hiding either")
      assert(metadata_refresh[:catalog_revision].is_a?(Integer),
             "expected metadata refreshes to preserve the optimistic catalog revision contract")

      snapshot = {
        "id" => reference["id"],
        "agent_key" => created[:key],
        "provider" => "github",
        "repository" => "example/web",
        "number" => 123,
        "url" => "https://github.com/example/web/pull/123",
        "title" => "Origin PR title",
        "state" => "open",
        "draft" => true,
        "head_sha" => "abc1234",
        "base_sha" => "def5678",
        "fetched_at" => Time.now.iso8601,
        "diff_format" => HQ::PullRequestDiff::DIFF_FORMAT,
        "files" => [
          {
            "path" => "lib/example.rb",
            "status" => "modified",
            "binary" => false,
            "additions" => 1,
            "deletions" => 0,
            "hunks" => []
          }
        ],
        "file_count" => 1,
        "additions" => 1,
        "deletions" => 0,
        "truncated" => false
      }
      HQ::PullRequestDiff::Store.new.save(snapshot)

      listed_from_snapshot = service.agent_pull_requests(created[:key]).first
      assert(listed_from_snapshot["title"] == "Origin PR title" &&
             listed_from_snapshot["state"] == "open" && listed_from_snapshot["draft"] == true,
             "expected saved origin metadata to backfill the agent PR catalog and listing")
      assert(!listed_from_snapshot.fetch("snapshot").key?("fresh"),
             "expected snapshot-seeded metadata to leave remote freshness unknown")

      diff = service.agent_pull_request_diff(created[:key], reference["id"])
      assert(diff["files"].first["path"] == "lib/example.rb", "expected saved PR diff snapshot to be returned")

      routed = server.send(:route, service, "GET",
                           "/agents/#{created[:key]}/pull-requests/#{reference["id"]}/diff", {}, nil)
      assert(routed.dig(:body, :diff, "file_count") == 1, "expected PR diff route to return saved snapshots")
    end
  end

  def assert_agent_pull_request_listing_avoids_eager_metadata_requests
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      client = FakeGitHubDiffClient.new
      snapshot_store = CountingPullRequestDiffStore.new(File.join(dir, "diffs.json"))
      service = HQ::RemoteService.new(registry:, github_client: client, pull_request_diff_store: snapshot_store)
      created = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Many pull requests",
        "prompt" => "Review pull requests.",
        "agent" => "codex"
      )
      agent = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
      memory = HQ::AgentMemory.new(agent)
      3.times do |index|
        memory.append_attachment!(
          {
            "kind" => "link",
            "title" => "PR #{index + 1}",
            "url" => "https://github.com/example/web/pull/#{index + 1}"
          },
          created_at: Time.parse("2026-08-09 13:00:0#{index}")
        )
      end

      listed = service.agent_pull_requests(created[:key])
      metadata_requests = client.requests.count { |kind, path| kind == :get_json && path.include?("/pulls/") }

      assert(listed.length == 3, "expected every attached pull request to be listed")
      assert(metadata_requests.zero?,
             "expected ordinary PR listing to avoid one blocking GitHub metadata request per pull request")
      assert(snapshot_store.all_calls == 1,
             "expected ordinary PR listing to parse the shared diff snapshot store only once")

      server = HQ::RemoteServer.new
      response = server.send(
        :route,
        service,
        "POST",
        "/agents/#{created[:key]}/pull-requests/metadata/refresh",
        {},
        nil
      )
      refreshed = response[:body]
      metadata_requests = client.requests.count { |kind, path| kind == :get_json && path.include?("/pulls/") }
      assert(metadata_requests == 3, "expected explicit metadata refresh to request each pull request once")
      assert(refreshed[:pull_requests].all? { |item| item["title"] == "Shared PR" },
             "expected refreshed GitHub metadata to be returned from the persistent catalog")
      assert(refreshed[:pull_requests].all? { |item| item["metadata_refreshed_at"].to_s.length.positive? },
             "expected cached PR metadata to expose its refresh time")
      catalog = JSON.parse(File.read(agent.pull_request_catalog_path))
      assert(catalog.fetch("entries").length == 3,
             "expected newly discovered pull requests to be persisted in the agent-owned PR catalog")
      assert(!File.exist?(File.join(HQ::AGENT_LOGS_DIR, "pull_request_catalog.json")),
             "expected agent PR listing to avoid a shared cross-agent catalog")

      second_created = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Other pull requests",
        "prompt" => "Review another list.",
        "agent" => "codex"
      )
      second_agent = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == second_created[:key] }
      HQ::AgentMemory.new(second_agent).append_attachment!(
        {
          "kind" => "link",
          "title" => "Other PR",
          "url" => "https://github.com/other/repository/pull/99"
        },
        created_at: Time.parse("2026-08-09 13:01:00")
      )
      requests_before_second_list = client.requests.length
      second_list = service.agent_pull_requests(second_created[:key])
      second_catalog = JSON.parse(File.read(second_agent.pull_request_catalog_path))
      assert(second_list.length == 1 && client.requests.length == requests_before_second_list,
             "expected another agent's PR list to remain network-free")
      assert(second_agent.pull_request_catalog_path != agent.pull_request_catalog_path,
             "expected each agent to own a distinct PR catalog path")
      assert(second_catalog.fetch("entries").length == 1 && catalog.fetch("entries").length == 3,
             "expected one agent's PR discovery to stay isolated from every other catalog")

      restarted = HQ::RemoteService.new(registry:, github_client: FakeUnavailableGitHubClient.new)
      cached = restarted.agent_pull_requests(created[:key])
      assert(cached.length == 3 && cached.all? { |item| item["title"] == "Shared PR" },
             "expected PR references and metadata to survive a Remote server restart")

      catalog_paths = [
        agent.pull_request_catalog_path,
        "#{agent.pull_request_catalog_path}.bak",
        "#{agent.pull_request_catalog_path}.lock"
      ]
      archive = agent.archive_logs!(File.join(dir, "archive"))
      assert(catalog_paths.all? { |path| File.exist?(File.join(archive, File.basename(path))) },
             "expected agent archive to move the PR catalog, backup, and lock sidecars")
      assert(catalog_paths.none? { |path| File.exist?(path) },
             "expected agent archive to leave no active PR catalog sidecars behind")
    end
  end

  def assert_concurrent_pull_request_diff_refreshes_are_coalesced
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      client = BlockingGitHubDiffClient.new
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(
        registry:,
        github_client: client,
        pull_request_diff_store: HQ::PullRequestDiff::Store.new(File.join(dir, "diffs.json"))
      )
      agents = 2.times.map do |index|
        created = service.create_agent(
          "project_key" => "web",
          "template_key" => "custom",
          "name" => "Shared PR agent #{index + 1}",
          "prompt" => "Review the shared PR.",
          "agent" => "codex"
        )
        agent = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
        HQ::AgentMemory.new(agent).append_attachment!(
          {
            "kind" => "link",
            "title" => "Shared PR",
            "url" => "https://github.com/example/web/pull/123"
          },
          created_at: Time.parse("2026-08-09 13:02:0#{index}")
        )
        agent
      end
      references = agents.map { |agent| HQ::PullRequestDiff.references_for_agent(agent).fetch(0) }
      first = Thread.new { service.send(:refresh_pull_request_snapshot, references.fetch(0)) }
      client.metadata_started.pop
      second = Thread.new { service.send(:refresh_pull_request_snapshot, references.fetch(1)) }

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
      Thread.pass until second.status == "sleep" || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
      follower_waiting = second.status == "sleep"

      client.release!
      [first, second].each(&:value)

      assert(follower_waiting, "expected the second agent refresh to join the in-flight PR fetch")
      assert(client.metadata_requests == 1 && client.diff_requests == 1,
             "expected concurrent identical diff refreshes to share one metadata and diff fetch")
      catalogs = agents.map { |agent| JSON.parse(File.read(agent.pull_request_catalog_path)) }
      assert(catalogs.all? { |catalog| catalog.dig("entries", references.first.id, "metadata", "title") == "Shared PR" },
             "expected every coalesced caller to persist metadata in its own agent catalog")
    end
  end




  def assert_remote_prompt_accepts_pull_request_context
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      diff_store = HQ::PullRequestDiff::Store.new(File.join(dir, "composer-diffs.json"))
      service = HQ::RemoteService.new(registry:, github_client: FakeGitHubDiffClient.new,
                                      pull_request_diff_store: diff_store)
      created = service.create_agent("project_key" => "web", "template_key" => "custom", "name" => "Composer",
                                     "prompt" => "Work.", "agent" => "codex")
      agent = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
      HQ::AgentMemory.new(agent).append_attachment!(
        { "kind" => "link", "title" => "PR", "url" => "https://github.com/example/web/pull/123" }
      )
      HQ::AgentStore.new(registry.projects).save([agent])
      reference = HQ::PullRequestDiff.reference_from_url("https://github.com/example/web/pull/123")
      diff_store.save(
        "id" => reference.id, "snapshot_id" => "composer-snapshot", "provider" => "github",
        "repository" => "example/web", "number" => 123, "base_sha" => "base", "head_sha" => "head",
        "diff_format" => HQ::PullRequestDiff::DIFF_FORMAT,
        "files" => [{ "path" => "lib/example.rb", "hunks" => [{ "lines" => [
          { "kind" => "removed", "old_number" => 3, "content" => "old" },
          { "kind" => "added", "new_number" => 4, "content" => "new" }
        ] }] }]
      )

      result = service.submit_prompt(created[:key],
                                     "prompt" => "Explain this range.",
                                     "pull_request_contexts" => [{
                                       "pull_request_id" => reference.id,
                                       "snapshot_id" => "composer-snapshot",
                                       "comment" => "Explain why these two sides differ.",
                                       "lines" => [
                                         { "path" => "lib/example.rb", "hunk_index" => 0, "line_index" => 0 },
                                         { "path" => "lib/example.rb", "hunk_index" => 0, "line_index" => 1 }
                                       ]
                                     }])
      content = result[:conversation].last[:content]
      assert(content.start_with?("Explain this range.") && content.include?(HQ::PullRequestSelection::OPEN),
             "expected normal composer messages to include validated PR context")
      assert(content.include?('"path":"lib/example.rb"') && content.include?('"side":"left"') &&
             content.include?('"side":"right"') && content.include?('"old_number":3') &&
             content.include?('"new_number":4') &&
             content.include?("Comment on this range:\nExplain why these two sides differ."),
             "expected PR context to carry repository file, side, and line metadata")

      unlimited_contexts = 6.times.map do |index|
        {
          "pull_request_id" => reference.id,
          "snapshot_id" => "composer-snapshot",
          "comment" => "Comment section #{index + 1}.",
          "lines" => [{ "path" => "lib/example.rb", "hunk_index" => 0, "line_index" => index.even? ? 0 : 1 }]
        }
      end
      unlimited_result = service.submit_prompt(created[:key],
                                               "prompt" => "Review every section.",
                                               "pull_request_contexts" => unlimited_contexts)
      unlimited_content = unlimited_result[:conversation].last[:content]
      assert(unlimited_content.scan(HQ::PullRequestSelection::OPEN).length == unlimited_contexts.length &&
             unlimited_contexts.all? { |context| unlimited_content.include?(context.fetch("comment")) },
             "expected every supplied PR comment section to survive without a five-section cap")

      begin
        service.submit_prompt(created[:key],
                              "prompt" => "Oversized comment.",
                              "pull_request_contexts" => [{
                                "pull_request_id" => reference.id, "snapshot_id" => "composer-snapshot",
                                "comment" => "x" * ((8 * 1024) + 1),
                                "lines" => [{ "path" => "lib/example.rb", "hunk_index" => 0, "line_index" => 0 }]
                              }])
        raise "expected oversized PR comment to fail"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 400 && e.message.include?("at most 8 KB"),
               "expected oversized PR comments to return a bounded input error")
      end

      begin
        asset_pattern = File.join(HQ::AGENT_LOGS_DIR, "assets", created[:key], "**", "*")
        asset_files_before = Dir.glob(asset_pattern).select { |path| File.file?(path) }
        service.submit_prompt(created[:key],
                              "prompt" => "Stale.",
                              "attachments" => [{
                                "filename" => "stale.txt", "mime_type" => "text/plain",
                                "content_base64" => Base64.strict_encode64("must not be imported")
                              }],
                              "pull_request_contexts" => [{
                                "pull_request_id" => reference.id, "snapshot_id" => "old",
                                "lines" => [{ "path" => "lib/example.rb", "hunk_index" => 0, "line_index" => 0 }]
                              }])
        raise "expected stale composer PR context to fail"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409 && e.message.include?("changed"),
               "expected stale composer PR context to return an actionable conflict")
        asset_files_after = Dir.glob(asset_pattern).select { |path| File.file?(path) }
        assert(asset_files_after == asset_files_before,
               "expected stale PR context validation to happen before uploaded files are written")
      end
    end
  end



  def assert_remote_prompt_accepts_uploaded_attachments
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      created = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Remote Agent",
        "prompt" => "Work remotely.",
        "agent" => "codex"
      )
      image_bytes = Base64.decode64(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/p9sAAAAASUVORK5CYII="
      )
      notes = "# Prompt Notes\n\nUse this as uploaded context.\n"
      binary_bytes = "\x00\x01tycho-binary-payload".b

      result = service.submit_prompt(
        created[:key],
        "prompt" => "Review the uploaded context.",
        "attachments" => [
          {
            "filename" => "screenshot.png",
            "mime_type" => "image/png",
            "kind" => "image",
            "content_base64" => Base64.strict_encode64(image_bytes)
          },
          {
            "filename" => "prompt-notes.md",
            "mime_type" => "text/markdown",
            "kind" => "document",
            "content_base64" => Base64.strict_encode64(notes)
          },
          {
            "filename" => "payload.custom",
            "mime_type" => "application/octet-stream",
            "content_base64" => Base64.strict_encode64(binary_bytes)
          }
        ]
      )

      uploads = result[:agent][:attachments].select { |attachment| attachment["source"] == "remote_upload" }
      assert(uploads.length == 3, "expected uploaded prompt attachments in the agent payload")
      assert(uploads.all? { |attachment| attachment["id"].start_with?("att_") },
             "expected uploaded prompt attachments to keep generated IDs")
      assert(uploads.all? { |attachment| attachment["type"] == "file" },
             "expected uploaded prompt attachments to use file attachment type")
      assert(uploads.all? { |attachment| attachment["path"].start_with?("/") },
             "expected uploaded prompt attachments to use absolute local file paths")
      assert(uploads.all? { |attachment| File.file?(attachment["path"]) },
             "expected uploaded prompt attachments to be written under the agent asset store")
      conversation_message = result[:conversation].find { |block| block[:kind] == "message" && block[:role] == "user" }
      assert(conversation_message.dig(:metadata, "attachments").length == 3,
             "expected conversation messages to expose uploaded attachment metadata")

      document = service.attachment(uploads.find { |item| item["title"] == "prompt-notes.md" }["id"])
      assert(document["content"].include?("Prompt Notes"), "expected uploaded markdown document preview")
      image = service.attachment(uploads.find { |item| item["title"] == "screenshot.png" }["id"])
      assert(image["blob_path"].end_with?("/blob"), "expected uploaded image to expose a blob path")
      blob = service.attachment_blob(image["id"])
      assert(blob[:body] == image_bytes, "expected uploaded image blob to be served unchanged")
      binary = service.attachment(uploads.find { |item| item["title"] == "payload.custom" }["id"])
      assert(binary["format"] == "binary", "expected arbitrary uploaded files to use download-only binary handling")
      assert(!binary.key?("content"), "expected arbitrary binary uploads not to expose preview content")
      binary_blob = service.attachment_blob(binary["id"])
      assert(binary_blob[:body] == binary_bytes, "expected arbitrary uploaded file blobs to be served unchanged")

      saved_agent = HQ::AgentStore.new(registry.projects).load.find { |agent| agent.key == created[:key] }
      prompt_context = HQ::AgentMemory.new(saved_agent).latest_user_message_after(Time.at(0))
      assert(prompt_context.include?("Attachments are available as files or links"),
             "expected resume prompt context to list local file attachments")
      assert(prompt_context.include?("prompt-notes.md"), "expected resume prompt context to name uploaded documents")

      upload_only = service.submit_prompt(
        created[:key],
        "attachments" => [
          {
            "filename" => "followup.txt",
            "mime_type" => "text/plain",
            "kind" => "document",
            "content_base64" => Base64.strict_encode64("Follow-up context\n")
          }
        ]
      )
      upload_only_message = upload_only[:conversation].reverse.find do |block|
        next false unless block[:kind] == "message" && block[:role] == "user"

        Array(block.dig(:metadata, "attachments")).any? { |attachment| attachment["title"] == "followup.txt" }
      end
      assert(upload_only_message, "expected attachment-only submissions to create a user message")
      assert(upload_only_message[:content] == "Please review the attached files.",
             "expected attachment-only submissions to use the upload review prompt")

      uploaded_document_path = document["path"]
      delete_upload = service.delete_attachment(document["id"])
      assert(delete_upload[:deleted], "expected uploaded attachment deletion to succeed")
      assert(!File.exist?(uploaded_document_path),
             "expected deleting a remote-upload attachment to remove its cached asset file")
      remaining_upload_titles = delete_upload.dig(:agent, :attachments).map { |attachment| attachment["title"] }
      assert(!remaining_upload_titles.include?("prompt-notes.md"),
             "expected deleted uploaded attachments to disappear from the agent payload")

      begin
        service.submit_prompt(
          created[:key],
          "prompt" => "Bad upload",
          "attachments" => [
            {
              "filename" => "payload.exe",
              "mime_type" => "application/octet-stream",
              "content_base64" => "not valid base64"
            }
          ]
        )
        raise "expected invalid uploads to fail"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 400, "expected invalid uploads to return a bad request")
      end
    end
  end

  def assert_remote_prompt_uploads_follow_atomic_acceptance
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      parent = service.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Upload parent",
        "prompt" => "Coordinate uploads.", "agent" => "codex"
      )
      other_parent = service.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Other upload parent",
        "prompt" => "Do not own the child.", "agent" => "codex"
      )
      child = service.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Upload child",
        "prompt" => "Review uploads.", "agent" => "codex", "parent_agent_key" => parent[:key]
      )
      store = service.instance_variable_get(:@agent_store)
      start_calls = 0
      store.define_singleton_method(:start_target!) do |target, _agents, run_metadata:|
        start_calls += 1
        target
      end

      malformed_requests = [
        {
          "prompt" => "Malformed non-array upload",
          "attachments" => "not-an-array",
          "parent_agent_key" => parent[:key],
          "start" => true
        },
        {
          "attachments" => ["not-an-object"],
          "parent_agent_key" => parent[:key],
          "start" => true
        },
        {
          "prompt" => "Malformed mixed upload",
          "attachments" => [remote_upload("valid-before-invalid.txt", "must not be written"), "not-an-object"],
          "parent_agent_key" => parent[:key],
          "delay" => 60
        },
        {
          "prompt" => "Malformed content upload",
          "attachments" => [{
            "filename" => "invalid.txt", "mime_type" => "text/plain", "content_base64" => "not base64"
          }],
          "parent_agent_key" => parent[:key],
          "delay" => 60
        }
      ]
      malformed_requests.each do |request|
        begin
          service.submit_prompt(child[:key], request)
          raise "expected malformed upload rejection"
        rescue HQ::RemoteServer::Error => e
          assert(e.status == 400, "expected malformed upload input to return a bad request")
        end
      end
      begin
        store.accept_or_abort_prompt!(
          child[:key], prompt: "Upload importer stored no files",
          actor: HQ::DelegationActor.parent_actor(parent[:key]), event_id: "prompt-arrival:empty-import",
          start: true, attachment_importer: ->(_target) { [] }
        )
        raise "expected empty attachment import rejection"
      rescue ArgumentError => e
        assert(e.message.include?("At least one attachment must be stored"),
               "expected acceptance to require a stored attachment")
      end
      rejected_payload = service.agent(child[:key])
      rejected_conversation = service.conversation(child[:key])
      assert(start_calls.zero? && Array(rejected_payload[:queued_prompts]).empty?,
             "expected malformed uploads not to start a harness or queue work")
      assert(remote_upload_files(child[:key]).empty?,
             "expected malformed uploads not to create asset files")
      rejected_text = malformed_requests.filter_map { |request| request["prompt"] }
      rejected_text << "Upload importer stored no files"
      assert(rejected_conversation.none? { |event| rejected_text.include?(event[:content]) } &&
             rejected_conversation.none? { |event| event[:content] == "Please review the attached files." },
             "expected malformed uploads not to create prompt evidence")

      unauthorized_upload = remote_upload("unauthorized.txt", "must not be written")

      begin
        service.submit_prompt(
          child[:key], "attachments" => [unauthorized_upload], "parent_agent_key" => other_parent[:key]
        )
        raise "expected unauthorized upload rejection"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 403, "expected unauthorized parent upload to be forbidden")
      end
      assert(remote_upload_files(child[:key]).empty?,
             "expected unauthorized upload rejection to leave no asset files")

      request_id = "550e8400-e29b-41d4-a716-446655440010"
      first = service.submit_prompt(
        child[:key], "attachments" => [remote_upload("accepted.txt", "accepted bytes")],
        "parent_agent_key" => parent[:key], "client_request_id" => request_id
      )
      files_after_accept = remote_upload_files(child[:key])
      bytes_after_accept = files_after_accept.to_h { |path| [path, File.binread(path)] }
      attachment_only_message = first[:conversation].reverse.find do |event|
        event[:content] == "Please review the attached files."
      end
      assert(files_after_accept.length == 1 && attachment_only_message &&
             Array(attachment_only_message.dig(:metadata, "attachments")).length == 1,
             "expected valid attachment-only input to store a file before acceptance")

      valid_text = service.submit_prompt(
        child[:key], "prompt" => "Valid text without attachments", "parent_agent_key" => parent[:key]
      )
      text_message = valid_text[:conversation].reverse.find do |event|
        event[:content] == "Valid text without attachments"
      end
      assert(text_message && Array(text_message.dig(:metadata, "attachments")).empty? &&
             remote_upload_files(child[:key]) == files_after_accept,
             "expected valid text-only input to remain accepted without file side effects")

      replay = service.submit_prompt(
        child[:key], "attachments" => [remote_upload("changed.txt", "replay bytes")],
        "parent_agent_key" => parent[:key], "client_request_id" => request_id
      )
      assert(first[:replayed] == false && replay[:replayed] == true,
             "expected the repeated upload UUID to report a replay")
      assert(remote_upload_files(child[:key]) == files_after_accept &&
             files_after_accept.all? { |path| File.binread(path) == bytes_after_accept.fetch(path) },
             "expected an upload replay not to add or replace asset files")

      begin
        service.submit_prompt(
          child[:key], "attachments" => [remote_upload("invalid-delay.txt", "must be rolled back")],
          "parent_agent_key" => parent[:key], "delay" => -1
        )
        raise "expected invalid delayed upload rejection"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409 && e.message.include?("zero or greater"),
               "expected invalid delayed upload to return a conflict")
      end
      assert(remote_upload_files(child[:key]) == files_after_accept,
             "expected a rejection after upload import to remove its asset files")

      archived = service.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Archived upload target",
        "prompt" => "Archive before upload.", "agent" => "codex"
      )
      service.archive_agent(archived[:key])
      begin
        service.submit_prompt(
          archived[:key], "attachments" => [remote_upload("archived.txt", "must stay absent")]
        )
        raise "expected archived upload rejection"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409 && e.message == HQ::ManagedAgent::ARCHIVE_ABORT_MESSAGE,
               "expected archived upload rejection to return the exact abort")
      end
      assert(remote_upload_files(archived[:key]).empty?,
             "expected archived upload rejection to leave no asset files")
    end
  end

  def remote_upload(filename, content)
    {
      "filename" => filename,
      "mime_type" => "text/plain",
      "content_base64" => Base64.strict_encode64(content)
    }
  end

  def remote_upload_files(agent_key)
    pattern = File.join(HQ::AGENT_LOGS_DIR, "assets", agent_key, "**", "*")
    Dir.glob(pattern).select { |path| File.file?(path) }.sort
  end

  def assert_remote_prompt_start_accepts_dash_prefixed_message
    old_codex_bin = ENV["TYCHO_CODEX_BIN"]
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      fake_codex = File.join(dir, "fake-codex")
      argv_path = File.join(dir, "codex-argv.json")
      File.write(fake_codex, <<~RUBY)
        #!#{RbConfig.ruby}
        require "json"
        File.write(#{argv_path.dump}, JSON.generate("argv" => ARGV, "prompt" => STDIN.read))
        if ARGV.include?("--full-auto")
          warn "error: unexpected argument '--full-auto' found"
          warn "For more information, try '--help'."
          exit 2
        end
        if ARGV.include?("--")
          output_index = ARGV.index("-o")
          if output_index
            File.write(ARGV[output_index + 1], JSON.generate(
              "status" => "success",
              "summary" => "Prompt accepted.",
              "summary_sections" => nil,
              "inquiry" => nil,
              "attachments" => nil,
              "memory_handoff" => nil
            ))
          end
          exit 0
        end

        prompt = ARGV.reverse.find { |argument| argument.include?("inquiry reply") }
        if prompt&.start_with?("-")
          warn "error: unexpected argument " + prompt.inspect
          warn "For more information, try '--help'."
          exit 2
        end
      RUBY
      File.chmod(0o755, fake_codex)
      ENV["TYCHO_CODEX_BIN"] = fake_codex

      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      created = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Remote Agent",
        "prompt" => "Work remotely.",
        "agent" => "codex"
      )
      store = HQ::AgentStore.new(registry.projects)
      agents = store.load
      seeded = agents.find { |agent| agent.key == created[:key] }
      seeded.instance_variable_set(:@session_id, "codex-session-123")
      seeded.runs << HQ::ManagedAgent::AgentRun.new(
        started_at: Time.now - 120,
        finished_at: Time.now - 90,
        exit_code: 0,
        status: "success",
        log_path: seeded.raw_log_path,
        command: "codex exec"
      )
      store.save(agents)

      message = <<~PROMPT.chomp
        - instead of "inquiry reply" use "user answers"
        - make the header right aligned like in user chat block
        - use header-style all-caps keys and humanize "the_key_name" -> "THE KEY NAME"
        - make the answers italic
      PROMPT

      service.submit_prompt(created[:key], "prompt" => message, "start" => true)
      result = wait_for_agent_terminal_status(service, created[:key])
      captured = JSON.parse(File.read(argv_path))
      argv = captured.fetch("argv")
      prompt = captured.fetch("prompt")

      assert(result[:status] == "succeeded",
             "expected dash-prefixed Remote UI prompt to start successfully, got #{result[:status].inspect}")
      assert(argv.last(2) == ["--", "-"] && prompt.include?(message) &&
             argv.none? { |argument| argument.include?("inquiry reply") },
             "expected dash-prefixed Codex prompt on stdin, got #{argv.inspect}")
    ensure
      if old_codex_bin
        ENV["TYCHO_CODEX_BIN"] = old_codex_bin
      else
        ENV.delete("TYCHO_CODEX_BIN")
      end
    end
  end

  def assert_remote_agent_conversation_includes_run_summary
    Dir.mktmpdir("hq-remote-test") do |dir|
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, File.join(dir, "agents"))
      old_archive_dir = replace_constant(HQ, :AGENT_ARCHIVE_DIR, File.join(dir, "agents", "archive"))

      FileUtils.mkdir_p(HQ::AGENT_LOGS_DIR)
      FileUtils.mkdir_p(HQ::AGENT_ARCHIVE_DIR)
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)

      created = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Remote Agent",
        "prompt" => "Work remotely.",
        "agent" => "codex"
      )
      agent = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
      memory = HQ::AgentMemory.new(agent)
      memory.append_assistant_message!(
        "The normal assistant response should stay in the conversation.",
        created_at: Time.now - 1
      )
      shared_time = Time.now
      memory.append_assistant_message!(
        "The first same-second assistant response is invalid.",
        created_at: shared_time,
        metadata: { "_stream_sequence" => 20 }
      )
      memory.append_validation_retry!(
        "Structured output failed validation. Retrying in the same native session (1 of 2).",
        created_at: shared_time,
        metadata: {
          "_stream_sequence" => 21,
          "will_retry" => true,
          "next_correction_attempt" => 1,
          "correction_limit" => 2,
          "errors" => [
            { "code" => "missing_field", "path" => "$.attachments" }
          ]
        }
      )
      memory.append_assistant_message!(
        "The second same-second assistant response is corrected.",
        created_at: shared_time,
        metadata: { "_stream_sequence" => 23 }
      )
      memory.append_run_summary!(
        summary: "A detailed run summary that should stay readable in the conversation.\n\nSecond paragraph stays available for the full Summary page.",
        status: "succeeded",
        created_at: shared_time,
        metadata: {
          "_stream_sequence" => 24,
          "attachments" => [
            {
              "type" => "file",
              "kind" => "document",
              "title" => "summary-notes.md",
              "path" => File.join(workspace, "summary-notes.md")
            }
          ],
          "summary_sections" => [
            { "type" => "text", "text" => "Preserved the legacy summary." },
            { "type" => "link", "text" => "Read the implementation", "url" => "https://example.test/implementation" },
            { "type" => "attachment", "attachment" => {
              "type" => "file", "title" => "summary-notes.md", "path" => File.join(workspace, "summary-notes.md")
            } }
          ]
        }
      )

      conversation = service.conversation(created[:key])
      summary = conversation.find { |block| block[:kind] == "run_summary" }
      retry_block = conversation.find { |block| block[:kind] == "validation_retry" }
      assistant = conversation.find { |block| block[:role] == "assistant" }
      invalid_assistant_index = conversation.index do |block|
        block[:role] == "assistant" && block[:content].include?("first same-second")
      end
      retry_index = conversation.index(retry_block)
      corrected_assistant_index = conversation.index do |block|
        block[:role] == "assistant" && block[:content].include?("second same-second")
      end
      summary_index = conversation.index(summary)
      memory_summary = memory.events.find { |event| event["type"] == "run_summary" }
      server = HQ::RemoteServer.new
      metadata_response = server.send(
        :route,
        service,
        "GET",
        "/agents/#{created[:key]}/conversation/metadata",
        {},
        nil
      )
      metadata = metadata_response.dig(:body, :metadata)

      assert(summary&.dig(:content)&.include?("A detailed run summary"),
             "expected Remote UI conversation payload to include run summary blocks")
      assert(metadata[:block_count] == conversation.length && !metadata_response[:body].key?(:conversation),
             "expected conversation metadata polling to omit the full block payload")
      assert(!metadata[:revision].to_s.empty?,
             "expected conversation metadata polling to expose the current revision")
      assert(summary&.dig(:content)&.include?("Second paragraph"),
             "expected Remote UI conversation payload to expose full run summaries for preview truncation")
      assert(summary&.dig(:metadata, "summary_id").to_s.start_with?("summary-"),
             "expected run summary conversation blocks to expose a stable summary id")
      assert(summary&.dig(:metadata, "attachments")&.first&.dig("title") == "summary-notes.md",
             "expected run summary conversation blocks to keep attachment metadata")
      assert(summary&.dig(:metadata, "summary_sections") == [
        { "type" => "text", "text" => "Preserved the legacy summary." },
        { "type" => "link", "text" => "Read the implementation", "url" => "https://example.test/implementation" },
        { "type" => "attachment", "attachment" => {
          "type" => "file", "title" => "summary-notes.md", "path" => File.join(workspace, "summary-notes.md")
        } }
      ], "expected run summary conversation blocks to keep ordered rich blocks beside attachments")
      assert(invalid_assistant_index && retry_index && corrected_assistant_index && summary_index &&
             invalid_assistant_index < retry_index && retry_index < corrected_assistant_index &&
             corrected_assistant_index < summary_index,
             "expected same-second retry events to stay between assistant responses and before the summary")
      assert(assistant&.dig(:content)&.include?("normal assistant response"),
             "expected normal assistant messages to remain visible in the conversation")
      assert(retry_block&.dig(:content)&.include?("Retrying in the same native session"),
             "expected Remote UI conversation payload to include Tycho system event blocks")
      assert(retry_block&.dig(:metadata, "errors", 0, "path") == "$.attachments",
             "expected system event blocks to expose safe field-level validation details")
      assert(memory_summary&.dig("content")&.include?("A detailed run summary"),
             "expected run summaries to remain persisted for the Summary page")
      service.archive_agent(created[:key])
      archived_summary = service.conversation(created[:key]).find { |block| block[:kind] == "run_summary" }
      assert(archived_summary&.dig(:metadata, "summary_sections") == summary[:metadata]["summary_sections"],
             "expected archived run history to restore structured sections")
    ensure
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
      replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
      replace_constant(HQ, :AGENT_ARCHIVE_DIR, old_archive_dir) if old_archive_dir
    end
  end

  def assert_remote_summary_errors_follow_stream_events_to_run_scoped_blocks
    Dir.mktmpdir("hq-remote-summary-errors") do |dir|
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, File.join(dir, "agents"))
      old_archive_dir = replace_constant(HQ, :AGENT_ARCHIVE_DIR, File.join(dir, "agents", "archive"))

      FileUtils.mkdir_p(HQ::AGENT_LOGS_DIR)
      FileUtils.mkdir_p(HQ::AGENT_ARCHIVE_DIR)
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      created = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Summary error agent",
        "prompt" => "Report failures.",
        "agent" => "codex"
      )
      agent = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
      memory = HQ::AgentMemory.new(agent)
      first_run = "failed-run-one"
      second_run = "failed-run-two"
      at = Time.utc(2026, 10, 10, 8, 0, 0)

      first_projector = HQ::AgentStreamProjector.new(memory_path: agent.memory_path, agent_type: "codex", run_id: first_run)
      first_projector.project_line(JSON.generate("type" => "error", "message" => "First run error"), source_sequence: 1, occurred_at: at)
      memory.append_assistant_message!("A safe update from the first run.", created_at: at + 1, metadata: { "run_id" => first_run })
      memory.append_run_summary!(
        summary: "## Summary unavailable\n\nThis run returned without a usable structured summary.",
        status: "failed",
        created_at: at + 2,
        metadata: { "run_id" => first_run, "summary_fallback" => true }
      )

      second_projector = HQ::AgentStreamProjector.new(memory_path: agent.memory_path, agent_type: "codex", run_id: second_run)
      second_projector.project_line(JSON.generate("type" => "error", "message" => "Second run first error"), source_sequence: 1, occurred_at: at + 3)
      second_projector.project_line(JSON.generate("type" => "turn.failed", "error" => { "message" => "Second run final error" }), source_sequence: 2, occurred_at: at + 4)
      memory.append_run_summary!(
        summary: "## Summary unavailable\n\nThis run returned without a usable structured summary.",
        status: "failed",
        created_at: at + 5,
        metadata: { "run_id" => second_run, "summary_fallback" => true }
      )

      blocks = service.conversation(created[:key])
      first_summary = blocks.find { |block| block[:kind] == "run_summary" && block.dig(:metadata, "run_id") == first_run }
      second_summary = blocks.find { |block| block[:kind] == "run_summary" && block.dig(:metadata, "run_id") == second_run }
      first_error = blocks.find { |block| block[:kind] == "summary" && block.dig(:metadata, "run_id") == first_run }
      grouped_errors = blocks.find do |block|
        block[:kind] == "summary" && Array(block.dig(:metadata, "summary_entries")).any? do |entry|
          entry["type"] == "error" && entry.dig("metadata", "run_id") == second_run
        end
      end
      server = HQ::RemoteServer.new
      response = server.send(:route, service, "GET", "/agents/#{created[:key]}/conversation", {}, nil)
      api_blocks = response.dig(:body, :conversation)

      assert(memory.events.count { |event| event["type"] == "stream_status" && event["run_id"] == second_run } == 2,
             "expected real stream projection to persist both second-run errors")
      assert(first_error&.dig(:metadata, "summary_entry_type") == "error" && first_error.dig(:metadata, "run_id") == first_run,
             "expected a single projected error to retain its owning run id")
      assert(Array(grouped_errors&.dig(:metadata, "summary_entries")).map { |entry| entry.dig("metadata", "run_id") }.uniq == [second_run],
             "expected grouped projected errors to retain only their owning run id")
      assert(first_summary&.dig(:metadata, "summary_fallback") == true && first_summary[:content].include?("Summary unavailable"),
             "expected the first persisted fallback summary to keep its nonempty production content")
      assert(second_summary&.dig(:metadata, "summary_fallback") == true && second_summary[:content].include?("Summary unavailable"),
             "expected the latest persisted fallback summary to keep its nonempty production content")
      assert(api_blocks == blocks,
             "expected the conversation API to preserve projected error and fallback summary metadata")
    ensure
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
      replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
      replace_constant(HQ, :AGENT_ARCHIVE_DIR, old_archive_dir) if old_archive_dir
    end
  end

  def assert_remote_summary_preserves_persisted_idle_stop_reason
    Dir.mktmpdir("hq-remote-idle-stop-summary") do |dir|
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, File.join(dir, "agents"))
      old_archive_dir = replace_constant(HQ, :AGENT_ARCHIVE_DIR, File.join(dir, "archive"))
      FileUtils.mkdir_p(HQ::AGENT_LOGS_DIR)
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      created = service.create_agent("project_key" => "web", "template_key" => "custom", "name" => "Idle-stop summary", "prompt" => "Synthetic wrapper only", "agent" => "codex")
      store = HQ::AgentStore.new(registry.projects)
      agents = store.load
      agent = agents.find { |item| item.key == created[:key] }
      at = Time.utc(2026, 10, 21, 6, 12, 59)
      marker = "Tycho stopped this run after no structured agent output stayed idle for 300 seconds."
      run = HQ::ManagedAgent::AgentRun.new(started_at: at, finished_at: at + 304, exit_code: 143, status: "stopped", log_path: agent.raw_log_path,
                                          run_id: "persisted-idle-run", log_start_offset: 0, metadata: { "operator_stop_reason" => "no_structured_output_idle" })
      agent.runs << run
      agent.instance_variable_set(:@started_at, at)
      agent.instance_variable_set(:@finished_at, at + 304)
      agent.instance_variable_set(:@last_exit_code, 143)
      agent.instance_variable_set(:@stop_requested_at, at + 303)
      File.write(agent.raw_log_path, "=== [#{at.iso8601}] start ===\n=== process output ===\nhttps://example.test/sso?callback=SYNTHETIC_CALLBACK_SECRET\ntoken=SYNTHETIC_LOGIN_SECRET\n#{marker}\n")
      agent.build_summary!
      agent.send(:capture_run_memory!, run)
      store.save(agents)
      reloaded = store.load.find { |item| item.key == agent.key }
      assert(reloaded.runs.last.metadata["operator_stop_reason"] == "no_structured_output_idle", "expected the run reason to survive a store reload")
      fresh_service = HQ::RemoteService.new(registry: registry)
      response = HQ::RemoteServer.new.send(:route, fresh_service, "GET", "/agents/#{agent.key}/conversation", {}, nil)
      block = response.dig(:body, :conversation).find { |item| item[:kind] == "run_summary" }
      assert(block&.dig(:metadata, "operator_stop_reason") == "no_structured_output_idle" && block[:content].include?(marker), "expected HTTP projection to retain safe persisted stop context")
      assert(!block[:content].include?("SYNTHETIC_") && !block[:content].include?("example.test"), "expected wrapper secrets to stay outside the Summary payload")
    ensure
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
      replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
      replace_constant(HQ, :AGENT_ARCHIVE_DIR, old_archive_dir) if old_archive_dir
    end
  end

  # Regression coverage for Fizzy #226: a huge finished agent's transcript must
  # not be shipped/rendered in one unbounded payload (iOS Safari PWA content-process
  # crash). GET /agents/:key/conversation defaults to a bounded tail window, exposes
  # the true total via conversation_block_count, and supports paging older blocks
  # with `before` without gaps or duplicates.
  def assert_remote_conversation_snapshot_windows_large_transcripts
    Dir.mktmpdir("hq-remote-test") do |dir|
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, File.join(dir, "agents"))
      old_archive_dir = replace_constant(HQ, :AGENT_ARCHIVE_DIR, File.join(dir, "agents", "archive"))

      FileUtils.mkdir_p(HQ::AGENT_LOGS_DIR)
      FileUtils.mkdir_p(HQ::AGENT_ARCHIVE_DIR)
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)

      created = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Huge transcript agent",
        "prompt" => "Work.",
        "agent" => "codex"
      )
      agent = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
      memory = HQ::AgentMemory.new(agent)
      block_total = 500
      block_total.times do |index|
        memory.append_assistant_message!("Message number #{index}", created_at: Time.now - (block_total - index))
      end

      full_conversation = service.conversation(created[:key])
      total = full_conversation.length
      assert(total > block_total,
             "expected the full internal conversation helper to include the #{block_total} seeded " \
             "assistant messages plus the agent's own seeded system/context blocks, got #{total}")

      default_snapshot = service.conversation_snapshot(created[:key])
      default_limit = HQ::RemoteService::CONVERSATION_TAIL_DEFAULT_LIMIT
      assert(default_limit == 50, "expected first paint to return the last 50 blocks, got #{default_limit}")
      assert(HQ::RemoteService::CONVERSATION_DIGEST_WINDOW_SIZE >= default_limit,
             "expected the digest window to cover at least the first-paint tail")
      assert(default_snapshot[:conversation].length == default_limit,
             "expected the default GET /conversation window to be capped at #{default_limit} blocks, " \
             "got #{default_snapshot[:conversation].length}")
      assert(default_snapshot[:conversation_block_count] == total,
             "expected conversation_block_count to expose the true transcript total even when windowed")
      assert(default_snapshot[:conversation_has_older] == true,
             "expected conversation_has_older to be true when the transcript exceeds the default window")
      assert(default_snapshot[:conversation].last[:content] == "Message number #{block_total - 1}",
             "expected the default window to be the most recent tail, not the oldest blocks")

      default_payload_bytes = JSON.generate(default_snapshot[:conversation]).bytesize
      full_payload_bytes = JSON.generate(full_conversation).bytesize
      assert(default_payload_bytes < full_payload_bytes,
             "expected the windowed payload (#{default_payload_bytes} bytes) to be smaller than " \
             "the full transcript payload (#{full_payload_bytes} bytes)")

      older_page = service.conversation_snapshot(created[:key], { "before" => default_limit.to_s })
      assert(older_page[:conversation].length == default_limit,
             "expected an older page request to return a full page of older blocks")
      assert(older_page[:conversation].last[:content] == full_conversation[total - default_limit - 1][:content],
             "expected the older page to end exactly where the default tail window begins, with no gap or overlap")
      assert(older_page[:conversation_has_older] == true,
             "expected more history to remain available beyond the second page")

      capped = service.conversation_snapshot(created[:key], { "limit" => "999999" })
      assert(capped[:conversation].length == total,
             "expected an oversized explicit limit to be satisfied in full for a transcript smaller than the max cap")

      metadata = service.conversation_metadata(created[:key])
      assert(metadata[:block_count] == total,
             "expected conversation metadata block_count to reflect the full transcript regardless of windowing")
      assert(!metadata[:digest].to_s.empty?,
             "expected conversation metadata to expose a digest for change detection")
    ensure
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
      replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
      replace_constant(HQ, :AGENT_ARCHIVE_DIR, old_archive_dir) if old_archive_dir
    end
  end

  def assert_remote_conversation_tail_is_bounded_by_bytes
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      service = HQ::RemoteService.new(registry: registry_for(dir, workspace))
      created = service.create_agent(
        "project_key" => "web", "template_key" => "custom", "name" => "Byte budget agent",
        "prompt" => "Work.", "agent" => "codex"
      )
      agent = HQ::AgentStore.new(registry_for(dir, workspace).projects).load.find { |item| item.key == created[:key] }
      memory = HQ::AgentMemory.new(agent)
      big = "x" * 100_000
      60.times do |index|
        memory.append_tool_summary!("#{index}:#{big}", tool_name: "Bash", created_at: Time.now - (60 - index))
      end
      memory.append_assistant_message!("Final answer", created_at: Time.now)

      total = service.conversation(created[:key]).length
      snapshot = service.conversation_snapshot(created[:key])
      payload_bytes = JSON.generate(snapshot[:conversation]).bytesize
      budget = HQ::RemoteService::CONVERSATION_TAIL_BYTE_BUDGET
      assert(payload_bytes <= budget, "expected tail payload #{payload_bytes} within byte budget #{budget}")
      assert(snapshot[:conversation].last[:content] == "Final answer", "expected newest block kept")
      truncated = snapshot[:conversation].select { |block| block[:content_truncated] }
      assert(truncated.any?, "expected oversized tool content to be truncated")
      assert(truncated.all? { |block| block[:content].include?("[truncated:") && block[:content_bytes] > 100_000 },
             "expected truncation marker and original byte size")
      assert(snapshot[:conversation_has_older] == true, "expected older blocks beyond the byte budget")
      assert(snapshot[:conversation_block_count] == total, "expected full block count")
      assert(snapshot[:conversation_window_start] == total - snapshot[:conversation].length,
             "expected window start to match the kept blocks")

      full = service.conversation_block(created[:key], truncated.first[:block_index])
      assert(full[:block][:content].bytesize == truncated.first[:content_bytes], "expected full block content")
      assert(!full[:block].key?(:content_truncated), "expected full block without truncation marker")
      [total, "abc", -1].each do |bad_index|
        status = begin
          service.conversation_block(created[:key], bad_index)
        rescue HQ::RemoteServer::Error => e
          e.status
        end
        assert(status == 404, "expected 404 for block index #{bad_index.inspect}, got #{status.inspect}")
      end

      older = service.conversation_snapshot(created[:key], { "before" => snapshot[:conversation].length.to_s })
      assert(older[:conversation_window_start] + older[:conversation].length == snapshot[:conversation_window_start],
             "expected before-paging to end exactly where the tail window begins")
    end
  end

  def assert_archived_conversation_cache_ignores_active_store_changes
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      created = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Archived cache fixture",
        "prompt" => "Work.",
        "agent" => "codex"
      )
      agent = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
      20.times { |index| HQ::AgentMemory.new(agent).append_assistant_message!("Archived message #{index}") }
      HQ::AgentStore.new(registry.projects).archive_agent!(agent.key)

      HQ::AgentArchiveStore.cache_mutex.synchronize do
        HQ::AgentArchiveStore.snapshot_cache.delete(HQ::AGENT_ARCHIVE_DIR)
      end
      archive_store = HQ::AgentArchiveStore.new
      archive = archive_store.find(agent.key)
      assert(archive&.agent&.key == agent.key, "expected direct archived-key lookup to resolve the manifest")
      assert(!HQ::AgentArchiveStore.snapshot_cache.key?(HQ::AGENT_ARCHIVE_DIR),
             "expected a direct archived-key lookup not to deserialize the full archive index")

      first = service.conversation_snapshot(agent.key)
      cached_blocks = service.instance_variable_get(:@conversation_blocks_cache).blocks_for(agent.key)
      first_revision = service.agent(agent.key).fetch(:revision)
      FileUtils.touch(HQ::AGENTS_FILE, mtime: Time.now + 60)
      second = service.conversation_snapshot(agent.key)
      second_blocks = service.instance_variable_get(:@conversation_blocks_cache).blocks_for(agent.key)
      second_revision = service.agent(agent.key).fetch(:revision)

      assert(first_revision == second_revision,
             "expected active managed-agent writes not to invalidate an immutable archive revision")
      assert(cached_blocks.equal?(second_blocks),
             "expected archived conversation blocks to stay cached after active-store changes")
      assert(first[:conversation] == second[:conversation],
             "expected cached archived conversation output to remain unchanged")
    end
  end

  def assert_archived_agent_list_reads_queue_store_once
    with_remote_temp_store do |dir|
      queues = HQ::QueueStore.new
      2.times do |index|
        manifest = File.join(HQ::AGENT_ARCHIVE_DIR, "20261216-09000#{index}-archive-#{index}", "agent_manifest.json")
        queues.write([{
          "key" => "archive-#{index}", "name" => "Archived #{index}", "project_key" => "web",
          "workspace" => dir, "prompt" => "Private prompt #{index}", "agent" => "codex"
        }], target: manifest)
      end

      reads = 0
      trace = TracePoint.new(:call) do |event|
        reads += 1 if event.defined_class == HQ::QueueStore && event.method_id == :read
      end
      store = HQ::AgentArchiveStore.new
      records = nil
      trace.enable { records = store.all }

      assert(records.map { |record| record.agent.key } == %w[archive-0 archive-1],
             "expected archived list to retain all queue-backed records")
      assert(reads == 1, "expected archived list to read the shared queue store once, got #{reads}")

      manifest = File.join(HQ::AGENT_ARCHIVE_DIR, "20261216-090002-archive-2", "agent_manifest.json")
      queues.write([{
        "key" => "archive-2", "name" => "Archived 2", "project_key" => "web",
        "workspace" => dir, "prompt" => "Private prompt 2", "agent" => "codex"
      }], target: manifest)
      trace.enable { records = store.all }

      assert(records.map { |record| record.agent.key } == %w[archive-0 archive-1 archive-2],
             "expected a reused archive store to read a changed archive snapshot")
      assert(reads == 2, "expected a fresh queue state for the updated archive snapshot, got #{reads}")
    end
  end

  def assert_archived_context_pressure_index_reuses_and_invalidates_telemetry
    with_remote_temp_store do |dir|
      2.times do |index|
        archive = File.join(HQ::AGENT_ARCHIVE_DIR, "20261216-10000#{index}-telemetry-#{index}")
        FileUtils.mkdir_p(archive)
        agent = HQ::ManagedAgent.new(
          key: "telemetry-#{index}", name: "Telemetry #{index}", project_key: "web", template_key: "default",
          workspace: dir, prompt: "Private prompt", agent: "codex", log_path: File.join(dir, "active-#{index}.raw.log")
        )
        File.write(File.join(archive, "agent_manifest.json"), JSON.generate(agent.to_hash))
        File.write(File.join(archive, "active-#{index}.raw.log"), JSON.generate(
          "type" => "token_count", "context_tokens" => 90_000, "context_window" => 100_000
        ) + "\n")
      end

      scans = 0
      trace = TracePoint.new(:call) do |event|
        scans += 1 if event.defined_class == HQ::ContextPressure && event.method_id == :scan_events
      end
      index_path = File.join(File.dirname(File.dirname(HQ::AGENT_ARCHIVE_DIR)), HQ::ArchivedContextPressureIndex::FILE_NAME)
      direct = HQ::AgentArchiveStore.new.find("telemetry-0")
      assert(direct&.agent&.key == "telemetry-0" && !File.exist?(index_path),
             "expected an uncached archive find not to create a telemetry index")
      store = HQ::AgentArchiveStore.new
      first = nil
      trace.enable { first = store.all }
      assert(scans == 2, "expected initial archive telemetry build to scan each raw log, got #{scans}")
      assert(first.map { |record| record.agent.context_pressure["state"] } == %w[warning warning],
             "expected indexed archive telemetry to preserve context pressure")
      assert(JSON.parse(File.read(index_path)).fetch("version") == HQ::ArchivedContextPressureIndex::VERSION,
             "expected archive telemetry index to record its version")

      scans = 0
      trace.enable { store.all }
      assert(scans.zero?, "expected a cached archive store to reuse indexed telemetry, got #{scans} raw scans")

      raw = File.join(HQ::AGENT_ARCHIVE_DIR, "20261216-100000-telemetry-0", "active-0.raw.log")
      File.open(raw, "a") do |file|
        file.puts(JSON.generate("type" => "token_count", "context_tokens" => 10_000, "context_window" => 100_000))
      end
      scans = 0
      found = nil
      trace.enable { found = store.find("telemetry-0") }
      assert(scans == 1 && found.agent.context_pressure["state"] == "normal",
             "expected a cached archive find to rebuild changed indexed telemetry")
      assert(JSON.parse(File.read(index_path)).fetch("entries").length == 2,
             "expected a cached archive find not to prune telemetry for other archives")

      indexed = JSON.parse(File.read(index_path))
      indexed.fetch("entries")["removed/agent_manifest.json"] = { "source" => {}, "raw" => {} }
      File.write(index_path, JSON.generate(indexed))
      File.open(raw, "a") do |file|
        file.puts(JSON.generate("type" => "token_count", "context_tokens" => 10_000, "context_window" => 100_000))
      end
      scans = 0
      refreshed = nil
      trace.enable { refreshed = store.all }
      assert(scans == 1, "expected only stale archive telemetry to rebuild, got #{scans} raw scans")
      assert(refreshed.find { |record| record.agent.key == "telemetry-0" }.agent.context_pressure["state"] == "normal",
             "expected a changed archived raw log to invalidate cached telemetry")
      entries = JSON.parse(File.read(index_path)).fetch("entries")
      assert(entries.length == 2 && !entries.key?("removed/agent_manifest.json"),
             "expected a stale rebuild to prune removed archive telemetry entries")

      File.write(index_path, JSON.generate([]))
      scans = 0
      trace.enable { refreshed = store.all }
      assert(scans == 2 && refreshed.map { |record| record.agent.context_pressure["state"] } == %w[normal warning],
             "expected a wrong index top level to rebuild telemetry from archived logs")
      assert(JSON.parse(File.read(index_path)).fetch("entries").length == 2,
             "expected a wrong index top level to be atomically replaced")

      indexed = JSON.parse(File.read(index_path))
      indexed.fetch("entries").fetch("20261216-100001-telemetry-1/agent_manifest.json").fetch("raw")["signal"] = "invalid"
      File.write(index_path, JSON.generate(indexed))
      scans = 0
      trace.enable { refreshed = store.all }
      assert(scans == 1 && refreshed.find { |record| record.agent.key == "telemetry-1" }.agent.context_pressure["state"] == "warning",
             "expected a malformed matching telemetry entry to rebuild instead of becoming unknown")

      %w[signal run_start session_id has_events].each do |field|
        indexed = JSON.parse(File.read(index_path))
        raw = indexed.fetch("entries").fetch("20261216-100001-telemetry-1/agent_manifest.json").fetch("raw")
        raw.delete(field)
        File.write(index_path, JSON.generate(indexed))
        scans = 0
        trace.enable { refreshed = store.all }
        rebuilt = JSON.parse(File.read(index_path)).fetch("entries").fetch("20261216-100001-telemetry-1/agent_manifest.json").fetch("raw")
        assert(scans == 1 && rebuilt.key?(field) &&
                 refreshed.find { |record| record.agent.key == "telemetry-1" }.agent.context_pressure["state"] == "warning",
               "expected a missing #{field} telemetry field to rebuild safely")
      end

      File.write(index_path, "{invalid")
      scans = 0
      trace.enable { refreshed = store.all }
      assert(scans == 2 && JSON.parse(File.read(index_path)).fetch("version") == HQ::ArchivedContextPressureIndex::VERSION,
             "expected invalid index JSON to rebuild and replace the cache")

      File.write(index_path, JSON.generate("version" => 0, "entries" => {}))
      HQ::AgentArchiveStore.cache_mutex.synchronize { HQ::AgentArchiveStore.snapshot_cache.delete(HQ::AGENT_ARCHIVE_DIR) }
      scans = 0
      trace.enable { store.all }
      assert(scans == 2, "expected an outdated telemetry index to rebuild, got #{scans} raw scans")

      FileUtils.rm_f(index_path)
      HQ::AgentArchiveStore.cache_mutex.synchronize { HQ::AgentArchiveStore.snapshot_cache.delete(HQ::AGENT_ARCHIVE_DIR) }
      threads = 2.times.map { Thread.new { HQ::AgentArchiveStore.new.all } }
      assert(threads.map(&:value).all? { |records| records.length == 2 },
             "expected concurrent archive readers to retain every archive record")
      assert(JSON.parse(File.read(index_path)).fetch("entries").length == 2,
             "expected concurrent archive telemetry updates to leave a complete index")
    end
  end

  def assert_archived_context_pressure_index_reuses_rollout_result
    with_remote_temp_store do |dir|
      archive = File.join(HQ::AGENT_ARCHIVE_DIR, "20261216-101000-rollout")
      FileUtils.mkdir_p(archive)
      agent = HQ::ManagedAgent.new(
        key: "rollout", name: "Rollout", project_key: "web", template_key: "default", workspace: dir,
        prompt: "Private prompt", agent: "codex", session_id: "01934567-1234-7890-abcd-1234567890ab",
        log_path: File.join(dir, "active.raw.log")
      )
      File.write(File.join(archive, "agent_manifest.json"), JSON.generate(agent.to_hash))
      old_codex_home = ENV["CODEX_HOME"]
      ENV["CODEX_HOME"] = File.join(dir, "codex")
      FileUtils.mkdir_p(File.join(ENV.fetch("CODEX_HOME"), "sessions"))

      store = HQ::AgentArchiveStore.new
      store.all
      index_path = File.join(File.dirname(File.dirname(HQ::AGENT_ARCHIVE_DIR)), HQ::ArchivedContextPressureIndex::FILE_NAME)
      raw = JSON.parse(File.read(index_path)).fetch("entries").values.fetch(0).fetch("raw")
      assert(raw["rollout_checked"], "expected the archive index build to retain its rollout lookup result")

      HQ::AgentArchiveStore.cache_mutex.synchronize { HQ::AgentArchiveStore.snapshot_cache.delete(HQ::AGENT_ARCHIVE_DIR) }
      reloaded = store.all.fetch(0).agent.context_pressure
      assert(reloaded["state"] == "unknown", "expected fresh archive readers to reuse archived rollout telemetry")
    ensure
      ENV["CODEX_HOME"] = old_codex_home
    end
  end

  def assert_conversation_blocks_cache_survives_requests_and_tracks_agent_files
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for(dir, workspace)
      cache = HQ::ConversationBlocksCache.new
      builds = Hash.new(0)
      counter = Mutex.new
      # Mirrors the server, which builds a fresh RemoteService per request and
      # hands every one of them the same server-lifetime cache.
      new_service = lambda do
        service = HQ::RemoteService.new(registry: registry, conversation_blocks_cache: cache)
        original = service.method(:chat_blocks_for_agent)
        service.define_singleton_method(:chat_blocks_for_agent) do |target|
          counter.synchronize { builds[target.key] += 1 }
          original.call(target)
        end
        service
      end
      create = lambda do |name|
        created = new_service.call.create_agent(
          "project_key" => "web", "template_key" => "custom", "name" => name,
          "prompt" => "Work.", "agent" => "codex"
        )
        HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
      end
      agent = create.call("Cache subject")
      other = create.call("Cache neighbour")
      HQ::AgentMemory.new(agent).append_assistant_message!("First reply")

      first = new_service.call.conversation_snapshot(agent.key)
      second = new_service.call.conversation_snapshot(agent.key)
      assert(builds[agent.key] == 1, "expected two reads from separate services to build blocks once")
      assert(first[:conversation] == second[:conversation], "expected the cached read to match the first read")

      HQ::AgentMemory.new(other).append_assistant_message!("Neighbour reply")
      FileUtils.touch(HQ::AGENTS_FILE, mtime: Time.now + 60)
      new_service.call.conversation_snapshot(agent.key)
      assert(builds[agent.key] == 1, "expected other agents and the shared agents file not to invalidate the cache")

      HQ::AgentMemory.new(agent).append_assistant_message!("Second reply")
      updated = new_service.call.conversation_snapshot(agent.key)
      assert(builds[agent.key] == 2, "expected an agent memory change to rebuild its blocks")
      assert(updated[:conversation].any? { |block| block[:content].to_s.include?("Second reply") },
             "expected the rebuilt blocks to include the new message")

      FileUtils.mkdir_p(File.dirname(agent.raw_log_path))
      File.open(agent.raw_log_path, "a") { |file| file.puts("{}") }
      new_service.call.conversation_snapshot(agent.key)
      assert(builds[agent.key] == 3, "expected an agent raw log change to rebuild its blocks")

      # Live-run blocks come from the agent record, which the key must track.
      live = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == agent.key }
      before_live = HQ::RemoteService.new(registry: registry).send(:conversation_cache_revision, live)
      live.instance_variable_set(:@pid, 424_242)
      live.instance_variable_set(:@finished_at, nil)
      after_live = HQ::RemoteService.new(registry: registry).send(:conversation_cache_revision, live)
      assert(before_live != after_live, "expected pid and finished_at to be part of the conversation cache key")

      before_concurrent = builds[agent.key]
      File.open(agent.raw_log_path, "a") { |file| file.puts("{}") }
      threads = Array.new(8) { Thread.new { new_service.call.conversation_snapshot(agent.key) } }
      threads.each(&:join)
      assert(builds[agent.key] == before_concurrent + 1,
             "expected concurrent reads of one revision to share a single build")

      new_service.call.archive_agent(other.key)
      assert(cache.blocks_for(other.key).nil?, "expected archiving an agent to drop its cached blocks")
    end
  end

  def assert_conversation_cache_is_bounded_and_single_flight
    cache = HQ::ConversationBlocksCache.new(limit: 2, block_budget: 10)
    %w[a b c].each { |key| cache.fetch(key, 1) { [key] } }
    assert(cache.size == 2 && cache.blocks_for("a").nil?, "expected the oldest entry to be evicted")

    cache.fetch("big", 1) { Array.new(6, "x") }
    assert(cache.block_count <= 10, "expected the total block count to respect the budget")
    cache.fetch("huge", 1) { Array.new(11, "x") }
    assert(cache.blocks_for("huge").nil?, "expected a transcript over the whole budget not to be cached")

    shared = HQ::ConversationBlocksCache.new
    builds = Queue.new
    start = Queue.new
    threads = Array.new(8) do
      Thread.new do
        start.pop
        shared.fetch("agent", 7) do
          builds << true
          sleep(0.05)
          [:block]
        end
      end
    end
    8.times { start << true }
    results = threads.map(&:value)
    assert(builds.size == 1, "expected eight concurrent cold reads to run one build, got #{builds.size}")
    assert(results.all? { |blocks| blocks == [:block] }, "expected every waiting reader to receive the built blocks")

    failing = HQ::ConversationBlocksCache.new
    begin
      failing.fetch("agent", 1) { raise "boom" }
    rescue RuntimeError
      nil
    end
    assert(failing.fetch("agent", 1) { [:retry] } == [:retry], "expected a failed build not to block later reads")
  end

  def assert_detail_resolves_only_referenced_archives
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      create = lambda do |name, parent = nil|
        attrs = { "project_key" => "web", "name" => name, "prompt" => "Work", "agent" => "codex" }
        attrs["parent_agent_key"] = parent[:key] if parent
        service.create_agent(attrs)
      end
      parent = create.call("Parent")
      target = create.call("Target", parent)
      children = %w[Visible Hidden Legacy Missing].map { |name| create.call(name, target) }
      service.update_agent_delegation(children.first[:key], "connected" => false)
      unrelated = create.call("Unrelated")
      ([parent, unrelated] + children).each { |agent| service.archive_agent(agent[:key]) }

      manifests = Dir.glob(File.join(HQ::AGENT_ARCHIVE_DIR, "*", "agent_manifest.json"))
      by_key = manifests.to_h { |path| [JSON.parse(File.read(path)).fetch("key"), path] }
      [true, nil].zip(children[1, 2]).each do |hidden, child|
        path = by_key.fetch(child[:key])
        record = JSON.parse(File.read(path))
        record["project_hidden_at_archive"] = hidden
        File.write(path, JSON.generate(record))
      end
      missing_record = JSON.parse(File.read(by_key.fetch(children.last[:key])))
      FileUtils.rm_rf(File.dirname(by_key.fetch(children.last[:key])))
      duplicate = File.join(HQ::AGENT_ARCHIVE_DIR, "20000101-000000-#{children.first[:key]}")
      FileUtils.mkdir_p(duplicate)
      record = JSON.parse(File.read(by_key.fetch(children.first[:key])))
      record["project_hidden_at_archive"] = true
      File.write(File.join(duplicate, "agent_manifest.json"), JSON.generate(record))
      HQ::AgentArchiveStore.cache_mutex.synchronize { HQ::AgentArchiveStore.snapshot_cache.clear }

      store = HQ::AgentArchiveStore.new
      original_load = store.method(:load_record)
      original_find = store.method(:find)
      lookups = []
      store.define_singleton_method(:find) do |key, **options|
        lookups << key
        original_find.call(key, **options)
      end
      loaded = []
      store.define_singleton_method(:load_record) do |path, **options|
        loaded << path
        original_load.call(path, **options)
      end
      store.define_singleton_method(:all) { raise "agent detail must not load every archive" }
      service = HQ::RemoteService.new(registry: registry)
      service.instance_variable_set(:@agent_archive_store, store)
      payload = service.agent(target[:key])
      assert(payload.dig(:delegation, :parent, :state) == "archived", "expected archived parent link")
      refs = payload.fetch(:delegation).fetch(:children).to_h { |ref| [ref[:agent_key], ref] }
      visible, hidden, legacy, missing = children.map { |child| refs.fetch(child[:key]) }
      assert(visible[:state] == "archived" && visible[:name] == "Visible" && !visible[:connected],
             "expected visible archived child and disconnected edge to survive selective lookup")
      assert(hidden[:state] == "hidden" && !hidden.key?(:name) && !hidden.key?(:project_key) && !hidden[:archived],
             "expected hidden archive reference to stay redacted")
      assert(legacy[:state] == "hidden" && !legacy.key?(:name), "expected unknown archive visibility to stay hidden")
      assert(missing[:state] == "missing" && missing[:name] == "Missing" && !missing[:archived],
             "expected missing archive to retain historical reference metadata")
      assert(loaded.sort == ([parent] + children.first(3)).map { |agent| by_key.fetch(agent[:key]) }.sort,
             "expected only needed valid manifests, without unrelated or older duplicate hydration")
      loaded.clear
      next_service = HQ::RemoteService.new(registry: registry)
      next_service.instance_variable_set(:@agent_archive_store, store)
      assert(next_service.agent(target[:key])[:delegation] == payload[:delegation] && loaded.empty?,
             "expected selective references to stay warm across service instances without a full scan")

      path = by_key.fetch(children.first[:key])
      original = JSON.parse(File.read(path))
      root_time = File.mtime(HQ::AGENT_ARCHIVE_DIR)
      [true, false].each do |hidden_state|
        saved = HQ::AgentArchiveStore::Record.new(
          agent: HQ::ManagedAgent.from_hash(original.merge("project_hidden_at_archive" => hidden_state)),
          directory: File.dirname(path), manifest_path: path
        )
        store.save(saved)
        File.utime(root_time, root_time, HQ::AGENT_ARCHIVE_DIR)
        updated = service.agent(target[:key]).dig(:delegation, :children).find { |ref| ref[:agent_key] == children.first[:key] }
        assert(updated[:state] == (hidden_state ? "hidden" : "archived"),
               "expected archive save to invalidate selective reference visibility")
      end

      context = service.send(:delegation_reference_context)
      reference = { "agent_key" => children.last[:key], "name" => "Missing" }
      before_miss = lookups.length
      2.times { service.send(:reference_payload, reference, reference_context: context) }
      assert(lookups.length == before_miss + 1, "expected one archive lookup per missing key in a response")
      assert(context.fetch(:archived).key?(children.last[:key]), "expected missing reference to be memoized")
      HQ::AgentArchiveStore.new.all
      loaded.clear
      warm = service.agent(target[:key])
      assert(warm[:delegation] == payload[:delegation], "expected cold and warm archive lookup semantics to match")
      assert(loaded.empty?, "expected a valid archive snapshot to avoid manifest hydration")
      directory = File.dirname(by_key.fetch(children.last[:key]))
      FileUtils.mkdir_p(directory)
      File.write(by_key.fetch(children.last[:key]), JSON.generate(missing_record))
      FileUtils.touch(HQ::AGENT_ARCHIVE_DIR, mtime: Time.now + 2)
      restored = service.agent(target[:key]).dig(:delegation, :children).find { |ref| ref[:agent_key] == children.last[:key] }
      assert(restored[:state] == "archived",
             "expected a later request to see a restored archive after snapshot invalidation")

      active = service.agent(target[:key])
      standalone = create.call("Standalone")
      empty_service = HQ::RemoteService.new(registry: registry)
      empty_service.instance_variable_set(:@agent_archive_store, store)
      loaded.clear
      assert(empty_service.agent(standalone[:key]).dig(:delegation, :children).empty?, "expected no links for standalone agent")
      assert(loaded.empty?, "expected no archive reads without relationships")
      shadow = File.join(HQ::AGENT_ARCHIVE_DIR, "20000101-000000-#{target[:key]}")
      FileUtils.mkdir_p(shadow)
      live_record = empty_service.send(:read_all_agents).find { |agent| agent.key == target[:key] }.to_hash
      File.write(File.join(shadow, "agent_manifest.json"), JSON.generate(live_record.merge("project_hidden_at_archive" => true)))
      loaded.clear
      archived_child = empty_service.agent(children.first[:key])
      assert(archived_child.dig(:delegation, :parent, :state) == "active" &&
             archived_child.dig(:delegation, :parent, :agent_key) == active[:key],
             "expected archived detail to retain its live parent link")
      assert(loaded.none? { |path| File.dirname(path) == shadow }, "expected active reference to take precedence without reading its archive")
      (HQ::AgentArchiveStore::REFERENCE_CACHE_LIMIT + 1).times { |i| store.find("absent-#{i}", latest: true) }
      references = HQ::AgentArchiveStore.reference_cache.fetch(HQ::AGENT_ARCHIVE_DIR).fetch(:records)
      assert(references.length == HQ::AgentArchiveStore::REFERENCE_CACHE_LIMIT && !references.key?("absent-0"),
             "expected selective hit/miss retention to stay bounded")
      (HQ::AgentArchiveStore::REFERENCE_ROOT_LIMIT + 1).times do |i|
        HQ::AgentArchiveStore.new(root: File.join(dir, "other-#{i}")).find("absent", latest: true)
      end
      assert(HQ::AgentArchiveStore.reference_cache.length == HQ::AgentArchiveStore::REFERENCE_ROOT_LIMIT,
             "expected selective cache roots to stay bounded")
    end
  end

  def assert_conversation_cache_does_not_serve_stale_delegation_references
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      secret_workspace = File.join(dir, "secret")
      FileUtils.mkdir_p([workspace, secret_workspace])
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")
      File.write(config_path, <<~YAML)
        projects:
          - key: web
            name: Web
            path: #{workspace}
          - key: secret
            name: Secret
            path: #{secret_workspace}
      YAML
      File.write(prompts_path, "custom: Default prompt for %{project_key}.\n")
      registry = HQ::Registry.new(path: config_path, system_prompts_path: prompts_path)
      cache = HQ::ConversationBlocksCache.new
      builds = Hash.new(0)
      new_service = lambda do
        service = HQ::RemoteService.new(registry: registry, conversation_blocks_cache: cache)
        original = service.method(:chat_blocks_for_agent)
        service.define_singleton_method(:chat_blocks_for_agent) do |target|
          builds[target.key] += 1
          original.call(target)
        end
        service
      end
      parent = new_service.call.create_agent(
        "project_key" => "web", "name" => "Parent", "prompt" => "Coordinate", "agent" => "codex"
      )
      visible_child = new_service.call.create_agent(
        "project_key" => "web", "name" => "Visible child", "prompt" => "Work", "agent" => "codex",
        "parent_agent_key" => parent[:key]
      )
      secret_child = new_service.call.create_agent(
        "project_key" => "secret", "name" => "Secret child", "prompt" => "Work", "agent" => "codex",
        "parent_agent_key" => parent[:key]
      )
      references = lambda do
        new_service.call.conversation(parent[:key]).select { |block| block.dig(:metadata, "agent_reference") }
      end
      reference_for = lambda do |blocks, key|
        blocks.find { |block| block.dig(:metadata, "agent_reference", "agent_key") == key }
      end

      parent_agent = new_service.call.instance_variable_get(:@agent_store).load.find { |agent| agent.key == parent[:key] }
      summary_memory = HQ::AgentMemory.new(parent_agent)
      # Historical creation records still supply Conversation references after reload.
      [visible_child, secret_child].each do |child|
        summary_memory.append_delegation_event!("Created agent #{child[:name]}", event_id: "legacy-created:#{child[:key]}", metadata: {
          "event" => "agent_created", "agent_reference" => { "agent_key" => child[:key], "name" => child[:name], "project_key" => child[:project_key] }
        })
      end
      summary_memory.append_run_summary!(summary: "Done", status: "success", metadata: {
        "delegated_actions" => [visible_child, secret_child].map do |child|
          { "action" => "agent_created", "agent_reference" => { "agent_key" => child[:key], "name" => child[:name], "project_key" => child[:project_key] } }
        end
      })
      persisted_summary = File.read(parent_agent.memory_path)
      initial = references.call
      assert(reference_for.call(initial, visible_child[:key]).dig(:metadata, "agent_reference", "state") == "active",
             "expected the visible child to start active")
      secret_text = reference_for.call(initial, secret_child[:key])[:content]
      assert(secret_text != "Started hidden agent", "expected the secret child to be readable before it is hidden")
      parent_builds = builds[parent[:key]]

      new_service.call.archive_agent(visible_child[:key])
      archived = reference_for.call(references.call, visible_child[:key])
      assert(archived.dig(:metadata, "agent_reference", "state") == "archived",
             "expected a child archived after caching to show as archived in the parent conversation")

      new_service.call.update_hidden_setting("scope" => "project", "key" => "secret", "hidden" => true)
      hidden = reference_for.call(references.call, secret_child[:key])
      assert(hidden.dig(:metadata, "agent_reference", "state") == "hidden" && hidden[:content] == "Started hidden agent",
             "expected a child hidden after caching to be redacted from the parent conversation")
      assert(!hidden.dig(:metadata, "delegation_report"), "expected hidden child report to be removed")
      summary_actions = new_service.call.conversation(parent[:key]).find { |block| block[:kind] == "run_summary" }.dig(:metadata, "delegated_actions")
      assert(summary_actions.first.dig("agent_reference", "state") == "archived", "expected archived Summary target links")
      secret_action = summary_actions.last.fetch("agent_reference")
      assert(secret_action["state"] == "hidden" && !secret_action.key?("name") && !secret_action.key?("project_key"),
             "expected hidden Summary targets to remove private names and projects")
      assert(File.read(parent_agent.memory_path) == persisted_summary, "expected reference projection to leave saved Summary untouched")
      assert(builds[parent[:key]] == parent_builds,
             "expected reference changes to be projected without rebuilding the parent's cached blocks")
    end
  end

  def assert_conversation_reads_resolve_nested_delegated_action_references
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      secret_workspace = File.join(dir, "secret")
      FileUtils.mkdir_p([workspace, secret_workspace])
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")
      File.write(config_path, <<~YAML)
        projects:
          - key: web
            name: Web
            path: #{workspace}
          - key: secret
            name: Secret
            path: #{secret_workspace}
      YAML
      File.write(prompts_path, "custom: Default prompt for %{project_key}.\n")
      registry = HQ::Registry.new(path: config_path, system_prompts_path: prompts_path)
      service = HQ::RemoteService.new(registry: registry)
      create = lambda do |name, project = "web"|
        service.create_agent("project_key" => project, "name" => name, "prompt" => "Work", "agent" => "codex")
      end
      target = create.call("Summary owner")
      active = create.call("Active")
      archived = create.call("Archived")
      hidden = create.call("Hidden", "secret")
      service.archive_agent(archived[:key])
      service.update_hidden_setting("scope" => "project", "key" => "secret", "hidden" => true)
      missing = { key: "missing-agent", name: "Missing", project_key: "web" }
      actions = [active, archived, missing, hidden].map do |agent|
        { "action" => "agent_created", "agent_reference" => {
          "agent_key" => agent[:key], "name" => agent[:name], "project_key" => agent[:project_key]
        } }
      end
      agent = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == target[:key] }
      HQ::AgentMemory.new(agent).append_run_summary!(summary: "Done", status: "success", metadata: {
        "delegated_actions" => actions + [nil, {}, { "agent_reference" => nil }]
      })
      persisted = File.read(agent.memory_path)

      snapshot = service.conversation_snapshot(target[:key])
      summary = snapshot.fetch(:conversation).find { |block| block[:kind] == "run_summary" }
      metadata = summary.fetch(:metadata)
      assert(!metadata.key?("agent_reference") && !metadata.key?("message_author"),
             "expected references only inside delegated actions")
      references = metadata.fetch("delegated_actions").map { |action| action.fetch("agent_reference") }
      assert(references.map { |ref| ref.fetch("state") } == %w[active archived missing hidden],
             "expected nested references to preserve each visibility state and skip invalid actions")
      assert(references.first(3).map { |ref| ref.fetch("name") } == %w[Active Archived Missing],
             "expected visible and missing references to retain historical names")
      assert(references[1]["archived"] && !references[2]["archived"], "expected correct archive flags")
      assert(!references.last.key?("name") && !references.last.key?("project_key"),
             "expected hidden action reference details to be removed")
      detail = service.conversation_metadata(target[:key])
      assert(detail[:block_count] == snapshot[:conversation_block_count] &&
             detail[:digest] == snapshot[:conversation_digest], "expected metadata reads to resolve the same conversation")
      assert(File.read(agent.memory_path) == persisted, "expected read projection to leave memory unchanged")
    end
  end

  def assert_remote_agent_debug_endpoints
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      server = HQ::RemoteServer.new
      old_log_file = replace_constant(HQ, :LOG_FILE, File.join(dir, "hq.log"))

      created = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Debug Agent",
        "prompt" => "Work remotely.",
        "agent" => "codex"
      )
      agent = HQ::AgentStore.new(registry.projects).load.find { |item| item.key == created[:key] }
      started_at = Time.now
      raw_lines = [
        "=== [#{started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ===",
        JSON.generate("type" => "item.completed", "item" => { "type" => "agent_message", "text" => "Debug reply." })
      ]
      File.write(agent.raw_log_path, "#{raw_lines.join("\n")}\n")
      File.write(HQ::LOG_FILE, "token=super-secret-token-value #{agent.key} Memory capture failed\n")
      memory = HQ::AgentMemory.new(agent)
      memory.append_user_message!("Debug prompt.", created_at: Time.now)
      memory.append_run_summary!(summary: "Debug summary.", status: "succeeded", created_at: Time.now)

      debug = service.agent_debug(agent.key)
      assert(debug.dig(:memory, :event_types, "user_message") == 1,
             "expected agent debug to count user memory events")
      assert(debug.dig(:memory, :event_types, "run_summary") == 1,
             "expected agent debug to count run summary memory events")
      assert(debug.dig(:memory, :event_types, "system_prompt").to_i.positive?,
             "expected agent debug to count seed system prompt memory events")
      assert(debug.dig(:files, :raw, :exists), "expected agent debug to expose raw log metadata")
      assert(debug[:recent_app_log].first.include?("[REDACTED]"), "expected agent debug app log tail to redact tokens")

      request = HQ::RemoteServer.const_get(:Request).new(
        method: "GET",
        path: "/agents/#{agent.key}/logs",
        query: "type=memory&tail=5",
        headers: {},
        body: ""
      )
      log_response = server.send(:route, service, "GET", "/agents/#{agent.key}/logs", {}, request)
      assert(log_response.dig(:body, :log, :type) == "memory", "expected agent log route to honor type")
      assert(log_response.dig(:body, :log, :tail).any? { |line| line.include?("Debug summary.") },
             "expected agent log route to return bounded memory tail")

      dry_run = service.agent_memory_capture_dry_run(agent.key)
      assert(dry_run[:current_run_line_count] == 1, "expected dry-run capture to inspect current raw run")
      assert(dry_run[:assistant_message_count] == 1, "expected dry-run capture to count assistant messages")

      FileUtils.rm_f(agent.memory_path)
      rebuilt = service.rebuild_agent_memory(agent.key)
      assert(rebuilt[:event_count].positive?, "expected memory rebuild endpoint to write events")
      assert(File.exist?(agent.memory_path), "expected memory rebuild endpoint to create memory jsonl")
    ensure
      replace_constant(HQ, :LOG_FILE, old_log_file) if old_log_file
    end
  end

  def assert_remote_project_payloads_include_status_and_detail
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      agent = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Remote Agent",
        "prompt" => "Work remotely.",
        "agent" => "codex"
      )

      projects = service.projects
      project = projects.find { |item| item[:key] == "web" }
      assert(project, "expected project list to include web")
      assert(project[:group] == "Core", "expected project group")
      assert(project[:status] == "configured", "expected project status")
      detail = service.project("web")
      assert(detail[:pr_number] == "123", "expected PR number")
      assert(detail[:managed_agent_count] == 1, "expected managed-agent count")
      assert(detail[:agent_template_summaries].first[:prompt] == "Default prompt for web.",
             "expected Remote UI project detail to expose full template prompt for agent creation")
      assert(detail.dig(:recent_agent_summary, :key) == agent[:key], "expected recent agent summary")
    end
  end

  def assert_remote_project_reads_use_cached_git_metadata
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      init_project_git_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      cache = HQ::ProjectGitMetadataCache.new
      refresher = HQ::RemoteService.new(registry: registry, project_metadata_cache: cache)
      cache.refresh(refresher.instance_variable_get(:@projects).find { |item| item.key == "web" })
      warm = project_detail_from_cache(registry, cache)
      assert(warm[:branch] == "main" && warm[:commit_hash].to_s.length >= 7 && warm[:dirty_files] == 0,
             "expected refresh to populate git metadata, got #{warm.slice(:branch, :commit_hash, :dirty_files)}")

      git!(workspace, "checkout", "-q", "-b", "feature/cached")
      File.write(File.join(workspace, "dirty.txt"), "dirty\n")
      request = HQ::RemoteService.new(registry: registry, project_metadata_cache: cache)
      git_reads = 0
      request.instance_variable_get(:@projects).each do |project|
        project.define_singleton_method(:read_git_metadata) do
          git_reads += 1
          super()
        end
      end

      request.projects
      detail = request.project("web")
      assert(git_reads.zero?, "expected project reads to skip live git, got #{git_reads} git reads")
      assert(detail[:branch] == "main" && detail[:dirty] == false && detail[:dirty_files].zero?,
             "expected project read to serve cached git metadata, got #{detail.slice(:branch, :dirty, :dirty_files)}")

      cache.refresh(refresher.instance_variable_get(:@projects).find { |item| item.key == "web" })
      refreshed = project_detail_from_cache(registry, cache)
      assert(refreshed[:branch] == "feature/cached" && refreshed[:dirty] == true && refreshed[:dirty_files] == 1,
             "expected refresh to pick up the new branch and dirty file, got #{refreshed.slice(:branch, :dirty, :dirty_files)}")
    end
  end

  def assert_remote_project_git_refresh_keeps_last_good_metadata
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      init_project_git_workspace(workspace)
      File.write(File.join(workspace, "dirty.txt"), "dirty\n")
      registry = registry_for_project(dir, workspace)
      cache = HQ::ProjectGitMetadataCache.new
      refresher = HQ::RemoteService.new(registry: registry, project_metadata_cache: cache)
      cache.refresh(refresher.instance_variable_get(:@projects).find { |item| item.key == "web" })
      good = project_detail_from_cache(registry, cache)
      assert(good[:branch] == "main" && good[:dirty_files] == 1, "expected a good git refresh first")

      git_dir = File.join(workspace, ".git")
      saved_git_dir = File.join(dir, "saved-git")
      FileUtils.mv(git_dir, saved_git_dir)
      File.write(git_dir, "not a git directory\n")
      begin
        cache.refresh(refresher.instance_variable_get(:@projects).find { |item| item.key == "web" })
      ensure
        File.delete(git_dir)
        FileUtils.mv(saved_git_dir, git_dir)
      end
      after_failed_status = project_detail_from_cache(registry, cache)
      assert(after_failed_status[:branch] == "main" && after_failed_status[:dirty_files] == 1,
             "expected failed git status to keep cached metadata, got #{after_failed_status.slice(:branch, :dirty_files)}")

      project = refresher.instance_variable_get(:@projects).find { |item| item.key == "web" }
      project.define_singleton_method(:refresh_metadata!) { raise "simulated refresh crash" }
      cache.refresh(refresher.instance_variable_get(:@projects).find { |item| item.key == "web" })
      assert(HQ::RemoteService.new(registry: registry, project_metadata_cache: cache).projects.any? { |item| item[:key] == "web" },
             "expected project list to keep working after a refresh failure")
      after_crash = project_detail_from_cache(registry, cache)
      assert(after_crash[:branch] == "main" && after_crash[:dirty_files] == 1,
             "expected project detail to keep cached metadata after a refresh failure, got #{after_crash.slice(:branch, :dirty_files)}")
    end
  end

  def assert_remote_project_metadata_refreshes_on_demand
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      init_project_git_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      cache = HQ::ProjectGitMetadataCache.new
      service = HQ::RemoteService.new(registry: registry, project_metadata_cache: cache)
      service.projects
      project = service.instance_variable_get(:@projects).first
      assert(!cache.known?(project), "expected list-only reads to leave metadata cold")
      detail = service.project("web")
      assert(detail[:git_metadata_refreshing], "expected a detail request to schedule background work")
      assert(wait_for_cached_project_branch(registry, cache, "main"), "expected demand to warm metadata")
      cache.close
    end
  end

  def assert_remote_project_partial_git_failure_keeps_last_good_metadata
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      init_project_git_workspace(workspace)
      File.write(File.join(workspace, "dirty.txt"), "dirty\n")
      registry = registry_for_project(dir, workspace)
      cache = HQ::ProjectGitMetadataCache.new
      refresher = HQ::RemoteService.new(registry: registry, project_metadata_cache: cache)
      cache.refresh(refresher.instance_variable_get(:@projects).find { |item| item.key == "web" })
      good = project_detail_from_cache(registry, cache)
      assert(good[:branch] == "main" && good[:commit_hash] && good[:dirty_files] == 1,
             "expected a good git refresh first, got #{good.slice(:branch, :commit_hash, :dirty_files)}")

      failed_status = Open3.capture2("false")[1]
      project = refresher.instance_variable_get(:@projects).find { |item| item.key == "web" }
      project.define_singleton_method(:git_command) do |*args|
        next super(*args) unless args.include?("branch")

        HQ::CommandRunner::Result.new(stdout: "", stderr: "", status: failed_status, timed_out: false)
      end
      cache.refresh(refresher.instance_variable_get(:@projects).find { |item| item.key == "web" })
      after = project_detail_from_cache(registry, cache)
      assert(after[:branch] == "main" && after[:commit_hash] == good[:commit_hash] && after[:dirty_files] == 1,
             "expected a failed branch read to keep every cached value, got #{after.slice(:branch, :commit_hash, :dirty_files)}")
    end
  end

  def assert_remote_project_unborn_branch_reports_no_commit
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      git!(workspace, "init", "-q", "-b", "main")
      registry = registry_for_project(dir, workspace)
      cache = HQ::ProjectGitMetadataCache.new
      cache.refresh(HQ::Project.new(registry.projects.find { |item| item.key == "web" }))
      detail = project_detail_from_cache(registry, cache)
      assert(detail[:commit_hash].nil? && detail[:branch] == "main" && detail[:dirty_files].zero?,
             "expected an unborn branch to report no commit, got #{detail.slice(:branch, :commit_hash, :dirty_files)}")
    end
  end

  def assert_remote_project_reload_does_not_refresh_metadata
    with_remote_temp_store do |dir|
      web = File.join(dir, "web")
      api = File.join(dir, "api")
      secret = File.join(dir, "secret")
      [web, api, secret].each { |path| init_project_git_workspace(path) }
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")
      File.write(prompts_path, "custom: Default prompt for %{project_key}.\n")
      File.write(config_path, <<~YAML)
        projects:
          - key: web
            name: Web
            group: Core
            path: #{web}
          - key: api
            name: Api
            group: Core
            path: #{api}
          - key: secret
            name: Secret
            group: Core
            path: #{secret}
            hidden: true
      YAML
      registry = HQ::Registry.new(path: config_path, system_prompts_path: prompts_path)
      cache = HQ::ProjectGitMetadataCache.new
      service = HQ::RemoteService.new(registry: registry, project_metadata_cache: cache)
      service.send(:reload_projects_from_registry!)

      assert(service.instance_variable_get(:@projects).all? { |item| !cache.known?(item) },
             "expected registry reload to leave all projects cold without Git reads")
      hidden = service.instance_variable_get(:@projects).find { |item| item.key == "secret" }
      assert(!cache.known?(hidden), "expected hidden projects to stay out of the git refresh")
    end
  end

  def assert_remote_project_hung_git_refresh_is_bounded
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      FileUtils.mkdir_p(File.join(workspace, ".git"))
      registry = registry_for_project(dir, workspace)
      cache = HQ::ProjectGitMetadataCache.new
      with_hung_git(dir) do |pid_file|
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        cache.refresh(HQ::Project.new(registry.projects.find { |item| item.key == "web" }))
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        assert(elapsed < 5, "expected a hung git to stop after its timeout, took #{elapsed.round(2)}s")
        assert_hung_git_children_gone(pid_file)
        detail = project_detail_from_cache(registry, cache)
        assert(detail[:git_metadata_known] == false,
               "expected a hung first read to report unknown git state, got #{detail.slice(:git_metadata_known)}")
      end
    end
  end

  # Synchronized, not timed: git stays hung until this test writes the release file. The GET must answer
  # while git is still hung. A synchronous startup refresh blocks the accept loop, so the GET times out.
  def assert_remote_server_accepts_requests_while_git_hangs
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      FileUtils.mkdir_p(File.join(workspace, ".git"))
      registry = registry_for_project(dir, workspace)
      with_controlled_hung_git(dir) do |git|
        server = HQ::RemoteServer.new(host: "127.0.0.1", port: 0, registry: registry, token: "", output: StringIO.new)
        thread, port = RemoteFixture.start(server)
        begin
          assert(get_while_git_hangs(port, "/projects").code == "200", "expected list-only startup to answer")
          assert(!File.exist?(git.pid_file), "startup and project lists must not launch metadata Git")
          response = get_while_git_hangs(port, "/projects/web")
          wait_for_hung_git_start(git.pid_file)
          assert(response.code == "200", "expected /projects/web to answer while git hangs, got #{response.code}")
          project = JSON.parse(response.body).fetch("project")
          assert(project["git_metadata_known"] == false && project["dirty"].nil?, "expected unknown git state while git hangs")
          readers = Array.new(8) { Thread.new { get_while_git_hangs(port, "/projects/web") } }
          assert(readers.map(&:value).all? { |reply| reply.code == "200" }, "concurrent detail reads must not wait for Git")
          assert(File.readlines(git.pid_file).length == 1, "concurrent HTTP detail reads must share one Git refresh")
        ensure
          File.write(git.release_file, "")
          server.shutdown
          thread.join(10)
        end
        assert(!thread.alive?, "expected the remote server to stop on shutdown")
        assert_hung_git_children_gone(git.pid_file)
      end
    end
  end

  def assert_closed_project_request_does_not_enqueue_git
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      init_project_git_workspace(workspace)
      cache = HQ::ProjectGitMetadataCache.new
      snapshots = Queue.new
      git_commands = Queue.new
      cache.define_singleton_method(:request) do |*args, **kwargs|
        snapshot = super(*args, **kwargs)
        snapshots << snapshot
        snapshot
      end
      server = HQ::RemoteServer.new(registry: registry_for_project(dir, workspace), token: "",
                                    project_metadata_cache: cache, output: StringIO.new)
      entered = Queue.new
      release = Queue.new
      server.define_singleton_method(:route) do |service, *args|
        service.instance_variable_get(:@projects).each do |project|
          project.define_singleton_method(:git_command) do |*command|
            git_commands << command
            super(*command)
          end
        end
        entered << true
        release.pop
        super(service, *args)
      end
      client, peer = Socket.pair(:UNIX, :STREAM, 0)
      worker = Thread.new { server.send(:handle_client, client) }
      begin
        peer.write("GET /projects/web HTTP/1.1\r\nHost: localhost\r\n\r\n")
        Timeout.timeout(5) { entered.pop }
        peer.close
        release << true
        assert(worker.join(5), "expected a disconnected detail request to finish")
        cache.close
        snapshot = Timeout.timeout(5) { snapshots.pop }
        assert(!snapshot[:refreshing], "closed HTTP requests must not enqueue new metadata demand")
        assert(git_commands.empty?, "closed HTTP requests must start zero metadata Git commands")
      ensure
        release << true
        peer.close unless peer.closed?
        worker.join(5)
        cache.close
      end
    end
  end

  def get_while_git_hangs(port, path)
    http = Net::HTTP.new("127.0.0.1", port)
    http.open_timeout = 5
    http.read_timeout = 5
    http.get(path)
  rescue Net::OpenTimeout, Net::ReadTimeout
    raise "GET #{path} did not answer within 5 s while git was hung"
  end

  # Fake git that records its PID and waits for the release file. The child leads its own process group,
  # so ensure can stop it and its children with one targeted group signal if the test fails early.
  def with_controlled_hung_git(dir)
    fake_bin = File.join(dir, "fake-bin")
    pid_file = File.join(dir, "hung-git.pids")
    release_file = File.join(dir, "release-git")
    FileUtils.mkdir_p(fake_bin)
    git_path = File.join(fake_bin, "git")
    File.write(git_path, "#!/bin/sh\necho $$ >> \"#{pid_file}\"\nwhile [ ! -e \"#{release_file}\" ]; do sleep 0.05; done\nexit 1\n")
    File.chmod(0o755, git_path)
    old_path = ENV["PATH"]
    old_timeout = replace_constant(HQ::Project, :GIT_COMMAND_TIMEOUT, 60)
    ENV["PATH"] = "#{fake_bin}#{File::PATH_SEPARATOR}#{old_path}"
    yield Struct.new(:pid_file, :release_file).new(pid_file, release_file)
  ensure
    ENV["PATH"] = old_path if old_path
    replace_constant(HQ::Project, :GIT_COMMAND_TIMEOUT, old_timeout) if old_timeout
    kill_owned_fixture_pids(pid_file) if pid_file
  end

  def kill_owned_fixture_pids(pid_file)
    return unless File.exist?(pid_file)

    File.read(pid_file).split.map(&:to_i).each do |pid|
      Process.kill("KILL", -pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end
  end

  # Card 712 timing requirement, guarded by work rather than wall-clock time: warm reads of the three
  # endpoints must not load the agent store or run git, however many agents exist.
  def assert_warm_schedule_setup_and_project_reads_do_bounded_work
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      FileUtils.mkdir_p(File.join(workspace, ".git"))
      registry = registry_for_project(dir, workspace)
      agents = Array.new(200) do |index|
        HQ::ManagedAgent.new(key: "bulk-#{index}", name: "Bulk #{index}", project_key: "web",
                             template_key: "default", workspace: workspace, prompt: "Work.")
      end
      HQ::AgentStore.new([]).save(agents)
      service = HQ::RemoteService.new(registry: registry, agent_list_cache: HQ::AgentListCache.new(max_age: 60),
                                      project_metadata_cache: HQ::ProjectGitMetadataCache.new)
      service.send(:load_all_agents)
      store = service.instance_variable_get(:@agent_store)
      store.define_singleton_method(:load_with_poll_events) { |**| raise "unexpected full agent load" }
      git_reads = 0
      service.instance_variable_get(:@projects).each do |project|
        project.define_singleton_method(:read_git_metadata) do
          git_reads += 1
          raise "unexpected live git read"
        end
      end

      schedules = service.schedules
      setup = service.setup_summary
      detail = service.project("web")
      assert(git_reads.zero?, "expected warm reads to run no git, got #{git_reads}")
      assert(detail[:managed_agent_count] == agents.length, "expected warm project read to count the cached agents")
      assert(schedules.is_a?(Hash) || schedules.is_a?(Array), "expected schedules payload")
      assert(setup.is_a?(Hash), "expected setup summary payload")
    end
  end

  def assert_remote_project_first_failed_read_is_unknown
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      git_file = File.join(workspace, ".git")
      File.write(git_file, "not a git directory\n")
      registry = registry_for_project(dir, workspace)
      cache = HQ::ProjectGitMetadataCache.new
      cache.refresh(HQ::Project.new(registry.projects.find { |item| item.key == "web" }))
      failed = project_detail_from_cache(registry, cache)
      assert(failed[:git_metadata_known] == false, "expected a failed first read to report unknown git state")
      failed_list = HQ::RemoteService.new(registry: registry, project_metadata_cache: cache).projects.find { |item| item[:key] == "web" }
      assert(!failed_list.key?(:dirty) && !failed_list.key?(:git_metadata_known),
             "expected the project list to omit git state, so the resource snapshot cannot hold stale git values")

      File.delete(git_file)
      init_project_git_workspace(workspace)
      cache.refresh(HQ::Project.new(registry.projects.find { |item| item.key == "web" }))
      recovered = project_detail_from_cache(registry, cache)
      assert(recovered[:git_metadata_known] == true && recovered[:branch] == "main",
             "expected a later successful read to report known git state, got #{recovered.slice(:git_metadata_known, :branch)}")
    end
  end

  # Fake git that records its PID and then sleeps. CommandRunner must stop it on timeout and leave no child behind.
  def with_hung_git(dir)
    fake_bin = File.join(dir, "fake-bin")
    pid_file = File.join(dir, "hung-git.pids")
    FileUtils.mkdir_p(fake_bin)
    git_path = File.join(fake_bin, "git")
    File.write(git_path, "#!/bin/sh\necho $$ >> \"#{pid_file}\"\nexec sleep 60\n")
    File.chmod(0o755, git_path)
    old_path = ENV["PATH"]
    old_timeout = replace_constant(HQ::Project, :GIT_COMMAND_TIMEOUT, 0.5)
    original_wait = HQ::CommandRunner.method(:wait_for)
    # Start the short hang deadline only after the shell has recorded its PID.
    # Under load spawn can return before the child gets CPU time. Keep the real
    # runner's timeout, process-group termination and reap path under test.
    HQ::CommandRunner.define_singleton_method(:wait_for) do |pid, timeout|
      RemoteServerTest.wait_for_hung_git_start(pid_file) if timeout == 0.5
      original_wait.call(pid, timeout)
    end
    HQ::CommandRunner.singleton_class.send(:private, :wait_for)
    ENV["PATH"] = "#{fake_bin}#{File::PATH_SEPARATOR}#{old_path}"
    yield pid_file
  ensure
    ENV["PATH"] = old_path if old_path
    replace_constant(HQ::Project, :GIT_COMMAND_TIMEOUT, old_timeout) if old_timeout
    HQ::CommandRunner.define_singleton_method(:wait_for, original_wait) if original_wait
    HQ::CommandRunner.singleton_class.send(:private, :wait_for) if original_wait
    kill_owned_fixture_pids(pid_file) if pid_file
  end

  def wait_for_hung_git_start(pid_file)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    until File.file?(pid_file) && !File.read(pid_file).strip.empty?
      raise "fake git did not start" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep(0.02)
    end
  end

  def assert_hung_git_children_gone(pid_file)
    pids = File.exist?(pid_file) ? File.read(pid_file).split.map(&:to_i) : []
    assert(!pids.empty?, "expected the fake git to start")
    pids.each do |pid|
      alive = begin
        Process.kill(0, pid)
        true
      rescue Errno::ESRCH
        false
      end
      assert(!alive, "expected fake git #{pid} to be gone after its timeout")
    end
  end

  def project_detail_from_cache(registry, cache)
    HQ::RemoteService.new(registry: registry, project_metadata_cache: cache).project("web")
  end

  def wait_for_cached_project_branch(registry, cache, branch)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
    loop do
      return true if project_detail_from_cache(registry, cache)[:branch] == branch
      return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep(0.05)
    end
  end

  def init_project_git_workspace(workspace)
    write_project_workspace(workspace)
    File.write(File.join(workspace, "README.md"), "web\n")
    git!(workspace, "init", "-q", "-b", "main")
    git!(workspace, "config", "user.email", "tycho@example.test")
    git!(workspace, "config", "user.name", "Tycho Test")
    git!(workspace, "add", ".")
    git!(workspace, "commit", "-q", "-m", "initial")
  end

  def assert_remote_project_git_diff_payload
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      File.write(File.join(workspace, "tracked.txt"), "one\n")
      git!(workspace, "init")
      git!(workspace, "config", "user.email", "tycho@example.test")
      git!(workspace, "config", "user.name", "Tycho Test")
      git!(workspace, "config", "diff.mnemonicPrefix", "true")
      git!(workspace, "add", ".")
      git!(workspace, "commit", "-m", "initial")
      File.write(File.join(workspace, "tracked.txt"), "one\ntwo\n")
      File.write(File.join(workspace, "notes draft.txt"), "draft\n")

      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      diff = service.project_git_diff("web", scope: "worktree")
      tracked = diff[:files].find { |file| file[:path] == "tracked.txt" }
      untracked = diff[:files].find { |file| file[:path] == "notes draft.txt" }
      assert(diff[:scope] == "worktree", "expected worktree diff scope")
      assert(tracked, "expected tracked file diff")
      assert(tracked[:hunks].first[:lines].any? { |line| line[:kind] == "added" && line[:content] == "two" },
             "expected tracked additions to be parsed")
      assert(untracked && untracked[:status] == "untracked", "expected untracked files to be represented")
      assert(untracked[:additions] == 1, "expected untracked text additions to be counted")

      server = HQ::RemoteServer.new
      request = HQ::RemoteServer.const_get(:Request).new(
        method: "GET",
        path: "/projects/web/git/diff",
        query: "scope=all",
        headers: {},
        body: ""
      )
      response = server.send(:route, service, "GET", "/projects/web/git/diff", {}, request)
      assert(response.dig(:body, :diff, :scope) == "all", "expected git diff route to honor query scope")

      status = server.send(:route, service, "GET", "/projects/web/git/status", {}, nil)
      assert(status.dig(:body, :git, :dirty), "expected git status route to report dirty workspace")
      assert(status.dig(:body, :git, :dirty_files).to_i >= 2, "expected git status route to count dirty files")
    end
  end

  def assert_remote_project_workspace_routes
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      FileUtils.mkdir_p(File.join(workspace, "docs"))
      File.write(File.join(workspace, "docs", "guide.md"), "# Guide\n")
      File.binwrite(File.join(workspace, "diagram.png"), "\x89PNG\r\n\x1A\n".b)
      File.write(File.join(workspace, ".env"), "TOKEN=secret\n")
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      server = HQ::RemoteServer.new

      listing_request = HQ::RemoteServer::Request.new(
        method: "GET",
        path: "/projects/web/workspace",
        query: "path=docs&limit=50",
        headers: {},
        body: ""
      )
      listing = server.send(:route, service, "GET", listing_request.path, {}, listing_request)
      assert(listing[:body].dig(:workspace, :path) == "docs", "expected workspace listing route")
      assert(listing[:body].dig(:workspace, :entries, 0, :path) == "docs/guide.md",
             "expected workspace routes to return relative paths")
      assert(!listing[:body].inspect.include?(workspace), "expected workspace API responses to hide host paths")

      search_request = HQ::RemoteServer::Request.new(
        method: "GET",
        path: "/projects/web/workspace/search",
        query: "query=guide",
        headers: {},
        body: ""
      )
      search = server.send(:route, service, "GET", search_request.path, {}, search_request)
      assert(search[:body].dig(:workspace, :query) == "guide", "expected workspace search route to preserve the query contract")
      assert(search[:body].dig(:workspace, :entries, 0, :path) == "docs/guide.md", "expected workspace search to return project-relative fuzzy matches")

      preview_request = HQ::RemoteServer::Request.new(
        method: "GET",
        path: "/projects/web/workspace/preview",
        query: "path=docs%2Fguide.md",
        headers: {},
        body: ""
      )
      preview = server.send(:route, service, "GET", preview_request.path, {}, preview_request)
      assert(preview[:body].dig(:preview, :content) == "# Guide\n", "expected text preview route")
      assert(preview[:body].dig(:preview, :format) == "markdown" && preview[:body].dig(:preview, :editable),
             "expected workspace preview route to classify editable Markdown")

      image_request = HQ::RemoteServer::Request.new(
        method: "GET",
        path: "/projects/web/workspace/image",
        query: "path=diagram.png",
        headers: {},
        body: ""
      )
      image = server.send(:route, service, "GET", image_request.path, {}, image_request)
      assert(image[:content_type] == "image/png" && image[:body].start_with?("\x89PNG".b),
             "expected workspace images to use the scoped binary endpoint")
      assert(image.dig(:headers, "X-Content-Type-Options") == "nosniff", "expected workspace images to disable MIME sniffing")

      authenticated_server = HQ::RemoteServer.new(registry: registry, token: "synthetic-image-token", output: StringIO.new)
      ["/projects/web/workspace/image?path=diagram.png", "/attachments/unregistered/blob"].each do |path|
        [nil, "wrong-token", "synthetic-image-token"].each do |token|
          accepted, client = Socket.pair(:UNIX, :STREAM, 0)
          worker = Thread.new { authenticated_server.send(:handle_client, accepted) }
          authorization = token ? "Authorization: Bearer #{token}\r\n" : ""
          client.write("GET #{path} HTTP/1.1\r\nHost: localhost\r\n#{authorization}\r\n")
          response = Timeout.timeout(5) { client.read }
          expected = token != "synthetic-image-token" ? 401 : path.start_with?("/projects/") ? 200 : 404
          assert(response.start_with?("HTTP/1.1 #{expected}"), "expected image resource authentication before lookup")
          if expected == 200
            assert(response.end_with?("\x89PNG\r\n\x1A\n".b), "expected exact image bytes after authentication")
          end
        ensure
          client&.close unless client&.closed?
          accepted&.close unless accepted&.closed?
          worker&.join(5)
        end
      end

      saved = server.send(
        :route,
        service,
        "PUT",
        "/projects/web/workspace/file",
        { "path" => "docs/guide.md", "content" => "# Updated\n", "version" => preview[:body].dig(:preview, :version) },
        nil
      )
      assert(saved.dig(:body, :preview, :content) == "# Updated\n", "expected workspace writes to return a fresh preview")
      assert(File.read(File.join(workspace, "docs", "guide.md")) == "# Updated\n", "expected workspace writes to stay project-scoped")

      deleted = server.send(
        :route,
        service,
        "DELETE",
        "/projects/web/workspace/file",
        { "path" => "docs/guide.md", "version" => saved.dig(:body, :preview, :version) },
        nil
      )
      assert(deleted.dig(:body, :deleted, :path) == "docs/guide.md", "expected workspace delete route to return the relative path")
      assert(!File.exist?(File.join(workspace, "docs", "guide.md")), "expected workspace delete route to stay project-scoped")

      traversal = HQ::RemoteServer::Request.new(
        method: "GET",
        path: "/projects/web/workspace",
        query: "path=%2e%2e%2foutside",
        headers: {},
        body: ""
      )
      begin
        server.send(:route, service, "GET", traversal.path, {}, traversal)
        raise "expected encoded traversal to be rejected"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 400 && e.details[:code] == "invalid_path", "expected sanitized workspace path error")
        assert(!e.message.include?(workspace), "expected workspace errors to hide host paths")
      end

      begin
        service.project_workspace("wrong-project")
        raise "expected wrong project routing to fail"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 404, "expected wrong project routing to stay project-scoped")
      end
    end
  end

  def assert_remote_project_update_route_edits_metadata
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      server = HQ::RemoteServer.new

      updated = server.send(
        :route,
        service,
        "PATCH",
        "/projects/web",
        {
          "name" => "Web Renamed",
          "group" => "Ops",
          "agent" => "claude",
          "model" => "sonnet",
          "reasoning_effort" => "low"
        },
        nil
      )
      project = updated.dig(:body, :project)
      assert(project[:name] == "Web Renamed", "expected updated project name in response")
      assert(project[:group] == "Ops", "expected updated project group in response")
      assert(project[:path] == workspace, "expected project workspace path to stay unchanged")
      assert(project[:agent] == "claude", "expected default harness to update")
      assert(project[:model] == "sonnet", "expected project model to update")
      assert(project[:reasoning_effort] == "low", "expected project effort to update")
      assert(project[:pr_url].end_with?("/pull/123"), "expected PR URL to stay unchanged")

      persisted = YAML.safe_load(File.read(registry.path), aliases: true)
      entry = persisted["projects"].find { |item| item["key"] == "web" }
      assert(entry["name"] == "Web Renamed", "expected updated project name to persist")
      assert(entry["group"] == "Ops", "expected updated project group to persist")
      assert(entry["path"] == workspace, "expected persisted workspace path to stay unchanged")
      assert(entry["agent"] == "claude", "expected default harness to persist")
      assert(entry["model"] == "sonnet", "expected model to persist")
      assert(entry["reasoning_effort"] == "low", "expected effort to persist")
      assert(entry["pr_url"].end_with?("/pull/123"), "expected PR URL to stay unchanged")

      begin
        server.send(:route, service, "PATCH", "/projects/web", { "path" => File.join(dir, "other") }, nil)
        raise "expected Remote project path edits to be rejected"
      rescue HQ::RemoteServer::Error => e
        assert(e.message.include?("path cannot be changed"), "expected immutable path error")
      end

      begin
        server.send(:route, service, "PATCH", "/projects/web", { "pr_url" => "https://github.com/example/web/pull/12" }, nil)
        raise "expected Remote project PR URL edits to be rejected"
      rescue HQ::RemoteServer::Error => e
        assert(e.message.include?("pr_url cannot be changed"), "expected immutable PR URL error")
      end
    end
  end

  def assert_remote_agent_model_and_effort_payloads
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")
      File.write(config_path, <<~YAML)
        projects:
          - key: web
            name: Web
            path: #{workspace}
            agent: codex
            model: gpt-5.1-codex-max
            reasoning_effort: low
      YAML
      File.write(prompts_path, <<~YAML)
        custom: Default prompt for %{project_key}.
        reviewer:
          name: Reviewer
          prompt: Review %{project_key}.
          agent: claude
          model: sonnet
          reasoning_effort: xhigh
      YAML
      registry = HQ::Registry.new(path: config_path, system_prompts_path: prompts_path)
      service = HQ::RemoteService.new(registry: registry)

      project = service.project("web")
      reviewer_template = project[:agent_template_summaries].find { |item| item[:key] == "reviewer" }
      assert(reviewer_template[:model] == "sonnet", "expected project detail to expose template model")
      assert(reviewer_template[:reasoning_effort] == "xhigh",
             "expected project detail to expose template reasoning effort")

      inherited = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Inherited",
        "prompt" => "Use project defaults."
      )
      assert(inherited[:model] == "gpt-5.1-codex-max", "expected created agent to inherit project model")
      assert(inherited[:reasoning_effort] == "low", "expected created agent to inherit project effort")

      updated = service.update_agent(
        inherited[:key],
        "model" => "opus",
        "reasoning_effort" => "max"
      )
      assert(updated[:model] == "opus", "expected update payload to save model")
      assert(updated[:reasoning_effort] == "max", "expected update payload to save effort")

      cloned = service.clone_agent(updated[:key], {})
      assert(cloned.dig(:agent, :model) == "opus", "expected clone to copy source model")
      assert(cloned.dig(:agent, :reasoning_effort) == "max", "expected clone to copy source effort")

      cleared = service.update_agent(updated[:key], "model" => "", "reasoning_effort" => "")
      assert(cleared[:model].nil?, "expected blank model update to clear model")
      assert(cleared[:reasoning_effort].nil?, "expected blank effort update to clear effort")

      pi = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Pi Agent",
        "prompt" => "Use Pi.",
        "agent" => "pi",
        "model" => "openai-codex/gpt-5.4",
        "reasoning_effort" => "high"
      )
      assert(pi[:agent] == "pi", "expected Remote API payload to preserve Pi harness selection")
      assert(pi[:model] == "openai-codex/gpt-5.4", "expected Remote API payload to preserve Pi model")
      assert(pi[:reasoning_effort] == "high", "expected Remote API payload to preserve Pi thinking level")
      assert(pi[:skill_trigger] == "/skill:", "expected Remote API payload to expose Pi skill invocation")
    end
  end

  def assert_remote_hidden_settings_filter_projects_and_agents
    with_remote_temp_store do |dir|
      prompts_path = File.join(dir, "system_prompts.yml")
      config_path = File.join(dir, "hq.yml")
      workspaces = %w[web-charlie worker docs].to_h do |key|
        path = File.join(dir, key)
        FileUtils.mkdir_p(path)
        [key, path]
      end
      File.write(config_path, <<~YAML)
        groups:
          Cookpad:
            hidden: true
        projects:
          - key: web-charlie
            name: Web Charlie
            group: Cookpad
            path: #{workspaces["web-charlie"]}
            hidden: false
          - key: worker
            name: Worker
            group: Cookpad
            path: #{workspaces["worker"]}
          - key: docs
            name: Docs
            group: Personal
            path: #{workspaces["docs"]}
      YAML
      File.write(prompts_path, <<~YAML)
        custom: Default prompt for %{project_key}.
      YAML
      registry = HQ::Registry.new(path: config_path, system_prompts_path: prompts_path)
      agents = [
        hidden_test_agent("web-charlie-agent-1", "web-charlie", workspaces["web-charlie"]),
        hidden_test_agent("worker-agent-1", "worker", workspaces["worker"]),
        hidden_test_agent("worker-archived-agent", "worker", workspaces["worker"]),
        hidden_test_agent("docs-agent-1", "docs", workspaces["docs"])
      ]
      HQ::AgentStore.new(registry.projects).save(agents)
      service = HQ::RemoteService.new(registry: registry)

      assert(service.projects.map { |project| project[:key] }.include?("web-charlie"),
             "expected explicit project hidden false to stay visible")
      assert(!service.projects.map { |project| project[:key] }.include?("worker"),
             "expected group-hidden project to be omitted from normal project list")
      visible_agent_keys = service.agents.map { |agent| agent[:key] }
      assert(visible_agent_keys.include?("web-charlie-agent-1") && visible_agent_keys.include?("docs-agent-1"),
             "expected normal agent list to include visible project agents")
      assert(!visible_agent_keys.include?("worker-agent-1"),
             "expected normal agent list to omit agents for hidden projects")
      begin
        service.submit_prompt("docs-agent-1", "prompt" => "Attach", "parent_agent_key" => "worker-agent-1")
        raise "expected hidden delegation parent to be rejected"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 404, "expected hidden delegation parent to be non-enumerable")
      end
      HQ::AgentStore.new(registry.projects).archive_agent!("worker-archived-agent")
      assert(service.archived_agents.dig(:pagination, :total).zero?,
             "expected hidden archives to stay out of discovery")
      legacy_record = HQ::AgentArchiveStore.new.find("worker-archived-agent")
      legacy_manifest = HQ::FileStore.read_json(legacy_record.manifest_path, fallback: {})
      legacy_manifest.delete("project_hidden_at_archive")
      HQ::FileStore.write_json(legacy_record.manifest_path, legacy_manifest)
      FileUtils.touch(File.dirname(File.dirname(legacy_record.manifest_path)))
      service_projects = service.instance_variable_get(:@projects)
      service.instance_variable_set(:@projects, service_projects.reject { |project| project.key == "worker" })
      assert(service.archived_agents.dig(:pagination, :total).zero?,
             "expected legacy archives for missing projects to fail closed")
      service.instance_variable_set(:@projects, service_projects)
      begin
        service.agent("worker-archived-agent")
        raise "expected hidden archived agent detail to be hidden"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 404, "expected hidden archived agent detail to return 404")
      end
      begin
        service.project("worker")
        raise "expected hidden project detail to be hidden"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 404, "expected hidden project detail to return 404")
      end

      settings = service.hidden_settings
      worker = settings[:projects].find { |project| project[:key] == "worker" }
      assert(worker[:hidden] == true && worker[:visibility_source] == "group",
             "expected hidden settings to expose group-inherited hidden project")

      updated = service.update_hidden_setting("scope" => "group", "key" => "Cookpad", "hidden" => false)
      assert(updated[:groups].find { |group| group[:name] == "Cookpad" }[:hidden_config] == false,
             "expected Remote hidden settings to update group hidden config")
      assert(service.projects.map { |project| project[:key] }.include?("worker"),
             "expected group visibility change to reveal inherited projects")
      assert(service.agents.map { |agent| agent[:key] }.include?("worker-agent-1"),
             "expected group visibility change to reveal inherited project agents")
      assert(service.archived_agents.dig(:pagination, :total).zero?,
             "expected legacy archives without immutable visibility to remain hidden")

      service.update_hidden_setting("scope" => "project", "key" => "docs", "hidden" => true)
      assert(!service.projects.map { |project| project[:key] }.include?("docs"),
             "expected project hidden setting to remove project from normal list")
      assert(!service.agents.map { |agent| agent[:key] }.include?("docs-agent-1"),
             "expected project hidden setting to remove its agents from normal list")
      persisted = YAML.safe_load(File.read(config_path), permitted_classes: [Symbol], aliases: true)
      assert(persisted.dig("groups", "Cookpad", "hidden") == false,
             "expected group hidden setting to persist to hq.yml")
      assert(persisted["projects"].find { |project| project["key"] == "docs" }["hidden"] == true,
             "expected project hidden setting to persist to hq.yml")
    end
  end

  def assert_remote_response_style_settings
    with_remote_temp_store do |dir|
      path = File.join(dir, "config", "response_style.md")
      FileUtils.mkdir_p(File.dirname(path))
      with_env_values("TYCHO_RESPONSE_STYLE_PATH" => path) do
        workspace = File.join(dir, "workspace")
        write_project_workspace(workspace)
        service = HQ::RemoteService.new(registry: registry_for_project(dir, workspace))
        server = HQ::RemoteServer.new

        fetched = server.send(:route, service, "GET", "/settings/response-style", {}, nil)
        assert(fetched.dig(:body, :response_style, :path) == path,
               "expected response style settings to expose the configured path")
        assert(fetched.dig(:body, :response_style, :exists) == false,
               "expected a missing response style to be an addable empty state")

        created_text = "Lead with the result.\n"
        created = server.send(
          :route,
          service,
          "PATCH",
          "/settings/response-style",
          { "content" => created_text },
          nil
        )
        assert(created.dig(:body, :response_style, :exists) == true,
               "expected saving the empty state to create a response style")
        assert(File.read(path) == created_text, "expected response style creation to persist")

        agent = service.create_agent(
          "project_key" => "web",
          "template_key" => "custom",
          "name" => "Styled Agent",
          "prompt" => "Use the global style.",
          "agent" => "codex"
        )
        assert(agent[:response_style_source] == "global",
               "expected agents without an override to report the active global response style")

        updated_text = "Write plainly. Keep technical precision.\n"
        updated = server.send(
          :route,
          service,
          "PATCH",
          "/settings/response-style",
          { "content" => updated_text },
          nil
        )
        assert(updated.dig(:body, :response_style, :content) == updated_text,
               "expected response style update to return saved content")
        assert(File.read(path) == updated_text, "expected response style update to persist atomically")
        assert(File.read("#{path}.bak") == "Lead with the result.\n",
               "expected response style update to retain a backup")

        deleted = server.send(:route, service, "DELETE", "/settings/response-style", {}, nil)
        assert(deleted.dig(:body, :response_style, :exists) == false,
               "expected removing a response style to return the addable empty state")
        assert(!File.exist?(path), "expected removing a response style to delete the configured file")
        assert(service.agent(agent[:key])[:response_style_source] == "disabled",
               "expected agents without an override to report disabled when the global style is removed")
        assert(File.read("#{path}.bak") == "Lead with the result.\n",
               "expected removing a response style to retain its existing backup")

        begin
          server.send(:route, service, "PATCH", "/settings/response-style", { "content" => 123 }, nil)
          raise "expected non-string response style content to fail"
        rescue HQ::RemoteServer::Error => e
          assert(e.status == 400, "expected invalid response style content to return a bad request")
        end
      end
    end
  end

  def assert_remote_schedule_routes
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for(dir, workspace)
      File.write(File.join(HQ::USER_SCHEDULES_DIR, "weekly.md"), "Run weekly review.\n")
      File.write(HQ::SCHEDULES_FILE, <<~YAML)
        schedules:
          - key: weekday
            cron: "0 9 * * 1-5"
            target:
              type: agent
              project_key: web
              message: "Run maintenance."
          - key: weekly-file
            cron: "0 12 * * 1"
            target:
              type: agent
              project_key: web
              message_source: file
              message_file: schedules/weekly.md
      YAML
      daemon_supervisor = FakeScheduleDaemonSupervisor.new
      service = HQ::RemoteService.new(registry: registry, schedule_daemon_supervisor: daemon_supervisor)
      server = HQ::RemoteServer.new

      listed = server.send(:route, service, "GET", "/schedules", {}, nil)
      assert(listed.dig(:body, :schedules).length == 2, "expected schedule list route")
      assert(listed.dig(:body, :daemon, :status) == "stopped", "expected schedule daemon status")
      assert(listed.dig(:body, :schedules, 0, :message_source) == "inline", "expected editable message source in payload")
      assert(listed.dig(:body, :schedules, 0, :message) == "Run maintenance.", "expected editable message in payload")

      message = server.send(:route, service, "GET", "/schedules/weekly-file/message", {}, nil)
      assert(message.dig(:body, :message, :message_file) == "schedules/weekly.md",
             "expected schedule message route to expose message_file")
      assert(message.dig(:body, :message, :content) == "Run weekly review.\n",
             "expected schedule message route to read markdown")
      updated_message = server.send(:route, service, "PATCH", "/schedules/weekly-file/message",
                                    { "content" => "Updated weekly review.\n" }, nil)
      assert(updated_message.dig(:body, :message, :content) == "Updated weekly review.\n",
             "expected schedule message route to save markdown")
      assert(File.read(File.join(HQ::USER_SCHEDULES_DIR, "weekly.md")) == "Updated weekly review.\n",
             "expected schedule message route to persist markdown")

      created = server.send(:route, service, "POST", "/schedules", {
                              "key" => "daily",
                              "name" => "Daily check",
                              "cron" => "15 10 * * *",
                              "timezone" => "UTC",
                              "project_key" => "web",
                              "agent_name" => "Daily Agent",
                              "agent" => "claude",
                              "model" => "claude-opus-5",
                              "reasoning_effort" => "high",
                              "system_message" => "Daily system context.",
                              "message_source" => "inline",
                              "message" => "Check the project.",
                              "policy" => {
                                "overlap" => "queue",
                                "missed" => "skip_missed",
                                "archive_previous_agent" => false
                              }
                            }, nil)
      assert(created[:status] == 201, "expected schedule create route")
      assert(created.dig(:body, :schedule, :key) == "daily", "expected created schedule payload")
      assert(created.dig(:body, :schedule, :project_key) == "web", "expected created schedule project")
      assert(created.dig(:body, :schedule, :system_message) == "Daily system context.",
             "expected created schedule system message")
      assert(created.dig(:body, :schedule, :agent) == "claude" &&
             created.dig(:body, :schedule, :model) == "claude-opus-5" &&
             created.dig(:body, :schedule, :reasoning_effort) == "high",
             "expected API schedule creation to return execution overrides")
      assert(created.dig(:body, :schedule, :policy, "overlap") == "skip",
             "expected schedule policy to use the fixed overlap default")

      updated = server.send(:route, service, "PATCH", "/schedules/daily", {
                              "key" => "daily",
                              "name" => "Daily check edited",
                              "cron" => "30 11 * * 1-5",
                              "timezone" => "local",
                              "project_key" => "web",
                              "agent" => "",
                              "model" => "",
                              "reasoning_effort" => "",
                              "system_message" => "Updated system context.",
                              "message_source" => "inline",
                              "message" => "Check weekdays.",
                              "policy" => {
                                "overlap" => "queue",
                                "missed" => "skip_missed",
                                "archive_previous_agent" => false
                              }
                            }, nil)
      assert(updated.dig(:body, :schedule, :name) == "Daily check edited", "expected schedule update route")
      assert(updated.dig(:body, :schedule, :cron) == "30 11 * * 1-5", "expected updated schedule cron")
      assert(updated.dig(:body, :schedule, :system_message) == "Updated system context.",
             "expected updated schedule system message")
      assert(updated.dig(:body, :schedule, :agent).nil? && updated.dig(:body, :schedule, :model).nil? &&
             updated.dig(:body, :schedule, :reasoning_effort).nil?,
             "expected empty API values to clear execution overrides")
      assert(updated.dig(:body, :schedule, :policy) == {
        "overlap" => "skip",
        "missed" => "run_once_on_start",
        "archive_previous_agent" => true
      }, "expected schedule update to ignore removed advanced policy options")
      stored_daily = YAML.safe_load_file(HQ::SCHEDULES_FILE).fetch("schedules").find { |item| item["key"] == "daily" }
      assert(!stored_daily.key?("enabled"), "expected schedule saves to drop enabled config")
      assert(!stored_daily.key?("policy"), "expected schedule saves to drop policy config")

      loop_agent = service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Review session",
        "prompt" => "Work on the open pull request.",
        "agent" => "codex"
      )
      loop_ends_at = Time.now + 3_600
      begin
        server.send(:route, service, "POST", "/agents/#{loop_agent[:key]}/loop-schedule", {
                      "schedule_key" => "daily",
                      "name" => "Duplicate loop",
                      "interval_minutes" => 10,
                      "ends_at" => loop_ends_at.iso8601,
                      "message" => "Check for reviews."
                    }, nil)
        raise "expected duplicate loop schedule key to fail"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 400, "expected duplicate loop schedule key to return a bad request")
      end
      untouched_agent = service.send(:load_all_agents).find { |item| item.key == loop_agent[:key] }
      assert(untouched_agent.schedule_key.to_s.empty?,
             "expected invalid loop creation to leave the existing session unscheduled")
      schedule_prompts = HQ::AgentMemory.new(untouched_agent).events.select do |event|
        event["type"] == "system_prompt" && event.dig("metadata", "prompt_role") == "schedule"
      end
      assert(schedule_prompts.empty?, "expected invalid loop creation not to alter session memory")

      begin
        with_stubbed_agent_start_error("loop start failed") do
          server.send(:route, service, "POST", "/agents/#{loop_agent[:key]}/loop-schedule", {
                        "schedule_key" => "broken-loop",
                        "name" => "Broken loop",
                        "interval_minutes" => 10,
                        "ends_at" => loop_ends_at.iso8601,
                        "message" => "Check for reviews."
                      }, nil)
        end
        raise "expected failed loop start to return an error"
      rescue HQ::RemoteServer::Error => e
        assert(e.status == 409, "expected failed loop start to return a conflict")
      end
      rolled_back_agent = service.send(:load_all_agents).find { |item| item.key == loop_agent[:key] }
      rolled_back_schedules = YAML.safe_load_file(HQ::SCHEDULES_FILE).fetch("schedules")
      assert(rolled_back_agent.schedule_key.to_s.empty?,
             "expected failed loop start to restore the agent schedule association")
      assert(rolled_back_schedules.none? { |item| item["key"] == "broken-loop" },
             "expected failed loop start to remove the created schedule")
      assert(!HQ::ScheduleStore.new.load.key?("broken-loop"),
             "expected failed loop start to remove the created schedule state")
      rolled_back_prompts = HQ::AgentMemory.new(rolled_back_agent).events.select do |event|
        event["type"] == "system_prompt" && event.dig("metadata", "prompt_role") == "schedule"
      end
      assert(rolled_back_prompts.empty?, "expected failed loop start to restore agent memory")

      loop_response = with_stubbed_agent_start do
        server.send(:route, service, "POST", "/agents/#{loop_agent[:key]}/loop-schedule", {
                      "schedule_key" => "review-loop",
                      "name" => "Review loop",
                      "interval_minutes" => 10,
                      "ends_at" => loop_ends_at.iso8601,
                      "message" => "Check for new PR reviews and address actionable feedback."
                    }, nil)
      end
      assert(loop_response[:status] == 201, "expected agent loop creation route")
      assert(loop_response.dig(:body, :schedule, :target_agent_key) == loop_agent[:key],
             "expected loop schedule to target the existing session")
      assert(loop_response.dig(:body, :schedule, :cron) == "*/10 * * * *",
             "expected loop interval to become a normal cron schedule")
      assert(loop_response.dig(:body, :schedule, :ends_at) == loop_ends_at.iso8601,
             "expected loop schedule to retain its end time")
      assert(loop_response.dig(:body, :agent, :schedule_key) == "review-loop",
             "expected the existing session to gain the loop schedule association")
      assert(daemon_supervisor.calls.include?([:start, nil, false]),
             "expected loop creation to start a stopped scheduler daemon")
      stored_loop = YAML.safe_load_file(HQ::SCHEDULES_FILE).fetch("schedules").find do |item|
        item["key"] == "review-loop"
      end
      assert(stored_loop.dig("target", "agent_key") == loop_agent[:key],
             "expected loop target session to persist in schedules.yml")
      assert(stored_loop.dig("target", "system_message").include?("owned by the Tycho schedule"),
             "expected loop schedule to persist the normal schedule system prompt")
      loop_state = HQ::ScheduleStore.new.load.fetch("review-loop")
      assert(loop_state.last_target_key == loop_agent[:key] && loop_state.run_count == 1,
             "expected the immediate first loop run to use the existing session")

      loop_memory_before_removal = File.binread(
        service.send(:load_all_agents).find { |item| item.key == loop_agent[:key] }.memory_path
      )
      removed_loop = server.send(:route, service, "DELETE", "/schedules/review-loop", {}, nil)
      assert(removed_loop.dig(:body, :deleted), "expected conversation schedule removal to delete the schedule")
      assert(removed_loop.dig(:body, :detached_agent_keys) == [loop_agent[:key]],
             "expected schedule removal to identify the preserved session")
      assert(removed_loop.dig(:body, :agents, 0, :key) == loop_agent[:key],
             "expected schedule removal to return every detached agent for immediate reconciliation")
      assert(removed_loop.dig(:body, :agent, :key) == loop_agent[:key] &&
             removed_loop.dig(:body, :agent, :schedule_key).nil? &&
             removed_loop.dig(:body, :agent, :scheduled) == false,
             "expected schedule removal to return an immediately detached agent payload")
      detached_loop_agent = service.send(:load_all_agents).find { |item| item.key == loop_agent[:key] }
      assert(detached_loop_agent && detached_loop_agent.schedule_key.nil? && !detached_loop_agent.scheduled?,
             "expected the scheduled session to remain active as an ordinary agent")
      assert(File.binread(detached_loop_agent.memory_path) == loop_memory_before_removal,
             "expected schedule removal to preserve the complete session memory")
      assert(!HQ::ScheduleStore.new.load.key?("review-loop") &&
             YAML.safe_load_file(HQ::SCHEDULES_FILE).fetch("schedules").none? { |item| item["key"] == "review-loop" },
             "expected schedule removal to stop future automatic runs in config and runtime state")
      ordinary_prompt = service.submit_prompt(loop_agent[:key], "prompt" => "Continue manually.", "start" => false)
      assert(ordinary_prompt.dig(:agent, :schedule_key).nil? &&
             ordinary_prompt.fetch(:conversation).any? { |block| block[:content] == "Continue manually." },
             "expected the detached agent to accept ordinary prompts without losing history")

      paused = server.send(:route, service, "POST", "/schedules/weekday/pause", {}, nil)
      assert(paused.dig(:body, :schedule, :paused), "expected schedule pause route")

      resumed = server.send(:route, service, "POST", "/schedules/weekday/resume", {}, nil)
      assert(!resumed.dig(:body, :schedule, :paused), "expected schedule resume route")

      refreshed = with_stubbed_agent_start do
        server.send(:route, service, "POST", "/schedules/weekday/refresh-session", {}, nil)
      end
      assert(refreshed.dig(:body, :agent, :key), "expected refresh-session route to start a fresh scheduled session")
      assert(refreshed.dig(:body, :schedule, :run_count) == 1,
             "expected refresh-session route to reset the new session run count")

      refreshed_state = HQ::ScheduleStore.new.load.fetch("weekday")
      refreshed_state.mark_stopped!
      HQ::ScheduleStore.new.save("weekday" => refreshed_state)
      resumed_run = with_stubbed_agent_start do
        server.send(:route, service, "POST", "/schedules/weekday/resume-and-run", {}, nil)
      end
      assert(resumed_run.dig(:body, :agent, :key) == refreshed.dig(:body, :agent, :key),
             "expected resume-and-run route to keep the current scheduled session")
      assert(resumed_run.dig(:body, :schedule, :run_count) == 2,
             "expected resume-and-run route to create a new run")

      reloaded = server.send(:route, service, "POST", "/schedules/reload", {}, nil)
      assert(reloaded.dig(:body, :ok), "expected schedule reload route")

      started = server.send(:route, service, "POST", "/schedules/daemon/start", { "interval" => 17 }, nil)
      assert(started[:status] == 202, "expected schedule daemon start route to be accepted")
      assert(started.dig(:body, :started), "expected schedule daemon start payload")
      assert(daemon_supervisor.calls.include?([:start, 17, false]), "expected start route to use separate daemon supervisor")

      stopped = server.send(:route, service, "POST", "/schedules/daemon/stop", {}, nil)
      assert(stopped[:status] == 202, "expected schedule daemon stop route to be accepted")
      assert(stopped.dig(:body, :stopped), "expected schedule daemon stop payload")

      restarted = server.send(:route, service, "POST", "/schedules/daemon/restart", { "dry_run" => true }, nil)
      assert(restarted[:status] == 202, "expected schedule daemon restart route to be accepted")
      assert(restarted.dig(:body, :restarted), "expected schedule daemon restart payload")
      assert(daemon_supervisor.calls.include?([:restart, nil, true, nil]), "expected restart route to use separate daemon supervisor")

      HQ::ScheduleStore.new.save(
        "daily" => HQ::ScheduleState.new(key: "daily", status: "paused", enabled: false, run_count: 1, skip_count: 0)
      )
      deleted = server.send(:route, service, "DELETE", "/schedules/daily", {}, nil)
      assert(deleted.dig(:body, :deleted), "expected schedule delete route")
      assert(!HQ::ScheduleStore.new.load.key?("daily"), "expected schedule delete to clear runtime state")
      persisted = YAML.safe_load_file(HQ::SCHEDULES_FILE)
      assert(Array(persisted["schedules"]).none? { |entry| entry["key"] == "daily" },
             "expected deleted schedule to be removed from schedules.yml")
    end
  end

  def assert_remote_setup_payload_includes_readiness
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      write_archived_config(dir)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(
        registry: registry,
        server_url: "http://127.0.0.1:7373",
        public_url: "http://hq.tailnet.test:7373/",
        auth_required: true,
        restartable: true
      )

      setup = service.setup
      summary = service.setup_summary
      assert(setup[:ui_url] == "http://127.0.0.1:7373/", "expected local UI URL")
      assert(setup[:public_ui_url] == "http://hq.tailnet.test:7373/", "expected public UI URL")
      assert(setup.dig(:tailscale, :https) == false, "expected HTTP Tailscale state")
      assert(setup.dig(:auth, :required), "expected auth state")
      assert(setup.dig(:auth, :status) == "token required", "expected required auth status")
      assert(setup.dig(:server, :restartable), "expected setup payload to expose Remote restart readiness")
      assert(setup.dig(:server, :update, :available) == false,
             "expected source Remote service to report Homebrew updates unavailable")
      assert(setup.dig(:build, :version) == HQ::VERSION, "expected setup payload to expose Tycho version")
      assert(setup.dig(:build, :asset_version).to_s.length == 12, "expected setup payload to expose Remote UI build")
      assert(setup.dig(:counts, :projects) == 1, "expected active project count")
      assert(setup.dig(:counts, :archived_projects) == 1, "expected archived project count")
      assert(setup[:refresh_intervals] == { active_ms: 5_000, idle_ms: 10_000, hidden_ms: 30_000 },
             "expected refresh intervals to use the 5s, 10s, and 30s policy")
      assert(setup[:harnesses].map { |item| item[:name] }.sort == %w[
        agy claude claude-wrapper codex codex-wrapper dsh opencode opencode-wrapper pi pi-wrapper
      ],
             "expected harness readiness entries")
      custom_profiles = setup[:harnesses].select { |item| item[:name].end_with?("-wrapper") }
      assert(custom_profiles.to_h { |item| [item[:name], item[:adapter]] } == {
        "claude-wrapper" => "claude",
        "codex-wrapper" => "codex",
        "opencode-wrapper" => "opencode",
        "pi-wrapper" => "pi"
      }, "expected Remote readiness to retain every custom profile adapter")
      codex_profile = custom_profiles.find { |item| item[:name] == "codex-wrapper" }
      assert(codex_profile[:commands] == ["env", "CUSTOM_GATEWAY=[configured]", "codex-wrapper"],
             "expected Remote readiness to redact custom profile environment values")
      claude = setup[:harnesses].find { |item| item[:name] == "claude" }
      claude_models = Array(claude[:model_suggestions]).map { |item| item[:value] }
      assert(claude_models == %w[claude-fable-5-2 claude-opus-5-6 claude-opus-5-5 claude-sonnet-5-6 claude-haiku-5-5],
             "expected Claude readiness to expose only current Anthropic model aliases")
      assert(setup[:tools].map { |item| item[:name] }.sort == %w[tailscale],
             "expected optional tool readiness entries")
      assert(summary[:harnesses].empty? && summary[:tools].empty? && summary.dig(:skill_installation, :harnesses).empty?,
             "expected setup summary to skip cold harness, tool, and skill diagnostics")
      assert(summary.slice(:build, :counts, :config, :onboarding, :refresh_intervals) ==
             setup.slice(:build, :counts, :config, :onboarding, :refresh_intervals),
             "expected setup summary to preserve shell and onboarding metadata")
      assert(setup.dig(:schema, :valid) == true, "expected valid result schemas")
      assert(setup[:schema] == { valid: true, path: HQ::AGENT_RESULT_SCHEMA },
             "expected setup to report ordinary result-schema readiness")
      assert(setup.dig(:config, :prompt_template_count) == 1, "expected prompt template count")
      schedule_prompt_template = setup.dig(:config, :schedule_system_message_template).to_s
      assert(schedule_prompt_template.include?("%{title}"),
             "expected setup payload to expose a title-aware schedule system message template")
      assert(schedule_prompt_template.include?("did not complete a requested change, answer, commit, review, or deliverable"),
             "expected schedule template to share strict no-action guidance")
      assert(setup[:safety].any? { |line| line.include?("Running agents") }, "expected safety defaults")
    end
  end

  def assert_remote_update_is_local_and_homebrew_gated
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      updater = Struct.new(:calls) do
        def status
          { available: true, detail: "Homebrew update ready" }
        end

        def update!
          self.calls += 1
          { updated: true, detail: "Tycho updated", executable: "tycho" }
        end
      end.new(0)
      daemon_supervisor = FakeScheduleDaemonSupervisor.new
      service = HQ::RemoteService.new(
        registry: registry_for_project(dir, workspace),
        tycho_updater: updater,
        schedule_daemon_supervisor: daemon_supervisor
      )
      server = HQ::RemoteServer.new(
        restart_command: [RbConfig.ruby, "bin/tycho", "serve"],
        logger: Logger.new(StringIO.new),
        output: StringIO.new
      )

      assert(service.setup.dig(:server, :update, :available), "expected setup to expose local update readiness")
      response = server.send(:route, service, "POST", "/update", {}, nil)
      assert(response[:status] == 202 && response.dig(:body, :update, :updated) && response.dig(:body, :restarting),
             "expected local update route to restart the updated local server")
      assert(updater.calls == 1, "expected local update route to call only its local updater")
      assert(daemon_supervisor.calls.include?([:restart_if_running, ["tycho", "schedule", "daemon"]]),
             "expected local update route to restart the scheduler daemon")
      assert(server.instance_variable_get(:@restart_requested),
             "expected local update route to schedule its own post-response replacement")
      assert(!HQ::RemoteBroker::RESOURCE_ROOTS.include?("update"),
             "expected broker proxy boundaries to exclude server update operations")
    end
  end

  def assert_remote_harness_catalogs_are_configurable
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      server = HQ::RemoteServer.new

      response = server.send(
        :route,
        service,
        "PATCH",
        "/setup/harnesses/claude/catalog",
        {
          "models" => ["claude-custom-1", "claude-custom-1", " gateway/model "],
          "reasoning_efforts" => ["TURBO", "low", ""]
        },
        nil
      )
      claude = response.dig(:body, :setup, :harnesses).find { |item| item[:name] == "claude" }
      model_values = Array(claude[:model_suggestions]).map { |item| item[:value] }

      assert(model_values.include?("claude-custom-1"), "expected saved custom model to appear in readiness")
      assert(model_values.include?("gateway/model"), "expected custom model names to be stripped")
      assert(claude[:configured_model_suggestions] == ["claude-custom-1", "gateway/model"],
             "expected setup to expose persisted custom model rows")
      assert(claude[:configured_reasoning_effort_suggestions] == %w[turbo low],
             "expected setup to expose persisted custom effort rows")
      assert(claude[:reasoning_effort_suggestions].include?("turbo"),
             "expected custom effort to merge into readiness suggestions")
      assert(claude[:catalog_source].include?("hq.yml custom catalog"),
             "expected catalog source to mention custom config")

      persisted = YAML.safe_load(File.read(registry.path), aliases: true)
      assert(persisted.dig("harness_catalogs", "claude", "models") == ["claude-custom-1", "gateway/model"],
             "expected custom model rows to persist in hq.yml")
      assert(persisted.dig("harness_catalogs", "claude", "reasoning_efforts") == %w[turbo low],
             "expected custom effort rows to persist in hq.yml")
    end
  end

  def assert_remote_setup_refreshes_harness_catalogs
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      server = HQ::RemoteServer.new

      HQ::HarnessCatalog.catalog_cache[:sentinel] = true
      response = server.send(:route, service, "POST", "/setup/harnesses/refresh", {}, nil)

      assert(response[:status] == 200, "expected harness refresh route to return ok")
      assert(!HQ::HarnessCatalog.catalog_cache.key?(:sentinel), "expected harness refresh to clear cached catalogs")
      assert(response.dig(:body, :setup, :harnesses).map { |item| item[:name] }.include?("codex"),
             "expected harness refresh to return fresh setup readiness")
    end
  end

  def assert_remote_harness_auth_check_persists_snapshot
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      bin_dir = File.join(dir, "bin")
      write_project_workspace(workspace)
      FileUtils.mkdir_p(bin_dir)
      executable = File.join(bin_dir, "codex")
      File.write(executable, <<~SH)
        #!/bin/sh
        if [ "$1" = "auth" ] && [ "$2" = "status" ]; then
          printf 'authenticated token=never-store-this\\n'
          exit 0
        fi
        exit 1
      SH
      FileUtils.chmod(0o755, executable)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      server = HQ::RemoteServer.new

      with_env_values("TYCHO_CODEX_BIN" => executable) do
        response = server.send(:route, service, "POST", "/setup/harnesses/codex/auth-check", {}, nil)
        codex = response.dig(:body, :setup, :harnesses).find { |item| item[:name] == "codex" }
        persisted = YAML.safe_load(File.read(registry.path), aliases: true)

        assert(response[:status] == 200, "expected harness auth check endpoint to return ok")
        assert(codex.dig(:auth_snapshot, :state) == "authenticated", "expected setup to return auth snapshot")
        assert(codex.dig(:auth_snapshot, :checked_at), "expected snapshot check time")
        assert(persisted.dig("harness_auth_snapshots", "codex", "state") == "authenticated",
               "expected auth snapshot to persist in hq.yml")
        assert(!File.read(registry.path).include?("never-store-this"), "expected auth command output not to persist")
      end
    end
  end

  def assert_remote_setup_uses_shared_executable_resolution
    with_remote_temp_store do |dir|
      home = File.join(dir, "home")
      empty_path = File.join(dir, "empty-bin")
      workspace = File.join(dir, "workspace")
      %w[claude codex opencode pi].each do |command|
        write_test_executable(File.join(home, ".local", "bin", command))
      end
      FileUtils.mkdir_p(empty_path)
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)

      with_env_values(
        "HOME" => home,
        "PATH" => empty_path,
        "TYCHO_CLAUDE_BIN" => nil,
        "TYCHO_CODEX_BIN" => nil,
        "TYCHO_OPENCODE_BIN" => nil,
        "TYCHO_PI_BIN" => nil
      ) do
        setup = HQ::RemoteService.new(registry: registry).setup
        codex = setup[:harnesses].find { |item| item[:name] == "codex" }
        claude = setup[:harnesses].find { |item| item[:name] == "claude" }
        opencode = setup[:harnesses].find { |item| item[:name] == "opencode" }
        pi = setup[:harnesses].find { |item| item[:name] == "pi" }
        assert(codex[:ready] && codex[:path].end_with?("/.local/bin/codex"),
               "expected Remote setup to find fallback Codex")
        assert(codex.key?(:model_suggestions), "expected Codex readiness to expose model suggestions")
        assert(codex.key?(:reasoning_effort_suggestions), "expected Codex readiness to expose effort suggestions")
        assert(claude[:ready] && claude[:path].end_with?("/.local/bin/claude"),
               "expected Remote setup to find fallback Claude")
        assert(claude[:reasoning_effort_suggestions].include?("low"),
               "expected Claude readiness to expose fallback effort suggestions")
        assert(opencode[:ready] && opencode[:path].end_with?("/.local/bin/opencode"),
               "expected Remote setup to find fallback OpenCode")
        assert(opencode[:reasoning_effort_suggestions].include?("high"),
               "expected OpenCode readiness to expose variant suggestions")
        assert(pi[:ready] && pi[:path].end_with?("/.local/bin/pi"),
               "expected Remote setup to find fallback Pi")
        assert(pi[:reasoning_effort_suggestions].include?("xhigh"),
               "expected Pi readiness to expose thinking suggestions")
        assert(pi[:safety_gaps].any? { |gap| gap.include?("no sandbox equivalent") },
               "expected Pi safety gaps in setup payload")
      end
    end
  end

  def assert_remote_setup_finds_mise_shims_outside_inherited_path
    with_remote_temp_store do |dir|
      home = File.join(dir, "home")
      empty_path = File.join(dir, "empty-bin")
      workspace = File.join(dir, "workspace")
      mise_pi = File.join(home, ".local", "share", "mise", "shims", "pi")
      write_test_executable(mise_pi)
      FileUtils.mkdir_p(empty_path)
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)

      with_env_values(
        "HOME" => home,
        "PATH" => empty_path,
        "TYCHO_PI_BIN" => nil
      ) do
        pi = HQ::RemoteService.new(registry: registry).setup[:harnesses].find { |item| item[:name] == "pi" }
        assert(pi[:ready] && pi[:path] == mise_pi,
               "expected Remote setup to find mise-managed Pi when the inherited PATH predates installation")
      end
    end
  end

  def assert_remote_setup_handles_utf8_harness_output_under_ascii_external
    with_remote_temp_store do |dir|
      home = File.join(dir, "home")
      bin_dir = File.join(dir, "bin")
      logs_dir = File.join(dir, "logs")
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p([home, bin_dir, logs_dir])
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      write_opencode_with_table_output(File.join(bin_dir, "opencode"))

      script = <<~RUBY
        require "json"
        require "hq/remote_server"

        registry = HQ::Registry.new(path: ARGV.fetch(0), system_prompts_path: ARGV.fetch(1))
        setup = HQ::RemoteService.new(registry: registry).setup
        body = JSON.pretty_generate(setup: setup)
        raise "expected OpenCode auth provider in setup payload" unless body.include?("anthropic")

        puts body.bytesize
      RUBY
      env = {
        "LC_ALL" => "C",
        "LANG" => "C",
        "HOME" => home,
        "PATH" => bin_dir,
        "TYCHO_LOGS_ROOT" => logs_dir,
        "TYCHO_CLAUDE_BIN" => nil,
        "TYCHO_CODEX_BIN" => nil,
        "TYCHO_OPENCODE_BIN" => File.join(bin_dir, "opencode")
      }
      out, err, status = Open3.capture3(env, RbConfig.ruby, "-Ilib", "-e", script,
                                        registry.path, registry.system_prompts_path)

      assert(status.success?,
             "expected setup payload to serialize under US-ASCII defaults, stdout=#{out.inspect}, stderr=#{err.inspect}")
    end
  end

  def assert_remote_setup_warns_when_public_url_has_no_token
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(
        registry: registry,
        server_url: "http://127.0.0.1:7373",
        public_url: "http://hq.tailnet.test:7373/",
        auth_required: false
      )

      setup = service.setup
      assert(setup.dig(:auth, :required) == false, "expected auth to remain optional")
      assert(setup.dig(:auth, :status) == "token recommended", "expected public URL to recommend token")
      assert(setup.dig(:auth, :warning).to_s.include?("TYCHO_REMOTE_TOKEN"),
             "expected setup auth warning to mention TYCHO_REMOTE_TOKEN")
      assert(setup[:safety].any? { |line| line.include?("TYCHO_REMOTE_TOKEN") },
             "expected setup safety guidance to mention TYCHO_REMOTE_TOKEN")
    end
  end

  def assert_remote_manual_project_creation
    with_remote_temp_store do |dir|
      dir = File.realpath(dir)
      home = File.join(dir, "home")
      outside = File.join(dir, "outside")
      FileUtils.mkdir_p([home, outside])
      starter = File.join(home, "tycho-projects")
      policy = HQ::RemoteProjectCreation.new(home: home, starter_directory: starter)
      assert(policy.prepare!("", key: "new") == File.join(starter, "new"), "expected visible starter folder")
      File.write(File.join(starter, "new", "keep.txt"), "keep")
      assert(policy.prepare!(File.join(starter, "new"), key: "existing") == File.join(starter, "new"), "expected existing folder")
      assert(File.read(File.join(starter, "new", "keep.txt")) == "keep", "expected existing files preserved")
      assert(policy.prepare!("~/tilde", key: "tilde") == File.join(home, "tilde"), "expected server home expansion")
      File.symlink(outside, File.join(home, "escape"))
      File.symlink(File.join(home, "missing"), File.join(home, "dangling"))
      File.symlink(starter, File.join(home, "inside"))
      assert(policy.prepare!(File.join(home, "inside", "linked"), key: "linked") == File.join(starter, "linked"), "expected safe internal symlink")
      File.write(File.join(home, "file"), "keep")
      [outside, "#{home}-other/new", "~/../outside/new", "relative", "~root/new",
       File.join(home, "escape", "new"), File.join(home, "escape"), File.join(home, "dangling"),
       File.join(home, "file"), File.join(home, "missing", "new"), home, "~/bad\0path"].each do |path|
        begin
          policy.prepare!(path, key: "invalid")
          raise "accepted unsafe path #{path.inspect}"
        rescue HQ::RemoteProjectCreation::Error
          # Rejected before registration or writes outside the home.
        end
      end
      assert(Dir.empty?(outside), "expected no outside writes")
      home_link = File.join(dir, "home-link")
      File.symlink(home, home_link)
      alias_policy = HQ::RemoteProjectCreation.new(home: home_link, starter_directory: File.join(home_link, "tycho-projects"))
      assert(alias_policy.prepare!(File.join(home_link, "alias-project"), key: "alias") == File.join(home, "alias-project"), "expected canonical home alias")
      File.symlink(outside, File.join(home, "bad-starter"))
      begin
        HQ::RemoteProjectCreation.new(home: home, starter_directory: File.join(home, "bad-starter")).prepare!("", key: "escape")
        raise "accepted outside starter symlink"
      rescue HQ::RemoteProjectCreation::Error
      end
      assert(Dir.empty?(outside), "expected no writes through starter symlink")

      registry = registry_for_project(dir, outside)
      service = HQ::RemoteService.new(registry: registry)
      server = HQ::RemoteServer.new
      safe_path = File.join(File.realpath(HQ::TYCHO_HOME), "manual-project")
      FileUtils.mkdir_p(File.dirname(safe_path))
      old_home = Dir.method(:home)
      Dir.define_singleton_method(:home) { File.dirname(safe_path) }
      response = server.send(:route, service, "POST", "/projects", {
        "key" => "manual", "name" => "Manual project", "path" => safe_path, "group" => "Personal"
      }, nil)
      assert(response.dig(:body, :project, :path) == File.realpath(safe_path), "expected creation route and persisted path")
      assert(registry.projects.any? { |project| project.key == "web" && project.path == outside }, "expected existing outside project preserved")
      assert(server.send(:route, service, "GET", "/setup/project-creation", {}, nil).dig(:body, :project_creation, :home) == Dir.home, "expected server home metadata")
      begin
        service.create_project("key" => "manual", "name" => "Duplicate", "path" => File.join(safe_path, "duplicate"))
        raise "accepted duplicate key"
      rescue HQ::RemoteService::Error
      end
      assert(!File.exist?(File.join(safe_path, "duplicate")), "expected duplicate rejection before folder creation")
      registry.update_group_hidden!("Private", true)
      begin
        service.create_project("key" => "private", "name" => "Private", "group" => "Private", "path" => File.join(safe_path, "private"))
        raise "accepted hidden group"
      rescue HQ::RemoteService::Error => e
        assert(e.message.include?("group is hidden"), "expected useful hidden group error")
      end
      assert(!File.exist?(File.join(safe_path, "private")), "expected hidden group rejection before folder creation")
    ensure
      Dir.define_singleton_method(:home, old_home) if old_home
    end
  end

  def assert_remote_welcome_onboarding_creates_project
    with_remote_temp_store do |dir|
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")
      dir = File.realpath(dir)
      welcome_path = File.join(dir, "tycho-projects", "welcome")
      old_home = Dir.method(:home)
      Dir.define_singleton_method(:home) { dir }
      old_starter = replace_constant(HQ, :USER_WORKSPACES_DIR, File.dirname(welcome_path))
      old_welcome_path = replace_constant(HQ, :WELCOME_WORKSPACE_DIR, welcome_path)
      File.write(config_path, "projects: []\n")
      File.write(prompts_path, "custom: Default prompt.\n")
      registry = HQ::Registry.new(path: config_path, system_prompts_path: prompts_path)
      service = HQ::RemoteService.new(registry: registry)

      setup = service.setup
      assert(setup.dig(:onboarding, :active) == true, "expected setup payload to mark onboarding active")
      assert(setup.dig(:onboarding, :welcome_workspace_path) == welcome_path,
             "expected setup payload to expose welcome workspace path")

      project = service.create_welcome_project
      persisted = YAML.safe_load(File.read(config_path), permitted_classes: [Symbol], aliases: true)
      entry = persisted["projects"].first

      assert(project[:key] == "welcome", "expected welcome project payload")
      assert(entry["key"] == "welcome", "expected welcome project to persist")
      assert(entry["path"] == welcome_path, "expected persisted welcome workspace path")
      assert(File.exist?(File.join(welcome_path, "README.md")), "expected welcome README")
      assert(service.setup.dig(:onboarding, :active) == false, "expected onboarding to finish after project creation")
    ensure
      replace_constant(HQ, :WELCOME_WORKSPACE_DIR, old_welcome_path) if old_welcome_path
      replace_constant(HQ, :USER_WORKSPACES_DIR, old_starter) if old_starter
      Dir.define_singleton_method(:home, old_home) if old_home
    end
  end

  def assert_remote_welcome_onboarding_exposes_agent_cli_guides
    with_remote_temp_store do |dir|
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")
      File.write(config_path, "projects: []\n")
      File.write(prompts_path, "custom: Default prompt.\n")
      registry = HQ::Registry.new(path: config_path, system_prompts_path: prompts_path)
      setup = HQ::RemoteService.new(registry: registry).setup
      guides = setup.dig(:onboarding, :agent_cli_guides)

      assert(guides.map { |guide| guide[:key] } == %w[codex claude opencode pi dsh],
             "expected onboarding CLI guides for each built-in harness")
      guides.each do |guide|
        assert(guide[:install_command].to_s.length.positive?, "expected #{guide[:key]} install command")
        assert(guide[:verify_command].to_s.end_with?("--version"), "expected #{guide[:key]} verification command")
        assert(guide[:setup].to_s.length.positive?, "expected #{guide[:key]} setup guidance")
        assert(guide[:documentation_url].to_s.start_with?("https://"), "expected #{guide[:key]} official docs URL")
      end
    end
  end

  def assert_remote_server_restart_route_schedules_restart
    output = StringIO.new
    server = HQ::RemoteServer.new(
      restart_command: [RbConfig.ruby, "bin/tycho", "serve", "--port", "7374"],
      logger: Logger.new(StringIO.new),
      output: output
    )
    closed = false
    listener = Object.new
    listener.define_singleton_method(:closed?) { closed }
    listener.define_singleton_method(:close) { closed = true }
    server.instance_variable_set(:@server, listener)

    response = server.send(:route, Object.new, "POST", "/server/restart", {})

    assert(response[:status] == 202, "expected restart route to return accepted")
    assert(response.dig(:body, :restarting), "expected restart route to acknowledge restart")
    assert(response.dig(:body, :command) == RbConfig.ruby, "expected restart route to expose command head")
    assert(response.dig(:headers, "Cache-Control").include?("no-store"),
           "expected restart route to disable caching for the restart response")
    assert(response.dig(:headers, "Clear-Site-Data") == "\"cache\"",
           "expected restart route to ask the browser to clear cached assets")
    assert(server.instance_variable_get(:@restart_requested), "expected restart route to mark restart requested")
    assert(server.instance_variable_get(:@shutdown), "expected restart route to request server shutdown")
    assert(closed, "expected restart route to close the listening socket")

    unavailable = HQ::RemoteServer.new(logger: Logger.new(StringIO.new), output: StringIO.new)
    begin
      unavailable.send(:route, Object.new, "POST", "/server/restart", {})
      raise "expected non-restartable server to reject restart"
    rescue HQ::RemoteServer::Error => e
      assert(e.status == 409, "expected non-restartable restart to return conflict")
    end

    Dir.mktmpdir("tycho-server-restart") do |dir|
      old_executable = File.join(dir, "Cellar", "tycho", "0.10.2", "bin", "tycho")
      FileUtils.mkdir_p(File.dirname(old_executable))
      File.write(old_executable, "#!/bin/sh\n")
      stable_executable = File.join(dir, "bin", "tycho")
      FileUtils.mkdir_p(File.dirname(stable_executable))
      File.write(stable_executable, "#!/bin/sh\n")
      File.delete(old_executable)
      updated_server = HQ::RemoteServer.new(
        restart_command: [old_executable, "serve", "--port", "7374"],
        logger: Logger.new(StringIO.new),
        output: StringIO.new
      )
      replacement = updated_server.send(:schedule_restart!)
      resolved_stable_executable = stable_executable
      assert(replacement[:command] == resolved_stable_executable,
             "expected Remote restart to resolve the stable Homebrew launcher after upgrade")
      assert(updated_server.instance_variable_get(:@restart_command) == [resolved_stable_executable, "serve", "--port", "7374"],
             "expected Remote restart command to replace the old Cellar executable")
    end
  end

  def assert_remote_broker_lists_configured_servers
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      config_path = File.join(dir, "hq.yml")
      prompts_path = File.join(dir, "system_prompts.yml")
      File.write(config_path, <<~YAML)
        remote_servers:
          - key: office-mac
            name: Office Mac
            icon: computer
            url: http://office-mac.example.test:7373/
            token_env: TYCHO_OFFICE_MAC_TOKEN
        projects:
          - key: web
            name: Web
            path: #{workspace}
      YAML
      File.write(prompts_path, "custom: Default prompt for %{project_key}.\n")
      registry = HQ::Registry.new(path: config_path, system_prompts_path: prompts_path)
      service = HQ::RemoteService.new(registry: registry, server_url: "http://127.0.0.1:7373")
      server = HQ::RemoteServer.new

      response = server.send(:route, service, "GET", "/servers", {}, nil)
      servers = response.dig(:body, :servers)

      assert(servers.map { |item| item[:key] } == %w[local office-mac],
             "expected broker server list to include local and configured remotes")
      assert(servers.first[:local] == true, "expected local broker server to be marked local")
      assert(servers.first[:icon] == "home", "expected local broker server to use the home icon")
      assert(servers.first.keys.sort == %i[auth_configured icon key local name url version],
             "expected broker server list to include only display metadata")
      assert(servers.first[:version] == HQ::VERSION,
             "expected local broker server to expose the running Tycho version")
      remote = servers.last
      assert(remote[:name] == "Office Mac", "expected configured remote display name")
      assert(remote[:icon] == "computer", "expected configured remote icon")
      assert(remote[:url] == "http://office-mac.example.test:7373",
             "expected configured remote URL to be normalized")
      assert(remote[:auth_configured] == false,
             "expected missing token env to avoid exposing credentials as configured")
    end
  end

  def assert_remote_resource_catalog_combines_and_retains_peer_resources
    peer_failing = false
    peer_payload = {
      schema_version: 1,
      build: { version: "0.9.0-peer" },
      server: { update: { available: true, detail: "Homebrew update ready" } },
      agents: [{ key: "peer-agent", name: "Peer Agent", project_key: "peer-project" }],
      projects: [{ key: "peer-project", name: "Peer Project" }]
    }
    handler = lambda do |request|
      if request[:method] == "GET" && request[:path] == "/resources" && !peer_failing
        {
          status: 200,
          content_type: "application/json",
          body: JSON.generate(peer_payload)
        }
      else
        {
          status: 503,
          content_type: "application/json",
          body: JSON.generate(error: "peer unavailable")
        }
      end
    end

    with_fixture_http_server(handler) do |target_url|
      with_remote_temp_store do |dir|
        workspace = File.join(dir, "workspace")
        write_project_workspace(workspace)
        config_path = File.join(dir, "hq.yml")
        prompts_path = File.join(dir, "system_prompts.yml")
        File.write(config_path, <<~YAML)
          remote_servers:
            - key: peer
              name: Peer
              url: #{target_url}
          projects:
            - key: local-project
              name: Local Project
              path: #{workspace}
        YAML
        File.write(prompts_path, "custom: Default prompt for %{project_key}.\n")
        registry = HQ::Registry.new(path: config_path, system_prompts_path: prompts_path)
        local_service_class = Struct.new(:payload) do
          def resource_snapshot
            payload
          end
        end
        local_service = local_service_class.new(
          {
            schema_version: 1,
            build: { version: HQ::VERSION },
            agents: [{ key: "local-agent", name: "Local Agent", project_key: "local-project" }],
            projects: [{ key: "local-project", name: "Local Project" }]
          }
        )
        snapshot_path = File.join(dir, "remote_resources.json")
        catalog = HQ::RemoteResourceCatalog.new(
          max_workers: 2,
          logger: Logger.new(StringIO.new),
          snapshot_path: snapshot_path
        )
        catalog.reconcile(registry: registry, server_url: "http://127.0.0.1:7373")
        catalog.refresh(
          "local",
          registry: registry,
          server_url: "http://127.0.0.1:7373",
          local_service: local_service,
          force: true
        )
        catalog.refresh(
          "peer",
          registry: registry,
          server_url: "http://127.0.0.1:7373",
          local_service: local_service,
          force: true
        )
        wait_for_resource_catalog(catalog) do |snapshot|
          snapshot[:servers].all? { |entry| entry[:status] == "online" }
        end

        snapshot = catalog.snapshot
        local, peer = snapshot[:servers]
        assert(local[:agents].first[:server_key] == "local",
               "expected local catalog resources to carry ownership")
        assert(peer[:agents].first[:server_key] == "peer",
               "expected peer catalog resources to carry ownership")
        assert(peer[:projects].first[:key] == "peer-project",
               "expected peer projects to share the combined catalog")
        assert(local[:version] == HQ::VERSION && peer[:version] == "0.9.0-peer",
               "expected resource catalog servers to expose host and peer Tycho versions")
        listed = HQ::RemoteServer.new(resource_catalog: catalog).send(
          :route,
          HQ::RemoteService.new(registry: registry, server_url: "http://127.0.0.1:7373"),
          "GET",
          "/servers",
          {},
          nil
        )
        listed_peer = listed.dig(:body, :servers).find { |entry| entry[:key] == "peer" }
        assert(listed_peer[:version] == "0.9.0-peer",
               "expected Settings server list to retain the peer version from the resource catalog")
        assert(listed_peer.dig(:update, :available) == true,
               "expected Settings server list to expose only the peer-reported Homebrew update capability")
        assert(File.exist?(snapshot_path), "expected a successful peer refresh to persist its snapshot")
        assert((File.stat(snapshot_path).mode & 0o777) == 0o600,
               "expected persisted peer snapshots to be private")

        peer_failing = true
        catalog.refresh(
          "peer",
          registry: registry,
          server_url: "http://127.0.0.1:7373",
          local_service: local_service,
          force: true
        )
        wait_for_resource_catalog(catalog) do |next_snapshot|
          next_snapshot[:servers].find { |entry| entry[:key] == "peer" }[:status] == "offline"
        end

        stale_peer = catalog.snapshot[:servers].find { |entry| entry[:key] == "peer" }
        assert(stale_peer[:stale] == true, "expected failed peer refreshes to mark cached data stale")
        assert(stale_peer[:agents].first[:key] == "peer-agent",
               "expected stale peer resources to remain visible")
        assert(stale_peer[:retry_after_ms].positive?,
               "expected failed peer refreshes to publish retry backoff")

        restarted_catalog = HQ::RemoteResourceCatalog.new(
          max_workers: 1,
          logger: Logger.new(StringIO.new),
          snapshot_path: snapshot_path
        )
        restarted_catalog.reconcile(registry: registry, server_url: "http://127.0.0.1:7373")
        restored_peer = restarted_catalog.snapshot[:servers].find { |entry| entry[:key] == "peer" }
        assert(restored_peer[:status] == "loading" && restored_peer[:stale] == true,
               "expected a restored peer snapshot to start stale while it reconnects")
        assert(restored_peer[:last_success_at] == peer[:last_success_at],
               "expected a restored peer snapshot to preserve its last successful refresh")
        assert(restored_peer[:version] == "0.9.0-peer",
               "expected a restored peer snapshot to preserve the last known Tycho version")
        assert(restored_peer[:agents].first[:key] == "peer-agent",
               "expected peer agents to survive a broker restart")

        peer_failing = false
        peer_payload = {
          schema_version: 1,
          projects: []
        }
        restarted_catalog.refresh(
          "peer",
          registry: registry,
          server_url: "http://127.0.0.1:7373",
          local_service: local_service,
          force: true
        )
        wait_for_resource_catalog(restarted_catalog) do |next_snapshot|
          next_snapshot[:servers].find { |entry| entry[:key] == "peer" }[:status] == "offline"
        end
        incomplete_peer = restarted_catalog.snapshot[:servers].find { |entry| entry[:key] == "peer" }
        assert(incomplete_peer[:agents].first[:key] == "peer-agent",
               "expected an incomplete successful response to retain the persisted peer snapshot")

        route_server = HQ::RemoteServer.new(resource_catalog: restarted_catalog)
        forgotten = route_server.send(
          :route,
          HQ::RemoteService.new(registry: registry, server_url: "http://127.0.0.1:7373"),
          "DELETE",
          "/servers/peer/resources",
          {},
          nil
        )
        forgotten_peer = forgotten.dig(:body, :servers).find { |entry| entry[:key] == "peer" }
        assert(forgotten_peer[:agents].empty? && forgotten_peer[:last_success_at].nil?,
               "expected the peer cache route to forget persisted resources without removing the server")
        assert(JSON.parse(File.read(snapshot_path)).fetch("servers").empty?,
               "expected forgetting peer resources to clear the disk snapshot")

        peer_payload = {
          schema_version: 1,
          agents: [{ key: "peer-agent", name: "Peer Agent", project_key: "peer-project" }],
          projects: [{ key: "peer-project", name: "Peer Project" }]
        }
        restarted_catalog.refresh(
          "peer",
          registry: registry,
          server_url: "http://127.0.0.1:7373",
          local_service: local_service,
          force: true
        )
        wait_for_resource_catalog(restarted_catalog) do |next_snapshot|
          peer_entry = next_snapshot[:servers].find { |entry| entry[:key] == "peer" }
          peer_entry[:status] == "online" && peer_entry[:agents].any?
        end

        peer_payload = {
          schema_version: 1,
          agents: [],
          projects: []
        }
        restarted_catalog.refresh(
          "peer",
          registry: registry,
          server_url: "http://127.0.0.1:7373",
          local_service: local_service,
          force: true
        )
        wait_for_resource_catalog(restarted_catalog) do |next_snapshot|
          peer_entry = next_snapshot[:servers].find { |entry| entry[:key] == "peer" }
          persisted_entry = JSON.parse(File.read(snapshot_path)).fetch("servers").first
          peer_entry[:status] == "online" &&
            peer_entry[:agents].empty? &&
            persisted_entry.fetch("agents").empty?
        rescue Errno::ENOENT, JSON::ParserError
          false
        end
        authoritative_peer = restarted_catalog.snapshot[:servers].find { |entry| entry[:key] == "peer" }
        assert(authoritative_peer[:agents].empty? && authoritative_peer[:projects].empty?,
               "expected a valid full snapshot to remove agents and projects that no longer exist")

        reloaded_catalog = HQ::RemoteResourceCatalog.new(
          max_workers: 1,
          logger: Logger.new(StringIO.new),
          snapshot_path: snapshot_path
        )
        reloaded_catalog.reconcile(registry: registry, server_url: "http://127.0.0.1:7373")
        reloaded_peer = reloaded_catalog.snapshot[:servers].find { |entry| entry[:key] == "peer" }
        assert(reloaded_peer[:agents].empty? && reloaded_peer[:projects].empty?,
               "expected authoritative remote deletions to remain deleted after restart")

        registry.remove_remote_server!("peer")
        reloaded_catalog.reconcile(registry: registry, server_url: "http://127.0.0.1:7373")
        persisted = JSON.parse(File.read(snapshot_path))
        assert(persisted.fetch("servers").empty?,
               "expected removing a peer to forget its persisted resource snapshot")
      end
    end
  end

  def assert_remote_broker_updates_homebrew_peer
    update_fails = false
    requests = []
    handler = lambda do |request|
      requests << request
      if request[:method] == "POST" && request[:path] == "/update"
        if update_fails
          { status: 409, content_type: "application/json", body: JSON.generate(error: "Updates are available only for Homebrew-installed Tycho.") }
        else
          { status: 202, content_type: "application/json", body: JSON.generate(update: { updated: true }, restarting: true) }
        end
      else
        { status: 404, content_type: "application/json", body: JSON.generate(error: "missing") }
      end
    end

    with_fixture_http_server(handler) do |target_url|
      with_remote_temp_store do |dir|
        workspace = File.join(dir, "workspace")
        write_project_workspace(workspace)
        config_path = File.join(dir, "hq.yml")
        prompts_path = File.join(dir, "system_prompts.yml")
        File.write(config_path, <<~YAML)
          remote_servers:
            - key: homebrew-peer
              name: Homebrew peer
              url: #{target_url}
          projects:
            - key: web
              name: Web
              path: #{workspace}
        YAML
        File.write(prompts_path, "custom: Default prompt.\n")
        registry = HQ::Registry.new(path: config_path, system_prompts_path: prompts_path)
        service = HQ::RemoteService.new(registry: registry)
        server = HQ::RemoteServer.new

        result = server.send(:route, service, "POST", "/servers/homebrew-peer/update", {}, nil)
        assert(result[:status] == 202 && result.dig(:body, "restarting"),
               "expected the dedicated peer update route to return the remote restart acknowledgement")
        assert(requests.last[:method] == "POST" && requests.last[:path] == "/update",
               "expected the peer update route to invoke the existing remote update API")

        request_count = requests.length
        begin
          server.send(:route, service, "POST", "/servers/loopback-7374/update", {}, nil)
          raise "expected an ad-hoc loopback alias to reject peer updates"
        rescue HQ::RemoteServer::Error => e
          assert(e.status == 404 && e.message.include?("configured remote"),
                 "expected updates to require an explicitly configured remote server")
          assert(requests.length == request_count,
                 "expected an ad-hoc loopback update alias not to make a remote request")
        end

        update_fails = true
        begin
          server.send(:route, service, "POST", "/servers/homebrew-peer/update", {}, nil)
          raise "expected a source-installed peer update to fail"
        rescue HQ::RemoteServer::Error => e
          assert(e.status == 409 && e.message.include?("Homebrew-installed"),
                 "expected peer update failures to retain the actionable remote installation error")
        end
      end
    end
  end

  def wait_for_resource_catalog(catalog)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3
    loop do
      snapshot = catalog.snapshot
      return snapshot if yield(snapshot)
      raise "resource catalog refresh timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep(0.01)
    end
  end

  def assert_remote_broker_proxies_configured_server_requests
    old_token = ENV["TYCHO_REMOTE_TARGET_TOKEN"]
    ENV["TYCHO_REMOTE_TARGET_TOKEN"] = "target-secret"
    requests = []
    json_blob = "{\"records\":[{\"path\":\"C:\\\\temp\\\\source\",\"label\":\"雪\"}]}\n"
    handler = lambda do |request|
      requests << request
      case [request[:method], request[:path]]
      when ["POST", "/agents/web-agent-1/messages"]
        {
          status: 200,
          content_type: "application/json",
          body: JSON.generate(
            agent: { key: "web-agent-1", name: "Remote Agent" },
            echoed_query: request[:query],
            echoed_body: JSON.parse(request[:body])
          )
        }
      when ["GET", "/projects/web/workspace"]
        {
          status: 200,
          content_type: "application/json",
          body: JSON.generate(
            workspace: {
              path: "docs",
              parent: "",
              entries: [{ name: "guide.md", path: "docs/guide.md", kind: "file", size_bytes: 8 }],
              offset: 0,
              limit: 100,
              total: 1,
              next_offset: nil,
              truncated: false
            }
          )
        }
      when ["GET", "/attachments/image/blob"]
        {
          status: 200,
          content_type: "image/png",
          body: "png-bytes".b,
          headers: { "X-Content-Type-Options" => "nosniff" }
        }
      when ["GET", "/attachments/json/blob"]
        {
          status: 200,
          content_type: "application/json",
          body: json_blob,
          headers: { "Content-Disposition" => 'attachment; filename="report.json"' }
        }
      when ["GET", "/agents/unauthorized"]
        {
          status: 401,
          content_type: "application/json",
          body: JSON.generate(error: "Unauthorized")
        }
      else
        {
          status: 404,
          content_type: "application/json",
          body: JSON.generate(error: "missing #{request[:path]}")
        }
      end
    end
    with_fixture_http_server(handler) do |target_url|
      with_remote_temp_store do |dir|
        workspace = File.join(dir, "workspace")
        write_project_workspace(workspace)
        config_path = File.join(dir, "hq.yml")
        prompts_path = File.join(dir, "system_prompts.yml")
        File.write(config_path, <<~YAML)
          remote_servers:
            - key: target
              name: Target
              url: #{target_url}
              token_env: TYCHO_REMOTE_TARGET_TOKEN
          projects:
            - key: web
              name: Web
              path: #{workspace}
        YAML
        File.write(prompts_path, "custom: Default prompt for %{project_key}.\n")
        registry = HQ::Registry.new(path: config_path, system_prompts_path: prompts_path)
        service = HQ::RemoteService.new(registry: registry)
        server = HQ::RemoteServer.new

        request = HQ::RemoteServer.const_get(:Request).new(
          method: "POST",
          path: "/servers/target/agents/web-agent-1/messages",
          query: "force=true",
          headers: {},
          body: ""
        )
        proxied = server.send(
          :route,
          service,
          "POST",
          "/servers/target/agents/web-agent-1/messages",
          { "prompt" => "Hello target" },
          request
        )
        assert(proxied[:status] == 200, "expected broker proxy to preserve target success status")
        assert(proxied.dig(:body, "echoed_query") == "force=true",
               "expected broker proxy to preserve query string")
        assert(proxied.dig(:body, "echoed_body", "prompt") == "Hello target",
               "expected broker proxy to forward JSON request body")
        assert(requests.last.dig(:headers, "authorization") == "Bearer target-secret",
               "expected broker proxy to use configured target token")

        workspace_request = HQ::RemoteServer.const_get(:Request).new(
          method: "GET",
          path: "/servers/target/projects/web/workspace",
          query: "path=docs&limit=100",
          headers: {},
          body: ""
        )
        workspace_response = server.send(
          :route,
          service,
          "GET",
          workspace_request.path,
          {},
          workspace_request
        )
        assert(workspace_response.dig(:body, "workspace", "entries", 0, "path") == "docs/guide.md",
               "expected project workspace payloads to stay scoped to the target server")
        assert(requests.last[:path] == "/projects/web/workspace" &&
               requests.last[:query] == "path=docs&limit=100",
               "expected project workspace paths and pagination to survive broker routing")

        blob = server.send(:route, service, "GET", "/servers/target/attachments/image/blob", {}, nil)
        assert(blob[:content_type] == "image/png", "expected broker proxy to preserve target content type")
        assert(blob[:body] == "png-bytes", "expected broker proxy to pass non-JSON response bodies through")
        assert(blob.dig(:headers, "X-Content-Type-Options") == "nosniff",
               "expected broker proxy to preserve safe blob headers")

        json_blob_response = server.send(:route, service, "GET", "/servers/target/attachments/json/blob", {}, nil)
        assert(json_blob_response[:raw_body] && json_blob_response[:content_type] == "application/json",
               "expected broker JSON attachment blobs to remain raw")
        assert(json_blob_response[:body] == json_blob.b,
               "expected broker JSON attachment blobs to preserve source bytes")

        unauthorized = server.send(:route, service, "GET", "/servers/target/agents/unauthorized", {}, nil)
        assert(unauthorized[:status] == 502, "expected target 401 to be mapped away from broker auth")
        assert(unauthorized.dig(:body, :error).include?("rejected broker credentials"),
               "expected target credential failures to be explicit")

        begin
          server.send(:route, service, "GET", "/servers/target/proxy/setup", {}, nil)
          raise "expected peer proxy to reject server-level routes"
        rescue HQ::RemoteServer::Error => e
          assert(e.status == 404, "expected peer proxy restriction to use not found")
        end
      end
    end
  ensure
    if old_token
      ENV["TYCHO_REMOTE_TARGET_TOKEN"] = old_token
    else
      ENV.delete("TYCHO_REMOTE_TARGET_TOKEN")
    end
  end

  def assert_remote_broker_proxies_loopback_peer_requests
    requests = []
    handler = lambda do |request|
      requests << request
      case [request[:method], request[:path]]
      when ["GET", "/agents"]
        {
          status: 200,
          content_type: "application/json",
          body: JSON.generate(agents: [{ key: "peer-agent-1", name: "Peer Agent" }])
        }
      else
        {
          status: 404,
          content_type: "application/json",
          body: JSON.generate(error: "missing #{request[:path]}")
        }
      end
    end

    with_fixture_http_server(handler) do |target_url|
      port = URI.parse(target_url).port
      key = "loopback-#{port}"
      with_remote_temp_store do |dir|
        workspace = File.join(dir, "workspace")
        write_project_workspace(workspace)
        registry = registry_for(dir, workspace)
        service = HQ::RemoteService.new(registry: registry)
        server = HQ::RemoteServer.new

        proxied = server.send(:route, service, "GET", "/servers/#{key}/agents", {}, nil)
        assert(proxied.dig(:body, "agents", 0, "key") == "peer-agent-1",
               "expected loopback peer API request to be proxied")
        assert(!requests.last.fetch(:headers, {}).key?("authorization"),
               "expected ad hoc loopback peer proxy to avoid forwarding browser authorization")
      end
    end
  end

  def assert_remote_broker_logs_recoverable_activity_5xx
    handler = lambda do |request|
      assert(request[:path] == "/activity", "expected focused peer activity request")
      {
        status: 503,
        content_type: "application/json",
        body: JSON.generate(error: "temporary failure for super-secret")
      }
    end

    with_fixture_http_server(handler) do |target_url|
      Dir.mktmpdir("tycho-peer-activity") do |dir|
        workspace = File.join(dir, "workspace")
        write_project_workspace(workspace)
        config_path = File.join(dir, "hq.yml")
        prompts_path = File.join(dir, "system_prompts.yml")
        File.write(config_path, <<~YAML)
          projects:
            - key: web
              name: Web
              path: #{workspace}
          remote_servers:
            - key: failing-peer
              name: Failing peer
              url: #{target_url}
        YAML
        File.write(prompts_path, "custom: Default prompt for %{project_key}.\n")
        registry = HQ::Registry.new(path: config_path, system_prompts_path: prompts_path)
        log_output = StringIO.new
        logger = Logger.new(log_output)
        broker = HQ::RemoteBroker.new(registry: registry, logger: logger)
        request = HQ::RemoteServer.const_get(:Request).new(
          method: "GET",
          path: "/servers/failing-peer/activity",
          headers: { "x-tycho-remote-server-token" => "super-secret" },
          body: ""
        )

        response = broker.proxy("failing-peer", "GET", "/activity", {}, request)
        assert(response[:status] == 503, "expected peer 5xx activity responses to remain recoverable broker results")
        log = log_output.string
        assert(log.include?("failing-peer") && log.include?("/activity") && log.include?("status=503") &&
               log.include?("treating as recoverable"),
               "expected peer activity failure logs to include safe peer, path, status, and recovery context")
        assert(!log.include?("super-secret"), "expected peer activity failure logs to omit credentials")
      end
    end
  end

  def assert_remote_server_persists_added_servers
    requests = []
    handler = lambda do |request|
      requests << request
      case [request[:method], request[:path]]
      when ["GET", "/resources"]
        {
          status: 200,
          content_type: "application/json",
          body: JSON.generate(
            schema_version: 1,
            build: { version: "0.10.1-peer" },
            agents: [{ key: "peer-agent-1", name: "Peer Agent" }],
            projects: []
          )
        }
      when ["GET", "/agents"]
        unless request.dig(:headers, "authorization") == "Bearer target-secret"
          next({
            status: 401,
            content_type: "application/json",
            body: JSON.generate(error: "Unauthorized")
          })
        end
        {
          status: 200,
          content_type: "application/json",
          body: JSON.generate(agents: [{ key: "peer-agent-1", name: "Peer Agent" }])
        }
      when ["GET", "/agents"]
        unless request.dig(:headers, "authorization") == "Bearer target-secret"
          next({
            status: 401,
            content_type: "application/json",
            body: JSON.generate(error: "Unauthorized")
          })
        end
        {
          status: 200,
          content_type: "application/json",
          body: JSON.generate(agents: [{ key: "peer-agent-1", name: "Peer Agent" }])
        }
      else
        {
          status: 404,
          content_type: "application/json",
          body: JSON.generate(error: "missing #{request[:path]}")
        }
      end
    end

    with_fixture_http_server(handler) do |target_url|
      with_remote_temp_store do |dir|
        workspace = File.join(dir, "workspace")
        write_project_workspace(workspace)
        config_path = File.join(dir, "hq.yml")
        prompts_path = File.join(dir, "system_prompts.yml")
        File.write(config_path, <<~YAML)
          projects:
            - key: web
              name: Web
              path: #{workspace}
        YAML
        File.write(prompts_path, "custom: Default prompt for %{project_key}.\n")
        registry = HQ::Registry.new(path: config_path, system_prompts_path: prompts_path)
        service = HQ::RemoteService.new(registry: registry, server_url: "http://127.0.0.1:7373")
        server = HQ::RemoteServer.new

        created = server.send(:route, service, "POST", "/servers", {
          "name" => "tycho-peer",
          "url" => target_url,
          "token" => "target-secret"
        }, nil)

        assert(created[:status] == 201, "expected Remote server add route to create a persisted server")
        assert(created.dig(:body, :server, :key) == "tycho-peer",
               "expected persisted server key to derive from display name")
        persisted = YAML.safe_load(File.read(config_path), aliases: true)
        assert(persisted.dig("remote_servers", 0, "key") == "tycho-peer",
               "expected added server to persist to hq.yml")
        assert(persisted.dig("remote_servers", 0, "url") == target_url.sub(%r{/+\z}, ""),
               "expected persisted server URL to be normalized")
        assert(!persisted.dig("remote_servers", 0).key?("token"),
               "expected UI-entered server token to stay out of hq.yml")
        assert(!persisted.dig("remote_servers", 0).key?("token_encrypted"),
               "expected UI-entered server token to stay out of hq.yml")
        assert(!File.read(config_path).include?("target-secret"),
               "expected Remote server route to avoid writing UI-entered tokens")
        assert(requests.all? { |request| request.dig(:headers, "authorization") == "Bearer target-secret" },
               "expected broker requests to use the provided browser-local token")

        catalog = server.instance_variable_get(:@resource_catalog)
        catalog.refresh(
          "tycho-peer",
          registry: service.registry,
          server_url: service.server_url,
          local_service: service,
          token_override: "target-secret",
          force: true
        )
        wait_for_resource_catalog(catalog) do |snapshot|
          snapshot[:servers].find { |entry| entry[:key] == "tycho-peer" }[:status] == "online"
        end

        refreshed_add = server.send(:route, service, "POST", "/servers", {
          "name" => "tycho-peer",
          "url" => target_url,
          "token" => "target-secret"
        }, nil)
        assert(refreshed_add.dig(:body, :server, :version) == "0.10.1-peer",
               "expected add-or-update response to preserve the cached peer version")

        promoted = server.send(:route, service, "POST", "/servers/tycho-peer/credentials", {
          "token" => "target-secret"
        }, nil)
        credential_path = File.join(dir, "remote_credentials.json")
        assert(promoted[:status] == 200 && promoted.dig(:body, :credential, :state) == "verified",
               "expected browser promotion to verify and persist the credential")
        assert(File.stat(credential_path).mode & 0o777 == 0o600,
               "expected browser-promoted credentials to use private file permissions")
        assert(!promoted.dig(:body, :credential).to_s.include?("target-secret"),
               "expected credential metadata to omit token values")
        assert(promoted.dig(:body, :servers).find { |entry| entry[:key] == "tycho-peer" }[:version] == "0.10.1-peer",
               "expected credential response to preserve the cached peer version")

        updated = server.send(:route, service, "PATCH", "/servers/tycho-peer", {
          "name" => "Studio Mac",
          "icon" => "computer"
        }, nil)
        assert(updated[:status] == 200, "expected Remote server identity update route to succeed")
        assert(updated.dig(:body, :server, :name) == "Studio Mac",
               "expected identity update route to return the new display name")
        assert(updated.dig(:body, :server, :icon) == "computer",
               "expected identity update route to return the new icon")
        assert(updated.dig(:body, :server, :version) == "0.10.1-peer",
               "expected identity update response to preserve the cached peer version")
        persisted_after_update = YAML.safe_load(File.read(config_path), aliases: true)
        assert(persisted_after_update.dig("remote_servers", 0, "name") == "Studio Mac",
               "expected identity update route to persist the display name")
        assert(persisted_after_update.dig("remote_servers", 0, "icon") == "computer",
               "expected identity update route to persist the icon")
        assert(persisted_after_update.dig("remote_servers", 0, "url") == target_url.sub(%r{/+\z}, ""),
               "expected identity update route to preserve the remote URL")

        begin
          server.send(:route, service, "PATCH", "/servers/local", {
            "name" => "Local",
            "icon" => "server"
          }, nil)
          raise "expected local server identity update to fail"
        rescue HQ::RemoteServer::Error => e
          assert(e.status == 400, "expected local server identity update rejection to return bad request")
        end

        proxy_request = HQ::RemoteServer.const_get(:Request).new(
          method: "GET",
          path: "/servers/tycho-peer/agents",
          query: "",
          headers: {},
          body: ""
        )
        proxied = server.send(:route, service, "GET", "/servers/tycho-peer/agents", {}, proxy_request)
        assert(proxied.dig(:body, "agents", 0, "key") == "peer-agent-1",
               "expected the broker to use the Tycho-stored credential after browser promotion")

        deleted = server.send(:route, service, "DELETE", "/servers/tycho-peer", {}, nil)
        assert(deleted[:status] == 200, "expected Remote server delete route to succeed")
        persisted_after_delete = YAML.safe_load(File.read(config_path), aliases: true)
        assert(!persisted_after_delete.key?("remote_servers"),
               "expected deleted server to be removed from hq.yml")
        credentials_after_delete = JSON.parse(File.read(credential_path))
        assert(!credentials_after_delete.fetch("servers").key?("tycho-peer"),
               "expected deleting a peer to remove its Tycho-stored credential")
      end
    end
  end

  def assert_remote_server_allows_tailnet_ad_hoc_servers
    service = HQ::RemoteService.allocate
    service.send(:validate_ad_hoc_remote_url!, "http://vps-cd946cb7.tail952bf7.ts.net:7373")
    service.send(:validate_ad_hoc_remote_url!, "https://vps-cd946cb7.tail952bf7.ts.net")

    begin
      service.send(:validate_ad_hoc_remote_url!, "http://example.com:7373")
      raise "expected public ad hoc host to be rejected"
    rescue HQ::RemoteServer::Error => e
      assert(e.status == 400, "expected public ad hoc host rejection to return bad request")
      assert(e.message.include?("loopback or Tailscale MagicDNS"),
             "expected rejection to explain supported ad hoc host types")
    end
  end

  def assert_server_detects_unauthenticated_non_loopback_bind
    output = StringIO.new
    logger = Logger.new(StringIO.new)
    server = HQ::RemoteServer.new(host: "100.64.0.10", token: "", logger: logger, output: output)

    assert(server.send(:unauthenticated_non_loopback?), "expected tokenless non-loopback bind to be flagged")
  end

  def assert_serve_command_accepts_daemon_mode
    captured = nil
    out = StringIO.new
    err = StringIO.new
    status = HQ::ServeCommand.run(
      ["daemon", "--host", "127.0.0.1", "--port", "7474"],
      executable: "bin/tycho",
      command_prefix: ["serve"],
      out: out,
      err: err,
      server_starter: ->(**kwargs) { captured = kwargs }
    )

    assert(status == 0, "expected serve daemon parser to succeed")
    assert(err.string.empty?, "expected no parser errors, got #{err.string.inspect}")
    assert(captured.fetch(:daemonize) == true, "expected serve daemon to request daemon mode")
    assert(captured.fetch(:explicit_host) == true, "expected explicit host to be preserved")
    assert(captured.dig(:options, :host) == "127.0.0.1", "expected host option to be parsed")
    assert(captured.dig(:options, :port) == 7474, "expected port option to be parsed")
    assert(captured.fetch(:restart_command) == ["bin/tycho", "serve", "daemon", "--host", "127.0.0.1", "--port", "7474"],
           "expected daemon restart command to preserve original argv")
  end

  def assert_remote_push_subscription_lifecycle
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      config = service.push_config

      assert(config[:configured], "expected push config to be ready")
      assert(!config[:public_key].to_s.empty?, "expected push config to expose VAPID public key")
      assert(config[:magic_dns_https_required], "expected push config to require HTTPS for MagicDNS")

      saved = service.save_push_subscription(
        {
          "endpoint" => "https://push.example.test/subscription/1",
          "keys" => {
            "p256dh" => "p256dh-key",
            "auth" => "auth-key"
          }
        },
        user_agent: "Remote UI test"
      )
      assert(saved[:subscribed], "expected subscription save response")
      assert(saved[:subscription_count] == 1, "expected one enabled subscription")
      current_status = service.push_status("endpoint" => "https://push.example.test/subscription/1")
      assert(current_status[:subscribed],
             "expected push config to identify the current browser subscription")
      assert(current_status[:endpoint_host] == "push.example.test" && current_status[:user_agent] == "Remote UI test",
             "expected push status to expose provider and browser diagnostics")
      assert(!current_status.key?(:endpoint) && !current_status.key?(:p256dh) && !current_status.key?(:auth),
             "expected push status to keep capability URLs and encryption keys private")
      assert(!service.push_status("endpoint" => "https://push.example.test/subscription/other")[:subscribed],
             "expected push config not to confuse another browser subscription with this browser")

      disabled = service.disable_push_subscription("endpoint" => "https://push.example.test/subscription/1")
      assert(!disabled[:subscribed], "expected unsubscribe response")
      assert(disabled[:subscription_count].zero?, "expected disabled subscription to be excluded from count")
      assert(!service.push_status("endpoint" => "https://push.example.test/subscription/1")[:subscribed],
             "expected push config to expose a disabled browser subscription as inactive")
    end
  end

  def assert_agent_read_snapshot_atomic_commits
    with_remote_temp_store do |dir|
      store = HQ::AgentStore.new([])
      agent = HQ::ManagedAgent.new(key: "atomic-read", name: "0", project_key: "web",
                                   template_key: "default", workspace: dir, prompt: "0")
      HQ::FileStore.write_json(HQ::AGENTS_FILE, [agent.to_hash])
      writer = Thread.new do
        60.times do |generation|
          record = agent.to_hash.merge("name" => generation.to_s, "prompt" => generation.to_s)
          store.send(:with_exclusive_lock) { HQ::FileStore.write_json(HQ::AGENTS_FILE, [record]) }
        end
      end
      120.times do
        snapshot, signature = store.read_snapshot
        current = snapshot.fetch(0)
        assert(current.name == current.prompt, "snapshot mixed concurrent record generations")
        assert(signature.first.length == 4, "expected a signature from the opened file descriptor")
      end
      writer.value
      snapshot, = store.read_snapshot
      assert(snapshot.first.name == "59", "snapshot must observe the last committed generation")
      File.write(HQ::AGENTS_FILE, "invalid synthetic JSON")
      begin
        store.read_snapshot
        raise "read used a stale backup"
      rescue IOError
        # Recovery belongs to maintenance. Reads fail without restoring retired data.
      end
    ensure
      writer&.join
    end
  end

  def assert_agent_get_after_unrelated_write_skips_maintenance
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      agent = HQ::ManagedAgent.new(key: "read-target", name: "Original", project_key: "web",
                                   template_key: "default", workspace: workspace, prompt: "Work.")
      store = HQ::AgentStore.new([])
      store.save([agent])
      service = HQ::RemoteService.new(registry: registry, web_push_notifier: RecordingPushNotifier.new,
                                      agent_list_cache: HQ::AgentListCache.new(max_age: 60))
      service.send(:load_all_agents)
      service.instance_variable_get(:@agent_store).define_singleton_method(:load_with_poll_events) do |**|
        raise "GET entered lifecycle maintenance"
      end
      assert(service.agent(agent.key)[:name] == "Original", "expected the primed cache to be readable")
      record = agent.to_hash.merge("name" => "Committed")
      HQ::FileStore.write_json(HQ::AGENTS_FILE, [record])
      locked = Queue.new
      release = Queue.new
      holder = Thread.new do
        store.send(:with_exclusive_lock) { locked << true; release.pop }
      end
      locked.pop
      begin
        reader = Thread.new { service.agent(agent.key) }
        assert(reader.join(2), "GET waited for the global maintenance lock")
        assert(reader.value[:name] == "Committed", "GET must see the latest committed record")
        assert(service.conversation_snapshot(agent.key)[:conversation].is_a?(Array), "conversation must use the read path")
      ensure
        release << true
        holder.join
        reader&.join
      end
      HQ::FileStore.write_json(HQ::AGENTS_FILE, [])
      begin
        service.agent(agent.key)
        raise "removed agent remained visible"
      rescue HQ::RemoteService::Error => error
        assert(error.status == 404, "expected missing agent after committed removal")
      end
    end
  end

  def assert_cached_agent_reads_skip_agent_load
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      agent = HQ::ManagedAgent.new(key: "cached-1", name: "Cached", project_key: "web", template_key: "default",
                                   workspace: workspace, prompt: "Work.")
      HQ::AgentStore.new([]).save([agent])
      metadata_cache = HQ::ProjectGitMetadataCache.new
      metadata_cache.refresh(HQ::Project.new(registry.projects.first))
      build = lambda do |max_age|
        HQ::RemoteService.new(registry: registry, web_push_notifier: RecordingPushNotifier.new,
                              agent_list_cache: HQ::AgentListCache.new(max_age: max_age),
                              project_metadata_cache: metadata_cache)
      end
      reads = lambda do |service|
        [service.schedules, service.setup_summary.except(:logs), service.project("web").except(:recent_agent_summary)]
      end
      baseline = reads.call(build.call(0))

      cached = build.call(60)
      cached.send(:load_all_agents)
      store = cached.instance_variable_get(:@agent_store)
      store.define_singleton_method(:load_with_poll_events) { |**| raise "unexpected full agent load" }
      timings = []
      result = nil
      3.times do
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        result = reads.call(cached)
        timings << ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round(1)
      end
      assert(result == baseline, "expected cached schedules, setup summary and project reads to match uncached reads")
      puts "cached agent reads (schedules+setup/summary+project) ms: #{timings.inspect}"
    end
  end

  def assert_remote_agent_push_notifications
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      notifier = RecordingPushNotifier.new
      activity_snapshot = HQ::AgentActivitySnapshot.new
      service = HQ::RemoteService.new(
        registry: registry,
        web_push_notifier: notifier,
        agent_activity_snapshot: activity_snapshot,
        agent_list_cache: HQ::AgentListCache.new(max_age: 60)
      )
      started_at = Time.now - 60

      input_agent = stale_running_agent(
        key: "web-agent-1",
        name: "Web input",
        workspace: workspace,
        started_at: started_at,
        structured_result: {
          "status" => "input_required",
          "summary" => "Needs release confirmation",
          "inquiry" => { "message" => "Release now?" }
        }
      )
      finished_agent = stale_running_agent(
        key: "web-agent-2",
        name: "Web done",
        workspace: workspace,
        started_at: started_at
      )
      no_action_agent = stale_running_agent(
        key: "web-agent-3",
        name: "Web no action",
        workspace: workspace,
        started_at: started_at,
        structured_result: {
          "status" => "no_action_needed",
          "summary" => "Checked pull requests. Nothing needs action."
        }
      )
      delegated_agents = %w[success partial failed blocked input_required no_action_needed].map do |status|
        stale_running_agent(
          key: "delegated-#{status}",
          name: "Delegated #{status}",
          workspace: workspace,
          started_at: started_at,
          structured_result: {
            "status" => status,
            "summary" => "Delegated #{status} outcome."
          },
          delegation_owner: "parent",
          delegation_generation: 1
        )
      end
      delegation_parent = HQ::ManagedAgent.new(
        key: "delegation-parent",
        name: "Delegation parent",
        project_key: "web",
        template_key: "default",
        workspace: workspace,
        prompt: "Coordinate delegated work",
        agent: "codex"
      )
      HQ::AgentMemory.new(delegation_parent).append_inquiry_request!(
        { "message" => "Hold callbacks", "fields" => [] },
        inquiry_id: "parent-hold"
      )
      all_agents = [delegation_parent, input_agent, finished_agent, no_action_agent, *delegated_agents]
      store = HQ::AgentStore.new([])
      delegated_agents.each do |agent|
        store.delegation_coordinator.attach!(
          agents: all_agents,
          child: agent,
          parent_key: delegation_parent.key
        )
      end
      store.delegation_coordinator.set_connected!(
        child_key: "delegated-no_action_needed",
        connected: false
      )
      store.save(all_agents)
      all_agents.each do |agent|
        File.write(File.join(HQ::AGENT_LOGS_DIR, "#{agent.key}.status"), "0")
      end

      refreshed_agents = store.load
      refreshed_input_agent = refreshed_agents.find { |agent| agent.key == "web-agent-1" }
      assert(refreshed_input_agent.status == "awaiting-input",
             "expected a normal agent refresh to observe the completed inquiry run")
      assert(notifier.payloads.empty?,
             "expected the independent refresh not to have access to the push notifier")

      result = service.dispatch_agent_push_notifications!
      assert(result[:events] == 2, "expected two agent push events")
      input_activity = activity_snapshot.snapshot[:agents].find { |agent| agent[:key] == "web-agent-1" }
      assert(input_activity[:awaiting_input] && input_activity[:unread],
             "expected notification reconciliation to publish finalized inquiry activity")
      assert(notifier.payloads.length == 2, "expected two push payloads")
      assert(notifier.payloads.any? { |payload| payload[:title] == "Input needed" },
             "expected requires-response notification")
      assert(notifier.payloads.any? { |payload| payload[:title] == "Done" },
             "expected finished notification")
      assert(notifier.payloads.all? { |payload| payload[:url].start_with?("/#notification/") },
             "expected notification click URLs to use durable notification targets")
      assert(notifier.payloads.all? { |payload| payload[:tag] == "hq:agents" },
             "expected agent notifications to share a group tag")
      assert(notifier.payloads.any? { |payload| payload[:renotify] == true && payload[:silent] == false },
             "expected input-required notifications to renotify audibly")
      assert(notifier.payloads.any? { |payload| payload[:silent] == true },
             "expected finished notifications to be silent")
      assert(notifier.payloads.all? { |payload| payload[:badge_count] == 2 },
             "expected agent notifications to carry the unread app badge count")
      agents = service.agents
      assert(agents.find { |agent| agent[:key] == "web-agent-1" }[:unread],
             "expected finalized input-required agent to be marked unread")
      assert(agents.find { |agent| agent[:key] == "web-agent-2" }[:unread],
             "expected finalized Codex agent to be marked unread")
      no_action_payload = agents.find { |agent| agent[:key] == "web-agent-3" }
      assert(no_action_payload[:last_result] == "no action", "expected no-action agent to expose no-action label")
      assert(!no_action_payload[:unread], "expected no-action agent to stay read")
      delegated_payloads = agents.select { |agent| agent[:key].start_with?("delegated-") }
      assert(delegated_payloads.length == 6 && delegated_payloads.none? { |agent| agent[:unread] },
             "expected every parent-owned terminal outcome to suppress operator unread state")
      delegated_agents.each do |agent|
        summary = File.readlines(agent.memory_path).map { |line| JSON.parse(line) }
                                              .find { |event| event["type"] == "run_summary" }
        assert(summary&.dig("metadata", "notification_suppressed") && summary.dig("metadata", "unread_suppressed"),
               "expected #{agent.key} summary to record both operator-attention suppressions")
      end
      reports = store.delegation_coordinator.delegation_store.reports.select do |report|
        report["parent_agent_key"] == delegation_parent.key
      end
      assert(reports.length == 5 && reports.all? { |report| !report["delivered_at"].to_s.empty? },
             "expected every connected delegated outcome to retain a delivered callback report")
      parent_payload = refreshed_agents.find { |agent| agent.key == delegation_parent.key }
      callback = parent_payload.queued_prompts.find { |entry| entry["source"] == "delegation_callback" }
      assert(callback&.dig("message_metadata", "delegation_reports")&.length == 5,
             "expected connected delegated outcomes to batch into one parent callback")
      assert(reports.none? { |report| report.dig("child", "agent_key") == "delegated-no_action_needed" },
             "expected a disconnected delegated completion to stay out of the callback ledger")
      assert(notifier.payloads.length == 2,
             "expected delegated terminal outcomes to suppress completion pushes while root turns still notify")
      forged_no_action_event = HQ::AgentStore::PollEvent.new(
        agent_key: "web-agent-3",
        from_status: "running",
        to_status: "succeeded",
        run_count: 1
      )
      no_action_result = service.send(:dispatch_agent_push_events, [forged_no_action_event], agents: HQ::AgentStore.new([]).load)
      assert(no_action_result[:events].zero?, "expected no-action events to be ignored by push dispatch")
      assert(notifier.payloads.length == 2, "expected forged no-action event not to send a push payload")
      queued_at = Time.now
      queued_agent = HQ::ManagedAgent.new(
        key: "web-agent-4",
        name: "Queue agent",
        project_key: "web",
        template_key: "default",
        workspace: workspace,
        prompt: "Queued follow-up",
        started_at: queued_at,
        finished_at: queued_at,
        last_exit_code: 0,
        summary: "Run finished",
        unread: true,
        runs: [HQ::ManagedAgent::AgentRun.new(
          started_at: queued_at,
          finished_at: queued_at,
          exit_code: 0,
          status: "succeeded",
          metadata: { "prompt_queue_claim_id" => "claim-1" }
        )]
      )
      queued_event = HQ::AgentStore::PollEvent.new(
        agent_key: queued_agent.key,
        from_status: "running",
        to_status: "succeeded",
        run_count: 1
      )
      queued_result = service.send(:dispatch_agent_push_events, [queued_event], agents: [queued_agent])
      assert(queued_result[:events].zero?, "expected queue-dispatched runs to skip push notifications")
      assert(notifier.payloads.length == 2, "expected queued completion not to send a push payload")
      service.send(:load_all_agents) # prime the shared cache so the reading call takes the cached path
      read_payload = service.mark_agent_read("web-agent-2")
      assert(!read_payload[:unread], "expected explicit reading mutation to clear unread state")
      read_activity = activity_snapshot.snapshot[:agents].find { |agent| agent[:key] == "web-agent-2" }
      assert(!read_activity[:unread], "expected the activity snapshot to show the agent as read right after reading")
      read_agent = service.agents.find { |agent| agent[:key] == "web-agent-2" }
      assert(!read_agent[:unread], "expected explicit reading mutation to persist")

      service.dispatch_agent_push_notifications!
      assert(notifier.payloads.length == 2, "expected duplicate agent push events to be suppressed")
    end
  end

  def assert_queue_failure_notification_lifecycle
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      notifier = RecordingPushNotifier.new
      service = HQ::RemoteService.new(registry:, web_push_notifier: notifier)
      agent = HQ::ManagedAgent.new(
        key: "durable-queue-agent",
        name: "Durable queue agent",
        project_key: "web",
        template_key: "custom",
        workspace: workspace,
        prompt: "Work",
        agent: "codex",
        finished_at: Time.now,
        last_exit_code: 0,
        summary: "Ready"
      )
      agent.enqueue_prompt!(prompt: "Retain this work", id: "queue-entry-1")
      agent.claim_pending_prompts!
      agent.prepare_prompt_queue_claim!
      agent.fail_prompt_queue_dispatch!("The harness was unavailable.")
      HQ::AgentStore.new(registry.projects).save([agent])

      agents = HQ::AgentStore.new(registry.projects)
                             .load_with_poll_events(process_delegations: false, dispatch_prompt_queues: false).first
      first = service.send(:dispatch_queue_failure_pushes, agents)
      repeated = service.send(:dispatch_queue_failure_pushes, agents)
      assert(first[:events] == 1 && repeated[:events].zero? && notifier.payloads.length == 1,
             "expected one durable push for one unresolved queue-work failure")
      pushed = notifier.payloads.first
      assert(pushed[:title] == "Queue processing failed" && pushed[:url].start_with?("/#notification/"),
             "expected queue failure push to use the durable notification route")

      notification_id = pushed[:url].split("/").last
      server = HQ::RemoteServer.allocate
      active_response = server.send(:route, service, "GET", "/notifications/#{notification_id}", {}, nil)
      active = active_response.dig(:body, :notification)
      assert(active["target_state"] == "active" && active["queue_work_batch_id"] &&
             active["queue_entry_ids"] == ["queue-entry-1"],
             "expected notification API to retain its durable queue-work target")
      read_response = server.send(:route, service, "POST", "/notifications/#{notification_id}/read", {}, nil)
      read = read_response.dig(:body, :notification)
      assert(!read["read_at"].to_s.empty?, "expected notification read state to persist")

      service.discard_prompt_queue(agent.key, "reason" => "Resolved in notification lifecycle test")
      service.dispatch_agent_push_notifications!
      resolved = service.notification(notification_id)
      assert(!resolved["resolved_at"].to_s.empty?,
             "expected queue recovery to settle the durable failure notification")
      service.archive_agent(agent.key)
      archived = service.notification(notification_id)
      assert(archived["target_state"] == "archived" && archived["target_url"] == "/#agent/#{agent.key}",
             "expected archived notification targets to remain openable")

      FileUtils.rm_rf(HQ::AGENT_ARCHIVE_DIR)
      missing = service.notification(notification_id)
      assert(missing["target_state"] == "archived_missing" && missing["target_url"].nil? &&
             missing["detail"] == "The harness was unavailable.",
             "expected removed archive targets to retain a useful notification fallback")
    end
  end

  def assert_remote_search_index_includes_agents_and_projects
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      write_project_workspace(workspace)
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)
      service.create_agent(
        "project_key" => "web",
        "template_key" => "custom",
        "name" => "Searchable Agent",
        "prompt" => "Work remotely.",
        "agent" => "codex"
      )

      index = service.search_index
      assert(index[:agents].any? { |agent| agent[:name] == "Searchable Agent" },
             "expected search index agents")
      assert(index[:projects].any? { |project| project[:key] == "web" },
             "expected search index projects")
    end
  end

  def assert_remote_skills_payload_uses_discovery
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      old_home = ENV["HOME"]
      home = File.join(dir, "home")
      ENV["HOME"] = home
      write_project_workspace(workspace)
      skill_dir = File.join(workspace, ".agents", "skills", "review")
      FileUtils.mkdir_p(skill_dir)
      File.write(File.join(skill_dir, "SKILL.md"), "# Review\n")
      user_skill_dir = File.join(home, ".agents", "skills", "teach")
      FileUtils.mkdir_p(user_skill_dir)
      File.write(File.join(user_skill_dir, "SKILL.md"), "# Teach\n")
      system_skill_dir = File.join(home, ".codex", "skills", ".system", "imagegen")
      FileUtils.mkdir_p(system_skill_dir)
      File.write(File.join(system_skill_dir, "SKILL.md"), "# Imagegen\n")
      opencode_skill_dir = File.join(workspace, ".opencode", "skills", "plan")
      FileUtils.mkdir_p(opencode_skill_dir)
      File.write(File.join(opencode_skill_dir, "SKILL.md"), "# Plan\n")
      registry = registry_for_project(dir, workspace)
      service = HQ::RemoteService.new(registry: registry)

      payload = service.skills("web", "codex")
      assert(payload[:trigger] == "$", "expected Codex skill trigger")
      assert(payload[:skills].any? { |skill| skill["name"] == "review" }, "expected discovered skill")
      assert(payload[:skills].any? { |skill| skill["name"] == "teach" },
             "expected Codex discovery to include ~/.agents/skills")
      assert(payload[:skills].any? { |skill| skill["name"] == "imagegen" },
             "expected Codex discovery to include nested ~/.codex/skills")

      opencode_payload = service.skills("web", "opencode")
      assert(opencode_payload[:trigger] == "$", "expected OpenCode fallback skill trigger")
      assert(opencode_payload[:skills].any? { |skill| skill["name"] == "plan" },
             "expected OpenCode discovery to include workspace .opencode/skills")
      assert(opencode_payload[:skills].any? { |skill| skill["name"] == "teach" },
             "expected OpenCode discovery to include ~/.agents/skills")

      pi_skill_dir = File.join(home, ".pi", "agent", "skills", "operate")
      FileUtils.mkdir_p(pi_skill_dir)
      File.write(File.join(pi_skill_dir, "SKILL.md"), "# Operate\n")
      pi_payload = service.skills("web", "pi")
      assert(pi_payload[:trigger] == "/skill:", "expected Pi skill command prefix")
      assert(pi_payload[:skills].any? { |skill| skill["name"] == "operate" },
             "expected Pi discovery to include ~/.pi/agent/skills")
      assert(pi_payload[:skills].any? { |skill| skill["name"] == "teach" },
             "expected Pi discovery to include ~/.agents/skills")

      agy_root = File.join(home, ".gemini", "antigravity-cli", "skills")
      FileUtils.mkdir_p(File.dirname(agy_root))
      agy_only_dir = File.join(home, ".gemini", "config", "skills", "agy-only")
      FileUtils.mkdir_p(agy_only_dir)
      File.write(File.join(agy_only_dir, "SKILL.md"), "# Agy Only\n")
      File.symlink(File.join(home, ".agents", "skills"), agy_root)
      target_only_dir = File.join(home, ".agents", "skills", "target-only")
      FileUtils.mkdir_p(target_only_dir)
      File.write(File.join(target_only_dir, "SKILL.md"), "# Target Only\n")
      agy_payload = service.skills("web", "agy")
      assert(agy_payload[:skills].any? { |skill| skill["name"] == "teach" },
             "expected agy discovery through the shared skills symlink")
      teach = agy_payload[:skills].find { |skill| skill["name"] == "teach" }
      assert(teach["path"].to_s.start_with?(File.realpath(File.join(home, ".agents", "skills"))),
             "expected reported paths to use the symlink target directory")
      target_only = agy_payload[:skills].find { |skill| skill["name"] == "target-only" }
      assert(target_only,
             "expected a skill existing only under the symlink target to be discovered through the symlinked root")
      assert(target_only["path"].to_s.start_with?(File.realpath(File.join(home, ".agents", "skills"))),
             "expected the symlink-only skill to report the resolved target path")
      assert(agy_payload[:skills].any? { |skill| skill["name"] == "agy-only" },
             "expected agy discovery in ~/.gemini/config/skills")
      assert(agy_payload[:skills].any? { |skill| skill["name"] == "review" },
             "expected agy workspace .agents skills")
      assert(agy_payload[:skills].count { |skill| skill["name"] == "teach" } == 1,
             "expected shared agy skills to be deduplicated")
      assert(File.symlink?(agy_root), "discovery must preserve the managed skills symlink")
    ensure
      ENV["HOME"] = old_home
    end
  end

  def assert_remote_ui_routes_load_without_auth
    server = HQ::RemoteServer.new(token: "secret", logger: Logger.new(StringIO.new), output: StringIO.new)
    ui_request = HQ::RemoteServer.const_get(:Request).new(
      method: "GET",
      path: "/",
      headers: {},
      body: ""
    )

    assert(server.send(:ui_request?, ui_request), "expected / to be recognized as a UI route")
    response = server.send(:route_ui, "/")
    assert(response[:content_type].include?("text/html"), "expected / to return HTML")
    assert(response[:body].include?("Tycho - Factorio for Agents"), "expected / body to include app shell title")
    legacy_request = HQ::RemoteServer.const_get(:Request).new(
      method: "GET",
      path: "/ui",
      headers: {},
      body: ""
    )
    assert(server.send(:ui_request?, legacy_request), "expected /ui compatibility route to be recognized")
    legacy_response = server.send(:route_ui, "/ui")
    assert(legacy_response[:content_type].include?("text/html"), "expected /ui compatibility route to return HTML")
    assert(response[:body].include?('name="theme-color" content="#282a36"'),
           "expected root shell to expose a PWA theme color")
    assert(response[:body].include?('id="tycho-boot-shell"') &&
           response[:body].include?('data-state="loading"') &&
           response[:body].include?('role="status" aria-live="polite" aria-atomic="true"'),
           "expected root shell to provide an accessible server-rendered loading surface")
    assert(response[:body].include?('class="tycho-boot-mark"') &&
           response[:body].include?('class="tycho-boot-orbit"') &&
           response[:body].include?('animation: tycho-boot-orbit 1.2s') &&
           response[:body].include?('id="tycho-boot-message"') &&
           response[:body].include?('id="tycho-boot-retry"') &&
           response[:body].include?('hq.remote.startup-message') &&
           response[:body].index('window.TychoStartup =') < response[:body].index('src="/ui.js'),
           "expected inline startup message, restrained motion, and recovery before application JavaScript")
    assert(response[:body].include?('@media (prefers-reduced-motion: reduce)') &&
           response[:body].include?('animation: none;'),
           "expected root shell to provide a static reduced-motion loading state")
    assert(response[:body].include?('content="width=device-width, initial-scale=1, viewport-fit=cover"'),
           "expected root shell viewport to expose iOS safe-area insets")
    assert(response[:body].match?(%r{href="/manifest\.webmanifest\?v=[0-9a-f]{12}"}),
           "expected root shell to link a versioned web app manifest")
    assert(response[:body].match?(%r{href="/favicon\.png\?v=[0-9a-f]{12}"}),
           "expected root favicon reference to use the Remote UI logo")
    assert(response[:body].match?(%r{href="/apple-touch-icon\.png\?v=[0-9a-f]{12}"}),
           "expected root shell to expose an Apple touch icon")
    assert(response[:body].match?(%r{src="/remote-logo\.png\?v=[0-9a-f]{12}"}),
           "expected root shell to render the Remote UI logo")
    assert(response[:body].include?('aria-controls="unread-agents-panel"'),
           "expected root shell logo to control the unread agents panel")
    assert(response[:body].include?('aria-label="Open agent switcher"'),
           "expected root shell logo to be clickable as an agent switcher")
    assert(response[:body].include?('id="unread-agents-panel"'),
           "expected root shell to expose the agent switcher popup")
    assert(response[:body].include?('id="growl"'),
           "expected root shell to expose growl notifications")
    assert(response[:body].include?("pull-refresh-spinner ui-icon"),
           "expected root shell to render the pull refresh hourglass icon")
    assert(response[:body].match?(%r{href="/ui\.css\?v=[0-9a-f]{12}"}),
           "expected root CSS reference to be asset-versioned")
    assert(response[:body].match?(%r{src="/ui\.js\?v=[0-9a-f]{12}"}),
           "expected root JavaScript reference to be asset-versioned")
    assert(!response[:body].include?("project-edit-button"), "expected Project edit to live in the shared More menu")
    assert(response[:body].include?("header-more-button"), "expected root shell to expose header More actions")
    assert(response[:body].include?('id="header-view-menu"'), "expected root shell to expose contextual view controls")
    assert(response[:body].include?('id="header-schedule-menu"'),
           "expected root shell to expose contextual schedule controls")
    assert(response[:body].include?('id="header-more-panel"'), "expected root shell to expose the header More menu panel")
    assert(response[:body].include?('data-overlay-surface="header-more"') &&
           response[:body].include?('aria-haspopup="menu"'),
           "expected the header More menu to use the shared overlay contract")
    assert(response[:body].include?('id="header-more-badge"'), "expected root shell to expose the header More badge")
    assert(response[:body].include?('id="quick-agent-fab"'), "expected root shell to expose New agent launch")
    assert(response[:body].include?('id="quick-create-menu"') &&
           response[:body].include?('aria-controls="quick-create-items"') &&
           response[:body].include?('aria-expanded="false"'),
           "expected the create menu to expose its accessible closed state")
    assert(response[:body].include?('id="quick-agent-dialog"'), "expected root shell to expose New agent modal")
    assert(response[:body].include?('aria-label="New agent"'), "expected the create-agent dialog to use consistent naming")
    assert(response[:body].include?('id="confirmation-dialog"') &&
           response[:body].include?('aria-labelledby="confirmation-title"') &&
           response[:body].include?('aria-describedby="confirmation-description"'),
           "expected the root shell to expose the shared labeled confirmation dialog")
    primary_nav = response[:body][%r{<nav id="bottom-nav".*?</nav>}m]
    assert(primary_nav.scan(/data-tab="/).length == 3 &&
           primary_nav.include?('data-tab="now"') &&
           primary_nav.include?('data-tab="agents"') &&
           primary_nav.include?('data-tab="schedules"') &&
           !primary_nav.include?('data-tab="settings"'),
           "expected primary navigation to contain Now, Agents, and Schedules controls")
    settings_link = response[:body][%r{<a class="sidebar-settings-link".*?</a>}m]
    assert(settings_link&.include?('href="#settings"') && settings_link.include?("<span>Settings</span>") &&
           settings_link.include?('<circle cx="12" cy="12" r="3">') &&
           !primary_nav.include?("sidebar-settings-link"),
           "expected a plain desktop Settings link outside primary navigation")
    assert(!response[:body].include?('data-tab="search"'), "expected root shell to remove Search navigation")
    assert(!response[:body].include?('data-tab="projects"'), "expected root shell to remove Projects navigation")
    assert(response[:body].include?("<svg class=\"ui-icon\""), "expected root shell controls to use SVG icons")
    %w[‹ ● ⌕ ▦ ⚙].each do |glyph|
      assert(!response[:body].include?(glyph), "expected root shell to avoid text icon glyph #{glyph.inspect}")
    end
    assert(!response[:body].include?("refresh-button"), "expected root shell to omit the header refresh button")

    service_worker = server.send(:route_ui, "/service-worker.js")
    assert(service_worker[:content_type].include?("javascript"), "expected service worker route to return JavaScript")
    assert(service_worker.dig(:headers, "Service-Worker-Allowed") == "/",
           "expected the service worker route to declare root scope")
    assert(service_worker.dig(:headers, "Cache-Control").include?("no-cache"),
           "expected the browser to revalidate service worker updates")
    assert(service_worker.dig(:headers, "X-Tycho-Asset-Version") == HQ::RemoteUI.asset_version,
           "expected service worker responses to identify their loaded daemon build")
    assert(service_worker[:body].include?("skipWaiting"), "expected service worker updates to activate immediately")
    assert(service_worker[:body].include?("clients.claim"), "expected service worker updates to claim active clients")
    assert(service_worker[:body].include?("showNotification"), "expected service worker to display push notifications")
    assert(service_worker[:body].include?('payload.title || "Tycho"'),
           "expected service worker push fallback title to use Tycho")
    assert(service_worker[:body].include?('payload.body || "Tycho has an update."'),
           "expected service worker push fallback body to use Tycho")
    assert(service_worker[:body].include?('icon: "/pwa-icon-192.png"'),
           "expected service worker notifications to use the PWA logo icon")
    assert(service_worker[:body].include?("payload.silent === true"),
           "expected service worker notifications to support silent pushes")
    assert(service_worker[:body].include?("Boolean(payload.renotify && payload.tag)"),
           "expected service worker notifications to support grouped renotify")
    assert(service_worker[:body].include?("syncAppBadge(payload.badge_count)"),
           "expected service worker pushes to sync the app badge count")
    assert(service_worker[:body].include?("setAppBadge"),
           "expected service worker to use the Badging API when available")

    css = server.send(:route_ui, "/ui.css")
    app_js = server.send(:route_ui, "/ui.js")
    assert(css[:content_type].include?("text/css"), "expected /ui.css to return CSS")
    assert(css[:body].include?('@font-face') &&
           css[:body].include?('font-family: "Plus Jakarta Sans"') &&
           css[:body].include?('/fonts/plus-jakarta-sans/plus-jakarta-sans-v12-latin-wght-normal-153fc85b7029.woff2') &&
           css[:body].include?('/fonts/plus-jakarta-sans/plus-jakarta-sans-v12-latin-wght-italic-bb113d8f5be8.woff2'),
           "expected Remote UI CSS to load the self-hosted Plus Jakarta Sans variable fonts")
    assert(css[:body].include?('--ds-font-sans: "Plus Jakarta Sans", ui-sans-serif') &&
           css[:body].include?("font-family: var(--ds-font-mono)"),
           "expected Plus Jakarta Sans for UI text and the existing monospace stack for code")
    assert(!css[:body].match?(%r{https?://(?:fonts\.)?(?:googleapis|gstatic)\.com}),
           "expected Remote UI fonts to have no Google Fonts runtime dependency")
    assert(response[:body].include?('font-family: "Plus Jakarta Sans", ui-sans-serif'),
           "expected the initial loading shell to use the Remote UI font stack")

    HQ::RemoteUI::FONT_ASSETS.each do |font_route, font_path|
      font_request = HQ::RemoteServer.const_get(:Request).new(
        method: "GET",
        path: font_route,
        headers: {},
        body: ""
      )
      assert(server.send(:ui_request?, font_request), "expected #{font_route} to be a public UI route")
      font = server.send(:route_ui, font_route)
      assert(font[:content_type] == "font/woff2", "expected #{font_route} to use the WOFF2 MIME type")
      assert(font[:body].byteslice(0, 4) == "wOF2".b, "expected #{font_route} to return a WOFF2 file")
      assert(font.dig(:headers, "Cache-Control") == "public, max-age=31536000, immutable",
             "expected #{font_route} to use immutable browser caching")
      assert(font.dig(:headers, "X-Content-Type-Options") == "nosniff",
             "expected #{font_route} to disable MIME sniffing")
      digest = Digest::SHA256.file(font_path).hexdigest[0, 12]
      assert(font_route.include?(digest),
             "expected #{font_route} to change when its font bytes change")
    end
    assert(File.read(HQ::RemoteUI::PLUS_JAKARTA_SANS_LICENSE_PATH).include?("SIL OPEN FONT LICENSE Version 1.1"),
           "expected the Plus Jakarta Sans license to ship with the font files")
    provenance = File.read(HQ::RemoteUI::PLUS_JAKARTA_SANS_PROVENANCE_PATH)
    assert(provenance.include?("@fontsource-variable/plus-jakarta-sans 5.3.0") &&
           provenance.include?("02b28c06b126c852a5b966b44aef777ca923f6f6"),
           "expected Plus Jakarta Sans provenance to identify its exact Fontsource release")
    HQ::RemoteUI::HARNESS_LOGO_ASSETS.each do |logo_route, logo_path|
      logo_request = HQ::RemoteServer.const_get(:Request).new(method: "GET", path: logo_route, headers: {}, body: "")
      assert(server.send(:ui_request?, logo_request), "expected #{logo_route} to be a public UI route")
      logo = server.send(:route_ui, logo_route)
      assert(logo[:content_type] == "image/svg+xml; charset=utf-8", "expected #{logo_route} to use the SVG MIME type")
      assert(logo[:body] == File.binread(logo_path), "expected #{logo_route} to serve the upstream file byte-for-byte")
    end
    assert(File.read(HQ::RemoteUI::JS_PATH).include?("const HARNESS_MARKS = {") &&
           File.read(HQ::RemoteUI::JS_PATH).include?("function harnessLabelHtml(name)"),
           "expected Remote UI to map built-in harness marks through the shared label helper")
    marks = File.read(HQ::RemoteUI::JS_PATH)[/const HARNESS_MARKS = \{.*?\n\};/m].to_s
    assert(marks.include?('codex: "/harness-logos/openai-blossom-dark.svg"'),
           "expected Codex to use the official OpenAI blossom mark")
    assert(marks.include?('claude: "/harness-logos/claude-spark-clay.svg"') &&
           marks.include?('opencode: "/harness-logos/opencode-logo-dark.svg"') &&
           marks.include?('pi: "/harness-logos/pi-logo-auto.svg"') &&
           marks.include?('dsh: "/harness-logos/deepseek-icon.svg"'),
           "expected every built-in harness mark to map to its packaged upstream file")
    assert(marks.include?('agy: "/harness-logos/antigravity-icon-one-color.svg"'),
           "expected Antigravity to use its official one-color product icon")
    assert(Digest::SHA256.file(File.join(HQ::RemoteUI::HARNESS_LOGO_ROOT, "antigravity-icon-one-color.svg")).hexdigest ==
           "5b5d0cfd07cb79ba5d299d80b754e7c91d782dc1199811688dec67a0a11ba240",
           "expected the Antigravity press asset to remain byte-identical")
    assert(Digest::SHA256.file(File.join(HQ::RemoteUI::HARNESS_LOGO_ROOT, "deepseek-icon.svg")).hexdigest ==
           "b15083e3cbb398bd35619b758c43adc0a632efccc7e2d69f2481a860862910fe",
           "expected the DeepSeek icon to remain the byte-identical official asset")
    %w[
      --ds-background-canvas
      --ds-text-primary
      --ds-action-brand
      --ds-feedback-danger
      --ds-focus-ring
      --ds-touch-target
      --ds-z-dialog
    ].each do |token|
      assert(css[:body].include?(token), "expected Remote UI CSS to expose semantic token #{token}")
    end
    %w[
      .ui-stack
      .ui-cluster
      .ui-grid
      .ui-surface
      .ui-button
      .ui-icon-button
      .ui-field
      .ui-input
      .ui-alert
      .ui-badge
      .ui-metadata-badge
      .ui-spinner
      .ui-skeleton
      .ui-empty-state
      .ui-loading-state
      .ui-overlay-surface
      .ui-confirmation-dialog
      .ui-form-layout
      .ui-form-section-heading
      .ui-form-actions
      .ui-section-nav
      .ui-section-panel
      .ui-detail-header
      .ui-detail-header__back
      .ui-detail-header__identity
      .ui-detail-header__text
      .ui-detail-header__title
      .ui-detail-header__metadata
      .ui-detail-header__actions
      .ui-detail-header__action
      .ui-searchable-collection
      .ui-collection-toolbar
      .ui-search-field
      .ui-collection-summary
      .ui-collection-results
      .ui-collection-group
    ].each do |selector|
      assert(css[:body].include?(selector), "expected Remote UI CSS to include #{selector}")
    end
    assert(css[:body].include?(".ui-status") &&
           css[:body].include?('.ui-badge[data-intent="active"]') &&
           css[:body].include?('.ui-badge[data-intent="neutral"]'),
           "expected shared badges to cover the complete product status taxonomy")
    assert(css[:body].include?(".ui-metadata-badge") &&
           css[:body].include?(".pill.ui-metadata-badge") &&
           css[:body].include?("var(--ds-background-surface-sunken)"),
           "expected neutral metadata badges to remain visually separate from semantic status")
    assert(css[:body].include?("@media (prefers-reduced-motion: reduce)"),
           "expected shared motion to respect reduced-motion preferences")
    assert(css[:body].include?("@media (forced-colors: active)"),
           "expected shared controls to retain boundaries in forced-colors mode")
    %w[#282a36 #f8f8f2 #bd93f9 #ff79c6].each do |color|
      assert(css[:body].include?(color), "expected Remote UI CSS to include Dracula color #{color}")
    end
    assert(css[:body].include?("color-scheme: dark"), "expected Remote UI CSS to use the Dracula dark scheme")
    assert(css[:body].include?("--safe-area-top: env(safe-area-inset-top, 0px);"),
           "expected Remote UI to reserve iOS top safe-area space")
    assert(css[:body].include?("padding-top: var(--safe-area-top);"),
           "expected Remote UI headers to absorb iOS safe-area top padding")
    assert(css[:body].include?("top: 0;"),
           "expected sticky and fixed headers to own their safe-area padding instead of being offset")
    assert(css[:body].include?(".agent-dock"), "expected Agent detail to have a bottom dock")
    assert(css[:body].include?("position: fixed"), "expected Agent detail dock to stay pinned to the viewport")
    assert(css[:body].include?(".agent-floating-actions"),
           "expected Agent detail shortcuts to float above the dock")
    assert(css[:body].include?(".go-recent-fab"), "expected Agent detail to include Go to recent")
    assert(css[:body].include?(".agent-settings-panel"), "expected Agent settings to render in the header")
    assert(css[:body].include?(".agent-ownership-badge.takeover"),
           "expected takeover relationships to have a distinct visual state")
    assert(css[:body].include?(".header-more-panel"), "expected header More menus to render as dropdown panels")
    assert(css[:body].include?(".more-menu-item"), "expected header More menus to style compact menu rows")
    assert(css[:body].include?(".more-menu-item.single-line"),
           "expected single-action More menus to use compact rows")
    assert(css[:body].include?(".more-menu-separator"),
           "expected Conversation More menu groups to support separators")
    assert(css[:body].include?(".header-more-badge"),
           "expected header More menus to expose badge styling")
    assert(css[:body].include?("#header-more-button") && css[:body].include?("border: 0;"),
           "expected the header More button to be borderless")
    assert(css[:body].include?(".header-schedule-control") && css[:body].include?(".header-schedule-popover"),
           "expected scheduled agent headers to expose a schedule action menu")
    assert(css[:body].include?(".header-schedule-control.info > summary") &&
           css[:body].include?("color: var(--info);"),
           "expected scheduled agent header icons to match informational agent status")
    assert(css[:body].include?(".status-mark.info"),
           "expected informational agent list icons to match their status pills")
    assert(css[:body].include?(".growl"), "expected Remote UI to style growl notifications")
    assert(css[:body].include?(".agent-sort-menu"), "expected Remote UI to style agent sort dropdowns")
    assert(css[:body].include?(".onboarding-cli-guide") && css[:body].include?(".onboarding-cli-options"),
           "expected Remote UI to style the onboarding CLI guide")
    assert(css[:body].include?(".agent-sort-trigger"), "expected Remote UI to style icon-only sort triggers")
    assert(css[:body].include?(".agent-sort-option"), "expected Remote UI to style text sort options")
    assert(css[:body].include?(".agent-ledger") &&
           css[:body].include?(".agent-ledger .agent-group.empty"),
           "expected grouped Agents results to use one compact ledger with one-line empty projects")
    assert(!css[:body].include?(".agent-settings-actions"),
           "expected Agent settings to move edit/archive actions into the More menu")
    assert(css[:body].include?(".agent-form"), "expected Remote UI to style agent lifecycle forms")
    assert(css[:body].include?("form.form-pending"),
           "expected Remote UI to visibly disable submitted forms while requests are pending")
    assert(css[:body].include?(".inline-icon-button"), "expected Remote UI action buttons to support SVG icons")
    assert(css[:body].include?("button:not(:disabled)") &&
           css[:body].include?("cursor: pointer"),
           "expected enabled button-like controls to show a pointer cursor")
    assert(css[:body].include?(".agent-summary-viewer"), "expected Agent summary to render as a focused page")
    assert(!css[:body].match?(/(?:agent-summary-markdown-viewer|agent-summary-fallback|summary-sections|summary-section-attachment)[^}]*max-width:\s*72ch/m),
           "expected full Summary content to use the natural HTML width")
    assert(css[:body].include?(".inquiry-form"), "expected Remote UI to style structured inquiry forms")
    assert(css[:body].include?(".inquiry-banner"), "expected Remote UI inquiry forms to show a decision banner")
    assert(css[:body].include?(".inquiry-mark"), "expected Remote UI inquiry forms to style the inquiry icon")
    assert(css[:body].include?("grid-template-columns: auto minmax(0, 1fr)"),
           "expected inquiry banners to align the icon beside the prompt")
    assert(css[:body].include?(".inquiry-choice-list"), "expected Remote UI inquiry forms to style multi-select choices")
    assert(css[:body].include?(".message.inquiry-response"),
           "expected Remote UI inquiry replies to use the existing answer block style")
    assert(css[:body].include?(".message.user.inquiry-response .message-role"),
           "expected Remote UI inquiry reply headers to keep their existing alignment")
    assert(css[:body].include?("justify-content: flex-end"),
           "expected Remote UI inquiry reply headers to stay right aligned")
    assert(css[:body].include?(".parsed-json-key"),
           "expected Remote UI parsed reply keys to have dedicated styling")
    assert(css[:body].include?("font-weight: 700"),
           "expected Remote UI parsed reply keys to use header-style font weight")
    assert(css[:body].include?("text-align: left"),
           "expected Remote UI parsed reply keys to align left")
    assert(css[:body].include?(".parsed-json-value"),
           "expected Remote UI parsed reply answers to have dedicated styling")
    assert(css[:body].include?(".parsed-json-field + .parsed-json-field"),
           "expected Remote UI parsed reply fields to use explicit compact spacing")
    assert(css[:body].include?(".row-title .relative-time.fresh"),
           "expected Remote UI to color very recent list timestamps")
    assert(css[:body].include?(".row-title .relative-time.recent"),
           "expected Remote UI to color recent list timestamps")
    assert(css[:body].include?("max-height: min(72dvh, 620px)"),
           "expected mobile inquiry docks to stay within a compact viewport")
    assert(css[:body].include?("max-height: min(24dvh, 220px)"),
           "expected mobile inquiry fields to scroll in a compact viewport")
    assert(css[:body].include?("-webkit-line-clamp: 3"),
           "expected mobile inquiry banners to avoid consuming the dock")
    assert(css[:body].include?("@keyframes poll-refresh-hourglass"),
           "expected refresh indicators to use the hourglass animation")
    assert(css[:body].include?("transform: rotate(.5turn)"),
           "expected refresh hourglass animation to rotate by half a turn")
    assert(css[:body].include?(".subtitle-status"),
           "expected header subtitles to reserve a persistent icon slot")
    assert(css[:body].include?("grid-template-columns: 14px minmax(0, 1fr)"),
           "expected header subtitle text to keep its position during refresh")
    assert(css[:body].include?("margin-left: 28px"),
           "expected user chat messages to be offset from the left")
    assert(css[:body].include?("margin-right: 28px"),
           "expected non-user chat messages to be offset from the right")
    assert(css[:body].include?("justify-self: end"),
           "expected user chat messages to align right")
    assert(css[:body].include?(".message.user .message-content"),
           "expected user chat message content to have dedicated alignment")
    assert(css[:body].include?(".message.user .message-content {\n  text-align: left;"),
           "expected user chat message text to stay readable with left alignment")
    assert(css[:body].include?(".message.user.pending"),
           "expected pending user chat messages to pulse while sending")
    assert(css[:body].include?(".message-send-status"),
           "expected pending user chat messages to show a sending status outside the bubble")
    assert(css[:body].include?(".tycho-loading-logo") && css[:body].include?("@keyframes tycho-loading-pulse"),
           "expected Remote UI loading states to animate the Tycho logo")
    assert(css[:body].include?(".message-content.markdown-message-content"),
           "expected assistant and legacy summary chat messages to render markdown with message-scoped layout")
    assert(css[:body].include?(".message-content {\n  min-width: 0;"),
           "expected chat message content to allow markdown blocks to shrink inside the viewport")
    assert(css[:body].include?(".message-markdown-viewer"),
           "expected assistant and legacy summary chat markdown to have compact message styling")
    assert(!css[:body].include?(".message.user .block-menu-popover"),
           "expected user message action menus to keep the shared inward alignment")
    assert(css[:body].include?(".agent-summary-markdown-viewer"),
           "expected Agent summary markdown to use focused page styling")
    assert(css[:body].include?("font-weight: 700"),
           "expected chat labels to render bold")
    assert(css[:body].include?(".message-group"),
           "expected internal chat messages to render in collapsed groups")
    assert(css[:body].include?(".message-group > summary"),
           "expected collapsed chat groups to expose a summary row")
    assert(css[:body].include?(".message-group {\n  width: calc(100% - 28px);\n  margin-right: 28px;\n  overflow: visible;"),
           "expected Agent activity groups to keep copy menus visible outside the unified box")
    assert(css[:body].include?(".message-group .message + .message"),
           "expected Agent activity rows to use horizontal separators instead of nested cards")
    assert(css[:body].include?(".message-group .message-role {\n  gap: 5px;\n  color: color-mix(in srgb, var(--muted) 82%, transparent);"),
           "expected Agent activity roles to use subtle text")
    assert(css[:body].include?(".message-group .message-content {\n  color: color-mix(in srgb, var(--text) 76%, var(--muted));\n  font-size: 14px;"),
           "expected Agent activity rows to use readable subtle text")
    assert(css[:body].include?(".turn-completed-metrics"),
           "expected Codex turn completion metrics to have dedicated layout")
    assert(css[:body].include?(".turn-completed-message-content {\n  display: block;\n  white-space: normal;"),
           "expected usage metric rows to avoid inherited pre-wrap blank lines")
    assert(css[:body].include?(".turn-completed-metric strong"),
           "expected Codex turn completion metrics to style compact values")
    assert(css[:body].include?(".attachment-flyout"), "expected Agent detail to style attachment flyouts")
    assert(css[:body].include?("max-block-size: min(46dvh, 340px)") &&
           css[:body].include?("overflow: hidden;"),
           "expected attachment flyouts to shrink-wrap until their viewport-aware height cap")
    assert(css[:body].include?(".attachment-list {\n  display: grid;\n  min-block-size: 0;\n  overflow-y: auto;") &&
           css[:body].include?("overscroll-behavior: contain;"),
           "expected attachment flyout lists to own bounded scrolling")
    assert(css[:body].include?("max-block-size: min(64dvh, 520px)"),
           "expected mobile attachment flyouts to use a viewport-aware height cap")
    assert(css[:body].include?(".attachment-item"), "expected Agent detail attachments to render as rows")
    assert(css[:body].include?(".attachment-main"), "expected Agent detail attachment rows to separate links from actions")
    assert(css[:body].include?(".attachment-actions"), "expected Agent detail attachment rows to expose row actions")
    assert(css[:body].include?(".attachment-viewer-actions"), "expected Attachment detail to style refresh/delete actions")
    assert(css[:body].include?(".attachment-viewer-menu") &&
           css[:body].include?(".attachment-viewer-menu-popover"),
           "expected Attachment detail actions to use a compact context menu")
    assert(css[:body].include?(".attachment-nav-drawer"), "expected Attachment detail to style the navigation drawer")
    assert(css[:body].include?(".attachment-nav-item.active"), "expected Attachment detail navigation to highlight the current item")
    assert(css[:body].include?(".pending-attachments"), "expected Agent detail to style pending prompt attachments")
    assert(css[:body].include?(".attachment-upload-button"), "expected Agent detail to style upload attachment controls")
    assert(css[:body].include?(".composer-drop-overlay"),
           "expected Agent detail composer to style drag-and-drop attachment overlays")
    assert(css[:body].include?(".composer.drop-active .composer-drop-overlay"),
           "expected Agent detail composer to reveal the drag-and-drop attachment overlay while active")
    assert(css[:body].include?(".message-attachments"), "expected chat messages to style attached prompt files")
    assert(css[:body].include?(".summary-attachment-menu"), "expected Conversation summaries to style attachment menus")
    assert(css[:body].include?(".summary-message-content p {\n    display: -webkit-box;") &&
           css[:body].include?("-webkit-line-clamp: 5;") &&
           css[:body].include?(".summary-message-actions {\n    flex-direction: column;") &&
           css[:body].include?(".summary-message-open {\n    width: var(--touch-target);"),
           "expected mobile Summary cards to clamp previews and stack icon-only touch actions")
    assert(css[:body].include?(".summary-attachment-menu-popover"),
           "expected Conversation summary attachments to open as a menu")
    assert(css[:body].include?("touch-action: pan-y;"),
           "expected Summary attachment menus to allow native vertical touch scrolling")
    assert(css[:body].include?(".summary-attachment-overlay-root") &&
           css[:body].include?("position: fixed") &&
           css[:body].include?("z-index: var(--ds-z-dropdown)"),
           "expected Conversation summary attachment menus to use a viewport overlay on the shared dropdown layer")
    assert(css[:body].include?(".summary-attachment-list-full"),
           "expected detailed Summary pages to render full attachment lists")
    assert(css[:body].include?(".summary-attachment-item") &&
           css[:body].include?(".summary-attachment-download"),
           "expected Summary attachments to pair detail links with quick download actions")
    assert(css[:body].include?(".summary-attachment-row"),
           "expected Summary attachments to render as block rows")
    assert(css[:body].include?(".attachment-text-viewer"), "expected Attachment detail to style plain text")
    assert(css[:body].include?(".attachment-image-viewer"), "expected Attachment detail to style image previews")
    assert(css[:body].include?(".html-attachment-frame"),
           "expected Attachment detail to style sandboxed HTML previews")
    assert(css[:body].include?(".code-viewer") && css[:body].include?(".code-line::before"),
           "expected Attachment detail to style syntax-highlighted text previews with line numbers")
    assert(css[:body].include?(".agent-attachment-shell"),
           "expected Agent detail to replace the conversation with an attachment viewer")
    assert(!css[:body].include?(".agent-view-switch"),
           "expected Agent detail attachment view to omit the old conversation header")
    assert(response[:body].include?('id="header-detail-close"') &&
           response[:body].include?('aria-label="Close detail view"') &&
           css[:body].include?(".header-detail-close {\n  border: 0;") &&
           css[:body].include?("@media (max-width: 899px) {\n  .header-detail-close"),
           "expected focused Summary, PR diff, and Attachment views to close from the desktop header")
    assert(css[:body].include?(".markdown-viewer"), "expected Attachment detail to style rendered markdown")
    assert(css[:body].include?(".markdown-viewer {\n  min-width: 0;\n  max-width: 100%;"),
           "expected markdown attachments to use the available viewer width")
    assert(css[:body].include?(".markdown-viewer th"),
           "expected rendered markdown tables to style header cells")
    assert(css[:body].include?("border-collapse: collapse"),
           "expected rendered markdown tables to use collapsed borders")
    assert(css[:body].include?("text-underline-offset: 3px"),
           "expected rendered markdown links to have readable underline spacing")
    assert(css[:body].include?("white-space: pre"),
           "expected rendered markdown code blocks to preserve whitespace")
    assert(css[:body].include?(".markdown-code-menu") && css[:body].include?(".markdown-code-menu-popover"),
           "expected rendered Markdown code blocks to style compact action menus")
    assert(css[:body].include?("overflow-wrap: anywhere"),
           "expected rendered markdown inline code to avoid horizontal page overflow")
    assert(css[:body].include?(".skill-flyout"), "expected skills to use a floating picker")
    assert(css[:body].include?(".skill-autocomplete"), "expected prompt skill autocomplete to use a floating picker")
    assert(css[:body].include?(".skill-autocomplete-action"), "expected skill autocomplete commands to have distinct styling")
    assert(css[:body].include?("min-height: min(180px, 42dvh)"),
           "expected the skill picker to show multiple skills before scrolling")
    assert(css[:body].include?(".agent-running-indicator"),
           "expected running agents to show an animated composer status icon")
    assert(css[:body].include?(".ui-icon"), "expected shared SVG icon styling")
    assert(css[:body].include?(".header-mark .brand-logo"), "expected Remote UI logo image styling")
    assert(css[:body].include?(".keyboard-shortcut-hint"),
           "expected Remote UI keyboard shortcut hints to have shared styling")
    assert(css[:body].include?(".shortcut-hints-visible .keyboard-shortcut-hint"),
           "expected Remote UI shortcut hints to appear while the modifier key is held")
    assert(css[:body].include?(".logo-alert-badge"), "expected Remote UI logo to style an unread count badge")
    assert(css[:body].include?(".header-mark.unread-panel-open"),
           "expected Remote UI logo to highlight while the unread popup is open")
    assert(css[:body].include?(".unread-agents-panel"), "expected Remote UI to style the unread agents popup")
    assert(css[:body].include?("border: 1px solid color-mix(in srgb, var(--pink) 62%, transparent);"),
           "expected unread popup to use the open logo border color")
    assert(css[:body].include?("0 0 0 4px color-mix(in srgb, var(--pink) 18%, transparent),"),
           "expected unread popup to use the open logo highlight ring")
    assert(css[:body].include?(".header-mark {\n  position: relative;"),
           "expected Remote UI header logo to have dedicated borderless styling")
    assert(!css[:body].include?(".app-header.header-hidden"),
           "expected detail headers to stay visible instead of using a hide class")
    assert(css[:body].include?(".app-header.detail-header"),
           "expected detail headers to be fixed to the top")
    assert(css[:body].include?(".content.detail-page"),
           "expected detail pages to reserve space for fixed headers")
    assert(css[:body].include?("var(--agent-dock-height, 220px) + 8px"),
           "expected Agent detail content to reserve space for the dock")
    assert(css[:body].include?(".agent-dock:has(.skill-flyout:not(.hidden))"),
           "expected the skill flyout to stack above the floating Summary shortcut")
    assert(css[:body].include?(".agent-dock:has(.attachment-flyout:not(.hidden))"),
           "expected the attachment flyout to stack above the skill flyout")
    assert(css[:body].include?(".agent-dock:has(.attachment-flyout:not(.hidden)) {\n    overflow: visible;"),
           "expected mobile attachment flyouts to escape the scrollable composer dock")
    assert(!css[:body].include?(".server-lifecycle-card"),
           "expected Settings restart readiness to use the normal automation readiness card")
    assert(css[:body].include?("#settings-push-notifications"),
           "expected Settings push section to support header menu scrolling")
    assert(css[:body].include?("grid-template-columns: repeat(3, minmax(0, 1fr));"),
           "expected bottom navigation to use the simplified three-tab layout")
    assert(!css[:body].include?(".desktop-settings {") &&
           css[:body].include?("@media (max-width: 380px)") &&
           css[:body].include?(".bottom-nav button {\n    font-size: 10px;"),
           "expected three-item mobile navigation to fit narrow screens")
    assert(app_js[:body].include?('const TOP_TABS = ["now", "agents", "schedules", "settings"];') &&
           app_js[:body].include?('activateNavTab(button.dataset.tab)') &&
           !app_js[:body].include?("desktopSettings"),
           "expected Schedules and Settings to retain hash-route navigation")
    assert(css[:body].include?(".bulk-action-bar"),
           "expected Agents tab to style bulk archive controls")
    assert(css[:body].include?(".quick-agent-fab"),
           "expected Remote UI to style the Quick Agent floating action button")
    assert(css[:body].include?(".quick-agent-dialog"),
           "expected Remote UI to style the Quick Agent modal")
    assert(css[:body].include?("height: 100dvh;") &&
           css[:body].include?(".quick-agent-dialog[open] {\n    position: fixed;\n    inset: 0;") &&
           css[:body].include?("overflow-y: auto;") &&
           css[:body].include?("overscroll-behavior: contain;"),
           "expected the mobile Quick Agent form to fill and scroll within the viewport")
    assert(css[:body].include?("--touch-target: 44px") && css[:body].include?("--control-height: 44px"),
           "expected audited Remote UI controls to share accessible sizing tokens")
    assert(css[:body].include?(".top-actions .search-box"),
           "expected Agents tab search to flex inside the action row")
    assert(css[:body].include?(".top-actions {\n  flex-wrap: nowrap;"),
           "expected Agents tab search and toolbar controls to stay on one row")
    assert(css[:body].include?("flex: 1 1 auto;"),
           "expected Agents tab search to shrink instead of forcing toolbar wrapping")
    assert(css[:body].include?(".agent-toolbar-actions"),
           "expected Agents tab toolbar actions to align independently from the search width")
    assert(css[:body].include?(".agent-toolbar-actions {\n  display: inline-flex;\n  flex: 0 0 auto;"),
           "expected Agents tab toolbar actions to keep fixed width beside search")
    assert(css[:body].include?(".ui-collection-toolbar {\n  position: sticky;") &&
           css[:body].include?("top: var(--app-header-height, 64px);"),
           "expected the Agents filter toolbar to stay below the sticky app header")
    assert(css[:body].include?(".agent-mobile-toolbar-menu") &&
           css[:body].include?(".agent-toolbar-actions {\n    display: none;"),
           "expected narrow Agents toolbars to collapse desktop actions into a context menu")
    assert(css[:body].include?(".agent-bulk-select-button"),
           "expected Agents tab to style the icon-only bulk selection control")
    assert(css[:body].include?(".agent-bulk-menu"),
           "expected Agents tab to style bulk action dropdowns")
    assert(!css[:body].include?(".agent-bulk-trigger"),
           "expected the bulk selector itself to anchor the bulk action dropdown")
    assert(css[:body].include?(".selectable-agent-row"),
           "expected Agents tab to style selectable bulk archive rows")
    assert(css[:body].include?(".compact-actions"),
           "expected Hidden settings rows to support compact action buttons")
    assert(css[:body].include?(".schedule-card-body") && css[:body].include?("padding: 0;"),
           "expected Schedule block body to remove extra card padding")
    assert(css[:body].include?(".schedule-details") && css[:body].include?("margin: 12px 0 0;"),
           "expected Schedule details wrapper to preserve compact top breathing room")
    assert(css[:body].include?(".schedule-disclosure") && css[:body].include?("position: absolute"),
           "expected Schedule block to pin a visible collapsible disclosure control")
    assert(css[:body].include?(".schedule-management-actions") && css[:body].include?("justify-content: flex-end"),
           "expected Schedule management actions to align right")
    assert(css[:body].include?("align-items: center;") && css[:body].include?(".schedule-action-menu"),
           "expected schedule row menus to retain shared action alignment")
    assert(css[:body].include?(".schedule-row") && css[:body].include?("grid-template-columns: auto minmax(0, 1fr) auto"),
           "expected Schedule rows to reserve a right-side action column")
    assert(css[:body].include?(".schedule-summary-grid > .status-mark") &&
           css[:body].include?(".schedule-row > .status-mark") &&
           css[:body].include?("background: transparent;") &&
           css[:body].include?("border: 0;"),
           "expected Schedule calendar icons to render without boxed backgrounds")
    assert(css[:body].include?(".schedule-row-title") && css[:body].include?("align-items: center"),
           "expected Schedule status labels to align inline with row titles")
    assert(css[:body].include?(".schedule-row-actions") && css[:body].include?("justify-content: flex-end"),
           "expected Schedule row buttons to align right")
    assert(css[:body].include?(".schedule-row-actions") && css[:body].include?("gap: 8px;"),
           "expected Schedule row buttons to be properly spaced")
    assert(css[:body].include?(".kv-copy-button"),
           "expected copyable key/value rows to style their copy button")
    assert(css[:body].include?(".hidden-toggle-button.active.visible-state"),
           "expected Hidden settings rows to style the visible segment in the triple toggle")
    assert(css[:body].include?("flex-wrap: nowrap"),
           "expected Hidden settings toggle segments to stay horizontal")
    assert(css[:body].include?(".project-info-title"),
           "expected Project edit form to style the read-only information title")
    assert(css[:body].include?(".diff-viewer") && css[:body].include?(".diff-line.added"),
           "expected Remote UI to style project Git diff rows")
    assert(css[:body].include?("overflow-x: auto;"),
           "expected diff file bodies to expose a horizontal scrollbar for long code lines")
    assert(css[:body].include?("-webkit-text-size-adjust: 100%;") &&
           css[:body].include?("text-size-adjust: 100%;"),
           "expected Remote UI to prevent mobile browser text inflation")
    assert(css[:body].include?(".diff-hunk-header code,\n  .diff-lines") &&
           css[:body].include?("font-size: 11px;"),
           "expected mobile diff code typography to stay compact")
    assert(!css[:body].include?("max-height: min(70dvh, 720px);"),
           "expected diff file bodies to avoid per-file vertical scroll limits")
    assert(!css[:body].include?("max-height: min(58dvh, 680px);"),
           "expected split diff file bodies to avoid per-file vertical scroll limits")
    assert(css[:body].include?(".diff-scope-switch"),
           "expected Remote UI to style Git diff scope toggles")
    helper_request = HQ::RemoteServer.const_get(:Request).new(
      method: "GET",
      path: "/ui-helpers.js",
      headers: {},
      body: ""
    )
    assert(server.send(:ui_request?, helper_request), "expected /ui-helpers.js to be recognized as a UI route")
    assert(response[:body].match?(%r{src="/ui-helpers\.js\?v=[0-9a-f]{12}"}),
           "expected root helper JavaScript reference to be asset-versioned")
    assert(response[:body].index("/ui-helpers.js") < response[:body].index("/ui.js"),
           "expected Remote UI helpers to load before the main application script")
    helpers_js = server.send(:route_ui, "/ui-helpers.js")
    assert(helpers_js[:content_type].include?("javascript"), "expected /ui-helpers.js to return JavaScript")
    assert(helpers_js[:body].include?("TychoRemoteHelpers"),
           "expected Remote UI helper asset to expose the helper namespace")
    assert(helpers_js[:body].include?("function compareAgentsBySort"),
           "expected agent sort comparators to live in the helper asset")
    assert(helpers_js[:body].include?("function compareQuickSwitchAgents"),
           "expected quick switch agent ordering to live in the helper asset")
    assert(helpers_js[:body].include?("function parseRoute") &&
           helpers_js[:body].include?("function routeHash") &&
           helpers_js[:body].include?("function routeStateKey"),
           "expected Remote UI route helpers to live in the helper asset")
    assert(helpers_js[:body].include?("function elementStateKey") &&
           helpers_js[:body].include?("function controlState") &&
           helpers_js[:body].include?("function safeLocalStorageGet"),
           "expected Remote UI form preservation primitives to live in the helper asset")
    assert(helpers_js[:body].include?("function markdownHeadingSlug") &&
           helpers_js[:body].include?("function decodeHashFragment"),
           "expected Remote UI Markdown anchor primitives to live in the helper asset")
    assert(helpers_js[:body].include?("function attachmentHref") &&
           helpers_js[:body].include?("function attachmentTarget") &&
           helpers_js[:body].include?("function attachmentBlobPath"),
           "expected Remote UI attachment target primitives to live in the helper asset")
    js = server.send(:route_ui, "/ui.js")
    %w[d e f].each do |id|
      route = "/now-mascot/#{id}.webp"
      image = server.send(:route_ui, route)
      assert(image[:content_type] == "image/webp", "expected mascot WebP MIME type")
      assert(image[:body].start_with?("RIFF") && image[:body].byteslice(8, 4) == "WEBP",
             "expected the encoded mascot image, not an HTML fallback")
      assert(image[:body].bytesize < 10_000, "expected a compact mascot asset")
    end
    assert(js[:body].include?('ownership === "takeover"') &&
           js[:body].include?('agent-ownership-badge takeover') &&
           !js[:body].include?('aria-label="generation'),
           "expected relationship rows to label takeovers without displaying delegated ownership generations")
    assert(js[:body].include?("function renderSkillInstallation") &&
           js[:body].include?('data-skill-action="install"') &&
           js[:body].include?('data-skill-action="update"') &&
           js[:body].include?("function changeHarnessSkills") &&
           js[:body].include?("Only Tycho-owned files can be updated") &&
           js[:body].include?("Changed before failure:"),
           "expected Settings to expose confirmed skill actions and partial change details")
    assert(js[:body].include?("function statusIntent") &&
           js[:body].include?("function statusBadge") &&
           js[:body].include?("function statusMarkAttributes") &&
           js[:body].include?('need: "warning"') &&
           js[:body].include?('running: "active"') &&
           js[:body].include?('done: "success"') &&
           js[:body].include?('fail: "danger"'),
           "expected one semantic mapping for legacy product status classes")
    assert(js[:body].include?("function agentStatusBadge") &&
           js[:body].include?("function agentStatusIconName") &&
           js[:body].include?('return "pause"') &&
           js[:body].include?('return "check"') &&
           js[:body].include?('return "ban"') &&
           js[:body].include?('case "awaiting-input":') &&
           js[:body].include?('case "input-required":') &&
           js[:body].include?('case "input_required":') &&
           js[:body].include?('return "badgeQuestionMark"') &&
           js[:body].include?('<path d="M20 6 9 17l-5-5"></path>') &&
           js[:body].include?('<path d="m4.9 4.9 14.2 14.2"></path>') &&
           js[:body].include?('case "no_action_needed":') &&
           js[:body].include?('case "partial":') &&
           js[:body].include?('case "idle":') &&
           js[:body].include?('normalizedStatus === "unread" || inquiryStatus ? "need"') &&
           js[:body].include?('role="img" aria-label="${escapeAttr(label)}"') &&
           js[:body].include?("agentStatusBadge(agent") &&
           !helpers_js[:body].include?("✅".b) &&
           !helpers_js[:body].include?("⏸️".b) &&
           !helpers_js[:body].include?("🚫".b),
           "expected agent status surfaces to use exact accessible Lucide icons without emoji")
    assert(js[:body].include?("bellOff:") &&
           js[:body].include?("function summarySuppressionIndicator") &&
           js[:body].include?("Operator notifications and unread count suppressed") &&
           js[:body].include?("summary-suppression-indicator"),
           "expected delegated summaries to expose an accessible bell-off suppression indicator")
    assert(js[:body].scan("statusBadge(").length >= 25 &&
           js[:body].scan("statusMarkAttributes(").length >= 15,
           "expected representative agent, schedule, setup, project, and diff states to use the semantic status contract")
    assert(js[:body].include?("function metadataBadge") &&
           js[:body].scan("metadataBadge(").length >= 14 &&
           js[:body].include?('data-kind="metadata"'),
           "expected compact factual metadata to use one neutral badge contract")
    assert(js[:body].include?('metadataBadge("Markdown")') &&
           js[:body].include?('metadataBadge(`PR #${project.pr_number}`, "chip")') &&
           js[:body].include?('metadataBadge(diffScopeLabel(normalizedScope), "chip")') &&
           js[:body].include?('metadataBadge(`pid ${daemon.pid}`)'),
           "expected format, project, diff, and scheduler metadata to use neutral badges")
    assert(!js[:body].match?(/class="(?:pill|chip) (?:detail|info)"/),
           "expected factual pill and chip markup to use the metadata or status helpers")
    assert(js[:body].include?('response-style-form ui-surface ui-stack'),
           "expected Response style to use the shared surface and layout primitives")
    assert(js[:body].include?('class="ui-input" id="response-style-input"') &&
           js[:body].include?('aria-describedby="response-style-help"'),
           "expected Response style to use the shared field contract")
    assert(js[:body].include?('class="notice need ui-alert"') &&
           js[:body].include?('data-intent="danger" role="alert"'),
           "expected Response style failures to use the shared danger alert")
    %w[agent-form project-form schedule-form schedule-message-form].each do |form_id|
      assert(js[:body].include?("id=\"#{form_id}\"") &&
             js[:body].match?(/id="#{Regexp.escape(form_id)}"[^>]*class="[^"]*ui-form-layout[^"]*"[^>]*data-ds-form="lifecycle"/),
             "expected #{form_id} to use the lifecycle form contract")
    end
    assert(js[:body].include?('<strong>Timing</strong>') &&
           js[:body].include?('<strong>Recurring messages</strong>') &&
           js[:body].scan("ui-form-actions").length >= 8,
           "expected lifecycle and Settings forms to share section-heading and action anatomy")
    %w[
      agent-template-help
      agent-response-style-help
      schedule-key-help
      schedule-cron-help
      schedule-ends-at-help
      schedule-system-message-help
      schedule-message-help
      schedule-message-content-help
    ].each do |description_id|
      assert(js[:body].include?("aria-describedby=\"#{description_id}\"") &&
             js[:body].include?("id=\"#{description_id}\""),
             "expected lifecycle form help #{description_id} to be programmatically connected")
    end
    assert(js[:body].scan('class="field-card ui-field ui-surface"').length >= 20,
           "expected lifecycle fields to use shared field and surface contracts")
    assert(js[:body].include?('class="agent-advanced-config ui-surface"') &&
           js[:body].include?("data-agent-advanced-summary") &&
           js[:body].include?("function syncAgentAdvancedSummary"),
           "expected agent runtime configuration to use a collapsed Advanced disclosure with a synchronized value summary")
    %w[
      session-loop-default-interval
      session-loop-default-end-time
      session-loop-template-name-
      session-loop-template-prompt-
    ].each do |control_id|
      assert(js[:body].match?(/class="ui-input" id="#{Regexp.escape(control_id)}/),
             "expected Session loop control #{control_id} to use the shared input color and state contract")
    end
    %w[session-loop-default-interval-help session-loop-default-end-time-help].each do |description_id|
      assert(js[:body].include?("aria-describedby=\"#{description_id}\"") &&
             js[:body].include?("id=\"#{description_id}\""),
             "expected Session loop help #{description_id} to be programmatically connected")
    end
    assert(js[:body].scan('data-variant="brand" type="submit"').length >= 7,
           "expected lifecycle primary submits to use the semantic brand action")
    legacy_action_tags = [response[:body], js[:body]].join("\n").scan(
      /<(?:button|a)\b[^>]*class="[^"]*\b(?:primary|danger|inline-icon-button|icon-button|button-link)\b[^"]*"[^>]*>/
    )
    assert(!legacy_action_tags.empty? && legacy_action_tags.all? { |tag| tag.include?("ui-button") },
           "expected every legacy action adapter to consume the shared button contract")
    legacy_action_tags.each do |tag|
      classes = tag[/class="([^"]+)"/, 1].to_s.split
      if classes.include?("icon-button")
        assert(classes.include?("ui-icon-button"),
               "expected legacy icon action to consume the shared icon-button contract: #{tag}")
      end
      if classes.include?("primary")
        assert(tag.include?('data-variant="brand"'),
               "expected legacy primary action to map to the brand variant: #{tag}")
      end
      if classes.include?("danger")
        assert(tag.include?('data-variant="danger"'),
               "expected legacy danger action to map to the danger variant: #{tag}")
      end
    end
    assert(js[:body].include?('<span>Create and run</span>') && js[:body].include?('type="submit"'),
           "expected Quick Agent to expose a visible primary submit action")
    assert(js[:body].include?('type="submit" value="create">${iconSvg("plus")}<span>Create</span>') &&
           js[:body].include?('type="submit" value="create-run">${iconSvg("loaderPinwheel")}<span>Create and Run</span>') &&
           js[:body].include?('class="agent-options ui-surface"') &&
           js[:body].include?('data-project-key="${escapeAttr(project.key)}"') &&
           !js[:body].include?('id="agent-project-name"') &&
           js[:body].include?('id="quick-agent-project"'),
           "expected project New Agent to keep project context without a Project field and keep project selection in Quick Agent")
    assert(js[:content_type].include?("javascript"), "expected /ui.js to return JavaScript")
    assert(js[:body].include?("DEFAULT_REFRESH_INTERVALS"), "expected UI JavaScript to define refresh defaults")
    activity_loader = js[:body][/async function loadAgentActivity\(options = \{\}\).*?^}/m].to_s
    assert(js[:body].include?("AGENT_ACTIVITY_POLL_INTERVALS") &&
           js[:body].include?("function pollAgentActivity") &&
           activity_loader.include?('brokerGet("/servers/activity")') &&
           !activity_loader.include?("/servers/${"),
           "expected logo agent activity to use the cached aggregate without blocking peer proxy requests")
    assert(js[:body].include?("function mergeAgentActivity") &&
           js[:body].include?("state.activityAppliedSequence") &&
           js[:body].include?("syncUnreadAlert();"),
           "expected activity polling to reject stale responses and update the logo without a page render")
    assert(js[:body].include?('activity_error: activityServer.activity_error || null') &&
           js[:body].include?('return "Degraded"') &&
           js[:body].include?("server-activity-error"),
           "expected cached peer activity failures to retain a visible degraded signal")
    assert(js[:body].include?("window.TychoRemoteHelpers"),
           "expected the main Remote UI script to use the helper namespace")
    assert(js[:body].include?('updateViaCache: "none"'),
           "expected service worker registration to bypass browser caches")
    assert(js[:body].include?("function resetRemoteCaches"),
           "expected Remote UI restart to clear browser Cache Storage")
    assert(js[:body].include?('url.searchParams.set("hq_restart"'),
           "expected Remote UI restart to reload with a cache-busting query")
    assert(js[:body].include?("function activateNavTab"),
           "expected Remote UI nav clicks to route through top-tab activation")
    assert(js[:body].include?("function scrollPageToTop"),
           "expected selected Remote UI nav clicks to scroll the current tab to the top")
    assert(js[:body].include?('route.type === "tab" && route.tab === tab'),
           "expected selected Remote UI nav detection to require the current top-level tab")
    assert(js[:body].include?('const DEFAULT_AGENT_SORT = "relevancy"'),
           "expected agent sorting to default to the Relevancy list")
    assert(js[:body].include?('const AGENT_SORT_STORAGE_KEY = "hq.remote.agentSort"'),
           "expected agent sort selection to use session storage")
    assert(js[:body].include?("data-agent-sort-choice"),
           "expected Agents screen to expose sort dropdown choices")
    assert(js[:body].include?('icon: "arrowDownAZ"') &&
           js[:body].include?('icon: "clockArrowDown"') &&
           js[:body].include?('icon: "arrowDownWideNarrow"'),
           "expected agent sort trigger to use lucide sort icons")
    assert(js[:body].include?('M20 8h-5') &&
           js[:body].include?('M15 10V6.5a2.5 2.5 0 0 1 5 0V10') &&
           js[:body].include?('M15 20v-3.5a2.5 2.5 0 0 1 5 0V20'),
           "expected A-Z and Z-A sort icons to use Lucide SVG paths")
    assert(js[:body].include?("function agentSortMenuHtml"),
           "expected Agents screen to render an icon-triggered sort dropdown")
    assert(js[:body].include?("setSessionStorageValue(AGENT_SORT_STORAGE_KEY, state.agentSort)"),
           "expected chosen agent sort to persist for the browser session")
    assert(js[:body].include?("function sortedAgentList"),
           "expected agent sort to support flat agent lists")
    assert(js[:body].include?("function agentSortUsesProjectGroups"),
           "expected agent sort to support project-grouped lists")
    assert(js[:body].include?("function compareAgentsBySort"),
           "expected agent list sorting to support multiple sort modes")
    assert(js[:body].include?("function showGrowl"), "expected UI JavaScript to expose growl notifications")
    assert(js[:body].include?("function handleDocumentCopyClick"),
           "expected copy buttons to be handled outside the main view")
    assert(js[:body].include?('showGrowl(successMessage, "done")'),
           "expected copy success to use growl feedback")
    assert(response[:body].include?('id="header-title-copy"') &&
           response[:body].include?('aria-label="Copy Session ID"') &&
           response[:body].include?('<span class="sr-only">Copy Session ID</span>'),
           "expected the Conversation header to expose an accessible Session ID copy control")
    assert(js[:body].include?('setHeader(agent.name || agent.key, agentHeaderLabel(agent), "A", { agentTitle: agent, copySessionId: agent.key })') &&
           js[:body].include?("function setHeaderTitleCopy") &&
           js[:body].include?("els.titleCopy.dataset.copy = value") &&
           js[:body].include?('els.titleCopy.removeAttribute("data-copy")'),
           "expected only Agent conversation headers to copy the canonical Tycho key and clear stale copy data")
    assert(css[:body].include?(".header-title-row") &&
           css[:body].include?(".header-title-copy") &&
           css[:body].include?("flex: 0 0 auto") &&
           css[:body].include?("width: 24px") &&
           css[:body].include?("border-top: 1px solid var(--border)") &&
           css[:body].include?("width: calc(100% + 12px)") &&
           css[:body].include?("margin-top: calc(var(--safe-area-top) + 12px)") &&
           css[:body].include?(".agent-workspace.has-detail") &&
           css[:body].include?(".agent-detail-pane") &&
           css[:body].include?("margin-top: 8px"),
           "expected the title copy control to preserve truncation and responsive header layout")
    assert(!js[:body].include?('setConnection("Copied to clipboard")'),
           "expected copy success to avoid changing the header subtitle")
    assert(js[:body].include?("function copyableKv"),
           "expected Remote UI to expose copyable key/value rows")
    assert(js[:body].include?("kv-copy-button"),
           "expected copyable key/value rows to render a copy control")
    assert(js[:body].include?('["Raw log", agent.log_path]') &&
           js[:body].include?('label === "Status" ? agentStatusKv(agent, { copyable: true }) : label === "Harness" ? kv(label, value, { copyable: true, valueHtml: harnessLabelHtml(value) }) : copyableKv(label, value)'),
           "expected Conversation settings rows to be copyable")
    assert(js[:body].include?('copyableKv("Path", project.path)') &&
           js[:body].include?('copyableKv("Templates",'),
           "expected Project workspace and template details to be copyable")
    assert(js[:body].include?('copyableKv("Root", setup.logs?.root)') &&
           js[:body].include?('copyableKv("Auth", setup.auth?.status)'),
           "expected Settings configuration, logs, and preferences rows to be copyable")
    assert(js[:body].include?("data-agent-dock"), "expected Agent detail composer to live in a dock")
    assert(js[:body].include?("function renderInquiryForm"),
           "expected Agent detail to render structured inquiry forms")
    prompt_attachment_input = js[:body][/function renderPromptAttachmentInput\(agent\).*?^}/m]
    assert(prompt_attachment_input&.include?('data-prompt-attachment-input') &&
           prompt_attachment_input.include?('tabindex="-1"'),
           "expected inquiry attachment inputs to stay out of the keyboard tab order")
    assert(js[:body].include?("function renderInquiryLoadingSkeleton") &&
           js[:body].include?('composerState === "inquiry-loading"') &&
           js[:body].include?('class="inquiry-loading-tools"') &&
           js[:body].scan('class="inquiry-loading-tool"').length == 3 &&
           js[:body].include?('class="inquiry-loading-submit"') &&
           js[:body].include?('REMOTE_HELPERS.agentComposerState(agent) === "inquiry-loading"') &&
           css[:body].include?(".inquiry-loading-skeleton") &&
           css[:body].include?("@keyframes inquiry-loading-sweep") &&
           css[:body].include?("@keyframes inquiry-loading-border"),
           "expected pending inquiry detail to hide Summary and render a quiet animated form skeleton")
    assert(js[:body].include?("TychoInquirySubmissions") &&
           js[:body].include?("function renderInquiryAnswerRecovery") &&
           js[:body].include?("function restoreInquirySubmissionDraft") &&
           js[:body].include?("data-retry-inquiry-answer"),
           "expected shipped inquiry recovery controls; behavioral contracts run in inquiry receipt tests")
    assert(js[:body].include?('id="inquiry-form" class="inquiry-form${'),
           "expected inquiry answers to use a dedicated form")
    assert(js[:body].include?("fullScreenInquiryKeys") &&
           js[:body].include?("data-toggle-inquiry-full-screen") &&
           css[:body].include?(".inquiry-form-full-screen"),
           "expected inquiry answers to support full-screen editing")
    assert(js[:body].include?('class="mobile-inquiry"') &&
           js[:body].include?('data-state-key="mobile-inquiry:') &&
           js[:body].include?("Answer required") &&
           js[:body].include?('${compact ? "" : inquiryBanner}') &&
           js[:body].include?('${fullScreenButton}') &&
           css[:body].include?(".mobile-inquiry > summary .mobile-inquiry-full-screen-button") &&
           css[:body].include?(".mobile-inquiry > summary"),
           "expected mobile inquiry answers to use one collapsible header with the full-screen action")
    assert(js[:body].include?("Leave feedback") &&
           js[:body].include?('name="feedback"') &&
           js[:body].include?("values.user_feedback = feedback || null;") &&
           js[:body].include?("const feedback = savedCorrection"),
           "expected every inquiry to end with optional user feedback")
    assert(!js[:body].include?("data-inquiry-confirm") &&
           js[:body].include?('class="inquiry-footer"'),
           "expected inquiry actions to use a direct anchored footer without redundant confirmation")
    assert(js[:body].include?('data-inquiry-validation') && js[:body].include?("function syncViewControls"),
           "expected inquiry answers to expose live validation before submission")
    assert(js[:body].include?("function syncInquiryFieldValidity") &&
           js[:body].include?("data-inquiry-field-error") &&
           css[:body].include?(".inquiry-field.invalid"),
           "expected inquiry validation to identify the required field beside its control")
    assert(js[:body].include?('data-ds-form="inquiry"') &&
           js[:body].include?('class="field-card inquiry-field ui-field ui-surface"') &&
           js[:body].include?('class="ui-input"') &&
           js[:body].include?('data-variant="brand" type="submit"'),
           "expected inquiry decisions to use shared field, surface, input, and action contracts")
    assert(js[:body].include?('role="group" data-inquiry-control data-inquiry-multi=') &&
           js[:body].include?('aria-labelledby="${escapeAttr(relationships.labelId || "")}"') &&
           js[:body].include?('aria-errormessage=') &&
           js[:body].include?('field.querySelector("[data-inquiry-control]")'),
           "expected multi-select inquiries to expose one labelled group with programmatic errors")
    assert(js[:body].include?('id="inquiry-validation"') &&
           js[:body].include?('aria-live="polite" aria-atomic="true"'),
           "expected inquiry readiness changes to be announced atomically")
    assert(css[:body].include?("align-content: start") &&
           css[:body].include?("grid-auto-rows: max-content") &&
           css[:body].include?("height: var(--control-height)"),
           "expected full-screen inquiry fields and controls to keep natural heights")
    assert(js[:body].include?("agentDetailViewMode") &&
           js[:body].include?("data-set-agent-detail-view") &&
           js[:body].include?('role="menuitemradio"'),
           "expected focused Summary and Attachment layouts to use one exclusive view menu")
    assert(js[:body].include?('if (fixed) {') &&
           js[:body].include?('aria-label="Conversation and detail" title="Conversation and detail"'),
           "expected fixed detail views to expose their single layout action directly")
    assert(js[:body].include?('class="focused-composer"') && js[:body].include?("Continue conversation"),
           "expected mobile focused views to collapse the follow-up composer")
    assert(js[:body].include?('iconSvg("badgeQuestionMark")'),
           "expected inquiry prompt banners to render a badge question icon")
    assert(js[:body].include?('class="inquiry-mark"'),
           "expected inquiry prompt icons to render without status-mark framing")
    assert(!js[:body].include?("Agent is waiting for your answer"),
           "expected inquiry prompt banners to omit the title section")
    assert(!js[:body].include?("Review before sending"),
           "expected inquiry confirmation to omit the extra review title")
    assert(js[:body].include?("novalidate"),
           "expected inquiry submit clicks to reach custom validation instead of becoming silent browser no-ops")
    assert(js[:body].include?("function inquiryAnswerPayload"),
           "expected Remote UI to serialize inquiry answers")
    assert(js[:body].include?('/inquiries/${encodeURIComponent(inquiryId)}/answer'),
           "expected Remote UI inquiry answers to use the guarded answer endpoint")
    assert(js[:body].include?("function renderInquiryLifecycleMenu") &&
           js[:body].include?('data-inquiry-lifecycle-action="${action}"') &&
           js[:body].include?('aria-label="Inquiry actions"') &&
           js[:body].include?('aria-busy="true"'),
           "expected inquiry and composer context menus to expose accessible pending lifecycle actions")
    assert(js[:body].include?('action === "dismiss" ? "Dismiss inquiry" : "Restore inquiry"') &&
           js[:body].include?('action === "dismiss" ? "Dismissing inquiry" : "Restoring inquiry"'),
           "expected dismiss and restore actions to expose stable accessible names and pending labels")
    assert(js[:body].include?("function runInquiryLifecycleAction") &&
           js[:body].include?('showGrowl(`Could not ${label} inquiry: ${error.message}`, "need")'),
           "expected inquiry lifecycle actions to announce failures")
    assert(js[:body].include?('retire_inquiry_id: options.retireInquiryId') &&
           js[:body].include?('findAgent(key)?.suspended_inquiry?.id'),
           "expected ordinary prompts to retire only the suspended inquiry rendered by that client")
    assert(css[:body].include?(".composer-action-menu") && css[:body].include?(".composer-action-popover"),
           "expected inquiry lifecycle context menus to be positioned in both composers")
    assert(js[:body].include?("normalizeInquiryInputType"),
           "expected Remote UI to normalize inquiry field input types")
    assert(js[:body].include?("function setHeaderMore"), "expected Remote UI to expose reusable header More menus")
    assert(js[:body].include?("function headerMoreKeyForRoute"),
           "expected header More menus to preserve open state across same-route refreshes")
    assert(js[:body].include?('route.tab === "settings") return "settings"'),
           "expected Settings More menu to preserve open state across same-route refreshes")
    assert(js[:body].include?("headerMoreBadge"),
           "expected header More menus to expose a discoverability badge")
    assert(js[:body].include?("function rememberOverlayFocus") &&
           js[:body].include?("function restoreOverlayFocus") &&
           js[:body].include?("function closeDetailsOverlays"),
           "expected non-modal overlays to share focus and peer-dismissal behavior")
    assert(js[:body].include?("function moveOverlayMenuFocus") &&
           js[:body].include?('["ArrowDown", "ArrowUp", "Home", "End"]') &&
           js[:body].include?("closeHeaderMore({ restoreFocus: true })"),
           "expected menus to support arrow navigation and Escape focus restoration")
    assert(js[:body].scan("data-overlay-menu").length >= 6,
           "expected representative details menus to adopt the overlay interaction contract")
    assert(js[:body].include?("function confirmAction") &&
           js[:body].include?("function settleConfirmation") &&
           js[:body].include?('dialog.querySelector("[data-confirmation-cancel]")?.focus'),
           "expected consequential actions to share a safely focused native-dialog contract")
    assert(js[:body].include?('els.confirmationDialog.addEventListener("cancel"') &&
           js[:body].include?("settleConfirmation(false)") &&
           js[:body].include?("settleConfirmation(true)"),
           "expected confirmation Escape, cancel, backdrop, and acceptance behavior")
    assert(js[:body].scan("window.confirm").length == 1,
           "expected window.confirm to remain only as the unsupported-browser fallback")
    assert(js[:body].include?('confirmLabel: "Remove response style"') &&
           js[:body].include?('confirmLabel: agent ? "Remove schedule" : "Delete schedule"') &&
           js[:body].include?('confirmLabel: "Delete attachment"'),
           "expected representative destructive workflows to use explicit confirmation labels")
    assert(helpers_js[:body].include?("function parseBackToRoute"),
           "expected Project routes to parse return crumbs")
    assert(helpers_js[:body].include?('key: parts.slice(1).join("/")'),
           "expected Project return crumbs to preserve remote scoped agent keys")
    assert(helpers_js[:body].include?("function routeBackQuery"),
           "expected Project routes to serialize return crumbs")
    assert(helpers_js[:body].include?('const route = { type: "projectDiff"'),
           "expected Project diff routes to be parsed")
    assert(js[:body].include?("function ensureProjectDiff"),
           "expected Remote UI to load project Git diffs from the API")
    assert(js[:body].include?("ensureProjectDiff(route.key, route.scope, options.forceProjectDiff || options.force || retryError)"),
           "expected loaded Git diffs to stay cached while initial transient errors can retry")
    assert(js[:body].include?("function renderProjectDiff"),
           "expected Remote UI to render project Git diffs")
    assert(js[:body].include?('/git/diff?scope='),
           "expected Remote UI to call the project Git diff endpoint")
    assert(js[:body].include?("data-open-project-diff"),
           "expected Project detail to expose Git diff navigation")
    assert(js[:body].include?("function agentBulkControlsHtml"),
           "expected Agents tab bulk selection to render beside the sort control")
    assert(js[:body].include?("function agentMoreMenuHtml"),
           "expected Conversation actions to move into the header More menu")
    assert(js[:body].include?("Conversation settings"),
           "expected Conversation settings to be available from the More menu")
    assert(js[:body].include?("Open project"),
           "expected Conversation More menu project navigation to use a verb label")
    assert(js[:body].include?('label: "New agent"') &&
           js[:body].include?('attrs: `data-create-agent="${escapeAttr(agent.project_key)}"`'),
           "expected Conversation More menu to create agents in the current project")
    assert(js[:body].include?('label: "Review"') &&
           js[:body].include?("pullRequestCount > 0") &&
           js[:body].include?('attrs: `data-open-agent-pr-diffs="${escapeAttr(agent.key)}"`'),
           "expected Conversation More menu to expose available pull request diffs")
    assert(helpers_js[:body].include?('back_to=${encodeURIComponent(value)}'),
           "expected Project links opened from agents to carry a back_to crumb")
    assert(js[:body].include?("function setAgentSettings"), "expected Agent metadata to move into header settings")
    assert(js[:body].include?('id="agent-model" name="model"'),
           "expected Remote UI agent form to expose model input")
    assert(js[:body].include?('name="reasoning_effort"'),
           "expected Remote UI agent form to expose reasoning effort input")
    assert(js[:body].include?("data-agent-model-select"),
           "expected Remote UI agent form to expose a persistent model choice control")
    assert(js[:body].include?("function modelChoiceOptions"),
           "expected Remote UI agent form to build model suggestions from setup payload")
    assert(js[:body].include?("model: String(formData.get(\"model\")"),
           "expected Remote UI agent form payload to include model")
    assert(js[:body].include?("Push notifications"), "expected Settings screen to expose push readiness")
    assert(js[:body].include?("function settingsMoreMenuHtml"),
           "expected Settings actions to move into the header More menu")
    assert(js[:body].include?("function setMainHeaderMore"),
           "expected main tabs to share the Settings More menu")
    assert(js[:body].include?("function openQuickAgent"),
           "expected Remote UI to expose Quick Agent creation")
    assert(js[:body].include?("function quickAgentProjectDefaults"),
           "expected Quick Agent to derive project-specific defaults")
    assert(js[:body].include?("void loadQuickAgentProject(newKey)"),
           "expected selected peer defaults to load asynchronously")
    assert(js[:body].include?("Tycho build"),
           "expected Settings screen to display the Tycho build")
    assert(js[:body].include?("function tychoBuildLabel"),
           "expected Settings screen to format Tycho build metadata")
    assert(js[:body].include?("data-toggle-server-form") &&
           js[:body].include?("state.serverFormOpen ? renderAddServerForm() :") &&
           js[:body].include?("data-refresh-all-servers") &&
           js[:body].include?("data-filter-server") &&
           !js[:body].include?("data-select-server") &&
           js[:body].include?("function renderServerActionsMenu") &&
           js[:body].include?("data-server-action-menu") &&
           js[:body].include?('data-overlay-key="server:'),
           "expected Settings to manage peers while Agents exposes one server filter")
    assert(js[:body].include?("function agentMobileToolbarMenuHtml") &&
           js[:body].include?('data-overlay-key="agent-mobile-toolbar"') &&
           js[:body].include?("data-agent-server-choice") &&
           js[:body].include?("data-toggle-bulk-archive"),
           "expected the narrow Agents toolbar menu to expose server, sort, and bulk actions")
    assert(!js[:body].include?("function renderServerSelect") &&
           !js[:body].include?("data-server-select") &&
           !js[:body].include?("Active Tycho server"),
           "expected Settings server switching to avoid the removed dropdown")
    assert(js[:body].include?("function renderAddServerForm") &&
           js[:body].include?("Add server") &&
           js[:body].include?('name="name"') &&
           js[:body].include?('name="token"') &&
           js[:body].include?("Remote token") &&
           js[:body].include?("tycho-peer"),
           "expected Settings to expose a named add-server form with token input and the 7374 peer default")
    assert(js[:body].include?('id="server-connection-form" class="server-connection-form ui-form-layout" data-ds-form="settings"') &&
           js[:body].include?('class="ui-input" id="server-name-input"') &&
           js[:body].include?('class="ui-input" id="server-url-input"') &&
           js[:body].include?('class="ui-input" id="server-token-input"') &&
           js[:body].include?('class="server-connection-actions ui-form-actions"'),
           "expected Add server to use the shared Settings form, field, input, and action contracts")
    %w[server-name-input-help server-url-input-help server-token-input-help].each do |description_id|
      assert(js[:body].include?("aria-describedby=\"#{description_id}\"") &&
             js[:body].include?("id=\"#{description_id}\""),
             "expected Add server help #{description_id} to be programmatically connected")
    end
    assert(js[:body].include?('brokerPost("/servers"') &&
           js[:body].include?('token: String(token || "")') &&
           js[:body].include?("SERVER_TOKENS_STORAGE_KEY") &&
           js[:body].include?("hq.remote.serverTokens") &&
           js[:body].include?("X-Tycho-Remote-Server-Token") &&
           js[:body].include?('brokerPost(`/servers/${encodeURIComponent(server?.key || "")}/credentials`') &&
           js[:body].include?("removeRemoteServerToken(server?.key)") &&
           js[:body].include?("removeRemoteServerToken(value)") &&
           js[:body].include?('brokerDelete(`/servers/${encodeURIComponent(value)}`') &&
           !js[:body].include?("hq.remote.customServers"),
           "expected Settings server add/remove to persist metadata through broker routes and tokens through browser storage")
    assert(js[:body].include?('label: "Forget cached data"') &&
           js[:body].include?("confirmForgetRemoteServerResources") &&
           js[:body].include?('brokerDelete(`/servers/${encodeURIComponent(value)}/resources`)'),
           "expected peer Settings to expose explicit persisted-resource cache clearing")
    assert(js[:body].include?("data-toggle-server-token-form") &&
           js[:body].include?("function renderServerTokenForm") &&
           js[:body].include?("saveRemoteServerToken") &&
           js[:body].include?('brokerPost(`/servers/${encodeURIComponent(serverKey)}/credentials`') &&
           js[:body].include?("Remote token moved to this Tycho host") &&
           js[:body].include?("Token needed here"),
           "expected Settings to let existing remote servers save a browser-local token")
    assert(js[:body].include?("function serverMetadataBadge") &&
           js[:body].include?('const text = server?.local ? ""') &&
           js[:body].include?("serverIconName(server)") &&
           js[:body].include?('server?.local) return "home"'),
           "expected local resource ownership to render as an accessible home icon without visible text")
    assert(js[:body].include?('return server.local ? "Host"'),
           "expected local ownership text to use Host")
    assert(js[:body].include?('function renderAgentTree({ root, entries }, query, options = { serverIcon: true })') &&
           js[:body].include?('renderAgentRow(agent, { ...options, query, delegationDepth: depth })') &&
           js[:body].include?('class="agent-server-inline"') &&
           css[:body].include?(".agent-server-inline > .ui-icon"),
           "expected flat Agent rows to show the local or peer server icon")
    assert(js[:body].include?("function renderServerIdentityForm") &&
           js[:body].include?("data-toggle-server-identity-form") &&
           js[:body].include?("data-server-identity-form") &&
           js[:body].include?('["server", "computer"]') &&
           js[:body].include?('brokerPatch(`/servers/${encodeURIComponent(serverKey)}`') &&
           js[:body].include?("Server identity saved"),
           "expected Settings to edit peer names and Lucide server or computer icons")
    assert(!js[:body].include?("function renderServerHealthNotices") &&
           !js[:body].include?("No cached agents or projects are available yet.") &&
           js[:body].include?("currentAgents().filter(resourceAvailableInNow)"),
           "expected Now to omit disconnected server cards and stale peer agents")
    assert(js[:body].include?("async function loadResourceCatalog") &&
           js[:body].include?('if (error.status !== 404) throw error;') &&
           js[:body].include?('compatibility_mode: "legacy-local"') &&
           js[:body].include?('state.resourceCatalogMode = "legacy"') &&
           js[:body].include?('if (state.resourceCatalogMode === "legacy") return false;'),
           "expected new Remote UI assets to remain usable against a running legacy daemon")
    assert(js[:body].include?("function resourceIsStale") &&
           js[:body].include?('return resourceIsStale(resource) ? "resource-stale" : "";') &&
           !js[:body].include?('if (resourceIsStale(agent)) return "Stale";') &&
           !js[:body].include?('if (resourceIsStale(project)) return "Stale";') &&
           css[:body].include?(".resource-stale") &&
           css[:body].include?("opacity: 0.68"),
           "expected stale peer projects and agents to stay subdued without replacing their status")
    assert(js[:body].include?('class="server-token-form ui-form-layout" data-ds-form="settings"') &&
           js[:body].include?("Verified, stored on this Tycho host, then removed from this browser.") &&
           js[:body].include?('class="primary inline-icon-button ui-button" data-variant="brand" type="submit"'),
           "expected Remote token recovery to use the shared field, input, description, and semantic action contracts")
    assert(css[:body].include?(".server-action-menu > summary") &&
           css[:body].include?("width: var(--touch-target)") &&
           css[:body].include?(".server-action-popover") &&
           css[:body].include?("z-index: var(--ds-z-dropdown)") &&
           css[:body].include?(".server-action-popover .more-menu") &&
           css[:body].include?(".server-action-popover .more-menu-item") &&
           css[:body].include?("#settings-servers") &&
           css[:body].include?("overflow: visible"),
           "expected remote server actions to use one touch-sized contextual menu")
    assert(js[:body].include?('label: "Refresh"') &&
           js[:body].include?('label: tokenEditorOpen ? "Close token editor" : "Edit token"') &&
           js[:body].include?('label: "Remove server"') &&
           js[:body].include?("closeDetailsOverlay(removeServer.closest") &&
           js[:body].include?("{ restoreFocus: true }"),
           "expected the peer menu to preserve refresh, token editing, destructive separation, and focus restoration")
    assert(js[:body].include?("Restart the local Remote server to enable ad hoc peer connections"),
           "expected stale broker errors to explain that the local Remote server must be restarted")
    assert(!js[:body].include?("Connect local peer"),
           "expected Settings to replace the URL-only peer form")
    assert(js[:body].include?('id="settings-push-notifications"'),
           "expected Settings to retain its push-notification controls")
    assert(js[:body].include?('data-scroll-settings-section="settings-push-notifications"') &&
           js[:body].include?('key === "settings"'),
           "expected the push shortcut to appear only in the Settings route menu")
    assert(js[:body].include?('label: "Settings"') &&
           js[:body].include?('attrs: "data-open-settings"') &&
           js[:body].include?('navigate({ type: "tab", tab: "settings" })'),
           "expected the global More menu to open Settings from its first action")
    assert(js[:body].include?('class="settings-section-nav ui-section-nav"') &&
           js[:body].include?('class="settings-section-panel ui-section-panel"') &&
           js[:body].include?('aria-current=') &&
           js[:body].include?("function syncSettingsSectionNav") &&
           css[:body].include?(".settings-section-nav-shell") &&
           css[:body].include?("flex-wrap: nowrap") &&
           css[:body].include?("overflow-x: auto"),
           "expected Settings to keep a sticky in-page section navigator with active-section feedback")
    assert(response[:body].include?("ui-detail-header__back") &&
           response[:body].include?("ui-detail-header__identity") &&
           response[:body].include?("ui-detail-header__title") &&
           response[:body].include?("ui-detail-header__metadata") &&
           response[:body].include?("ui-detail-header__actions") &&
           response[:body].include?("ui-detail-header__action") &&
           js[:body].include?('classList.toggle("ui-detail-header", subpage && !onboarding)'),
           "expected focused routes to activate the shared detail-header anatomy without changing shell behavior")
    assert(js[:body].include?('class="ui-searchable-collection resource-grid-page"') &&
           js[:body].include?('class="search-box ui-search-field"') &&
           js[:body].include?('id="agent-results-summary" role="status"') &&
           js[:body].include?('aria-describedby="agent-results-summary"') &&
           js[:body].include?("ui-collection-group ui-surface"),
           "expected Agents to use the searchable collection and explicit result-feedback contract")
    assert(css[:body].include?("position: sticky") &&
           css[:body].include?("scroll-margin-top: calc(var(--app-header-height"),
           "expected Settings section jumps to remain visible below the sticky header and navigator")
    assert(js[:body].include?("function renderHiddenSettings"),
           "expected Settings screen to expose a dedicated Hidden settings page")
    assert(js[:body].include?('apiGet("/settings/hidden")'),
           "expected Hidden settings page to load hidden configuration")
    assert(js[:body].include?('apiPatch("/settings/hidden"'),
           "expected Hidden settings page to update hidden configuration")
    assert(js[:body].include?("data-open-hidden-settings"),
           "expected Settings More menu to link to Hidden settings")
    assert(js[:body].include?('"eyeOff"') && js[:body].include?('"slash"') && js[:body].include?('"eye"'),
           "expected Hidden settings to use hidden/inherit/visible icon toggle buttons")
    assert(js[:body].include?("Restart server"), "expected Settings More menu to expose Remote restart action")
    assert(js[:body].include?("data-restart-server"), "expected Settings More menu to expose Remote restart action")
    assert(js[:body].include?("Update Tycho") &&
           js[:body].include?("data-update-tycho") &&
           js[:body].include?('apiPost("/update"') &&
           js[:body].include?("update.detail || \"Homebrew update ready.\"") &&
           js[:body].include?("restart its running Remote server and scheduler daemon automatically") &&
           !js[:body].include?("scheduler daemon afterward using their existing controls"),
           "expected Settings More menu to offer Homebrew Tycho updates through the local API")
    assert(js[:body].include?("Remote restart"),
           "expected Settings readiness to include Remote restart status")
    assert(js[:body].include?("function renderAutomationReadiness(setup)") &&
           js[:body].index('${renderAutomationReadiness(setup)}') < js[:body].index('${settingsPanel("configuration"'),
           "expected Automation readiness checks to render before Configuration")
    assert(js[:body].include?("Refresh harness catalogs"),
           "expected Settings More menu to expose harness catalog refresh")
    assert(js[:body].include?("data-refresh-harnesses"), "expected Settings to wire harness catalog refresh")
    assert(js[:body].include?("function renderHarnessDetails") &&
           js[:body].include?('class="harness-details"'),
           "expected Settings to expose collapsible harness detail rows")
    assert(js[:body].include?("state.harnessCatalogRefreshing") &&
           js[:body].include?('loading ? "loaderPinwheel" : "rotateCcw"') &&
           js[:body].include?('loading ? "disabled" : ""'),
           "expected harness refresh button to show loading state and disable while refreshing")
    assert(js[:body].include?('apiPost("/setup/harnesses/refresh"'),
           "expected Remote UI harness refresh action to call the refresh endpoint")
    assert(js[:body].include?("Harness refresh unsupported by the host; rechecked status"),
           "expected Remote UI harness refresh to tolerate older servers")
    assert(js[:body].include?("data-harness-catalog-form") &&
           js[:body].include?('name="models"') &&
           js[:body].include?('name="reasoning_efforts"') &&
           js[:body].include?("function saveHarnessCatalog") &&
           js[:body].include?('apiPatch(`/setup/harnesses/${encodeURIComponent(harness)}/catalog`') &&
           js[:body].include?("Harness catalog editing unsupported by the host"),
           "expected Settings to edit and save custom harness model catalogs")
    assert(js[:body].include?("harness-catalog-form ui-form-layout") &&
           js[:body].include?('data-ds-form="settings" data-harness-catalog-form=') &&
           js[:body].include?("One model ID per line. Discovered models remain available.") &&
           js[:body].include?("One reasoning-effort value per line.") &&
           js[:body].include?('data-loading="${saving ? "true" : "false"}"') &&
           js[:body].include?('aria-busy="${saving ? "true" : "false"}"'),
           "expected harness catalogs to use described shared fields and expose pending state")
    assert(js[:body].include?('class="harness-catalog-editor"') &&
           js[:body].include?('data-state-key="harness-catalog-editor:') &&
           js[:body].include?("configuredSummary") &&
           js[:body].include?('configuredSummary || "No custom values"') &&
           js[:body].include?('configuredCount ? `${configuredCount} configured` : "Optional"'),
           "expected custom harness values to stay collapsed behind a stateful toggle with a visible value summary")
    assert(js[:body].include?('data-testid="response-style-form"') &&
           js[:body].include?('data-testid="response-style-input"') &&
           js[:body].include?("function saveResponseStyle") &&
           js[:body].include?('apiPatch("/settings/response-style"'),
           "expected Settings to edit and save the global response style")
    assert(js[:body].include?('data-testid="response-style-summary"') &&
           js[:body].include?("Add response style") &&
           js[:body].include?("Edit response style") &&
           js[:body].include?('data-testid="response-style-excerpt"') &&
           js[:body].include?('data-testid="response-style-delete"') &&
           js[:body].include?('replace(/\\s+/g, " ")') &&
           js[:body].include?('iconSvg("squarePen")') &&
           js[:body].include?('iconSvg("trash2")') &&
           js[:body].include?('class="inline-icon-button ui-button" type="button" data-open-response-style') &&
           js[:body].include?("Applied to cold and resumed managed-agent runs unless a project or template overrides it."),
           "expected Settings to retain response-style scope and the correct add or edit action with an excerpt")
    assert(js[:body].include?("function deleteResponseStyle()") &&
           js[:body].include?('apiDelete("/settings/response-style")') &&
           js[:body].include?("Managed agents will stop receiving this writing guidance"),
           "expected configured response styles to expose a confirmed remove action")
    assert(js[:body].include?('["Agent key", agent.resource_key || agent.key]') &&
           js[:body].include?('["Server", serverDisplayName(resourceServer(agent.server_key))]') &&
           js[:body].include?('["Model / reasoning", `${agent.model || "default"} / ${agent.reasoning_effort || "default"}`]') &&
           !js[:body].include?('["Effort", agent.reasoning_effort') &&
           !js[:body].include?('["Model", agent.model') &&
           js[:body].include?('["Response style", responseStyleSourceLabel(agent.response_style_source)]') &&
           js[:body].include?("left.localeCompare(right)") &&
           !js[:body].include?('copyableKv("Exit", agent.last_exit_code'),
           "expected Conversation settings to show the generated key and response style source alphabetically")
    assert(js[:body].include?('id="agent-response-style"') &&
           js[:body].include?('name="response_style_mode"') &&
           js[:body].include?("Independent from Prompt Template") &&
           js[:body].include?("function agentResponseStyleMode") &&
           js[:body].include?("function applyAgentResponseStyleChoice") &&
           js[:body].include?('response_style_mode: String(formData.get("response_style_mode")'),
           "expected the agent form to select response style independently from Prompt Template")
    assert(js[:body].include?("if (!responseStyle.drafting)") &&
           js[:body].include?("data-cancel-response-style"),
           "expected the response style editor to stay collapsed until requested and support canceling")
    assert(css[:body].include?(".response-style-form") &&
           css[:body].include?("min-height: 180px") &&
           css[:body].include?("p.response-style-excerpt") &&
           css[:body].include?("color: var(--text)"),
           "expected the response style editor to have a readable responsive layout")
    assert(js[:body].include?('key === "settings"') &&
           js[:body].include?('label: "Recheck status"') &&
           js[:body].include?('label: "Push notifications"') &&
           js[:body].include?('label: "Settings"'),
           "expected the main More menu to separate global navigation from Settings-only actions")
    assert(js[:body].include?('label: "Refresh"') &&
           js[:body].include?("...(!server.local ? ["),
           "expected every server to refresh while local rows omit remote-only actions")
    assert(js[:body].include?("function restartRemoteServer"), "expected Remote UI to handle Remote restarts")
    assert(js[:body].include?('apiPost("/server/restart"'),
           "expected Remote UI restart action to call the restart endpoint")
    assert(js[:body].include?("function waitForRemoteRestart"),
           "expected Remote UI to poll until restart comes back online")
    assert(js[:body].include?("data-scheduler-action"),
           "expected Remote UI to expose scheduler daemon controls")
    assert(js[:body].include?('schedule?.message_source === "file"'),
           "expected inline schedules to avoid unavailable message-file requests")
    assert(js[:body].include?("calendarCheck2"),
           "expected Remote UI schedule surfaces to use the calendar-check-2 icon")
    assert(js[:body].include?("function agentListStatusIcon") &&
           js[:body].include?("function agentIdentityIcon") &&
           js[:body].include?('label: "Scheduled agent", role: "scheduled"') &&
           js[:body].include?("statusIcon || agentIdentityIcon(agent)"),
           "expected scheduled agent rows to preserve scheduling without replacing terminal status icons")
    assert(js[:body].include?("function scheduledAgentIconStatusClass") &&
           js[:body].include?("if (!schedule) return statusClass(agent);") &&
           js[:body].include?('if (scheduleStatus === "stopped") return "fail";') &&
           js[:body].include?('if (scheduleStatus === "paused"') &&
           js[:body].include?('status-mark ${escapeAttr(className)}'),
           "expected stopped and paused schedules to override associated agent icon colors")
    assert(js[:body].include?("function renderSchedules()") && js[:body].include?('class="schedule-list resource-block-grid"'),
           "expected responsive schedule blocks on a dedicated Schedules page")
    assert(js[:body].include?('class="schedule-card" aria-label="Schedules"') &&
           !js[:body].include?('class="detail-card schedule-card"') &&
           !js[:body].include?('class="schedule-summary-row"'),
           "expected Schedules to show rows without a duplicate heading or enclosing panel")
    assert(!js[:body].include?("schedule-now-details") && !js[:body].include?("schedule-disclosure"),
           "expected schedules to remain visible without a disclosure control")
    assert(js[:body].include?("function scheduleSectionRows"),
           "expected Schedule section rows to keep non-attention schedules visible")
    assert(!js[:body].include?("attention.length ? attention : upcomingSchedules().slice(0, 4)"),
           "expected interactive schedules not to filter out healthy schedule rows")
    assert(js[:body].include?('/schedules/daemon/${action}'),
           "expected Remote UI scheduler controls to call daemon endpoints")
    assert(js[:body].include?("data-schedule-action"),
           "expected Remote UI to expose schedule run/pause/resume controls")
    assert(js[:body].include?("function scheduleRunCountBadge") &&
           js[:body].include?("schedule.session_run_count ?? schedule.run_count ?? 0") &&
           js[:body].include?("count >= 50 ? \"fail\" : (count >= 30 ? \"need\" : \"info\")") &&
           js[:body].include?("Runs in current session"),
           "expected schedule rows to show current-session run counts with threshold colors")
    assert(js[:body].include?('label: "Refresh session"') &&
           js[:body].include?('data-schedule-action="refresh-session"') &&
           js[:body].include?('sublabel: "Archive this session and run a fresh one"') &&
           js[:body].include?('icon: "folderSync"'),
           "expected Schedule refresh-session action to use folder-sync for archive-and-run")
    assert(js[:body].include?('data-archive-schedule-session="${escapeAttr(schedule.key)}"') &&
           js[:body].include?('<span>Archive</span>') &&
           js[:body].include?('aria-label="Archive ${escapeAttr(schedule.name || schedule.key)} session"') &&
           js[:body].include?('apiPost(`/schedules/${encodeURIComponent(key)}/archive-session`)'),
           "expected every schedule row to expose an accessible session archive action")
    assert(js[:body].include?('label: "Archive all sessions"') &&
           js[:body].include?('attrs: "data-archive-all-schedule-sessions"') &&
           js[:body].include?('apiPost("/schedules/archive-sessions")') &&
           js[:body].include?("Every schedule stays configured") &&
           js[:body].include?("Active work stops and queued work is recorded as unperformed"),
           "expected the schedule-list menu to confirm and report safe bulk session archive")
    assert(js[:body].include?('folderDown: `') &&
           js[:body].include?('M12 10v6') &&
           js[:body].include?('iconSvg("folderDown")') &&
           js[:body].scan('icon: "folderDown"').length >= 3 &&
           !js[:body].include?('icon: "archive"') &&
           !js[:body].include?('iconSvg("archive")'),
           "expected every Remote UI archive control to use the Lucide folder-down icon")
    assert(js[:body].include?('label: "Run now"') &&
           js[:body].include?('attrs: `data-schedule-action="run" data-schedule-key="${escapeAttr(schedule.key)}"`') &&
           !js[:body].include?("schedule-run-button"),
           "expected schedule Run now controls to live only in each schedule context menu")
    assert(js[:body].include?("sportShoe"),
           "expected Remote UI Run now menu items to use Lucide sport-shoe")
    assert(js[:body].include?("function renderAgentScheduleMenu") &&
           js[:body].include?('data-header-schedule-menu') &&
           js[:body].include?('header-schedule-control ${scheduledAgentIconStatusClass(agent, schedule)}') &&
           js[:body].include?('label: "Run now"') &&
           js[:body].include?('const toggleAction = blocked ? "resume" : "pause"'),
           "expected scheduled agent headers to expose run and pause/resume controls")
    assert(js[:body].include?('label: scheduleStatusLabel(schedule) === "stopped" ? "Resume and run now" : "Run now"') &&
           js[:body].include?('data-schedule-action="${scheduleStatusLabel(schedule) === "stopped" ? "resume-and-run" : "run"}"'),
           "expected stopped schedule menus to resume and create a run in one action")
    assert(js[:body].include?('label: "Remove schedule"') &&
           js[:body].include?("data-remove-agent-schedule") &&
           js[:body].include?("Schedule removed; conversation kept") &&
           js[:body].include?("The agent and its full session history will remain available"),
           "expected scheduled conversations to remove automation with confirmed history-preserving UX")
    assert(js[:body].include?("data-new-schedule"),
           "expected Remote UI to expose schedule creation")
    assert(js[:body].include?("scheduleListMenuItems(state.scheduleDaemon, schedules)") &&
           js[:body].include?("...settingsMoreMenuItems(state.setup, key)") &&
           !js[:body].include?('data-overlay-key="schedule-daemon"'),
           "expected one header menu to combine schedule list and page actions")
    assert(js[:body].include?('label: "Restart daemon"') &&
           js[:body].include?('label: "Stop daemon"') &&
           !js[:body].include?('class="compact-actions schedule-daemon-actions"'),
           "expected restart and stop daemon controls to live only in the context menu")
    assert(js[:body].include?('label: "Loop session"') &&
           js[:body].include?("function renderAgentLoopForm") &&
           js[:body].include?('id="agent-loop-form"') &&
           js[:body].include?('apiPost(`/agents/${encodeURIComponent(agentKey)}/loop-schedule`, payload)'),
           "expected conversation context menus to create quick session loops")
    assert(js[:body].include?('id="session-loop-settings-form"') &&
           js[:body].include?('id="session-loop-templates-form"') &&
           js[:body].include?('apiPatch("/settings/session-loops/defaults"') &&
           js[:body].include?('apiPatch("/settings/session-loops/prompt-templates"') &&
           js[:body].include?("data-session-loop-template-row") &&
           js[:body].include?("session-loop-settings-actions") &&
           js[:body].include?("data-edit-session-loop-template") &&
           js[:body].include?("<span>Save</span>") &&
           !js[:body].include?("Save defaults") &&
           js[:body].include?("Save templates") &&
           js[:body].include?('data-state-key="session-loop-template:${escapeAttr(stateKey)}:prompt"'),
           "expected General Settings to configure loop defaults and prompt templates independently")
    assert(js[:body].include?('>Test</button>') &&
           js[:body].include?('>Disable</button>') &&
           !js[:body].include?(">Send test</button>") &&
           !js[:body].include?(">Disable notifications</button>") &&
           js[:body].include?("push-notification-card"),
           "expected Push notification controls and status treatment to use the compact Settings card")
    assert(js[:body].include?("function renderServersActionsMenu") &&
           js[:body].include?("data-refresh-all-servers") &&
           js[:body].include?("data-toggle-server-form") &&
           js[:body].include?('iconSvg("copy")') &&
           css[:body].include?(".server-action-menu > summary") &&
           css[:body].include?("border: 0;"),
           "expected server actions to move into borderless context menus with copy controls")
    assert(css[:body].include?(".session-loop-settings-actions") &&
           css[:body].include?("var(--mobile-nav-height, 70px) + 24px"),
           "expected session loop settings save actions to remain reachable on mobile")
    assert(helpers_js[:body].include?('{ type: "agentLoop", segment: "loop", statePrefix: "agent-loop" }') &&
           helpers_js[:body].include?("function simpleAgentRouteValue"),
           "expected session loop forms to have a stable agent route")
    assert(js[:body].include?("state.setup?.config?.schedule_system_message_template"),
           "expected Remote UI schedule defaults to consume the backend-provided template")
    assert(js[:body].include?("data-edit-schedule") && js[:body].include?("data-delete-schedule"),
           "expected Remote UI schedule rows to expose edit and delete controls")
    assert(js[:body].include?("data-edit-schedule-message"),
           "expected file-backed schedule rows to expose message editing")
    assert(js[:body].include?("form.dataset.pendingFormKey") &&
           js[:body].include?("delete form.dataset.pendingFormKey"),
           "expected Remote UI pending forms to clear the original key after navigation")
    assert(js[:body].include?("function renderScheduleForm"),
           "expected Remote UI to render schedule create/edit forms")
    assert(js[:body].include?("function renderScheduleMessageForm"),
           "expected Remote UI to render schedule message file forms")
    assert(js[:body].include?("function ensureScheduleMessage"),
           "expected Remote UI to load schedule message markdown")
    assert(js[:body].include?('id="schedule-form"'),
           "expected Remote UI schedule forms to have a dedicated submit target")
    assert(js[:body].include?('id="schedule-message-form"'),
           "expected Remote UI schedule message forms to have a dedicated submit target")
    assert(js[:body].include?("function scheduleFormPayload"),
           "expected Remote UI to serialize schedule form payloads")
    assert(!js[:body].include?("schedule-overlap") &&
           !js[:body].include?("schedule-missed") &&
           !js[:body].include?('name="archive_previous_agent"') &&
           !js[:body].include?('name="enabled"'),
           "expected Remote UI schedule form to omit removed advanced scheduling options")
    assert(js[:body].include?('apiPost("/schedules", payload)'),
           "expected Remote UI to call the schedule create endpoint")
    assert(js[:body].include?('apiPatch(`/schedules/${encodeURIComponent(scheduleKey)}`, payload)'),
           "expected Remote UI to call the schedule update endpoint")
    assert(js[:body].include?('apiDelete(`/schedules/${encodeURIComponent(key)}`)'),
           "expected Remote UI to call the schedule delete endpoint")
    assert(js[:body].include?('apiGet(`/schedules/${encodeURIComponent(key)}/message`)'),
           "expected Remote UI to call the schedule message read endpoint")
    assert(js[:body].include?('apiPatch(`/schedules/${encodeURIComponent(scheduleKey)}/message`, payload)'),
           "expected Remote UI to call the schedule message update endpoint")
    assert(js[:body].include?('class="schedule-row-title"') &&
           js[:body].include?('statusBadge(titleFromKey(scheduleStatusLabel(schedule)), className)'),
           "expected Remote UI schedule status labels to render inline with the title")
    assert(js[:body].include?("const ends = schedule.ends_at") &&
           js[:body].include?("schedule.last_resume_reason === \"user_message\"") &&
           js[:body].include?("resumed after your reply"),
           "expected Remote UI schedule rows to show optional loop expiry and user-message auto-resume state")
    assert(!js[:body].include?("last ${schedule.last_status}"),
           "expected Remote UI schedule rows not to render last status text")
    assert(js[:body].include?("MagicDNS push requires Tailscale HTTPS"),
           "expected Remote UI to warn when MagicDNS is not HTTPS")
    assert(js[:body].include?("navigator.serviceWorker.register"),
           "expected Remote UI to register the service worker")
    assert(js[:body].include?("await navigator.serviceWorker.ready"),
           "expected push setup to wait for the active service worker")
    assert(js[:body].include?('push.subscribed === true') &&
           js[:body].include?('apiPost("/push/status", { endpoint: existing.endpoint })'),
           "expected push controls to track this browser instead of the global subscription count")
    assert(js[:body].include?("await existing.unsubscribe()") &&
           js[:body].include?("pushSubscriptionApplicationServerKey"),
           "expected push setup to replace expired or VAPID-mismatched browser subscriptions")
    assert(js[:body].include?("function renderAgentForm"),
           "expected Remote UI to render create/edit agent forms")
    assert(js[:body].include?('const DEFAULT_AGENT_SORT = "relevancy"') &&
           js[:body].include?('{ value: "relevancy", label: "Relevancy"'),
           "expected the Agents page to default to the direct Relevancy agent list")
    assert(helpers_js[:body].include?('case "relevancy":') &&
           helpers_js[:body].include?("return compareQuickSwitchAgents(a, b);"),
           "expected Relevancy to reuse the quick switch ordering")
    assert(js[:body].include?("function renderOnboardingCliGuide") &&
           js[:body].include?("data-select-onboarding-cli") &&
           js[:body].include?("agent_cli_guides"),
           "expected onboarding to render selectable server-provided CLI installation guides")
    assert(js[:body].include?("Found at ${escapeHtml(path)}.") &&
           js[:body].include?("aria-pressed") &&
           js[:body].include?("target=\"_blank\" rel=\"noreferrer\""),
           "expected onboarding CLI guidance to expose readiness, keyboard semantics, and safe official-doc links")
    assert(js[:body].include?("[data-select-onboarding-cli].selected") &&
           js[:body].include?("?.focus({ preventScroll: true })"),
           "expected onboarding CLI selection to retain keyboard focus after rendering")
    assert(!js[:body].include?('name="workspace"'),
           "expected Remote UI agent forms to omit editable workspace fields")
    assert(!js[:body].include?('formData.get("workspace")'),
           "expected Remote UI agent forms to let the server preserve/default workspace")
    assert(js[:body].include?("data-create-agent"),
           "expected Project detail to expose Add agent navigation")
    assert(js[:body].include?("function projectMoreMenuHtml"),
           "expected Project detail actions to render from the header More menu")
    assert(js[:body].include?('label: "Edit project"') && js[:body].include?("data-edit-project"),
           "expected Project More menu to expose edit navigation")
    assert(js[:body].include?('label: "See diff"') && js[:body].include?("function navigateProjectDiff"),
           "expected More menus to expose Project diff navigation")
    assert(js[:body].include?('label: "Browse workspace"') &&
           js[:body].include?("function renderProjectWorkspace") &&
           js[:body].include?("function ensureProjectWorkspacePreview"),
           "expected Project detail to expose the workspace browser")
    assert(!js[:body].include?("project-primary-actions"),
           "expected Project detail to keep Browse workspace and See diff out of the main surface")
    assert(js[:body].include?('label: "New agent"') &&
           js[:body].include?("attrs: `data-edit-project=\"${escapeAttr(project.key)}\"`,\n    }),\n    moreMenuSeparator(),\n    moreMenuButton({\n      label: \"New agent\"") &&
           js[:body].include?("attrs: `data-create-agent=\"${escapeAttr(project.key)}\"`,\n    }),\n  ]);"),
           "expected Project More menu to isolate New agent after a divider as its final action")
    assert(js[:body].include?('label: "All servers"') &&
           js[:body].include?('icon: "globe"'),
           "expected the All servers action to use a globe icon")
    assert(js[:body].include?("function performProjectWorkspaceRequest") &&
           js[:body].include?("requests[key] !== requestId"),
           "expected workspace navigation responses to be race-safe")
    assert(js[:body].include?("function ensureProjectWorkspaceSearch") &&
           js[:body].include?("/workspace/search?") &&
           js[:body].include?("function queueProjectWorkspaceSearch") &&
           js[:body].include?("}, 500);"),
           "expected workspace search to use its scoped API contract with a 500 ms debounce")
    assert(js[:body].include?('aria-label="Project workspace file browser"') &&
           js[:body].include?('aria-label="Workspace path"') &&
           js[:body].include?('class="workspace-text-preview" tabindex="0"'),
           "expected workspace browsing and previews to expose keyboard and screen-reader contracts")
    assert(js[:body].include?("function ensureProjectWorkspaceImage") &&
           js[:body].include?("renderMarkdown(preview.content || \"\"") &&
           js[:body].include?("data-edit-workspace-file") &&
           js[:body].include?("workspace-file-editor") &&
           js[:body].include?('apiPut(`/projects/${encodeURIComponent(projectKey)}/workspace/file`, { path, content, version })'),
           "expected workspace previews to reuse Markdown and image renderers and offer guarded plain-text editing")
    assert(css[:body].include?("height: calc(100dvh - 154px);") &&
           css[:body].include?("grid-template-rows: auto minmax(0, 1fr);") &&
           css[:body].include?(".workspace-entry-list {\n  display: grid;\n  align-content: start;\n  flex: 1;\n  min-width: 0;\n  min-height: 0;\n  margin: 0;\n  overflow-y: auto;\n  overscroll-behavior: contain;") &&
           css[:body].include?(".workspace-preview-pane > .markdown-viewer {\n  flex: 1;\n  min-height: 0;\n  overflow: auto;\n  padding: 14px;\n}") &&
           css[:body].include?(".workspace-browser-grid.has-preview .workspace-list-pane { display: none; }") &&
           css[:body].include?(".workspace-file-editor-full-screen {") &&
           css[:body].include?("@media (max-width: 760px)"),
           "expected workspace browsing to fill the available panel, separate mobile panes, and support full-screen editing")
    assert(css[:body].include?(".workspace-entry-list {\n  display: grid;\n  align-content: start;"),
           "expected workspace file rows to stay packed at the top instead of stretching vertically")
    assert(helpers_js[:body].include?('type: "projectWorkspace"') &&
           helpers_js[:body].include?('params.set("file", route.file)') &&
           helpers_js[:body].include?('project-workspace:${route.key}:${route.path || ""}:${route.file || ""}'),
           "expected workspace directory and preview state to persist in browser history")
    assert(helpers_js[:body].include?('return { type: "projectForm", key: parts[1] };'),
           "expected Remote UI to parse Project edit routes")
    assert(js[:body].include?("function renderProjectForm"),
           "expected Remote UI to render Project edit forms")
    assert(js[:body].include?('<strong>Key</strong>') && js[:body].include?('<strong>Workspace</strong>'),
           "expected Project edit form to label read-only metadata fields")
    assert(js[:body].include?('id="project-form"'),
           "expected Project edit form to use a dedicated form")
    assert(js[:body].include?('id="project-harness" name="agent"'),
           "expected Project edit form to expose default harness")
    assert(js[:body].include?("data-project-model-select"),
           "expected Project edit form to expose model choices")
    assert(!js[:body].include?('id="project-pr-url"'),
           "expected Project edit form to keep PR URL readonly")
    assert(!js[:body].include?('formData.get("pr_url")'),
           "expected Project edit form payload to omit PR URL")
    assert(js[:body].include?("function projectFormPayload"),
           "expected Project edit form to serialize project metadata")
    assert(js[:body].include?('apiPatch(`/projects/${encodeURIComponent(projectKey)}`'),
           "expected Project edit form to update projects through the API")
    assert(!js[:body].include?("Project editing opens in the TUI"),
           "expected Project detail to remove the old TUI-only edit notice")
    assert(js[:body].include?("data-edit-agent"),
           "expected Agent More menu to expose edit navigation")
    assert(js[:body].include?("data-archive-agent"),
           "expected Agent More menu to open archive choices")
    assert(js[:body].include?("Clone instead"),
           "expected archive choices to expose clone instead")
    assert(js[:body].include?("mode === \"clone\""),
           "expected Remote UI agent form to support clone mode")
    assert(js[:body].include?("payload.replace_schedule_target = true") &&
           js[:body].include?("payload.expected_schedule_key = expectedScheduleKey"),
           "expected context-pressure cloning to request one coherent schedule target replacement")
    assert(js[:body].include?("if (expectedScheduleKey)") &&
           !js[:body].include?("if (!expectedScheduleKey) return;"),
           "expected unscheduled context-pressure actions to retain ordinary clone behavior")
    assert(js[:body].include?("els.headerMorePanel.addEventListener"),
           "expected Agent More menu actions to work from the fixed header panel")
    assert(js[:body].include?('route.type === "project" && route.backTo'),
           "expected Project Back to honor agent return crumbs")
    assert(js[:body].include?("apiPatch"),
           "expected Remote UI to update agents through the API")
    assert(js[:body].include?("function toggleSkillFlyout"), "expected Insert Skill to use a floating slash picker")
    assert(js[:body].include?("function refreshSkillAutocomplete"),
           "expected Remote UI to provide prompt skill autocomplete")
    assert(js[:body].include?("function ensureSkillsForProject"),
           "expected Remote UI autocomplete to load skills for form project/harness pairs")
    assert(js[:body].include?("skillAutocompleteToken(control, trigger)"),
           "expected Remote UI autocomplete to replace the active trigger token")
    assert(js[:body].include?("event.key === \"Enter\" || event.key === \"Tab\""),
           "expected Remote UI autocomplete to support keyboard selection")
    assert(js[:body].include?("data-skill-autocomplete-rescan"),
           "expected Remote UI autocomplete to expose a re-scan command")
    assert(js[:body].include?("ensureSkillsForProject(active.projectKey, active.harness, { force: true })"),
           "expected Remote UI autocomplete re-scan to refresh the skill cache")
    assert(js[:body].include?("function restoreSkillAutocompleteAfterRender"),
           "expected Remote UI autocomplete to persist across polling renders")
    assert(js[:body].include?("scrollSkillAutocompleteHighlightIntoView"),
           "expected Remote UI autocomplete arrows to scroll the highlighted item into view")
    assert(js[:body].include?("!event.target.closest(\"[data-skill-flyout]\")"),
           "expected Skill flyout to close when clicking outside it")
    assert(js[:body].include?("agentIsRunning(agent)"),
           "expected Send Prompt to render a running-only indicator")
    assert(js[:body].include?("iconSvg(\"loaderPinwheel\")"),
           "expected running agents to render the loader-pinwheel icon")
    assert(js[:body].include?("iconSvg(\"hourglass\")"),
           "expected polling refresh state to render a lucide hourglass icon")
    assert(js[:body].include?("state.refreshing = text === \"Refreshing\""),
           "expected polling refresh state to be tracked separately from header subtitles")
    assert(js[:body].include?("function renderHeaderSubtitle"),
           "expected refresh decoration to preserve the current route subtitle")
    assert(js[:body].include?("function agentHeaderLabel"),
           "expected Agent detail headers to combine project and harness labels")
    assert(js[:body].include?("agentHeaderLabel(agent)"),
           "expected Agent detail headers to show the selected harness beside the project")
    assert(js[:body].include?('data-toggle-skills aria-label="Insert skill" title="Insert skill">'),
           "expected Skill toggle to remain usable while the agent is running")
    assert(js[:body].include?("function agentComposerAction"),
           "expected Agent detail composer action to switch by running state")
    assert(js[:body].include?("function speechModeShortcutLabel"),
           "expected Remote UI to expose a platform-aware speech shortcut label")
    assert(js[:body].include?("function macPlatform"),
           "expected platform detection to be shared by speech and existing shortcut labels")
    assert(js[:body].include?("return `${platformShortcutModifier()}+Shift+.`;"),
           "expected speech mode to use Cmd/Ctrl+Shift+. rather than a browser-reserved shortcut")
    assert(js[:body].include?("function handleSpeechModeShortcut"),
           "expected a document-level speech-mode shortcut handler")
    assert(js[:body].include?("event.repeat || event.isComposing"),
           "expected speech shortcut to ignore held keys and IME composition")
    assert(js[:body].include?("isTextEntryFocused() && !document.activeElement?.closest?.(\"#composer\")"),
           "expected speech shortcut not to hijack other text inputs or contenteditable controls")
    assert(js[:body].include?("function speechTargetComposer"),
           "expected speech shortcut to select an eligible visible composer")
    assert(js[:body].include?("els.quickAgentDialog?.open || els.confirmationDialog?.open"),
           "expected speech shortcut to defer to open dialogs")
    assert(js[:body].include?("dialog[open], [role='dialog']"),
           "expected speech shortcut to defer to every other visible dialog")
    assert(js[:body].include?("function startSpeechMode(composer)"),
           "expected the visible Speech control and shortcut to share one activation path")
    assert(js[:body].include?("function updateSpeechModeControls"),
           "expected active Speech controls to update without waiting for a full render")
    assert(js[:body].include?("data-toggle-speech-mode"),
           "expected composers to expose a discoverable Speech mode control")
    assert(js[:body].include?("aria-keyshortcuts="),
           "expected Speech mode control to expose its shortcut to assistive technology")
    assert(js[:body].include?('type="submit" data-agent-key="${escapeAttr(agent.key)}">Queue</button>') &&
           js[:body].include?('class="agent-floating-pill stop-fab"') &&
           js[:body].include?('data-agent-action="stop" data-agent-key="${escapeAttr(agent.key)}"') &&
           js[:body].include?('iconSvg("square")'),
           "expected running agents to expose Queue in the composer and Stop in the top action row")
    assert(js[:body].include?("function renderPromptQueue") &&
           js[:body].include?('data-state-key="agent-prompt-queue:${escapeAttr(agent.key)}"'),
           "expected Agent detail to render a persistent expandable prompt queue")
    assert(js[:body].include?("data-edit-queued-prompt") && js[:body].include?("data-delete-queued-prompt") &&
           js[:body].include?("data-retry-prompt-queue") && js[:body].include?("data-discard-prompt-queue"),
           "expected queued prompts to expose Edit, Delete, retry, and safe failed-batch discard actions")
    assert(js[:body].include?("data-select-queue-entry") && js[:body].include?('data-queue-action="process-selected"') &&
           js[:body].include?('data-queue-action="remove-selected"') && js[:body].include?('data-queue-action="process-all"') &&
           js[:body].include?('data-queue-action="remove-all"'),
           "expected stopped queues to expose stable-ID selected and bulk controls")
    assert(js[:body].include?("expected_entry_ids") && js[:body].include?("syncPendingPromptQueueActions"),
           "expected queue actions to reject stale snapshots and remain hidden while pending")
    assert(js[:body].include?('enterkeyhint="enter"'),
           "expected Agent composer textarea to hint newline-capable keyboards")
    assert(js[:body].include?('event.target?.id === "prompt-input"'),
           "expected Agent composer textarea to handle Enter submissions")
    assert(js[:body].include?("function touchKeyboardLikely"),
           "expected Agent composer Enter handling to detect touch keyboards")
    assert(js[:body].include?("event.metaKey || event.ctrlKey"),
           "expected Agent composer Enter handling to support explicit keyboard submits")
    assert(js[:body].include?("if (touchKeyboardLikely()) return;"),
           "expected Agent composer Enter handling to preserve mobile newlines")
    assert(js[:body].include?("event.shiftKey || event.isComposing"),
           "expected Agent composer Enter handling to preserve newlines and IME input")
    assert(js[:body].include?("form.requestSubmit(submitButton)"),
           "expected Agent composer Enter handling to submit through the form")
    assert(js[:body].include?("button?.dataset.agentKey || form.dataset.agentKey"),
           "expected keyboard prompt submits to resolve the agent key from the form")
    assert(js[:body].include?("iconSvg(\"squareSlash\")"), "expected Insert Skill to render a square slash SVG icon")
    assert(js[:body].include?("iconSvg(\"robot\")"), "expected Agent marks to render a robot SVG icon")
    assert(js[:body].include?("iconSvg(\"search\")"), "expected search controls to render an SVG icon")
    assert(js[:body].include?("iconSvg(\"scanText\")"), "expected Summary to render a scan-text SVG icon")
    assert(js[:body].include?("iconSvg(\"folder\")"), "expected Project marks to render a folder SVG icon")
    assert(js[:body].include?("function brandLogoHtml"), "expected HQ header mark to render the Remote UI logo")
    assert(js[:body].include?("function agentSwitcherShortcutLabel"),
           "expected the Remote UI to label the agent switcher shortcut by platform")
    assert(js[:body].include?('class="keyboard-shortcut-hint logo-shortcut-hint"'),
           "expected the Remote UI logo to render the agent switcher keyboard hint")
    assert(js[:body].include?("function setShortcutModifierActive"),
           "expected the Remote UI to track pressed shortcut modifier keys")
    assert(js[:body].include?('classList.toggle("shortcut-hints-visible", state.shortcutModifierActive)'),
           "expected the Remote UI logo shortcut hint to sync through logo rerenders")
    assert(js[:body].include?('window.addEventListener("blur", () => setShortcutModifierActive(false))'),
           "expected Remote UI shortcut hints to clear when the window loses focus")
    assert(js[:body].include?("function unreadAgents"),
           "expected the Remote UI to compute unread agents for the logo popup")
    assert(js[:body].include?("function quickSwitchAgents"),
           "expected the Remote UI logo popup to include all agents")
    assert(js[:body].include?("function compareQuickSwitchAgents"),
           "expected the Remote UI logo popup to sort response-needed agents first")
    assert(js[:body].include?("REMOTE_HELPERS.compareQuickSwitchAgents"),
           "expected the Remote UI logo popup to use the shared quick switch ordering")
    assert(helpers_js[:body].include?("function agentNeedsResponse") &&
           helpers_js[:body].include?("agent?.awaiting_input || agent?.latest_inquiry"),
           "expected quick switch ordering to recognize awaiting input and active inquiries")
    assert(js[:body].include?("function syncAppBadge"),
           "expected the Remote UI to sync unread agents to the PWA app badge")
    assert(js[:body].include?("navigator.setAppBadge"),
           "expected the Remote UI to use the Badging API when available")
    assert(js[:body].include?("navigator.clearAppBadge"),
           "expected the Remote UI to clear the PWA app badge when unread agents clear")
    assert(js[:body].include?("function toggleUnreadPanel"),
           "expected the Remote UI logo to toggle an agent switcher popup")
    assert(js[:body].include?("function openUnreadPanelFromKeyboard"),
           "expected the Remote UI logo switcher to open from the keyboard shortcut")
    assert(js[:body].include?("function handleUnreadPanelKeydown"),
           "expected the Remote UI logo switcher to support keyboard selection")
    assert(js[:body].include?("openSelectedSwitcherAgent"),
           "expected the Remote UI logo switcher to open the selected agent")
    assert(js[:body].include?('event.key.toLowerCase() === "k"'),
           "expected Cmd/Ctrl+K to trigger the Remote UI logo switcher")
    assert(js[:body].include?('navigate({ type: "tab", tab: "now" })'),
           "expected a second Remote UI logo click to navigate to Now")
    assert(js[:body].include?("function renderUnreadAgentsPanel"),
           "expected agents to render in a header popup")
    assert(js[:body].include?('id="unread-agent-search"') &&
           js[:body].include?("function filterQuickSwitchAgents") &&
           js[:body].include?("function focusUnreadPanelSearch"),
           "expected the agent switcher to focus and filter through a search field")
    assert(js[:body].include?("function clearUnreadPanelSearch") &&
           js[:body].include?('data-clear-unread-agent-search') &&
           js[:body].include?("if (state.unreadPanelQuery) clearUnreadPanelSearch();"),
           "expected Escape and the clear button to reset agent switcher search")
    assert(js[:body].include?('classList.toggle("unread-panel-open"'),
           "expected the Remote UI logo to track the open unread popup state")
    assert(js[:body].include?("els.mark.addEventListener(\"click\", toggleUnreadPanel)"),
           "expected the Remote UI header logo to open the unread agents popup")
    assert(js[:body].include?("function eventPathIncludes"),
           "expected the unread popup outside-click guard to survive logo re-rendering during clicks")
    assert(js[:body].include?("eventPathIncludes(event, els.mark)"),
           "expected the unread popup click guard to use the original event path for the logo")
    assert(js[:body].include?("els.mark.innerHTML = brandLogoHtml(unreadCount);"),
           "expected the Remote UI header mark to stay on the brand logo with unread state")
    assert(!js[:body].include?("function markHtml"),
           "expected page-specific icons to stay out of the header brand mark")
    assert(js[:body].include?("headerSubtitleIcon"),
           "expected header subtitle icon state to stay separate from the brand mark")
    assert(js[:body].include?("function headerSubtitleIconName"),
           "expected header subtitle icons to normalize legacy header mark aliases")
    assert(js[:body].include?('state.refreshing ? iconSvg("hourglass") : iconSvg(state.headerSubtitleIcon)'),
           "expected refresh to swap the subtitle icon without shifting the text")
    assert(js[:body].include?("function statusIcon"), "expected readiness marks to use SVG status icons")
    assert(js[:body].include?("data-agent-summary-page"), "expected Agent detail to expose a focused Summary page")
    assert(js[:body].include?("data-open-agent-summary"),
           "expected Agent summary shortcut to navigate to the focused Summary page")
    assert(js[:body].include?("function renderAgentSummaryView"),
           "expected Agent summary to render as its own view")
    assert(js[:body].include?("function runSummaryNavigation") &&
           js[:body].include?('aria-label="${label}"') &&
           js[:body].include?('title="${label}"'),
           "expected focused Summary pages to navigate between run summaries")
    assert(!js[:body].include?("function toggleAgentSummary"),
           "expected Summary to use route navigation instead of a dock toggle")
    assert(js[:body].include?("function renderAgentSummaryToggle"),
           "expected Summary toggle markup to be shared across agent views")
    assert(js[:body].include?('kind = "project-diff";') &&
           js[:body].include?('fullView: agentDetailViewMode(`${agent.key}:project-diff`) === "full"'),
           "expected agent dirty diffs to share the focused detail layout menu")
    assert(js[:body].include?("function renderAgentFloatingActions"),
           "expected Agent detail floating actions to be reusable")
    assert(!js[:body].include?("function closeAgentSummary"), "expected Summary page to avoid outside-click panel handling")
    assert(!js[:body].include?("Current activity"), "expected Current activity copy to move into Summary naming")
    assert(js[:body].include?("data-preserve-open"), "expected floating controls to preserve open state")
    assert(js[:body].include?("openElements"), "expected polling snapshots to preserve floating control state")
    assert(js[:body].include?("renderedViewHtml"),
           "expected polling renders to skip unchanged Remote UI view HTML")
    assert(js[:body].include?("preserveLiveEditor: true,") &&
           js[:body].include?("function liveEditorRefreshPlan") &&
           js[:body].include?("function reconcileViewAroundEditor"),
           "expected polling renders to reconcile around stable Conversation and inquiry forms")
    assert(js[:body].include?("replaceSiblingsAroundAnchor") &&
           js[:body].include?('data-agent-running="${running ? "true" : "false"}"'),
           "expected live editor reconciliation to preserve controls without hiding real agent state transitions")
    assert(js[:body].include?("scrollContainers"),
           "expected polling snapshots to preserve scroll positions for restored controls")
    assert(js[:body].include?("pageScroll"),
           "expected polling snapshots to preserve page scroll on same-route renders")
    assert(js[:body].include?('class="agent-detail-pane" aria-label="${escapeAttr(detailKind)}" data-preserve-scroll'),
           "expected split workspace detail panes to preserve local diff scroll across polling")
    assert(js[:body].include?('data-preserve-scroll data-preserve-poll-content data-state-key="agent-attachment:${escapeAttr(id)}"'),
           "expected embedded attachment viewers to preserve their split-pane scroll position")
    assert(js[:body].include?("preservePollContent: !options.force && !options.forceAttachment") &&
           js[:body].include?("function transplantPreservedPollContent") &&
           js[:body].include?("data-preserve-poll-content"),
           "expected scheduled polling to retain unchanged attachment content DOM")
    assert(js[:body].include?("REMOTE_HELPERS.reconcileAgentDetail(detail, agent)") &&
           js[:body].include?("focusedAgent?.detail_stale") &&
           js[:body].include?("await ensureAgentDetail(focusedAgent.key)"),
           "expected catalog revision changes to retain attachments while refreshing stale focused details")
    assert(js[:body].include?("function preserveWorkspaceDuringPoll") &&
           js[:body].include?("if (options.forceAttachment) return false") &&
           js[:body].include?("if (options.force && !options.preserveFocusedWorkspace) return false") &&
           js[:body].include?("function focusedWorkspacePreservedDuringPoll") &&
           js[:body].include?("agentProjectLabel(agent)") &&
           js[:body].include?("serverDisplayName(resourceServer(agent.server_key))") &&
           js[:body].include?("function syncFocusedWorkspaceCatalog") &&
           js[:body].include?('els.view.querySelector("#inquiry-form")') &&
           js[:body].include?("currentInquiryAgent.latest_inquiry === preservedInquiryAgent.latest_inquiry") &&
           js[:body].include?("mergeAgentActivityFields(preservedInquiryAgent, activityFields(currentInquiryAgent))") &&
           js[:body].include?("const preserveCurrentWorkspace = routeChangedDuringRefresh || preserveWorkspaceDuringPoll(options)") &&
           js[:body].include?("if (!preserveCurrentWorkspace) await ensureRouteData({ ...options, initializing: !state.initialRouteLoaded })") &&
           js[:body].include?("syncFocusedWorkspaceCatalog(currentRoute)"),
           "expected focused workspace polling to reconcile catalog state without fetching or rendering route data")
    assert(js[:body].include?("state.preservePollContentDuringRender") &&
           js[:body].include?("replaceViewContent(html)"),
           "expected explicit attachment refreshes to replace preserved attachment content")
    assert(helpers_js[:body].include?("function controlScrollFor"),
           "expected polling snapshots to preserve prompt textarea scroll offsets")
    assert(js[:body].include?("function restorePageScroll"),
           "expected polling renders to restore PR diff and conversation page scroll")
    assert(js[:body].include?("state.prDiffExpandAll[agent.key] !== false"),
           "expected PR diff files to open by default")
    assert(js[:body].include?("const expand = state.prDiffExpandAll[key] === false"),
           "expected PR diff collapse-all control to toggle from the open default")
    assert(js[:body].include?("state.projectDiffExpandAll[diffKey] !== false"),
           "expected local project diff files to open by default")
    assert(js[:body].include?("data-toggle-project-diff-expand-all"),
           "expected local project diff views to expose a collapse-all control")
    assert(js[:body].include?("const expand = state.projectDiffExpandAll[key] === false"),
           "expected local project diff collapse-all control to toggle from the open default")
    assert(js[:body].include?("toggleProjectDiffExpandAllButton.innerHTML"),
           "expected local project diff collapse-all control to update in place without rerendering")
    assert(js[:body].include?("function syncPreservedOpenState"),
           "expected restored floating controls to update related button state")
    assert(js[:body].include?("const discovered = state.skills"),
           "expected discovered skills to take priority over stale per-agent skill snapshots")
    assert(!js[:body].include?("start-after-send"), "expected Send Prompt to start agents by default")
    assert(!js[:body].include?("Start run"), "expected Agent detail to omit redundant Start run")
    assert(js[:body].include?("function syncAgentDockLayout"),
           "expected Agent detail dock height to update page padding")
    assert(js[:body].include?("fullScreenComposerKeys") &&
           js[:body].include?("data-toggle-composer-full-screen") &&
           js[:body].include?("function setComposerFullScreen"),
           "expected Conversation composer to support full-screen editing across polling renders")
    assert(js[:body].include?('event.key === "Escape"') &&
           css[:body].include?(".composer-full-screen #prompt-input"),
           "expected the full-screen Conversation editor to provide keyboard exit and a viewport-filling prompt")
    assert(js[:body].include?('role="dialog" aria-modal="true"') &&
           js[:body].include?("function syncFullScreenComposerModal") &&
           js[:body].include?("element.inert = active"),
           "expected the full-screen Conversation editor to isolate an accessible modal")
    assert(!js[:body].include?("composer-full-screen-header") &&
           !js[:body].include?("composer-draft-status") &&
           js[:body].include?("composer-close-button"),
           "expected the full-screen Conversation editor to show only an X close control without explanatory chrome")
    assert(css[:body].include?(".composer-full-screen-button .ui-icon") &&
           css[:body].include?("place-items: center") &&
           css[:body].include?("border: 0"),
           "expected top-right composer controls to center their icons without borders")
    assert(js[:body].include?("function trapFullScreenComposerFocus") &&
           js[:body].include?("function queueComposerDraftSave") &&
           js[:body].include?('window.addEventListener("pagehide", flushComposerDraftSaves)'),
           "expected the full-screen Conversation editor to trap focus and save drafts continuously")
    assert(js[:body].include?("state.fullScreenComposerKeys.clear()") &&
           css[:body].include?("width: min(100%, 960px)") &&
           css[:body].include?("--composer-viewport-height"),
           "expected full-screen mode to clear on navigation and use a constrained visual-viewport layout")
    assert(js[:body].include?('["Session ID", agent.session_id || "n/a"]'),
           "expected Conversation settings to expose a copyable native session ID")
    assert(js[:body].include?("renderAgentWorkspace(agent, blocks, {") &&
           css[:body].include?(".agent-workspace.conversation-only"),
           "expected desktop conversations to keep the composer in the workspace flow")
    assert(css[:body].include?("grid-template-columns: 144px minmax(0, 1fr)") &&
           !css[:body].include?("left: calc(50% - 690px)"),
           "expected desktop primary navigation to use an uncropped shell column")
    assert(js[:body].include?('els.nav.classList.toggle("subpage-nav", subpage)') &&
           css[:body].include?(".bottom-nav.subpage-nav") &&
           css[:body].include?(".app-shell:has(> .bottom-nav:not(.hidden))"),
           "expected wide-screen primary navigation to persist across detail routes")
    assert(css[:body].include?("margin-top: calc(var(--safe-area-top) + 12px)") &&
           css[:body].include?("grid-row: 1 / span 2"),
           "expected the wide-screen sidebar to clear the page top border")
    assert(js[:body].include?('els.header.classList.remove("header-hidden")'),
           "expected detail header rendering to clear stale hidden state")
    assert(js[:body].include?("function syncDetailHeaderLayout"),
           "expected detail content padding to track header height")
    assert(!js[:body].include?("function updateDetailHeaderVisibility"),
           "expected detail header visibility to stay fixed instead of responding to scroll")
    assert(!js[:body].include?("detailFooterFocused"),
           "expected detail header to stay visible while the footer is focused")
    assert(js[:body].include?("data-go-recent"), "expected Agent conversation detail to show a Go to recent action")
    assert(js[:body].include?("renderConversationCatchUpActions") &&
           js[:body].include?("const recent = load ? \"\" :") &&
           js[:body].include?("data-load-pending-conversation") &&
           js[:body].include?("Conversation catch-up"),
           "expected Load new messages to replace Go to recent while staged messages are pending")
    assert(js[:body].include?("conversationOverlayHtml") &&
           js[:body].include?("renderConversationCatchUpOverlay(agent)") &&
           css[:body].include?(".conversation-catchup-overlay") &&
           css[:body].include?("bottom: calc(var(--agent-dock-height, 220px) + 12px)") &&
           !js[:body].include?("const catchUp = options.recent"),
           "expected conversation catch-up controls to overlay the conversation independently from dock actions")
    assert(js[:body].include?("iconSvg(\"chevronDown\")") &&
           css[:body].include?(".load-new-messages-fab") &&
           !css[:body].include?(".new-conversation-messages"),
           "expected bottom catch-up controls to reuse the downward chevron without a top-sticky message control")
    assert(js[:body].include?('["summary", "attachment"].includes(detailKind) ? "" : renderConversationCatchUpOverlay(agent)'),
           "expected Summary and Attachment views to omit the conversation catch-up overlay")
    assert(js[:body].include?("function updateGoRecentVisibility"),
           "expected Agent detail to hide Go to recent at the bottom")
    assert(js[:body].include?("function scrollConversationToRecent"),
           "expected Agent detail to scroll conversations to the recent sentinel")
    assert(js[:body].include?('root.scrollTo({ top: root.scrollHeight, behavior: "auto" });') &&
           !js[:body].include?('root.scrollTo({ top: root.scrollHeight, behavior: "smooth" });'),
           "expected Go to recent to snap immediately without changing distinct smooth scrolling actions")
    assert(js[:body].include?("function scrollAgentConversationToBottom"),
           "expected Agent detail to auto-scroll to the bottom after agent-page renders")
    assert(!js[:body].include?("preserveSummaryOnAutoScroll"),
           "expected Summary page routing to avoid preserving a docked Summary panel")
    assert(!js[:body].include?("openSummaryAfterAutoScroll"),
           "expected Agent detail scrolling to avoid reopening a docked Summary panel")
    assert(js[:body].include?("function shouldOpenSummaryForSucceededAgent"),
           "expected Agent detail to open the Summary page when the active agent succeeds")
    assert(js[:body].include?("REMOTE_HELPERS.shouldOpenSucceededAgentSummary(previous, next, route.type)") &&
           helpers_js[:body].include?("previous.scheduled || next.scheduled || previous.schedule_key || next.schedule_key"),
           "expected Summary to open only for unscheduled agent success transitions")
    assert(js[:body].include?('navigate({ type: "agentSummary", key: currentRoute.key });'),
           "expected successful agent transitions to navigate to the Summary page")
    assert(js[:body].include?("conversationTailMarkers"),
           "expected Agent detail to remember the latest conversation tail marker")
    assert(js[:body].include?("function markAgentReading"),
           "expected Agent detail to explicitly mark visible conversations as read")
    assert(js[:body].include?("function scheduleAgentReading"),
           "expected Agent detail to mark read from visible render state rather than data fetch")
    assert(js[:body].include?("readMarkTimer"),
           "expected Agent detail read marking to use a guarded dwell timer")
    assert(js[:body].include?("/reading"),
           "expected Agent detail read state to use the reading endpoint")
    assert(js[:body].include?('if (agent.unread) return "Unread";'),
           "expected unread agents to show unread as the visible status before final run status")
    assert(js[:body].include?("function shouldAutoScrollAgentConversation"),
           "expected Agent detail to auto-scroll only when conversation content changes")
    assert(js[:body].include?("function renderConversationBlocks"),
           "expected Agent detail to group internal conversation blocks before rendering")
    assert(js[:body].include?("function renderAgentAttachments"),
           "expected Agent detail to render saved attachments")
    assert(js[:body].include?("function dedupeAgentAttachments"),
           "expected Agent detail to dedupe saved attachments before rendering")
    assert(js[:body].include?("function attachmentDedupeKey"),
           "expected Agent detail to dedupe saved attachments by target")
    assert(js[:body].include?("function refreshAttachment"),
           "expected Attachment detail to support refreshing cached preview data")
    assert(js[:body].include?("function deleteAttachment"),
           "expected Attachment rows and detail to support deleting attachments")
    assert(js[:body].include?('const refresh = kind === "file" && id') &&
           js[:body].include?('label: "Refresh cache"') &&
           js[:body].include?("await ensureAttachment(id, true)"),
           "expected every file Attachment detail to expose a forced cache refresh action")
    assert(css[:body].include?(".agent-workspace-attachment.has-detail .agent-attachment-shell") &&
           css[:body].include?("grid-template-rows: auto minmax(0, 1fr)") &&
           js[:body].include?("function syncHeaderDetailViewRoute") &&
           js[:body].include?("setHeaderDetailView(agent && kind ? renderAgentDetailViewMenu(agent, kind)"),
           "expected Attachment navigation and viewer to use separate rows with the view menu in the page header")
    assert(js[:body].include?("data-delete-attachment"),
           "expected Attachment list and detail to expose delete actions")
    assert(js[:body].include?('label: kind === "file" ? "Copy absolute path" : "Copy link"') &&
           js[:body].include?('data-copy="${escapeAttr(target)}"'),
           "expected Attachment detail to expose explicit absolute-path and link copy actions")
    assert(js[:body].include?('data-attachment-viewer-menu') &&
           js[:body].include?('aria-label="Attachment actions"'),
           "expected Attachment detail utilities to use an accessible ellipsis menu")
    assert(js[:body].include?("function copyAttachmentContent") &&
           js[:body].include?("function copyAttachmentImageToClipboard"),
           "expected Attachment detail to copy supported attachment content")
    assert(js[:body].include?("data-copy-attachment-content"),
           "expected Attachment detail to expose a content copy action")
    assert(js[:body].include?("data-close-attachment-viewer-menu") &&
           js[:body].include?("function closeAttachmentViewerMenus"),
           "expected Attachment detail menu actions and outside clicks to close the menu")
    assert(js[:body].include?('label = "Copy image"') &&
           js[:body].include?('label = attachment.content_truncated ? "Copy preview" : "Copy content"'),
           "expected Attachment detail content copy actions to label images, full text, and truncated previews clearly")
    assert(js[:body].include?('showGrowl("Use download for binary files", "need")'),
           "expected binary attachment copy attempts to direct users to download")
    assert(js[:body].include?("function renderAttachmentToggle"),
           "expected Agent detail to expose attachments from a composer toggle")
    assert(js[:body].include?("function renderPendingAttachments"),
           "expected Agent detail to render pending prompt attachments before sending")
    assert(js[:body].include?("function pendingAttachmentPayloads"),
           "expected Remote UI to serialize prompt attachments into API payloads")
    assert(js[:body].include?("function pendingAttachmentDedupeKey"),
           "expected Remote UI pending attachments to dedupe repeated browser files")
    assert(js[:body].include?("state.pendingPromptAttachments[agentKey] = accepted.concat(pending);"),
           "expected Remote UI pending attachments to prepend newly added files")
    assert(js[:body].include?('els.view.addEventListener("paste"'),
           "expected Agent detail composer to listen for pasted attachment files")
    assert(js[:body].include?("function handleClipboardAttachmentPaste"),
           "expected Remote UI to route pasted clipboard files into pending attachments")
    assert(js[:body].include?("function clipboardAttachmentFiles"),
           "expected Remote UI to extract files from clipboard data")
    assert(js[:body].include?('els.view.addEventListener("dragover"'),
           "expected Agent detail composer to listen for dragged attachment files")
    assert(js[:body].include?("function handlePromptAttachmentDrop"),
           "expected Remote UI to route dropped files into pending attachments")
    assert(js[:body].include?("function dataTransferHasFiles"),
           "expected Remote UI to ignore non-file drag events")
    assert(js[:body].include?("Drop files to attach"),
           "expected Remote UI composer drop overlay to explain the action")
    assert(js[:body].include?("function clipboardAttachmentFilename"),
           "expected Remote UI to synthesize filenames for nameless clipboard blobs")
    assert(js[:body].include?("new File([file], filename"),
           "expected Remote UI to wrap nameless clipboard blobs with safe filenames")
    assert(js[:body].include?("data-add-prompt-attachment"),
           "expected Agent detail composer to expose a file picker trigger")
    assert(js[:body].include?("data-prompt-attachment-input"),
           "expected Agent detail composer to include a hidden file input")
    composer_file_input = js[:body].match(/<input\b[^>]*\bdata-prompt-attachment-input\b[^>]*>/m)&.[](0)
    assert(composer_file_input && !composer_file_input.match?(/\baccept\s*=/),
           "expected Agent detail composer file input to allow any file type")
    backdrop_file_input = js[:body].match(/<input\b[^>]*\bdata-theme-image-file\b[^>]*>/m)&.[](0)
    assert(backdrop_file_input&.include?(%Q(accept="image/png,image/jpeg,image/webp")),
           "expected backdrop picker to limit raster formats independently of the composer")
    assert(js[:body].include?("content_base64"),
           "expected Remote UI prompt attachments to submit base64 file content")
    assert(js[:body].include?("function renderMessageAttachments"),
           "expected chat messages to render their own attachment rows")
    assert(js[:body].include?("function formatJsonObjectMessage"),
           "expected Remote UI to parse JSON object user replies for display")
    assert(js[:body].include?("includeUserFeedback: inquiryResponseBlock(block)") &&
           js[:body].include?('entries.push(["user_feedback", null])'),
           "expected historical inquiry answers to keep the existing feedback row")
    assert(js[:body].include?("function inquiryResponseBlock"),
           "expected Remote UI to detect inquiry response messages")
    assert(js[:body].include?("function runSummaryNumber"),
           "expected Remote UI to label each run summary with its stable run number")
    assert(js[:body].include?('return iconSvg("badgeQuestionMark")'),
           "expected Remote UI inquiry answers to keep the existing answer icon")
    assert(js[:body].include?("function humanizeJsonKey"),
           "expected Remote UI parsed replies to humanize JSON keys")
    assert(js[:body].include?("return words.toUpperCase();"),
           "expected Remote UI parsed reply keys to render as all-caps")
    assert(js[:body].include?('return inquiryResponseBlock(block) ? "user answers" : blockLabel(block);'),
           "expected Remote UI inquiry answers to keep the existing answer label")
    assert(js[:body].include?("function renderQueueReadConversationBlock") &&
           js[:body].include?('data-queue-read-block') &&
           js[:body].include?('class="message-group queue-read-block"') &&
           js[:body].include?('<summary class="queue-read-summary"') &&
           js[:body].include?('class="queue-read-preview"') &&
           js[:body].include?('class="queue-work-state"') &&
           js[:body].include?('showCanonicalDetails: true'),
           "expected explicit queue reads to render as one concise accessible Conversation disclosure")
    assert(css[:body].include?("details.queue-read-block:not([open]) > .queue-read-body") &&
           css[:body].include?("display: none"),
           "expected closed Read queue disclosures to hide their body despite shared message-group styling")
    assert(js[:body].include?('class="parsed-json-key"'),
           "expected Remote UI parsed replies to style key labels")
    assert(js[:body].include?('class="parsed-json-value"'),
           "expected Remote UI parsed replies to italicize answer values")
    assert(js[:body].include?("escapeHtml(humanizeJsonKey(key))"),
           "expected Remote UI parsed reply keys to render without trailing punctuation")
    assert(js[:body].include?("JSON.stringify(value, null, 2)"),
           "expected Remote UI parsed replies to preserve non-string JSON values")
    assert(js[:body].include?("function renderAttachmentViewer"),
           "expected Remote UI to render attachment detail routes")
    assert(js[:body].include?("function renderAgentAttachmentView"),
           "expected Agent detail to render attachment views without losing the composer")
    assert(js[:body].include?("${renderAgentFloatingActions(agent)}"),
           "expected Agent detail attachment view to expose the Summary page shortcut")
    assert(js[:body].include?("renderAgentFloatingActions(agent, { recent: true })"),
           "expected Agent conversation view to keep the Go to recent shortcut")
    assert(js[:body].include?("function renderAttachmentNavigationDrawer"),
           "expected Agent detail attachment view to render a navigation drawer")
    assert(js[:body].include?('data-state-key="attachment-nav"'),
           "expected Attachment navigation drawer state to be restorable")
    assert(js[:body].include?('aria-current="page"'),
           "expected Attachment navigation to mark the current attachment")
    assert(js[:body].include?("function attachmentViewerHtml"),
           "expected Attachment viewer markup to be reusable inside Agent detail")
    assert(helpers_js[:body].include?('return { type: "agentAttachment", key: parts[1], attachmentId: parts[3] };'),
           "expected Remote UI to support in-agent attachment routes")
    assert(helpers_js[:body].include?('return { type: "agentSummary", key: parts[1], summaryId: parts[3] || "" };'),
           "expected Remote UI to support in-agent Summary routes")
    assert(helpers_js[:body].include?('const suffix = route.summaryId ? `/${encodeURIComponent(route.summaryId)}` : "";'),
           "expected Remote UI to generate in-agent Summary route hashes")
    assert(helpers_js[:body].include?('routeHash({ type: "agentAttachment", key: agentKey, attachmentId: id })'),
           "expected document attachments to open inside the owning Agent detail")
    assert(js[:body].include?("function formDraftRouteKey"),
           "expected composer drafts to survive switching between conversation and attachment views")
    assert(js[:body].include?("function saveAgentShellFormDrafts"),
           "expected focused composer drafts to be saved before attachment route switches")
    assert(js[:body].include?("Loading file preview") && js[:body].include?("Loading image"),
           "expected attachment views to use the Tycho loading state before preview data loads")
    assert(!js[:body].include?("Preview unavailable for this file."),
           "expected unsupported attachment formats to render download actions instead of preview messaging")
    assert(!js[:body].include?("function renderAgentViewToggle") &&
           js[:body].include?("panelRightClose:") &&
           js[:body].include?('"agentSummary", "agentAttachment", "agentPullRequests"') &&
           js[:body].include?("state.agentSidePanels.delete(agentKey);") &&
           js[:body].include?('navigate({ type: "agent", key: agentKey });'),
           "expected focused Summary, PR diff, and Attachment views to close from their desktop header")
    assert(!js[:body].include?("function renderAgentAttachmentToggle"),
           "expected attachment views to omit the old Conversation header")
    assert(js[:body].include?("function ensureAttachmentImage"),
           "expected Remote UI to fetch authenticated image blobs")
    assert(js[:body].include?("function apiBlob"),
           "expected Remote UI to support non-JSON attachment blob responses")
    assert(js[:body].include?("function downloadAttachmentFile"),
           "expected Remote UI to download attachments through authenticated fetch")
    assert(js[:body].include?("data-download-attachment"),
           "expected Remote UI attachment download controls to opt into authenticated downloads")
    assert(js[:body].include?('attrs: `data-download-attachment="${escapeAttr(id)}"') &&
           !js[:body].include?('<a class="icon-button attachment-viewer-icon-action" href="${escapeAttr(download)}" data-download-attachment='),
           "expected Remote UI attachment detail downloads to use background button handlers instead of navigational links")
    assert(js[:body].include?("event.preventDefault();") &&
           js[:body].include?("downloadAttachmentButton.dataset.downloadAttachment"),
           "expected Remote UI attachment download clicks to avoid unauthenticated navigation")
    assert(js[:body].include?("URL.createObjectURL"),
           "expected Remote UI to render fetched image blobs through object URLs")
    assert(js[:body].include?('class="attachment-image-viewer"'),
           "expected Remote UI to render image attachments as images")
    assert(helpers_js[:body].include?('const path = `/attachments/${encodeURIComponent(id)}/blob`;'),
           "expected Remote UI to load images from the attachment blob route")
    assert(helpers_js[:body].include?('return { type: "attachment", id: parts[1] };'),
           "expected Remote UI to support #attachment/:id routes")
    assert(js[:body].include?("function renderMarkdown"),
           "expected markdown attachments to render as markdown")
    assert(js[:body].include?("function prepareMarkdownCodeBlocks") &&
           js[:body].include?("function renderMarkdownCodeMenu"),
           "expected fenced Markdown code blocks to expose reusable action menus")
    assert(js[:body].include?("data-toggle-markdown-code-menu") &&
           js[:body].include?("data-close-markdown-code-menu"),
           "expected Markdown code menus to support isolated toggles and copy actions")
    assert(js[:body].include?("markdownMenuScope: `conversation:${index}:${blockStateToken(block)}`") &&
           js[:body].include?("menuScope: `attachment:${id}`"),
           "expected Markdown code menus to use their owning message or attachment as a stable scope")
    assert(js[:body].include?("renderMarkdown(content, { breaks: true, menuScope: `attachment:${id}`, imageContext: { agent, attachment } })") &&
           js[:body].include?("breaks: options.breaks === true"),
           "expected only markdown attachment call sites to opt into single-newline breaks")
    assert(js[:body].include?("function renderHtmlAttachment") &&
           js[:body].include?('sandbox="allow-popups allow-scripts"') &&
           js[:body].include?("if (attachment?.content_truncated)") &&
           js[:body].include?("This HTML file is too large to preview safely."),
           "expected HTML attachments to render in a script-capable sandbox")
    assert(js[:body].include?("function sandboxedHtmlDocument") &&
           js[:body].include?("\"form-action 'none'\"") &&
           js[:body].include?("\"object-src 'none'\""),
           "expected sandboxed HTML previews to include a restrictive content policy")
    assert(js[:body].include?("function renderRunSummaryMessageContent"),
           "expected run summaries to render as compact Conversation blocks")
    assert(js[:body].include?("function runSummaryStatusBadge") &&
           js[:body].include?("function runSummaryPreviewText") &&
           js[:body].include?("function collapseKnownStoppedRunSummaryText") &&
           js[:body].include?("removedStatusPrefix"),
           "expected compact run summaries to limit duplicate cleanup to the known stopped-run producer shape")
    assert(js[:body].include?("summaryStatusHtml") &&
           js[:body].include?("summary-message-status"),
           "expected compact run summary statuses to render beside the Summary header")
    assert(js[:body].include?("function renderSummarySections") &&
           js[:body].include?('class="summary-sections" aria-label="Structured summary details"') &&
           js[:body].include?("? renderSummarySections(sections, agent, menuScope)"),
           "expected full Summary pages to prefer ordered rich blocks over the compact summary")
    assert(js[:body].include?("renderMarkdown(section.text"),
           "expected rich summary text blocks to preserve Markdown rendering")
    assert(!js[:body].include?("${renderSummarySections(block?.metadata?.summary_sections, agent)}"),
           "expected compact Conversation summaries not to repeat rich summary sections")
    assert(css[:body].include?(".summary-section-text") && css[:body].include?(".summary-section-attachment"),
           "expected rich summary text and attachments to have focused styling")
    assert(css[:body].include?(".summary-message-content {\n  display: flex;") &&
           css[:body].include?(".summary-message-actions {") &&
           css[:body].include?("margin-left: auto;") &&
           css[:body].include?(".summary-message-status.need"),
           "expected compact Summary content, actions, and status variants to use responsive focused styling")
    assert(js[:body].include?('data-open-agent-summary="${escapeAttr(agentKey)}"'),
           "expected compact run summaries to link to the full Summary page")
    assert(js[:body].include?('block.role === "assistant"'),
           "expected assistant messages to render as markdown")
    assert(js[:body].include?("function renderAgentSummaryContent"),
           "expected Agent summary text to render as markdown")
    assert(js[:body].include?("function runSummaryDetailContent") &&
           js[:body].include?('excerpt === `${status}: ${firstLine}` ? detail : content'),
           "expected full Summary pages to remove duplicated status-prefixed excerpts")
    assert(js[:body].include?("function lastSafeRunError") &&
           js[:body].include?("function summaryBlockErrorForRun") &&
           js[:body].include?("summary_entries") &&
           js[:body].include?("### Error"),
           "expected failed Summary fallbacks to show only the selected run's known error")
    assert(js[:body].include?('viewerClassName: "markdown-viewer message-markdown-viewer"'),
           "expected chat markdown to use message-scoped markdown styling")
    assert(js[:body].include?('viewerClassName: "markdown-viewer agent-summary-markdown-viewer"'),
           "expected Agent summary markdown to use focused page styling")
    assert(js[:body].include?("function renderMarkdownRoute"),
           "expected markdown parser load completion to re-render active markdown routes")
    assert(js[:body].include?("CODE_LANGUAGE_BY_EXTENSION"),
           "expected text attachments to infer syntax languages from file extensions")
    assert(js[:body].include?("function renderCodeAttachment"),
           "expected text attachments to render with the code attachment viewer")
    assert(js[:body].include?("https://cdn.jsdelivr.net/npm/prismjs@"),
           "expected code highlighting to lazy-load Prism from a pinned CDN URL")
    assert(js[:body].include?("https://cdn.jsdelivr.net/npm/marked@"),
           "expected markdown rendering to lazy-load marked from a pinned CDN URL")
    assert(js[:body].include?("https://cdn.jsdelivr.net/npm/dompurify@"),
           "expected markdown rendering to sanitize parsed HTML with DOMPurify")
    assert(js[:body].include?("https://cdn.jsdelivr.net/npm/mermaid@12.2.0/") &&
           js[:body].include?("function prepareMarkdownCodeBlocks") &&
           js[:body].include?("function previewMermaidCodeBlock") &&
           js[:body].include?("function showMermaidCodeBlock") &&
           js[:body].include?("data-preview-mermaid-code") &&
           js[:body].include?("data-show-mermaid-code"),
           "expected Mermaid code fences to toggle individual previews through a pinned lazy CDN build")
    assert(js[:body].include?('securityLevel: "strict"'),
           "expected Mermaid rendering to use strict security mode")
    assert(js[:body].include?("function renderPlainTextMarkdown"),
           "expected markdown rendering to fall back to escaped plain text")
    assert(helpers_js[:body].include?('routeHash({ type: "attachment", id })'),
           "expected document attachments to open the attachment viewer")
    assert(js[:body].include?('target="_blank" rel="noreferrer"'),
           "expected link attachments to open in a new tab")
    assert(!js[:body].include?('const description = String(attachment?.description'),
           "expected attachment rows not to render descriptions")
    assert(js[:body].include?("function toggleAttachmentFlyout"),
           "expected Agent detail attachments to be toggleable")
    assert(js[:body].include?("aria-controls=\"agent-attachment-flyout\"") &&
           js[:body].include?("function handleAttachmentFlyoutKeydown") &&
           js[:body].include?("button.focus({ preventScroll: true })"),
           "expected attachment flyouts to retain named trigger and Escape focus behavior")
    assert(js[:body].include?("data-preserve-open data-state-key=\"agent-attachment-flyout\"") &&
           js[:body].include?("attachment-list\" data-preserve-scroll data-state-key=\"agent-attachment-flyout-list\""),
           "expected attachment flyout open state and list scroll state to persist independently")
    assert(js[:body].include?("!event.target.closest(\"[data-attachment-flyout]\")"),
           "expected Attachment flyout to close when clicking outside it")
    assert(js[:body].include?('aria-label="Upload file"') && js[:body].include?("iconSvg(\"upload\")"),
           "expected upload control to render the lucide upload SVG icon")
    assert(js[:body].include?('${iconSvg("paperclip")}<span class="attachment-count">'),
           "expected Attachment toggle to render a paperclip SVG icon")
    assert(js[:body].include?("function attachmentHref"),
           "expected Agent detail attachments to only link safe browser-openable targets")
    assert(js[:body].include?("iconSvg(\"fileText\")"),
           "expected document attachments to use the file-text SVG icon")
    assert(js[:body].include?("iconSvg(\"image\")"),
           "expected image attachments to use the image SVG icon")
    assert(js[:body].include?("iconSvg(\"link\")"),
           "expected link attachments to use the link SVG icon")
    assert(js[:body].include?("primaryConversationBlock"),
           "expected Agent detail to keep user and assistant messages visible")
    assert(js[:body].include?('block?.kind === "run_summary"'),
           "expected Agent detail to keep legacy run summary rendering compatible")
    assert(helpers_js[:body].include?("summaryId: parts[3] || \"\""),
           "expected Agent detail summary routes to support per-summary pages")
    assert(js[:body].include?("data-open-agent-summary-id"),
           "expected run summary rows to open their own full summary")
    assert(js[:body].include?('aria-label="Open full summary" title="Open full summary"') &&
           js[:body].include?("summary-message-open ui-button primary"),
           "expected run summary rows to keep an accessible Open label and tooltip")
    assert(js[:body].include?("queueRunSummaryConversationScroll"),
           "expected per-summary pages to scroll the conversation to the opened summary")
    assert(js[:body].include?("pendingSummaryScrollId"),
           "expected per-summary conversation scrolling to be a one-shot click action")
    assert(js[:body].include?("consumePendingRunSummaryConversationScroll"),
           "expected polling renders not to re-scroll already-open summaries")
    assert(js[:body].include?("data-missing-summary-attachment"),
           "expected stale summary attachments to show a growl instead of navigating")
    assert(js[:body].include?("renderSummaryAttachmentMenu"),
           "expected Conversation summary attachments to use a menu trigger")
    assert(js[:body].include?("Choose summary attachment"),
           "expected Conversation summary attachment menus to be accessible")
    assert(js[:body].include?("data-preserve-scroll data-state-key=\"summary-attachment-menu-list:") &&
           js[:body].include?('role="region" tabindex="0" aria-label="${escapeAttr(regionLabel)}"'),
           "expected Summary attachment menus to retain scroll position and accept keyboard focus")
    assert(js[:body].include?("summaryAttachmentScroll: {}") &&
           js[:body].scan("[data-summary-attachment-menu-popover][data-state-key]").length >= 2,
           "expected refresh state capture to preserve portaled Summary attachment scroll")
    assert(js[:body].include?('data-state-key="summary-attachment-menu:${escapeAttr(menuKey)}"'),
           "expected Conversation summary attachment menus to preserve open state across polling")
    assert(js[:body].include?("function repositionOpenSummaryAttachmentMenus"),
           "expected restored summary attachment menus to recompute viewport-safe popover coordinates")
    assert(js[:body].include?("function repositionSummaryAttachmentMenusOnViewportScroll") &&
           js[:body].include?("event.target.closest(\"[data-summary-attachment-menu-popover]\")") &&
           js[:body].include?("if (popover.parentElement !== els.summaryAttachmentOverlay)"),
           "expected Summary attachment scrolling to avoid repositioning itself while retaining ancestor-scroll positioning")
    assert(js[:body].include?("closeSummaryAttachmentMenus();"),
           "expected Summary attachment menus to close on outside clicks")
    assert(js[:body].include?("renderSummaryAttachmentList"),
           "expected detailed Summary pages to render attachment list blocks")
    assert(js[:body].include?('class="summary-attachment-download icon-button ui-button ui-icon-button"') &&
           js[:body].include?('data-download-filename="${escapeAttr(attachmentDownloadFilename(current))}"'),
           "expected detailed Summary pages to download files without replacing their detail links")
    assert(js[:body].include?("function attachmentDownloadFilename") &&
           js[:body].include?('attachment?.filename || attachment?.original_filename') &&
           js[:body].include?('target.split(/[\\\\/]/).filter(Boolean).pop()'),
           "expected Remote UI downloads to prefer original filenames over display titles")
    assert(js[:body].include?('renderSummaryCostMetric(summary)') &&
           js[:body].include?('const value = sessionCostSnapshotText(summary.costSnapshot);') &&
           js[:body].include?('return kv("Est. total cost", value)'),
           "expected detailed Summary pages to keep saved cost formatting through the native-use control")
    assert(!js[:body].include?('kv("Completed", timeShort(summary.createdAt'),
           "expected detailed Summary pages to avoid repeating the header timestamp")
    assert(js[:body].include?('return "Untracked";'),
           "expected missing Summary cost snapshots to use compact copy")
    assert(js[:body].include?("function sessionCostSnapshotText") &&
           js[:body].include?('snapshot.coverage === "partial"'),
           "expected Summary cost formatting to distinguish partial tracking")
    assert(js[:body].include?("costSnapshot: block.metadata?.cost_snapshot || null"),
           "expected historical Summary pages to use their own cost snapshots")
    assert(js[:body].include?("Open attachment"),
           "expected Summary attachment menu items to remain individually accessible")
    assert(js[:body].include?("Attachment might have been removed."),
           "expected stale summary attachment growl copy")
    assert(js[:body].include?("<details class=\"message-group\""),
           "expected Agent detail internal groups to be collapsed by default")
    assert(js[:body].include?('block?.kind === "validation_retry"') &&
           js[:body].include?("function renderSystemEventBlock") &&
           js[:body].include?("function renderValidationRetryBlock") &&
           js[:body].include?('<span class="validation-retry-brand">TYCHO</span>'),
           "expected structured-output retries to render as collapsed Tycho system event blocks")
    assert(js[:body].include?("system-event-block validation-retry-block") &&
           css[:body].include?(".system-event-block.validation-retry-block") &&
           css[:body].include?(".validation-retry-errors"),
           "expected Tycho system event blocks to have compact expandable styling")
    assert(js[:body].include?("function renderCodexTurnCompletedContent"),
           "expected Codex turn completion summaries to render parsed metrics")
    assert(js[:body].include?("function agentUsageSummaryBlock") &&
           js[:body].include?('"result"'),
           "expected Claude result summaries to render parsed metrics")
    assert(js[:body].include?("function opencodeStepFinishBlock") &&
           js[:body].include?('"step_finish"'),
           "expected OpenCode step_finish summaries to render parsed metrics")
    assert(js[:body].include?("formatCurrencyMetric") &&
           js[:body].include?("formatDurationMetric"),
           "expected Claude result metrics to include cost and duration formatting")
    assert(js[:body].include?("formatCompactMetricNumber"),
           "expected Codex usage metrics to use compact number formatting")
    assert(js[:body].include?("codexTurnCompletedCopyText") &&
           js[:body].include?('`${metric.copyLabel}: ${metric.fullValue}`'),
           "expected Codex turn completion copy text to include full metric labels")
    assert(js[:body].include?("return metrics.filter(Boolean);"),
           "expected usage summary metrics to discard unavailable optional metrics before copy text rendering")
    assert(js[:body].include?("iconSvg(\"squareUserRound\")"),
           "expected user chat labels to render the square-user-round icon")
    assert(js[:body].include?("iconSvg(\"botMessageSquare\")"),
           "expected assistant chat labels to render the bot-message-square icon")
    assert(js[:body].include?("checkCheck") &&
           js[:body].include?('return iconSvg("checkCheck")'),
           "expected usage completion labels to render the Lucide check-check icon")
    assert(js[:body].include?("iconSvg(\"hammer\")"),
           "expected tool chat labels to render the hammer icon")
    assert(js[:body].include?('icon: "hardHat"') &&
           js[:body].include?('data-agent-role="${role}"') &&
           js[:body].include?('label: "Orchestrator"'),
           "expected orchestrator names to render an accessible hard-hat role icon")
    assert(js[:body].include?('icon: "hammer"') &&
           js[:body].include?('label: "Subagent"'),
           "expected delegated subagent names to render an accessible hammer role icon")
    assert(js[:body].include?('icon: "shieldUser"') &&
           js[:body].include?('label: "Taken-over subagent"'),
           "expected taken-over subagent names to render an accessible shield-user role icon")
    assert(css[:body].include?(".agent-name-inline") &&
           css[:body].include?("display: inline-flex;"),
           "expected delegation role icons to remain inline with agent names")
    assert(css[:body].include?(".agent-name-role-icon.subagent {\n  color: var(--accent);") &&
           css[:body].include?(".agent-name-role-icon.takeover {\n  color: var(--warning);"),
           "expected agent-controlled roles to be purple and user takeover roles to be orange")
    assert(js[:body].include?("options.agentTitle") &&
           js[:body].include?("els.title.innerHTML = agentNameHtml(options.agentTitle);"),
           "expected Conversation headers to render agent role icons")
    assert(js[:body].include?("function agentReferenceNameHtml") &&
           js[:body].include?("renderAgentReference(reference, { embedded: true, relationshipRole, projectName })") &&
           js[:body].include?("const projectName = options.projectName || startedProjectName(reference);"),
           "expected connected-agent references to render delegation role icons and project names")
    assert(!js[:body].include?("function renderAgentRelationshipContext") &&
           !js[:body].include?("${renderAgentRelationshipContext(agent)}") &&
           js[:body].include?("function renderLinkedAgentsFlyout") &&
           js[:body].include?("function renderLinkedAgentSections"),
           "expected linked agents to stay in the composer flyout without a redundant conversation-top list")
    assert(js[:body].include?("function parentAgentMessageAuthor") &&
           js[:body].include?('parentAgentMessage(block) ? "parent-agent-message"') &&
           js[:body].include?('if (parentAgentMessage(block)) return iconSvg("hardHat")'),
           "expected parent-authored user messages to show the signing agent")
    assert(css[:body].include?(".message.user.parent-agent-message .message-role") &&
           css[:body].include?("text-transform: none;"),
           "expected parent-authored messages to retain the right-aligned user treatment with an agent signature")
    assert(js[:body].include?('class="switcher-agent-title-line">${agentNameHtml(agent, state.unreadPanelQuery)}${linkedSymbol}') &&
           js[:body].include?('aria-label="Show linked agents"') &&
           !js[:body].include?('${iconSvg("link")}<span>${escapeHtml(String(linkedCount))}</span>'),
           "expected Quick Agents to place a count-free linked control beside the agent name")
    assert(js[:body].include?("function replaceView"), "expected UI JavaScript to centralize view replacement")
    assert(js[:body].include?("FORM_DRAFT_STORAGE_PREFIX"),
           "expected Remote UI to persist blurred text form drafts")
    assert(js[:body].include?("function formDraftStorageKey"),
           "expected Remote UI draft storage to use dedicated form keys")
    assert(js[:body].include?("routeStateKey(parseRoute())"),
           "expected Remote UI form drafts to be scoped by route")
    assert(js[:body].include?("form.dataset.inquiryId"),
           "expected Remote UI inquiry drafts to be scoped by inquiry id")
    assert(js[:body].include?("function draftableInquiryControl") &&
           js[:body].include?("function formDraftControls") &&
           js[:body].include?("function viewStateControlKey") &&
           js[:body].include?("return `${formStateKey(form)}|${elementStateKey(control, index)}`;") &&
           js[:body].include?("data-server-key=\"${escapeAttr(agent.server_key || \"local\")}\"") &&
           js[:body].include?("data-project-key=\"${escapeAttr(agent.project_key || \"\")}\"") &&
           js[:body].include?("if (!hasValue && form.id !== \"inquiry-form\")") &&
           js[:body].include?("if (value.type !== type) return;") &&
           js[:body].include?("const form = event.target.closest(\"#inquiry-form\");") &&
           js[:body].include?("saveInquiryAnswerCorrectionFromForm(form);"),
           "expected inquiry drafts to persist all current form control types without crossing form identities")
    assert(js[:body].include?('els.view.addEventListener("focusout"'),
           "expected Remote UI to save text form drafts on blur")
    assert(js[:body].include?("restoreFormDrafts();"),
           "expected Remote UI to restore form drafts after rendering")
    assert(js[:body].include?("function setFormPending"),
           "expected non-composer Remote UI forms to disable controls while requests are pending")
    assert(js[:body].include?("pendingComposerKeys"),
           "expected Remote UI chat composer sending state to survive optimistic conversation re-renders")
    assert(js[:body].include?("agentComposerRunning(findAgent(key))") &&
           js[:body].include?('type="submit" data-agent-key="${escapeAttr(agent.key)}">Queue</button>'),
           "expected an in-flight first prompt to switch immediately to an enabled queue composer")
    assert(js[:body].include?("OPTIMISTIC_PROMPT_QUEUE_STORAGE_PREFIX") &&
           js[:body].include?("addOptimisticPromptQueueEntry") &&
           js[:body].include?("reconcileOptimisticPromptQueue(agent)"),
           "expected optimistic queued prompts to persist locally until server reconciliation")
    assert(js[:body].include?("if (!queueing) setComposerSending(form, true);") &&
           js[:body].include?('const pendingMessageId = queueing ? "" : addPendingConversationMessage'),
           "expected Remote UI to clear ordinary prompts before optimistic rendering and omit queued prompts from conversation")
    assert(js[:body].include?("pendingConversationMessages"),
           "expected Remote UI to render optimistic pending chat messages")
    assert(js[:body].include?("pull_request_contexts: options.submittedPullRequestContexts.map") &&
           js[:body].include?("block.send_status = \"Sent\"") &&
           js[:body].include?("state.promptReconciler.request()"),
           "expected accepted local chat to remain visible until separate server-backed reconciliation")
    assert(js[:body].include?("loadingConversations"),
           "expected Remote UI to track conversation loading per agent")
    assert(js[:body].include?("state.loadingConversation = Object.keys(state.loadingConversations).length > 0;"),
           "expected Remote UI per-agent conversation loading to preserve the global loadingConversation flag")
    assert(js[:body].include?("function conversationLoadingState"),
           "expected Remote UI to render a loading state before empty conversations are fetched")
    assert(js[:body].include?("function tychoLoadingState"),
           "expected Remote UI loading states to share the pulsating Tycho logo")
    assert(js[:body].include?("function emptyState") &&
           js[:body].include?('data-state="${escapeAttr(stateName)}"'),
           "expected empty states to expose a stable state contract without live-region semantics")
    assert(js[:body].include?("function feedbackMessage") &&
           js[:body].include?('options.announce === "assertive"') &&
           js[:body].include?('options.announce === "polite"'),
           "expected feedback messages to separate visual intent from announcement timing")
    assert(js[:body].include?('data-state="loading" role="status" aria-live="polite" aria-atomic="true"'),
           "expected loading states to announce progress once as a polite atomic status")
    assert(js[:body].include?('feedbackMessage("Diff unavailable", diff.error, {') &&
           js[:body].include?('announce: "assertive"'),
           "expected asynchronous diff failures to use assertive feedback semantics")
    assert(js[:body].include?("Loading conversation"),
           "expected Remote UI conversation loading copy to avoid showing an empty state while fetching")
    assert(js[:body].include?("Loading pull requests") &&
           js[:body].include?("Loading PR diff") &&
           js[:body].include?("Loading diff"),
           "expected PR and local diff loading states to use the Tycho loading state")
    assert(js[:body].include?("data-add-pr-diff-form") &&
           js[:body].include?("Attach your first PR diff") &&
           js[:body].include?("https://github.com/owner/repo/pull/123") &&
           js[:body].include?('<input class="ui-input" type="url" name="url"') &&
           !js[:body].include?('id="composer" data-add-pr-diff-form'),
           "expected manual PR attachment to be discoverable on the PR Diffs empty page, outside the composer")
    assert(js[:body].include?("data-remove-pr-diff") &&
           js[:body].include?('class="icon-button ui-button ui-icon-button" href="${escapeAttr(item.url)}"') &&
           js[:body].include?('aria-label="Open pull request" title="Open pull request"') &&
           js[:body].include?("keeps source attachments, GitHub data, and saved shared snapshots") &&
           js[:body].include?("catalog_revision: current?.catalogRevision") &&
           css[:body].include?(".pr-diff-add-form") &&
           css[:body].match?(/\.pr-diff-title-actions\s*\{[^}]*flex-direction:\s*row;/m),
           "expected aligned PR actions, removal safety copy, optimistic state, revision guards, and responsive form styling")
    assert(js[:body].include?('class="message-send-status" role="status" aria-live="polite" aria-atomic="true">${escapeHtml(block.send_status || "sending...")}</div>'),
           "expected Remote UI pending chat status copy to stay concise and announce progress")
    assert(js[:body].include?("clearFormDraft(form)"),
           "expected Remote UI to clear submitted or cancelled form drafts")
    assert(js[:body].include?("function syncMarkdownHeadingAnchors"),
           "expected Remote UI to add stable anchors to rendered Markdown headings")
    assert(js[:body].include?("function handleMarkdownAnchorClick"),
           "expected Remote UI to intercept Markdown attachment hash links")
    assert(js[:body].include?('.markdown-viewer a[href^=\\"#\\"]'),
           "expected Remote UI to scope in-document hash link handling to Markdown viewers")
    assert(js[:body].include?("history.replaceState(null, \"\", routeHash(route))"),
           "expected Markdown hash links to preserve the attachment route")
    assert(!response[:body].include?('data-tab="reviews"'),
           "expected Remote UI to hide the paused review inbox")
    assert(!helpers_js[:body].include?('parts[0] === "reviews"'),
           "expected legacy review inbox hashes to fall back to Now without fetching review data")
    assert(helpers_js[:body].include?('if (parts[0] === "search" || parts[0] === "projects") return { type: "tab", tab: "agents" };'),
           "expected legacy Search and Projects hashes to land on Agents")
    assert(helpers_js[:body].include?('return "#settings/hidden";'),
           "expected Hidden settings to use the Settings route")
    assert(js[:body].include?('setHeader("Settings"'),
           "expected Setup screen to be labeled Settings")
    assert(js[:body].include?("function agentProjectGroups"),
           "expected Agents tab to render project groups in sorted order")
    assert(js[:body].include?("function renderGroupedAgentLedger") &&
           !js[:body].include?("agent-group-count"),
           "expected Agents tab project sorting to omit project agent counts")
    assert(js[:body].include?("function serverHealthIconBadge") &&
           js[:body].include?('iconName = server?.status === "online" && !server?.stale ? "wifi" : "wifiOff"') &&
           js[:body].include?("serverIdentityBadge(project || agents[0], { compactHealth: true })"),
           "expected Agents tab project groups to show compact Wi-Fi health icons")
    assert(js[:body].include?('class="summary-card attention attention-summary"') &&
           js[:body].include?('class="attention-summary-copy"') &&
           js[:body].include?('>Answer next</button>') &&
           js[:body].include?('aria-label="Answer ${escapeAttr(waiting[0]?.name || "next agent")}"') &&
           !js[:body].include?("Answer paused agents first.") &&
           !css[:body].include?(".big-number") &&
           css[:body].include?(".attention-summary-action"),
           "expected Now to use a compact waiting-attention header")
    now_section_order = ["${nowSection}", "${unreadSection}", "${runningSection}"]
      .map { |section| js[:body].index(section) }
    assert(now_section_order.none?(&:nil?) && now_section_order == now_section_order.sort &&
           !js[:body].include?("${scheduleSection}"),
           "expected Now to preserve agent list order without schedules")
    assert(js[:body].include?("const FORM_POLL_QUIET_MS = 3_000;") &&
           js[:body].include?("function deferPollAfterFormInput") &&
           js[:body].include?('target.closest("form")') &&
           js[:body].include?('document.addEventListener("input", deferPollAfterFormInput, true)') &&
           js[:body].include?("quietRemaining > 0 && !options.force"),
           "expected form typing to defer automatic polling for three seconds")
    activity_poll = js[:body][/async function pollAgentActivity\(\).*?^}/m]
    assert(activity_poll && !activity_poll.include?("fullScreenEditorOpen"),
           "expected logo activity polling to continue while full-screen editors are open")
    assert(js[:body].include?('class="card agent-summary-card') &&
           js[:body].include?("serverIdentityBadge(agent, { compactHealth: true })") &&
           js[:body].include?('class="agent-card-status"') &&
           js[:body].include?("agentListSubtextHtml(agent)") &&
           js[:body].include?('class="card-copy agent-card-excerpt"') &&
           css[:body].include?(".agent-card-excerpt") &&
           css[:body].include?("font-style: italic"),
           "expected Now agent cards to align server health with status and separate excerpts")
    assert(js[:body].include?("agent-group-project-title") &&
           js[:body].include?('iconSvg("folder")'),
           "expected compact project headers to show an unboxed folder icon beside the project name")
    assert(js[:body].include?("function compareAgentProjectKeys"),
           "expected Agents tab group sorting to compare project display names")
    assert(helpers_js[:body].include?("function compareAgentsByName"),
           "expected Agents tab to sort agents alphabetically within each project group")
    assert(js[:body].include?("rankMatchingAgents(serverFilteredAgents(), query, compareAgentsForCurrentSort)"),
           "expected Agents tab filtering to use ranked agent search")
    assert(!js[:body].include?("No managed agents"),
           "expected Agents tab to omit redundant zero-agent empty rows")
    assert(js[:body].include?("agent-group-create"),
           "expected Agents tab to keep zero-agent projects reachable from the group header")
    assert(js[:body].include?('class="sr-only">New agent</span>'),
           "expected compact per-project create controls to retain an accessible text label")
    assert(js[:body].include?("data-toggle-bulk-archive"),
           "expected Agents tab toolbar to expose bulk archive selection mode")
    assert(js[:body].include?("data-run-bulk-archive"),
           "expected Agents tab bulk menu to expose bulk archive submission")
    assert(js[:body].include?("data-cancel-bulk-archive"),
           "expected Agents tab bulk menu to expose selection cancellation")
    assert(!js[:body].include?("agent-bulk-trigger"),
           "expected Agents tab bulk actions to avoid a separate ellipsis trigger")
    assert(js[:body].include?('const path = resourceApiPath(serverKey, "/agents/archive")') &&
           js[:body].include?("agents.map(resourceRawKey)"),
           "expected Remote UI to group bulk archive calls by owner server")
    assert(js[:body].include?("function agentArchiveable"),
           "expected Remote UI to guard running agents from bulk archives")
    assert(js[:body].include?("function relativeTimeShort"),
           "expected Remote UI list metadata to use compact relative times")
    assert(js[:body].include?("function relativeTimeBucket"),
           "expected Remote UI list metadata to bucket relative times by recency")
    assert(js[:body].include?("function relativeTimeHtml"),
           "expected Remote UI list metadata to color only relative time tokens")
    assert(js[:body].include?("function agentListSubtextHtml"),
           "expected Agents tab rows to build dedicated list subtitles")
    assert(js[:body].include?('class="relative-time ${escapeAttr(bucket)}"'),
           "expected Remote UI agent subtitles to render colorable relative time spans")
    assert(!js[:body].include?("function renderSearch"),
           "expected Search tab rendering to be removed")
    assert(!js[:body].include?("function renderProjects"),
           "expected Projects tab rendering to be removed")
    assert(!js[:body].include?("${statusLabel(agent)} / ${agentMeta(agent)}"),
           "expected Agents tab rows to omit status from subtext")
    assert(!js[:body].include?("agent.project_key, agent.agent, agent.template_key"),
           "expected Remote UI list metadata to omit agent template keys")
    assert(!js[:body].include?('agent.template_key || "template"'),
           "expected Remote UI agent cards to omit agent template keys")
    direct_view_writes = js[:body].scan(/els\.view\.innerHTML\s*=\s*(?!\s*html\b)/)
    assert(direct_view_writes.empty?, "expected page renderers to use replaceView so polling preserves form state")
    assert(!js[:body].include?("detail.open === detail.hasAttribute"),
           "expected details state preservation to avoid reflected open-attribute comparison")

    favicon_request = HQ::RemoteServer.const_get(:Request).new(
      method: "GET",
      path: "/favicon.ico",
      headers: {},
      body: ""
    )
    assert(server.send(:ui_request?, favicon_request), "expected favicon to be recognized as a UI route")
    favicon = server.send(:route_ui, "/favicon.ico")
    assert(favicon[:content_type].include?("image/png"), "expected favicon to return the PNG logo")
    assert(favicon[:body].byteslice(0, 8) == "\x89PNG\r\n\x1A\n".b, "expected favicon body to be a PNG")

    logo = server.send(:route_ui, "/remote-logo.png")
    assert(logo[:content_type].include?("image/png"), "expected Remote UI logo route to return PNG")
    assert(logo[:body].bytesize.positive?, "expected Remote UI logo route to return image bytes")


    horizontal_logo = server.send(:route_ui, "/remote-logo-horizontal.png")
    assert(horizontal_logo[:content_type].include?("image/png"), "expected Remote UI horizontal logo route to return PNG")
    assert(horizontal_logo[:body].bytesize.positive?, "expected Remote UI horizontal logo route to return image bytes")

    %w[remote-logo-light remote-logo-horizontal-light].each do |name|
      request = HQ::RemoteServer.const_get(:Request).new(method: "GET", path: "/#{name}.png", headers: {}, body: "")
      assert(server.send(:ui_request?, request), "expected light logo to be a public UI asset")
      asset = server.send(:route_ui, request.path)
      assert(asset[:content_type] == "image/png", "expected light logo PNG content type")
      assert(asset[:body] == HQ::RemoteUI.png_asset(name), "expected exact light logo bytes")
      assert(asset[:headers]["X-Tycho-Asset-Version"] == HQ::RemoteUI.asset_version,
             "expected light logos to use the shared cache version")
    end

    manifest_request = HQ::RemoteServer.const_get(:Request).new(
      method: "GET",
      path: "/manifest.webmanifest",
      headers: {},
      body: ""
    )
    assert(server.send(:ui_request?, manifest_request), "expected manifest to be recognized as a UI route")
    manifest = server.send(:route_ui, "/manifest.webmanifest")
    assert(manifest[:content_type].include?("application/manifest+json"),
           "expected manifest route to return a web app manifest")
    parsed_manifest = JSON.parse(manifest[:body])
    assert(parsed_manifest["name"] == "Tycho - Factorio for Agents",
           "expected manifest name to match the Remote UI page title")
    assert(parsed_manifest["short_name"] == "Tycho", "expected manifest short name to use Tycho")
    assert(parsed_manifest["display"] == "standalone", "expected manifest to install as a standalone PWA")
    assert(parsed_manifest["id"] == "/", "expected manifest id to use the Remote UI root")
    assert(parsed_manifest["start_url"] == "/", "expected manifest to start at the Remote UI root")
    assert(parsed_manifest["theme_color"] == "#282a36", "expected manifest to match the Remote UI theme")
    assert(parsed_manifest["icons"].any? { |icon| icon["sizes"] == "192x192" },
           "expected manifest to expose a 192px icon")
    assert(parsed_manifest["icons"].any? { |icon| icon["sizes"] == "512x512" },
           "expected manifest to expose a 512px icon")
    assert(parsed_manifest["icons"].any? { |icon| icon["purpose"].to_s.include?("maskable") },
           "expected manifest to expose a maskable icon")

    apple_icon = server.send(:route_ui, "/apple-touch-icon.png")
    assert(apple_icon[:content_type].include?("image/png"), "expected Apple touch icon route to return PNG")
    pwa_icon = server.send(:route_ui, "/pwa-icon-192.png")
    assert(pwa_icon[:content_type].include?("image/png"), "expected PWA icon route to return PNG")
  end

  def assert_write_http_keeps_keyword_body_compatibility
    server = HQ::RemoteServer.new(logger: Logger.new(StringIO.new), output: StringIO.new)
    client = StringIO.new

    server.send(:write_http, client, 401, error: "Unauthorized")

    response = client.string
    assert(response.include?("HTTP/1.1 401 Unauthorized"), "expected keyword body response to include status")
    assert(response.include?('"error": "Unauthorized"'), "expected keyword body response to include JSON error")
  end

  def assert_server_prints_public_url
    output = StringIO.new
    logger = Logger.new(StringIO.new)
    server = HQ::RemoteServer.new(public_url: "http://hq.tailnet.test:7373/", logger: logger, output: output)

    server.send(:log_server, "Remote UI available at http://hq.tailnet.test:7373/")

    line = output.string
    assert(line.include?("Remote UI available at http://hq.tailnet.test:7373/"),
           "expected console log to include public UI URL")
  end

  def assert_server_prints_startup_messages
    output = StringIO.new
    logger = Logger.new(StringIO.new)
    server = HQ::RemoteServer.new(startup_messages: ["Tailscale detected; using MagicDNS hq.tailnet.test"],
                                  logger: logger, output: output)

    server.instance_variable_get(:@startup_messages).each { |message| server.send(:log_server, message) }

    line = output.string
    assert(line.include?("[Remote]"), "expected startup messages to use Remote prefix")
    assert(line.include?("Tailscale detected; using MagicDNS hq.tailnet.test"),
           "expected startup messages to include Tailscale notice")
  end

  def assert_server_prints_public_url_qr
    output = StringIO.new
    logger = Logger.new(StringIO.new)
    server = HQ::RemoteServer.new(public_url: "http://hq.tailnet.test:7373/", logger: logger, output: output)

    server.send(:log_server, "Scan this QR code to open HQ Remote")
    output.puts
    output.puts(HQ::TerminalQR.render("http://hq.tailnet.test:7373/"))

    rendered = output.string
    assert(rendered.include?("Scan this QR code to open HQ Remote"), "expected QR scan instruction")
    assert(rendered.include?("Remote\n\n"), "expected blank line before terminal QR")
    assert(rendered.include?("▀"), "expected terminal QR half-block characters")
  end

  def assert_server_daemonizes_after_startup_to_log
    Dir.mktmpdir("hq-remote-daemon-test") do |dir|
      output = StringIO.new
      logger = Logger.new(StringIO.new)
      daemonized = []
      log_path = File.join(dir, "remote_server_daemon.log")
      server = HQ::RemoteServer.new(
        logger: logger,
        output: output,
        daemon_log_path: log_path,
        daemonizer: ->(nochdir, noclose) { daemonized << [nochdir, noclose] }
      )

      server.send(:daemonize_after_startup!)

      assert(daemonized == [[true, false]], "expected server to detach without changing cwd")
      assert(output.string.include?("Remote server daemonizing; logs at #{log_path}"),
             "expected startup output to show daemon log path")
      assert(File.read(log_path).include?("Remote server daemon started with PID"),
             "expected daemon output to continue in the daemon log")
    end
  end

  class RecordingPushNotifier
    attr_reader :payloads

    def initialize
      @payloads = []
    end

    def config
      {
        configured: true,
        public_key: "test-public-key",
        subject: "mailto:test@example.invalid",
        subscription_count: 1
      }
    end

    def send_payload!(payload, **_options)
      @payloads << payload
      { sent: 1, failed: 0, attempted: 1 }
    end

    def send_test!(endpoint: nil)
      { sent: endpoint.to_s.empty? ? 0 : 1, failed: 0, attempted: endpoint.to_s.empty? ? 0 : 1 }
    end
  end

  def stale_running_agent(key:, name:, workspace:, started_at:, structured_result: nil,
                          delegation_owner: nil, delegation_generation: nil)
    log_path = File.join(HQ::AGENT_LOGS_DIR, "#{key}.raw.log")
    File.write(log_path, stale_agent_log(started_at, structured_result))
    HQ::ManagedAgent.new(
      key: key,
      name: name,
      project_key: "web",
      template_key: "default",
      workspace: workspace,
      prompt: "Work on the task.",
      started_at: started_at,
      pid: 999_999,
      log_path: log_path,
      runs: [
        HQ::ManagedAgent::AgentRun.new(
          started_at: started_at,
          status: "running",
          log_path: log_path,
          delegation_owner: delegation_owner,
          delegation_generation: delegation_generation
        )
      ]
    )
  end

  def hidden_test_agent(key, project_key, workspace)
    HQ::ManagedAgent.new(
      key: key,
      name: key,
      project_key: project_key,
      template_key: "custom",
      workspace: workspace,
      prompt: "Work on #{project_key}.",
      agent: "codex"
    )
  end

  def stale_agent_log(started_at, structured_result)
    lines = ["=== [#{started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ==="]
    lines << JSON.generate(structured_result) if structured_result
    "#{lines.join("\n")}\n"
  end

  def registry_for(dir, workspace)
    config_path = File.join(dir, "hq.yml")
    prompts_path = File.join(dir, "system_prompts.yml")
    File.write(config_path, <<~YAML)
      custom_harnesses:
        - key: codex-wrapper
          adapter: codex
          execution_command:
            - env
            - CUSTOM_GATEWAY=work
            - codex-wrapper
        - key: claude-wrapper
          adapter: claude
          execution_command: claude-wrapper
        - key: opencode-wrapper
          adapter: opencode
          execution_command: opencode-wrapper
        - key: pi-wrapper
          adapter: pi
          execution_command: pi-wrapper
      projects:
        - key: web
          name: Web
          path: #{workspace}
    YAML
    File.write(prompts_path, <<~YAML)
      custom: Default prompt.
    YAML
    HQ::Registry.new(path: config_path, system_prompts_path: prompts_path)
  end

  def assert_agent_state_revision_survives_concurrent_content_write
    with_remote_temp_store do |dir|
      workspace = File.join(dir, "workspace")
      FileUtils.mkdir_p(workspace)
      registry = registry_for_project(dir, workspace)
      store = HQ::AgentStore.new(registry.projects)
      service = HQ::RemoteService.new(registry:, agent_list_cache: HQ::AgentListCache.new(max_age: 60))
      pid = Process.spawn(RbConfig.ruby, "-e", "sleep 30", pgroup: true, out: File::NULL, err: File::NULL)
      now = Time.now
      log_path = File.join(HQ::AGENT_LOGS_DIR, "state-revision.raw.log")
      agent = HQ::ManagedAgent.new(
        key: "runner", name: "Runner", project_key: "web", template_key: "custom", workspace:,
        prompt: "Detail-only prompt", agent: "codex", pid:, started_at: now, log_path:,
        runs: [HQ::ManagedAgent::AgentRun.new(started_at: now, status: "running", log_path:)]
      )
      store.save([agent])
      initial = service.agent("runner")
      assert(initial[:running] && initial[:state_revision], "expected a running record with a state revision")

      ready = Queue.new
      release = Queue.new
      service.define_singleton_method(:attachment_payloads) do |*args|
        ready << true
        release.pop
        super(*args)
      end
      pending = Thread.new { service.agent("runner") }
      begin
        Timeout.timeout(5) { ready.pop }
        stopped_agent = store.stop_agent!("runner")
        stopped = service.live_snapshot.fetch(:resources).fetch(:agents).first
        assert(!stopped[:running] && stopped[:state_revision].to_i > initial[:state_revision].to_i,
               "expected a newer committed stopped record in the live snapshot")
        HQ::AgentMemory.new(stopped_agent).append_user_message!("Memory changed after the stop")
        release << true
        late = pending.value

        assert(late[:running] && late[:revision].to_f > stopped[:revision].to_f,
               "fixture must produce old lifecycle fields with a newer content revision")
        assert(late[:state_revision] == initial[:state_revision],
               "a concurrent memory write must not advance the captured state revision")
        assert(late[:prompt] == "Detail-only prompt", "expected independent detail fields")
      ensure
        release << true if pending.alive?
        pending.join(5)
      end
    ensure
      if pid && !Process.wait(pid, Process::WNOHANG)
        begin
          Process.kill("TERM", pid)
        rescue Errno::ESRCH
          nil
        ensure
          Process.wait(pid)
        end
      end
    end
  end

  def with_remote_temp_store
    Dir.mktmpdir("hq-remote-test") do |dir|
      old_agents_file = replace_constant(HQ, :AGENTS_FILE, File.join(dir, "managed_agents.json"))
      old_delegations_file = replace_constant(HQ, :DELEGATIONS_FILE, File.join(dir, "agent_delegations.json"))
      old_server_identity_file = replace_constant(HQ, :SERVER_IDENTITY_FILE, File.join(dir, "server_identity.json"))
      old_usage_metrics_file = replace_constant(HQ, :USAGE_METRICS_FILE, File.join(dir, "usage_metrics.json"))
      old_schedules_file = replace_constant(HQ, :SCHEDULES_FILE, File.join(dir, "config", "schedules.yml"))
      old_schedules_state_file = replace_constant(HQ, :SCHEDULES_STATE_FILE, File.join(dir, "schedules.json"))
      old_scheduler_daemon_file = replace_constant(HQ, :SCHEDULER_DAEMON_FILE, File.join(dir, "scheduler_daemon.json"))
      old_user_schedules_dir = replace_constant(HQ, :USER_SCHEDULES_DIR, File.join(dir, "schedules"))
      old_logs_dir = replace_constant(HQ, :AGENT_LOGS_DIR, File.join(dir, "agents"))
      old_archive_dir = replace_constant(HQ, :AGENT_ARCHIVE_DIR, File.join(dir, "agents", "archive"))
      old_project_logs_dir = replace_constant(HQ, :PROJECT_LOGS_DIR, File.join(dir, "projects"))
      old_project_archive_dir = replace_constant(HQ, :PROJECT_ARCHIVE_DIR, File.join(dir, "projects", "archived"))
      old_push_file = replace_constant(HQ, :PUSH_SUBSCRIPTIONS_FILE, File.join(dir, "push_subscriptions.json"))
      old_push_notifications_file = replace_constant(HQ, :PUSH_NOTIFICATIONS_FILE,
                                                     File.join(dir, "push_notifications.json"))
      old_vapid_file = replace_constant(HQ, :WEB_PUSH_VAPID_FILE, File.join(dir, "web_push_vapid.json"))
      old_process_detection = ENV["TYCHO_DISABLE_SCHEDULE_PROCESS_DETECTION"]
      ENV["TYCHO_DISABLE_SCHEDULE_PROCESS_DETECTION"] = "1"

      FileUtils.mkdir_p(HQ::AGENT_LOGS_DIR)
      FileUtils.mkdir_p(HQ::AGENT_ARCHIVE_DIR)
      FileUtils.mkdir_p(HQ::PROJECT_LOGS_DIR)
      FileUtils.mkdir_p(HQ::PROJECT_ARCHIVE_DIR)
      FileUtils.mkdir_p(File.dirname(HQ::SCHEDULES_FILE))
      FileUtils.mkdir_p(HQ::USER_SCHEDULES_DIR)
      yield dir
    ensure
      replace_constant(HQ, :AGENTS_FILE, old_agents_file) if old_agents_file
      replace_constant(HQ, :DELEGATIONS_FILE, old_delegations_file) if old_delegations_file
      replace_constant(HQ, :SERVER_IDENTITY_FILE, old_server_identity_file) if old_server_identity_file
      replace_constant(HQ, :USAGE_METRICS_FILE, old_usage_metrics_file) if old_usage_metrics_file
      replace_constant(HQ, :SCHEDULES_FILE, old_schedules_file) if old_schedules_file
      replace_constant(HQ, :SCHEDULES_STATE_FILE, old_schedules_state_file) if old_schedules_state_file
      replace_constant(HQ, :SCHEDULER_DAEMON_FILE, old_scheduler_daemon_file) if old_scheduler_daemon_file
      replace_constant(HQ, :USER_SCHEDULES_DIR, old_user_schedules_dir) if old_user_schedules_dir
      replace_constant(HQ, :AGENT_LOGS_DIR, old_logs_dir) if old_logs_dir
      replace_constant(HQ, :AGENT_ARCHIVE_DIR, old_archive_dir) if old_archive_dir
      replace_constant(HQ, :PROJECT_LOGS_DIR, old_project_logs_dir) if old_project_logs_dir
      replace_constant(HQ, :PROJECT_ARCHIVE_DIR, old_project_archive_dir) if old_project_archive_dir
      replace_constant(HQ, :PUSH_SUBSCRIPTIONS_FILE, old_push_file) if old_push_file
      replace_constant(HQ, :PUSH_NOTIFICATIONS_FILE, old_push_notifications_file) if old_push_notifications_file
      replace_constant(HQ, :WEB_PUSH_VAPID_FILE, old_vapid_file) if old_vapid_file
      if old_process_detection
        ENV["TYCHO_DISABLE_SCHEDULE_PROCESS_DETECTION"] = old_process_detection
      else
        ENV.delete("TYCHO_DISABLE_SCHEDULE_PROCESS_DETECTION")
      end
    end
  end

  def registry_for_project(dir, workspace)
    config_path = File.join(dir, "hq.yml")
    prompts_path = File.join(dir, "system_prompts.yml")
    File.write(config_path, <<~YAML)
      custom_harnesses:
        - key: codex-wrapper
          adapter: codex
          execution_command:
            - env
            - CUSTOM_GATEWAY=work
            - codex-wrapper
        - key: claude-wrapper
          adapter: claude
          execution_command: claude-wrapper
        - key: opencode-wrapper
          adapter: opencode
          execution_command: opencode-wrapper
        - key: pi-wrapper
          adapter: pi
          execution_command: pi-wrapper
      projects:
        - key: web
          name: Web
          group: Core
          path: #{workspace}
          pr_url: https://github.com/example/web/pull/123
    YAML
    File.write(prompts_path, <<~YAML)
      custom: Default prompt for %{project_key}.
    YAML
    HQ::Registry.new(path: config_path, system_prompts_path: prompts_path)
  end

  def write_project_workspace(workspace)
    FileUtils.mkdir_p(workspace)
  end

  def with_fixture_http_server(handler)
    tcp = TCPServer.new("127.0.0.1", 0)
    port = tcp.addr[1]
    stop = false
    thread = Thread.new do
      until stop
        begin
          client = tcp.accept
        rescue IOError, Errno::EBADF
          break
        end

        begin
          request = read_fixture_http_request(client)
          response = handler.call(request)
          write_fixture_http_response(client, response)
        rescue StandardError => e
          write_fixture_http_response(
            client,
            status: 500,
            content_type: "application/json",
            body: JSON.generate(error: e.message)
          )
        ensure
          client&.close
        end
      end
    end

    yield "http://127.0.0.1:#{port}"
  ensure
    stop = true
    tcp&.close
    thread&.join(1)
    thread&.kill if thread&.alive?
  end

  def read_fixture_http_request(client)
    request_line = client.gets&.strip
    method, raw_path = request_line.to_s.split(/\s+/, 3)
    headers = {}
    while (line = client.gets)
      line = line.chomp
      break if line.empty?

      name, value = line.split(":", 2)
      headers[name.to_s.downcase] = value.to_s.strip unless name.to_s.empty?
    end
    body = client.read(headers["content-length"].to_i).to_s
    path, query = raw_path.to_s.split("?", 2)
    {
      method: method.to_s.upcase,
      path: path.to_s,
      query: query.to_s,
      headers: headers,
      body: body
    }
  end

  def write_fixture_http_response(client, response)
    status = response.fetch(:status)
    body = response.fetch(:body, "").to_s
    content_type = response.fetch(:content_type, "application/json")
    client.write "HTTP/1.1 #{status} OK\r\n"
    client.write "Content-Type: #{content_type}\r\n"
    client.write "Content-Length: #{body.bytesize}\r\n"
    response.fetch(:headers, {}).each do |name, value|
      client.write "#{name}: #{value}\r\n"
    end
    client.write "Connection: close\r\n"
    client.write "\r\n"
    client.write body
  end

  def git!(workspace, *args)
    return if system("git", "-C", workspace, *args, out: File::NULL, err: File::NULL)

    raise "git #{args.join(" ")} failed"
  end

  def with_stubbed_agent_start
    original = HQ::ManagedAgent.instance_method(:start!)
    HQ::ManagedAgent.define_method(:start!) do |delegation_stamp: nil, run_metadata: nil|
      now = Time.now
      FileUtils.mkdir_p(File.dirname(raw_log_path))
      File.write(raw_log_path, "prompt=#{send(:prompt_for_execution)}\n")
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
        command: "stubbed",
        delegation_owner: delegation_stamp&.fetch("owner", nil),
        delegation_generation: delegation_stamp&.fetch("generation", nil),
        metadata: run_metadata.is_a?(Hash) ? run_metadata : {}
      )
      self
    end
    yield
  ensure
    HQ::ManagedAgent.define_method(:start!, original)
  end

  def with_stubbed_agent_start_error(message)
    original = HQ::ManagedAgent.instance_method(:start!)
    HQ::ManagedAgent.define_method(:start!) { |delegation_stamp: nil, run_metadata: nil, before_spawn: nil| raise message }
    yield
  ensure
    HQ::ManagedAgent.define_method(:start!, original)
  end

  def write_test_executable(path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "#!/bin/sh\nexit 0\n")
    File.chmod(0o755, path)
  end

  def write_opencode_with_table_output(path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, <<~SH)
      #!/bin/sh
      if [ "$1" = "models" ]; then
        printf 'Provider MODEL\\n'
        printf 'opencode/model-test\\n'
        exit 0
      fi
      if [ "$1" = "auth" ] && [ "$2" = "list" ]; then
        printf 'Provider Status\\n'
        printf '\\342\\224\\200\\342\\224\\200\\n'
        printf 'anthropic logged-in\\n'
        exit 0
      fi
      exit 0
    SH
    File.chmod(0o755, path)
  end

  def with_env_values(values)
    old_values = {}
    had_keys = {}
    values.each_key do |key|
      had_keys[key] = ENV.key?(key)
      old_values[key] = ENV[key]
    end
    values.each do |key, value|
      value.nil? ? ENV.delete(key) : ENV[key] = value
    end
    yield
  ensure
    values.each_key do |key|
      had_keys[key] ? ENV[key] = old_values[key] : ENV.delete(key)
    end
  end

  def write_archived_config(dir)
    File.write(File.join(dir, HQ::Registry::DEFAULT_ARCHIVED_BASENAME), <<~YAML)
      projects:
        - key: archived
          name: Archived
          path: #{File.join(dir, "archived")}
    YAML
  end

  def wait_for_agent_terminal_status(service, key, timeout: 15.0)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      # Service fixtures have no server poll timer. Advance lifecycle explicitly;
      # GET reads only the committed state, as the production timer supplies it.
      service.send(:load_all_agents)
      payload = service.agent(key)
      return payload if %w[succeeded failed stopped blocked].include?(payload[:status].to_s)
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      raise "expected agent #{key} to finish within #{timeout}s" if now >= deadline

      sleep 0.05
    end
  end

  def assert_server_prints_request_logs
    output = StringIO.new
    logger = Logger.new(StringIO.new)
    server = HQ::RemoteServer.new(logger: logger, output: output)
    request = HQ::RemoteServer.const_get(:Request).new(
      method: "GET",
      path: "/agents",
      headers: {},
      body: ""
    )

    server.send(:log_request, request, 200, HQ::RequestTiming.new)

    line = output.string
    assert(line.include?("[Remote]"), "expected console log to include Remote prefix")
    assert(line.include?("GET /agents 200"), "expected console log to include request method, path, and status")
    assert(line.include?("ms"), "expected console log to include duration")
  end

  class FakeScheduleDaemonSupervisor
    attr_reader :calls

    def initialize
      @calls = []
    end

    def start!(interval:, dry_run:)
      @calls << [:start, interval, dry_run]
      {
        started: true,
        daemon: {
          status: "starting",
          interval: interval,
          dry_run: dry_run
        }
      }
    end

    def stop!
      @calls << [:stop]
      {
        stopped: true,
        daemon: {
          status: "stopped"
        }
      }
    end

    def restart!(interval:, dry_run:, command: nil)
      @calls << [:restart, interval, dry_run, command]
      {
        restarted: true,
        daemon: {
          status: "starting",
          interval: interval,
          dry_run: dry_run
        }
      }
    end

    def restart_if_running!(command:)
      @calls << [:restart_if_running, command]
      {
        restarted: true,
        detail: "Scheduler daemon restart requested",
        daemon: {
          status: "running",
          pid: 1234,
          mode: "daemon"
        }
      }
    end
  end

  class FakeGitHubDiffClient
    attr_reader :requests
    attr_accessor :head_sha

    def initialize
      @requests = []
      @head_sha = "head"
    end

    def enabled?
      true
    end

    def capability
      { enabled: true, api_url: "https://api.github.test" }
    end

    def get_json(path, **)
      @requests << [:get_json, path]
      HQ::GitHubAPIClient::Response.new(
        status: 200,
        body: {
          "title" => "Shared PR",
          "body" => "Review this change.",
          "html_url" => "https://github.com/example/web/pull/123",
          "state" => "open",
          "draft" => false,
          "mergeable" => true,
          "mergeable_state" => "clean",
          "user" => { "login" => "author" },
          "base" => { "sha" => "base", "ref" => "main" },
          "head" => { "sha" => @head_sha, "ref" => "feature" },
          "changed_files" => 1,
          "updated_at" => "2026-07-28T00:00:00Z"
        },
        headers: {},
        rate_limit: { remaining: 100 },
        not_modified: false
      )
    end

    def get_text(path, **)
      @requests << [:get_text, path]
      HQ::GitHubAPIClient::Response.new(
        status: 200,
        body: "diff --git a/app.rb b/app.rb\n--- a/app.rb\n+++ b/app.rb\n@@ -1 +1 @@\n-old\n+new\n",
        headers: {},
        not_modified: false
      )
    end

    def paginate(path, **)
      @requests << [:paginate, path]
      [[], nil]
    end

  end

  class BlockingGitHubDiffClient
    attr_reader :metadata_started, :metadata_requests, :diff_requests

    def initialize
      @metadata_started = Queue.new
      @lock = Mutex.new
      @condition = ConditionVariable.new
      @released = false
      @metadata_requests = 0
      @diff_requests = 0
    end

    def enabled?
      true
    end

    def get_json(_path, **)
      @metadata_requests += 1
      @metadata_started << true
      @lock.synchronize { @condition.wait(@lock) until @released }
      HQ::GitHubAPIClient::Response.new(
        status: 200,
        body: {
          "title" => "Shared PR",
          "html_url" => "https://github.com/example/web/pull/123",
          "head" => { "sha" => "head", "ref" => "feature" },
          "base" => { "sha" => "base", "ref" => "main" }
        },
        headers: {},
        not_modified: false
      )
    end

    def get_text(_path, accept:, **)
      @diff_requests += 1
      HQ::GitHubAPIClient::Response.new(
        status: 200,
        body: <<~DIFF,
          diff --git a/app.rb b/app.rb
          --- a/app.rb
          +++ b/app.rb
          @@ -1 +1 @@
          -old
          +new
        DIFF
        headers: {},
        not_modified: false
      )
    end

    def release!
      @lock.synchronize do
        @released = true
        @condition.broadcast
      end
    end
  end

  class CountingPullRequestDiffStore < HQ::PullRequestDiff::Store
    attr_reader :all_calls

    def initialize(path)
      super
      @all_calls = 0
    end

    def all
      @all_calls += 1
      super
    end
  end

  class FakeUnavailableGitHubClient
    def enabled?
      true
    end

    def capability
      { enabled: true, available: true, source: "gh", gh: { available: true, authenticated: true } }
    end

    def get_json(*)
      raise HQ::GitHubAPIClient::Error.new("GitHub metadata unavailable", status: 503)
    end
  end

  def assert(condition, message)
    raise message unless condition
  end

  def replace_constant(mod, name, value)
    old = mod.const_get(name)
    mod.send(:remove_const, name)
    mod.const_set(name, value)
    old
  end
end

RemoteServerTest.run! if $PROGRAM_NAME == __FILE__
