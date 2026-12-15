# frozen_string_literal: true

require_relative "constants"
require_relative "file_transaction"
require_relative "file_store"
require_relative "queue_store"
require_relative "agent_store_recovery"
require_relative "agent_archive_store"
require_relative "agent_attachment_store"
require_relative "managed_agent"
require_relative "delegation_coordinator"
require_relative "schedule_store"
require_relative "visibility"
require_relative "../ui/rendering/styles"
require_relative "request_timing"
require "securerandom"
require "digest"
require "shellwords"
require "yaml"

module HQ
  class AgentStore
    StaleScheduleTarget = Class.new(StandardError)
    StoppedScheduleTarget = Class.new(StandardError)
    ArchiveWorkChanged = Class.new(StandardError)
    ArchiveScopeChanged = Class.new(StandardError)
    class ArchivePartialFailure < StandardError
      attr_reader :stopped_agent_keys, :affected_agent_keys

      def initialize(error, stopped_agent_keys:, affected_agent_keys:, persistence_error: nil)
        @stopped_agent_keys = stopped_agent_keys
        @affected_agent_keys = affected_agent_keys
        message = if persistence_error
                    "#{error.message}; could not save stopped agent outcome: #{persistence_error.message}"
                  else
                    "#{error.message}; stopped agents remain active with their stop outcome saved"
                  end
        super(message)
      end
    end
    PALETTE_SIZE = HQ::UI::Rendering::Styles::CHAT_BORDER_PALETTE.length
    SCHEDULE_SYSTEM_PROMPT_TEMPLATE = [
      "This managed agent is owned by the Tycho schedule %{title}.",
      "Treat each scheduled user message as one recurring run in the same long-lived session.",
      "Use prior session context when it helps, but make each run's outcome clear and operator-facing.",
      "When a run reviews or changes a pull request, attach its canonical GitHub pull request URL and state the outcome briefly.",
      ManagedAgent::NO_ACTION_STATUS_GUIDANCE,
      "If you need human input, ask a precise structured inquiry and stop instead of guessing."
    ].join("\n")
    PollEvent = Struct.new(:agent_key, :from_status, :to_status, :run_count, keyword_init: true)

    def self.scheduled_system_prompt_template
      SCHEDULE_SYSTEM_PROMPT_TEMPLATE
    end

    def self.schedule_system_prompt(schedule_key:, name:, system_message: nil)
      custom = system_message.to_s.strip
      return custom unless custom.empty?

      label = name.to_s.strip
      title = label.empty? ? schedule_key.to_s : "#{label} (#{schedule_key})"
      format(scheduled_system_prompt_template, title:)
    end

    class PromptInputRejected < ArgumentError; end

    attr_reader :delegation_coordinator, :usage_metrics_store

    def initialize(projects, usage_metrics_store: nil, delegation_coordinator: nil, recovery: nil)
      CustomPromptFiles.recover!
      @projects = projects
      @usage_metrics_store = usage_metrics_store || UsageMetrics.store(
        path: File.join(File.dirname(AGENTS_FILE), "usage_metrics.json")
      )
      @delegation_coordinator = delegation_coordinator || DelegationCoordinator.new
      @recovery = recovery || AgentStoreRecovery.new(store_path: AGENTS_FILE)
    end

    def load
      agents, = load_with_poll_events
      agents
    end

    # Writers publish the primary file with an atomic rename. An open descriptor
    # reads one committed generation without waiting for lifecycle maintenance.
    # Do not recover backups here: an old backup can contain an archived agent.
    # Retired keys are excluded read-only, as load does; the signature covers the recovery ledger too.
    def read_snapshot
      loop do
        before = QueueStore.signature
        begin
          result = read_queue_snapshot
        rescue IOError
          raise if before == QueueStore.signature

          next
        end
        return result if before == QueueStore.signature
      end
    end

    def read_queue_snapshot
      ledger_signature = AgentStoreRecovery.state_signature(AGENTS_FILE)
      records, signature = RequestTiming.measure("record_read") do
        File.open(AGENTS_FILE, "r:UTF-8") do |file|
          stat = file.stat
          [JSON.parse(file.read), [stat.ino, stat.size, stat.mtime.to_i, stat.mtime.nsec]]
        end
      end
      raise IOError, "Invalid agent store" unless records.is_a?(Array) && records.all? { |record| record.is_a?(Hash) }

      queue_store = QueueStore.new
      if File.exist?(QueueStore.journal_path)
        journal = queue_store.read_journal
        records = journal.fetch("records") if journal["target"] == AGENTS_FILE
        state = journal.fetch("queues")
      else
        state = queue_store.read
      end
      records = @recovery.without_retired(records)
      agents = RequestTiming.measure("record_build") do
        records.map do |record|
          agent = attach_usage_metrics_store(ManagedAgent.from_hash(queue_store.hydrate(record, state:)))
          agent.queue_store_generation = state.dig("agents", agent.key, "generation")
          agent.queue_store_fingerprint = QueueStore.fingerprint(state.dig("agents", agent.key))
          agent
        end
      end
      [agents, [signature, ledger_signature, QueueStore.signature]]
    rescue Errno::ENOENT
      [[], nil]
    rescue JSON::ParserError => e
      raise IOError, "Invalid agent store: #{e.class}"
    end

    # after_load runs inside the lock, so it can observe the file state that matches the loaded agents.
    # on_poll_success certifies the requested pass completed using readable primary/backup data.
    # Missing stores are healthy empty stores; unreadable fallbacks and rescued errors never certify a pass.
    def load_with_poll_events(process_delegations: true, dispatch_prompt_queues: true, after_load: nil, on_poll_success: nil)
      with_exclusive_lock do
        successful = false
        check = -> { successful = true } if on_poll_success
        agents, events = RequestTiming.measure("lifecycle") do
          load_with_poll_events_unlocked(process_delegations:, dispatch_prompt_queues:, on_poll_success: check)
        end
        after_load&.call(agents)
        on_poll_success&.call if successful
        [agents, events]
      end
    end

    def mutate(dispatch_prompt_queues: true)
      with_exclusive_lock do
        agents, events = load_with_poll_events_unlocked(dispatch_prompt_queues:)
        result = yield agents, events
        save_unlocked(agents)
        result
      end
    end

    def load_with_poll_events_unlocked(process_delegations: true, dispatch_prompt_queues: true, on_poll_success: nil)
      if on_poll_success
        begin
          File.stat(AGENTS_FILE)
        rescue Errno::ENOENT
          on_poll_success.call
          return [[], []]
        end
      else
        return [[], []] unless File.exist?(AGENTS_FILE)
      end

      changed = false
      events = []
      schedule_states = ScheduleStore.new.load
      schedule_keys = schedule_keys_by_agent(schedule_states)
      unreadable = Object.new
      records = RequestTiming.measure("record_read") { FileStore.read_json(AGENTS_FILE, fallback: unreadable) }
      readable = !records.equal?(unreadable)
      raw_records = readable ? Array(records) : []
      raw_records, recovered = @recovery.reconcile_loaded(raw_records)
      changed = recovered || raw_records.any? { |record| !record.key?("queue_ref") }
      queue_store = QueueStore.new
      queue_store.write(raw_records) if readable && raw_records.any? { |record| !record.key?("queue_ref") }
      queue_state = queue_store.read
      raw_records = raw_records.map { |record| queue_store.hydrate(record, state: queue_state) }
      agents = RequestTiming.measure("record_build") do
        raw_records.map do |hash|
          agent = ManagedAgent.from_hash(hash)
          agent.queue_store_generation = queue_state.dig("agents", agent.key, "generation")
          agent.queue_store_fingerprint = QueueStore.fingerprint(queue_state.dig("agents", agent.key))
          agent.usage_metrics_store = @usage_metrics_store
          if agent.missing_native_session_identity?
            HQ.logger.warn("AgentStore") do
              "#{agent.key} has prior #{agent.agent} runs without a recoverable native session ID; " \
                "its next run will start fresh"
            end
          end
          agent
        end
      end
      # Recover already-confirmed launches before any parent poll can freeze its
      # Summary and consume its exit evidence. Unconfirmed launches keep their
      # existing per-agent recovery path and are not released by this pass.
      agents.each do |agent|
        next unless agent.prepared_native_launch.is_a?(Hash) || agent.staged_queue_delivery.is_a?(Hash)
        next if agent.queue_delivery_rollback.is_a?(Hash)
        next unless agent.native_start_recorded_at

        changed = recover_staged_native_launch!(agent, agents) || changed
        changed = recover_prepared_native_launch!(agent, agents) || changed
      end
      agents.each_with_index do |agent, index|
        hash = raw_records.fetch(index)
        changed = true if hash != agent.to_hash
        if agent.schedule_key.nil? && schedule_keys.key?(agent.key)
          agent.associate_schedule!(schedule_keys.fetch(agent.key))
          changed = true
        end
        project = project_for(agent.project_key)
        changed = agent.reconcile_project_group!(project.group) || changed if project
        before_hash = agent.to_hash
        was_running = running_for_poll_event?(agent)
        changed = recover_queue_delivery_rollback!(agent, agents) || changed
        changed = recover_staged_native_launch!(agent, agents) || changed
        changed = recover_prepared_native_launch!(agent, agents) || changed
        agent.poll!
        changed = true if before_hash != agent.to_hash
        if (completed_claim = agent.dispatched_prompt_queue_claim)
          mark_claim_reports_resumed!(completed_claim)
          agent.complete_prompt_queue_claim!
          changed = true
        end
        if was_running && !running_for_poll_event?(agent) && !agent.active_queue_work&.fetch("resume_pending", false)
          delegation_stamp = @delegation_coordinator.ownership_stamp(agent.key)
          unless agent.no_action_needed? || agent.suppresses_operator_attention?(delegation_stamp:)
            agent.mark_unread!
            changed = true
            events << PollEvent.new(
              agent_key: agent.key,
              from_status: "running",
              to_status: agent.status,
              run_count: agent.run_count
            )
          end
        end
        changed = backfill_project_context_prompt!(agent) || changed
      end
      changed = backfill_color_indexes!(agents) || changed
      changed = backfill_delegation_parents!(agents) || changed
      agents.each { |agent| changed = materialize_sleep_recovery!(agent) || changed }
      changed = @delegation_coordinator.process!(agents) || changed if process_delegations
      changed = dispatch_prompt_queues!(agents, schedule_states:) || changed if dispatch_prompt_queues
      save_unlocked(agents) if changed
      on_poll_success&.call if readable
      [agents, events]
    rescue StandardError => e
      HQ.logger.warn("AgentStore") { "Failed to load agents from #{AGENTS_FILE}: #{e.class} - #{e.message}" }
      raise if e.is_a?(IOError) || e.is_a?(DelegationStore::Error)

      [[], []]
    end

    def cleanup_empty_queue_migrations(apply: false)
      with_exclusive_lock(recover: apply) { QueueStore.new.cleanup_empty_migrations(apply:) }
    end

    def save(agents)
      with_exclusive_lock do
        state = QueueStore.new.read
        agents.each do |agent|
          generation = agent.queue_store_generation
          next unless generation && generation != state.dig("agents", agent.key, "generation")
          next if agent.queue_store_fingerprint == QueueStore.fingerprint(state.dig("agents", agent.key))

          raise IOError, "Queue changed since agent #{agent.key} was loaded; reload before saving"
        end
        save_unlocked(agents)
      end
    end

    # Clears the unread flag on one stored record without a full load, poll, or reconciliation.
    # Returns nil for an unknown key, false when the flag is already clear (no write), true after a write.
    # after_write receives the updated record and runs inside the lock.
    def mark_read!(key, before_write: nil, after_write: nil)
      with_exclusive_lock do
        current = File.exist?(AGENTS_FILE) ? Array(FileStore.read_json(AGENTS_FILE, fallback: [])) : []
        index = current.index { |record| record["key"] == key.to_s }
        next nil unless index
        next false unless current[index]["unread"]

        records = current.each_with_index.map { |record, i| i == index ? record.merge("unread" => false) : record }
        prepared = @recovery.prepare(records, current_records: current, allow_retired_keys: false, allow_large_reduction: false)
        before_write&.call
        queues = QueueStore.new
        committed = queues.write(prepared)
        state = queues.read
        hydrated = committed.map { |record| queues.hydrate(record, state:) }
        @recovery.after_save(hydrated, allow_retired_keys: false)
        after_write&.call(hydrated[index])
        true
      end
    end

    def assert_project_not_deleting!(project_key)
      path = File.join(File.dirname(AGENTS_FILE), "project_deletions", "#{Digest::SHA256.hexdigest(project_key.to_s)}.json")
      return unless File.exist?(path)

      deletion = JSON.parse(File.read(path))
      project_exists = if deletion["status"] == "completed" && deletion["config_path"]
                         data = YAML.safe_load_file(deletion["config_path"], permitted_classes: [], aliases: true)
                         Array(data["projects"]).any? { |project| project["key"] == project_key }
                       else
                         true
                       end
      if !project_exists || %w[queued running failed].include?(deletion["status"])
        raise ArgumentError, "Project deletion is pending; new agents are blocked"
      end
    end

    def save_unlocked(agents, allow_retired_keys: false, allow_large_reduction: false)
      current = File.exist?(AGENTS_FILE) ? Array(FileStore.read_json(AGENTS_FILE, fallback: [])) : []
      current_keys = current.map { |record| record["key"] }
      agents.reject { |agent| current_keys.include?(agent.key) }.each do |agent|
        assert_project_not_deleting!(agent.project_key)
      end
      records = @recovery.prepare(
        agents.map(&:to_hash),
        current_records: current,
        allow_retired_keys:,
        allow_large_reduction:
      )
      committed = QueueStore.new.write(records)
      generations = committed.to_h { |record| [record.fetch("key"), record.fetch("queue_generation")] }
      agents.each { |agent| agent.queue_store_generation = generations.fetch(agent.key) }
      queue_state = QueueStore.new.read
      agents.each { |agent| agent.queue_store_fingerprint = QueueStore.fingerprint(queue_state.dig("agents", agent.key)) }
      @recovery.after_save(records, allow_retired_keys:)
    end

    def create_for_project(project)
      create_from_template(project, project.agent_templates.first.key)
    end

    def create_from_template(project, template_key, existing_agents: nil)
      assert_project_not_deleting!(project.key)
      existing = existing_agents || load
      suffix = next_suffix(project.key, existing)
      now = Time.now
      key = next_agent_key(project.key, existing, now:)
      template = template_for(project, template_key)
      agent = ManagedAgent.new(
        key: key,
        name: "#{project.name} #{template.name.downcase} #{suffix}",
        auto_name_default: template.key == "custom" ? "#{project.name} #{template.name.downcase} #{suffix}" : nil,
        project_key: project.key,
        project_group: project.group,
        template_key: template.key,
        workspace: project.path,
        prompt: template.prompt,
        created_at: now,
        sandbox_mode: template.sandbox_mode,
        agent: template.agent,
        model: template.model,
        reasoning_effort: template.reasoning_effort,
        response_style: template.response_style,
        messages: system_messages_for(project, template.prompt),
        color_index: next_color_index(existing)
      )
      seed_memory_system_prompts!(agent, project, template.prompt)
      attach_usage_metrics_store(agent)
    end

    # Keep the read, construction, and commit of a new agent in one store
    # transaction so a concurrent foreground write cannot be overwritten by a
    # worker's stale agent list.
    def create_from_template_and_persist!(project, template_key, delegation: nil, creation_request: nil,
                                         creation_archive_health: nil)
      mutate(dispatch_prompt_queues: false) do |agents, _events|
        if creation_request
          matches_request = ->(agent) { agent.creation_request&.fetch("id", nil) == creation_request.fetch("id") }
          existing = agents.find(&matches_request)
          unless existing
            archive_store = AgentArchiveStore.new
            existing = archive_store.find_creation_request(creation_request.fetch("id"))&.agent
            creation_archive_health&.merge!(archive_store.receipt_scan_health)
          end
          if existing
            unless existing.creation_request == creation_request
              raise ArgumentError, "This creation request was already used with different options"
            end
            next existing
          end
        end
        target = create_from_template(project, template_key, existing_agents: agents)
        target.creation_request = creation_request
        yield target, agents if block_given?
        if delegation
          delegation[:validate]&.call(agents)
          persist_created_delegation!(agents, target, delegation)
        else
          agents.unshift(target)
        end
        target
      end
    end

    def update_agent!(key)
      mutate(dispatch_prompt_queues: false) do |agents, _events|
        target = find_agent_in!(agents, key)
        yield target, agents if block_given?
        target
      end
    end

    def create_scheduled(project, schedule_key:, name:, system_message: nil, execution_overrides: {}, existing_agents: load)
      assert_project_not_deleting!(project.key)
      now = Time.now
      key = next_agent_key(project.key, existing_agents, now:)
      prompt = scheduled_system_prompt(schedule_key:, name:, system_message:)
      system_messages = system_messages_for(project, prompt)
      agent = ManagedAgent.new(
        key: key,
        name: scheduled_agent_name(project, schedule_key:, name:),
        project_key: project.key,
        project_group: project.group,
        template_key: "scheduled",
        workspace: project.path,
        prompt: prompt,
        sandbox_mode: "danger-full-access",
        agent: execution_overrides[:agent] || (project.respond_to?(:agent) ? project.agent : project.config.agent),
        model: execution_overrides[:model] || (project.respond_to?(:model) ? project.model : project.config.model),
        reasoning_effort: execution_overrides[:reasoning_effort] || (project.respond_to?(:reasoning_effort) ? project.reasoning_effort : project.config.reasoning_effort),
        response_style: project.respond_to?(:response_style) ? project.response_style : project.config.response_style,
        messages: system_messages,
        created_at: now,
        color_index: next_color_index(existing_agents),
        schedule_key: schedule_key
      )
      seed_memory_system_prompts!(agent, project, prompt)
      attach_usage_metrics_store(agent)
    end

    def add_scheduled_message!(agent, schedule_key:, message:, due_at: nil)
      agent.associate_schedule!(schedule_key)
      metadata = {
        "schedule_key" => schedule_key,
        "scheduled_prompt" => true,
        "scheduled_due_at" => due_at&.iso8601
      }.compact
      agent.add_user_message!(
        message,
        metadata: metadata
      )
    end

    def associate_delegation!(agents:, child:, parent_key:, parent_server_id: nil, now: Time.now, created_agent: false)
      @delegation_coordinator.attach!(
        agents:,
        child:,
        parent_key:,
        parent_server_id:,
        now:,
        created_agent:
      )
    end

    def persist_with_delegation!(agents:, child:, parent_key: nil, parent_server_id: nil, creating: false, actor: nil)
      key = parent_key.to_s.strip
      with_exclusive_lock do
        current, = load_with_poll_events_unlocked(process_delegations: false)
        index = current.index { |agent| agent.key == child.key }
        if !index && creating
          current.unshift(child)
        elsif !index
          raise ArgumentError, "Unknown agent: #{child.key}"
        else
          child = current[index]
        end
        if key.empty?
          save_unlocked(current) if creating
          agents.replace(current)
          return child
        end

        if actor&.parent? && actor.agent_key != key
          raise DelegationStore::Error, "An agent can delegate only as itself"
        end

        parent = current.find { |agent| agent.key == key }
        paths = [AGENTS_FILE, DELEGATIONS_FILE, child.memory_path, parent&.memory_path].compact
        FileTransaction.run(paths) do
          _relation, created = associate_delegation!(agents: current, child:, parent_key: key, parent_server_id:, created_agent: creating)
          @delegation_coordinator.accept_prompt!(child:, owner: "user") if created && actor&.user?
          save_unlocked(current)
        end
        agents.replace(current)
        child
      end
    end

    def restore_archived_agents!(archived_agents)
      with_exclusive_lock do
        current, = load_with_poll_events_unlocked(process_delegations: false)
        existing = current.to_h { |agent| [agent.key, true] }
        additions = Array(archived_agents).reject { |agent| existing[agent.key] }
        save_unlocked(current + additions, allow_retired_keys: true) unless additions.empty?
      end
    end

    def backups
      with_exclusive_lock { @recovery.backups }
    end

    def restore_backup!(path)
      with_exclusive_lock { @recovery.restore!(path) }
    end

    def start_agent!(key, run_metadata: nil, prefer_queued: false, actor: nil)
      mutate(dispatch_prompt_queues: false) do |agents, _events|
        target = agents.find { |agent| agent.key == key.to_s }
        raise ArgumentError, "Unknown agent: #{key}" unless target
        raise ArgumentError, "Context replacement recovery is pending" if target.context_replacement_recovery

        parent = active_prompt_parent_unlocked!(target, agents, actor:)

        target.cancel_pending_sleep_recovery!
        unless target.running?
          if prefer_queued && target.pending_prompts?
            target.clear_prompt_queue_dispatch_error!
            dispatch_prompt_queue!(target, agents)
          else
            start_target!(target, agents, run_metadata:, delegated_action_origin: delegated_action_origin(parent))
          end
        end
        target
      end
    end

    # Run schedule acceptance and process start under one AgentStore lock.
    # Archive removes the target under this same lock, so an archived target
    # cannot receive a stale schedule message or start a harness.
    def dispatch_scheduled_message!(key, schedule_key:, message:, due_at: nil, automatic: false, acknowledged_target_stop: nil)
      mutate(dispatch_prompt_queues: false) do |agents, _events|
        target = find_agent_in!(agents, key)
        raise ArgumentError, "Context replacement recovery is pending" if target.context_replacement_recovery
        state = ScheduleStore.new.load[schedule_key.to_s]
        current_target = state&.last_target_key.to_s
        if !current_target.empty? && current_target != target.key
          raise StaleScheduleTarget,
                "Schedule #{schedule_key.inspect} now targets agent #{current_target.inspect}"
        end
        # Validate the current run under the same lock as acceptance and start.
        # The scheduler snapshot cannot authorize a later committed stop.
        stopped_run = target.stopped_run_identity
        if automatic && stopped_run && stopped_run != acknowledged_target_stop
          raise StoppedScheduleTarget, "Schedule #{schedule_key.inspect} requires Resume for the current stopped run"
        end
        add_scheduled_message!(target, schedule_key:, message:, due_at:)
        start_target!(target, agents, run_metadata: nil) unless target.running?
        target
      end
    end

    # Create, record, and start a new scheduled session from the current store
    # state. A scheduler tick must never save its old agent snapshot here.
    def create_and_dispatch_scheduled!(project, schedule_key:, name:, message:, due_at: nil,
                                       system_message: nil, execution_overrides: {})
      start_error = nil
      target = mutate(dispatch_prompt_queues: false) do |agents, _events|
        target = create_scheduled(
          project, schedule_key:, name:, system_message:, execution_overrides:, existing_agents: agents
        )
        agents.unshift(target)
        add_scheduled_message!(target, schedule_key:, message:, due_at:)
        yield target if block_given?
        begin
          start_target!(target, agents, run_metadata: nil)
        rescue StandardError => e
          start_error = e
        end
        target
      end
      raise start_error if start_error

      target
    end

    # Resolve committed acceptance before revalidating inputs that can expire after a lost reply.
    def replay_prompt_receipt(key, event_id:, fingerprint:)
      with_exclusive_lock do
        agents, = read_snapshot
        target = agents.find { |agent| agent.key == key.to_s }
        target && prompt_replay_unlocked(target, event_id, fingerprint:)
      end
    end

    # Accept active work or record its terminal archive result under the archive lock.
    # Callers must not retain and later save a stale agent snapshot.
    def accept_or_abort_prompt!(key, prompt:, actor:, event_id:, archive_metadata: {}, message_metadata: {},
                                attachments: nil, delayed: false, delay: nil, client_request_id: nil,
                                source: nil, retire_inquiry_id: nil, start: false, parent_server_id: nil,
                                attachment_importer: nil, receipt_fingerprint: nil, input_preparer: nil, receipt_schedule_targets_for: nil)
      with_exclusive_lock do
        agents, = load_with_poll_events_unlocked(process_delegations: false, dispatch_prompt_queues: false)
        target = agents.find { |agent| agent.key == key.to_s }
        unless target
          return record_archived_prompt_unlocked!(
            key, prompt:, attachments:, actor:, event_id:, metadata: archive_metadata, active_agents: agents
          )
        end

        paths = [AGENTS_FILE, DELEGATIONS_FILE, target.memory_path, target.attachments_path]
        parent = active_prompt_parent_unlocked!(target, agents, actor:)
        paths << parent.memory_path if parent
        FileTransaction.run(paths.compact) do |transaction|
          replay = prompt_replay_unlocked(target, event_id, fingerprint: receipt_fingerprint)
          if receipt_fingerprint && !replay
            resume_targets = receipt_schedule_targets_for ? receipt_schedule_targets_for.call(target) : []
            message_metadata = (message_metadata || {}).merge("prompt_receipt" => {
              "fingerprint" => receipt_fingerprint, "accepted_at" => Time.now.utc.iso8601(6), "source" => source,
              "schedule_resume_targets" => resume_targets,
              "schedule_resume_complete" => resume_targets.empty?,
              "schedule_resume_result" => []
            })
          end
          begin
            if !replay && input_preparer
              prepared = input_preparer.call(target)
              prompt = prepared.fetch(:prompt)
              attachment_importer = prepared[:attachment_importer]
            end
            result = replay || accept_active_prompt_unlocked!(
              target, agents, prompt:, actor:, event_id:, message_metadata:, attachments:,
              delayed:, delay:, client_request_id:, source:, retire_inquiry_id:, start:, parent_server_id:,
              attachment_importer:, transaction:
            )
          rescue ArgumentError => e
            raise PromptInputRejected, e.message if receipt_fingerprint
            raise
          end
          if receipt_fingerprint && !replay
            receipt = result[:entry]&.dig("message_metadata", "prompt_receipt") || result[:receipt_metadata]
            target.prompt_receipts[event_id] = receipt
          end
          record_accepted_agent_send!(
            parent:, target:, prompt:, event_id:, result:
          ) if actor&.parent? && !result.fetch(:replayed)
          save_unlocked(agents)
          result
        end
      rescue PromptInputRejected => e
        # The failed transaction has rolled back. Fence this ID before another attempt can accept it.
        restored, = read_snapshot
        target = find_agent_in!(restored, key)
        receipt = { "fingerprint" => receipt_fingerprint, "rejected" => true, "reason" => e.message }
        target.prompt_receipts[event_id] = receipt
        save_unlocked(restored)
        { status: :rejected, agent: target, replayed: false, receipt_metadata: receipt }
      end
    end

    def complete_prompt_receipt_effect!(key, event_id:, resumed_schedules:)
      with_exclusive_lock do
        agents, = read_snapshot
        target = find_agent_in!(agents, key)
        receipt = target.prompt_receipts.fetch(event_id)
        receipt["schedule_resume_result"] = resumed_schedules.map { |schedule| schedule.transform_keys(&:to_s) }
        receipt["schedule_resume_complete"] = true
        save_unlocked(agents)
        target
      end
    end

    def record_archived_prompt_attempt!(key, prompt:, actor:, event_id:, metadata: {})
      with_exclusive_lock do
        agents, = load_with_poll_events_unlocked(process_delegations: false, dispatch_prompt_queues: false)
        return :active if agents.any? { |agent| agent.key == key.to_s }

        record_archived_prompt_unlocked!(
          key, prompt:, attachments: nil, actor:, event_id:, metadata:, active_agents: agents
        )
        :archived
      end
    end

    def start_target!(target, agents, run_metadata:, delegation_stamp: :current, delegated_action_origin: nil)
      assert_project_not_deleting!(target.project_key)
      raise ArgumentError, "Context replacement recovery is pending" if target.context_replacement_recovery
      return if target.running?

      # The process can exit after the normal report scan. Preserve its
      # terminal report before start! replaces last_run and clears the result.
      target.finalize_previous_run!
      @delegation_coordinator.delegation_store.record_report!(child: target)

      options = {}
      stamp = delegation_stamp == :current ? @delegation_coordinator.ownership_stamp(target.key) : delegation_stamp
      options[:delegation_stamp] = stamp if stamp
      metadata = (run_metadata || {}).merge("delegated_action_origin" => delegated_action_origin).compact
      options[:run_metadata] = metadata unless metadata.empty?
      if target.method(:start!).parameters.any? { |_kind, name| name == :before_spawn }
        options[:before_spawn] = ->(_run) { save_unlocked(agents) }
      end
      if target.method(:start!).parameters.any? { |_kind, name| name == :before_native_spawn }
        options[:before_native_spawn] = ->(_run) { stage_queue_delivery!(target, agents) }
      end
      if target.method(:start!).parameters.any? { |_kind, name| name == :native_spawn_failed }
        options[:native_spawn_failed] = lambda do |_run, delivery|
          rollback_staged_queue_delivery!(
            target,
            agents,
            delivery,
            failure_message: dispatch_failure_message("Native agent harness did not start")
          )
        end
      end
      accepted = target.start!(**options)
      record_started_delegated_agent!(target:, agents:) if accepted
      accepted
    end

    def stage_queue_delivery!(target, agents)
      return unless target.active_queue_work

      queue_work = Marshal.load(Marshal.dump(target.queue_work))
      batch = target.active_queue_work
      prior_delivery_count = batch.fetch("delivery_count", 0).to_i
      read_id = batch["read_id"].to_s
      read_id = "queue-read:#{batch.fetch('id')}" if read_id.empty?
      prior_events = nil
      prior_claim = Marshal.load(Marshal.dump(target.prompt_queue_claim)) if target.prompt_queue_claim
      run_metadata = Marshal.load(Marshal.dump(target.last_run&.metadata || {}))
      FileTransaction.run([AGENTS_FILE]) do |transaction|
        transaction.on_rollback do
          target.restore_queue_work!(queue_work)
          target.restore_prompt_queue_claim!(prior_claim)
          target.last_run.metadata = run_metadata if target.last_run
        end
        AgentMemory.new(target).update_events! do |events|
          prior_events = events.each_with_index.filter_map do |event, index|
            [index, Marshal.load(Marshal.dump(event))] if event["event_id"].to_s == read_id
          end
          read_result = target.ensure_active_queue_work_read!(journal_events: events)
          delivery = {
            "batch_id" => batch.fetch("id"),
            "read_id" => read_id,
            "rollback_required" => prior_delivery_count.zero? && !read_result.nil?,
            "queue_work" => queue_work,
            "prompt_queue_claim" => prior_claim,
            "prior_events" => prior_events
          }
          target.stage_queue_delivery!(delivery)
          save_unlocked(agents)
          [events, delivery]
        end
      end
    end

    def rollback_staged_queue_delivery!(target, agents, delivery, failure_message: nil)
      return unless delivery.is_a?(Hash)

      unless delivery["rollback_required"] == true
        target.clear_staged_queue_delivery!
        target.fail_prompt_queue_dispatch!(failure_message) if failure_message && target.prompt_queue_claim
        save_unlocked(agents)
        return
      end

      current_queue_work = Marshal.load(Marshal.dump(target.queue_work))
      current_claim = Marshal.load(Marshal.dump(target.prompt_queue_claim)) if target.prompt_queue_claim
      current_metadata = Marshal.load(Marshal.dump(target.last_run&.metadata || {}))
      rollback = Marshal.load(Marshal.dump(delivery))
      rollback["failure_message"] = failure_message if failure_message
      FileTransaction.run([AGENTS_FILE]) do |transaction|
        transaction.on_rollback do
          target.restore_queue_work!(current_queue_work)
          target.restore_prompt_queue_claim!(current_claim)
          target.last_run.metadata = current_metadata if target.last_run
        end
        AgentMemory.new(target).update_events! do |events|
          restore_queue_delivery!(target, events, rollback)
          target.begin_queue_delivery_rollback!(rollback)
          save_unlocked(agents)
          [events, true]
        end
      end
      target.complete_queue_delivery_rollback!
      save_unlocked(agents)
    end

    def recover_queue_delivery_rollback!(target, agents)
      rollback = target.queue_delivery_rollback
      return false unless rollback.is_a?(Hash)

      AgentMemory.new(target).update_events! do |events|
        restore_queue_delivery!(target, events, rollback)
        [events, true]
      end
      target.complete_queue_delivery_rollback!
      save_unlocked(agents)
      true
    end

    def restore_queue_delivery!(target, events, delivery)
      read_id = delivery.fetch("read_id").to_s
      events.reject! { |event| event["event_id"].to_s == read_id }
      Array(delivery["prior_events"]).sort_by(&:first).each do |index, event|
        events.insert([index.to_i, events.length].min, Marshal.load(Marshal.dump(event)))
      end
      target.restore_queue_work!(delivery.fetch("queue_work"))
      target.restore_prompt_queue_claim!(delivery["prompt_queue_claim"])
      failure_message = delivery["failure_message"].to_s
      target.fail_prompt_queue_dispatch!(failure_message) if !failure_message.empty? && target.prompt_queue_claim
    end

    def recover_prepared_native_launch!(target, agents)
      target.recover_prepared_native_launch!(
        native_started: lambda do |_run|
          record_started_delegated_agent!(target:, agents:, recovering: true)
          save_unlocked(agents)
        end,
        native_failed: lambda do |_run|
          target.fail_prompt_queue_dispatch!(
            dispatch_failure_message("Native agent harness did not start")
          ) if target.prompt_queue_claim
          save_unlocked(agents)
        end
      )
    end

    def recover_staged_native_launch!(target, agents)
      delivery = target.staged_queue_delivery
      return false unless delivery.is_a?(Hash)

      ensure_staged_queue_delivery_evidence!(target, agents, delivery)
      target.recover_staged_native_launch!(
        native_started: lambda do |_run, _delivery|
          # Persist acknowledgement before polling can finalize the run or complete its queue claim.
          record_started_delegated_agent!(target:, agents:, recovering: true)
          save_unlocked(agents)
        end,
        native_failed: lambda do |_run, delivery|
          rollback_staged_queue_delivery!(
            target,
            agents,
            delivery,
            failure_message: dispatch_failure_message("Native agent harness did not start")
          )
        end
      )
    end

    def ensure_staged_queue_delivery_evidence!(target, agents, delivery)
      batch = target.active_queue_work
      batch_id = delivery["batch_id"].to_s
      read_id = delivery["read_id"].to_s
      unless batch && batch.fetch("id").to_s == batch_id && !read_id.empty? &&
             batch["read_id"].to_s == read_id && batch.fetch("delivery_count", 0).to_i.positive?
        raise IOError, "Staged queue delivery identity is inconsistent"
      end

      # The staged agent store can become durable before the journal rewrite. Repair the
      # journal first while the native gate is closed. A stop after this rewrite is safe:
      # the next recovery sees the same canonical event and repeats no delivery.
      AgentMemory.new(target).update_events! do |events|
        target.ensure_active_queue_work_read!(journal_events: events)
        [events, true]
      end
      save_unlocked(agents)
    end

    def accept_delegation_prompt!(child, owner:, parent_key: nil, now: Time.now)
      @delegation_coordinator.accept_prompt!(child:, owner:, parent_key:, now:)
    end

    def accept_prompt_from!(child, actor:, agents: nil, now: Time.now)
      if agents
        return accept_prompt_from_unlocked!(child, actor:, now:)
      end

      mutate(dispatch_prompt_queues: false) do |current, _events|
        target = find_agent_in!(current, child.key)
        accept_prompt_from_unlocked!(target, actor:, now:)
      end
    end

    def stop_agent!(key)
      mutate(dispatch_prompt_queues: false) do |agents, _events|
        target = agents.find { |agent| agent.key == key.to_s }
        raise ArgumentError, "Unknown agent: #{key}" unless target

        target.inquiry_receipts.each_value do |receipt|
          receipt["start_result"] ||= "superseded"
          receipt["schedule_resume_superseded"] = true
        end
        target.stop! if target.running?
        dispatch_prompt_queue!(target, agents) if prompt_queue_dispatchable?(target, ScheduleStore.new.load)
        target
      end
    end

    def stop_context_replacement!(key)
      mutate(dispatch_prompt_queues: false) do |agents, _events|
        target = find_agent_in!(agents, key)
        target.stop! if target.running?
        target
      end
    end

    def record_context_replacement_recovery!(key, source_key:, pending_actions:, errors:, queue_work_retained: false)
      mutate(dispatch_prompt_queues: false) do |agents, _events|
        target = find_agent_in!(agents, key)
        target.record_context_replacement_recovery!(
          source_key:, pending_actions:, errors:,
          queue_work_retained: queue_work_retained || target.pending_prompts?
        )
        target
      end
    end

    def complete_context_replacement_recovery!(key, source_key:, errors:)
      mutate(dispatch_prompt_queues: false) do |agents, _events|
        target = find_agent_in!(agents, key)
        raise ArgumentError, "No context replacement recovery is pending" unless target.context_replacement_recovery

        pending_errors = errors.transform_keys(&:to_s).transform_values(&:to_s)
        if target.running? && !pending_errors.key?("stop_replacement")
          pending_errors["stop_replacement"] = "Replacement is still running"
        end
        if pending_errors.empty? && !target.pending_prompts?
          target.clear_context_replacement_recovery!
        else
          target.record_context_replacement_recovery!(
            source_key:, pending_actions: pending_errors.keys, errors: pending_errors,
            queue_work_retained: target.pending_prompts?
          )
        end
        target
      end
    end

    def clear_context_replacement_recovery_if_safe!(key)
      mutate(dispatch_prompt_queues: false) do |agents, _events|
        target = find_agent_in!(agents, key)
        recovery = target.context_replacement_recovery
        raise ArgumentError, "No context replacement recovery is pending" unless recovery
        if Array(recovery["pending_actions"]).any?
          raise ArgumentError, "Recovery safety actions are still pending"
        end
        raise ArgumentError, "Replacement is still running" if target.running?
        if target.pending_prompts?
          raise ArgumentError, "Remove or process retained replacement queue work before clearing recovery"
        end

        target.clear_context_replacement_recovery!
        target
      end
    end

    def restore_context_replacement_schedule!(source_key:, replacement_key:, schedule_registry:, schedule_store:)
      schedule_store.with_lock do
        with_exclusive_lock do
          agents, = load_with_poll_events_unlocked(process_delegations: false, dispatch_prompt_queues: false)
          source = find_agent_in!(agents, source_key)
          replacement = find_agent_in!(agents, replacement_key)
          schedule_key = replacement.schedule_key.to_s
          raise ArgumentError, "Replacement #{replacement.key} is not connected to a schedule" if schedule_key.empty?

          schedule_registry.reload!
          schedule = schedule_registry.find(schedule_key)
          raise ArgumentError, "Schedule #{schedule_key.inspect} no longer exists" unless schedule
          states = schedule_store.load
          state = states.fetch(schedule_key)
          raise StaleScheduleTarget, "Schedule #{schedule_key.inspect} no longer targets replacement #{replacement.key.inspect}" unless state.last_target_key.to_s == replacement.key
          configured_target = schedule.agent_key.to_s
          unless configured_target.empty? || configured_target == replacement.key
            raise StaleScheduleTarget, "Schedule #{schedule_key.inspect} configuration no longer targets replacement #{replacement.key.inspect}"
          end

          project = project_for(source.project_key)
          FileTransaction.run([AGENTS_FILE, schedule_store.path, schedule_registry.path, source.memory_path]) do
            replacement.detach_schedule!(template_key: project&.agent_templates&.first&.key)
            adopt_schedule!(source, schedule_key:, name: schedule.name, system_message: schedule.system_message,
                            created_at: source.created_at || Time.now)
            state.previous_target_key = replacement.key
            state.last_target_key = source.key
            state.last_target_kind = "agent"
            schedule_registry.replace_agent_target(schedule_key, expected_agent_key: replacement.key,
                                                    replacement_agent_key: source.key) unless configured_target.empty?
            save_unlocked(agents)
            schedule_store.save(states)
          end
          source
        rescue StandardError
          schedule_registry.reload!
          raise
        end
      end
    end

    def enqueue_prompt!(key, prompt:, attachments: nil, accepted_at: nil, id: nil, client_request_id: nil,
                        authority: nil, message_metadata: nil, source: nil)
      mutate do |agents, _events|
        target = agents.find { |agent| agent.key == key.to_s }
        raise ArgumentError, "Unknown agent: #{key}" unless target
        raise ArgumentError, "Agent is no longer running" unless target.running?

        attributes = { prompt:, attachments:, accepted_at: accepted_at || Time.now, authority:, message_metadata:, source: }
        attributes[:id] = id if id
        attributes[:client_request_id] = client_request_id if client_request_id
        [target, target.enqueue_prompt!(**attributes)]
      end
    end

    def enqueue_prompt_from!(key, prompt:, attachments: nil, actor:, accepted_at: nil, id: nil,
                             client_request_id: nil, message_metadata: nil, source: nil, not_before: nil,
                             require_running: true)
      with_exclusive_lock do
        agents, = load_with_poll_events_unlocked(process_delegations: false, dispatch_prompt_queues: false)
        target = find_agent_in!(agents, key)
        raise ArgumentError, "Agent is no longer running" if require_running && !target.running?

        FileTransaction.run([AGENTS_FILE, DELEGATIONS_FILE, target.memory_path]) do
          parent = active_prompt_parent_unlocked!(target, agents, actor:)
          entry = enqueue_prompt_from_unlocked!(
            target, prompt:, attachments:, actor:, accepted_at:, id:, client_request_id:,
            message_metadata:, source:, not_before:, delegated_action_origin: delegated_action_origin(parent)
          )
          save_unlocked(agents)
          [target, entry]
        end
      end
    end

    def enqueue_delayed_prompt_from!(key, prompt:, actor:, delay:, id: nil, source: nil)
      seconds = begin
        Float(delay)
      rescue ArgumentError, TypeError
        raise ArgumentError, "Delay must be a non-negative number"
      end
      raise ArgumentError, "Delay must be zero or greater" if seconds.negative?

      accepted_at = Time.now
      enqueue_prompt_from!(
        key,
        prompt:,
        actor:,
        accepted_at:,
        not_before: accepted_at + seconds,
        id:,
        source: source || (actor.internal? ? "internal_continuation" : actor.parent? ? "parent" : "user"),
        message_metadata: { "delayed_send" => true },
        require_running: false
      )
    end

    def edit_queued_prompt!(key, entry_id, prompt:)
      mutate(dispatch_prompt_queues: false) do |agents, _events|
        target = agents.find { |agent| agent.key == key.to_s }
        raise ArgumentError, "Unknown agent: #{key}" unless target

        [target, target.edit_queued_prompt!(entry_id, prompt:)]
      end
    end

    def delete_queued_prompt!(key, entry_id)
      mutate(dispatch_prompt_queues: false) do |agents, _events|
        target = agents.find { |agent| agent.key == key.to_s }
        raise ArgumentError, "Unknown agent: #{key}" unless target

        [target, target.delete_queued_prompt!(entry_id)]
      end
    end

    def retry_prompt_queue!(key, expected_entry_ids: nil, expected_batch_id: nil, include_result: false)
      mutate do |agents, _events|
        target = agents.find { |agent| agent.key == key.to_s }
        raise ArgumentError, "Unknown agent: #{key}" unless target
        validate_failed_queue_snapshot!(target, expected_entry_ids, expected_batch_id)
        if expected_batch_id && target.prompt_queue_claim
          # A guarded retry cannot replay work with a durable outcome.
          unresolved = target.active_queue_work ? QueueWork.unresolved_ids(target.active_queue_work) : []
          claimed = Array(target.prompt_queue_claim["entries"]).map { |entry| entry["id"].to_s }
          raise ArgumentError, "Queue changed; refresh and try again" if (claimed - unresolved).any?
        end
        raise ArgumentError, "No queued dispatch is waiting for retry" unless target.prompt_queue_dispatch_error
        raise ArgumentError, "An inquiry must be resolved before retrying queued work" if target.inquiry_blocking_prompt_queue?

        batch = target.active_queue_work
        batch_id = batch&.fetch("id", nil)
        baseline_run_count = target.run_count
        target.clear_prompt_queue_dispatch_error!
        target.active_queue_work["resume_pending"] = true if target.active_queue_work && !target.prompt_queue_claim
        dispatch_prompt_queue!(target, agents)
        if include_result
          run = target.last_run
          claim = target.prompt_queue_claim
          # Proof follows the selected delivery, which can be smaller than the batch.
          retried_ids = if target.run_count > baseline_run_count && run&.metadata&.fetch("prompt_queue_claim_id", nil) == batch_id
                          Array(run.metadata["prompt_queue_entry_ids"]).map(&:to_s)
                        elsif claim && claim["id"] == batch_id
                          Array(claim["entries"]).map { |entry| entry["id"].to_s }
                        else
                          []
                        end
          { "status" => target.running? ? "started" : "accepted", "batch_id" => batch_id,
            "processed_entry_ids" => retried_ids,
            "current_entry_ids" => target.visible_prompt_queue_entries.map { |entry| entry["id"].to_s }, "agent" => target }
        else
          target
        end
      end
    end

    def discard_prompt_queue!(key, reason: nil, expected_entry_ids: nil, expected_batch_id: nil)
      mutate(dispatch_prompt_queues: expected_batch_id.nil?) do |agents, _events|
        target = agents.find { |agent| agent.key == key.to_s }
        raise ArgumentError, "Unknown agent: #{key}" unless target
        validate_failed_queue_snapshot!(target, expected_entry_ids, expected_batch_id)
        raise ArgumentError, "An inquiry must be resolved before discarding queued work" if target.inquiry_blocking_prompt_queue?

        result = target.discard_failed_prompt_queue!(reason: reason)
        dispatch_prompt_queue!(target, agents) unless expected_batch_id
        result.merge("agent" => target)
      end
    end

    def validate_failed_queue_snapshot!(target, expected_entry_ids, expected_batch_id)
      if expected_entry_ids && Array(expected_entry_ids).map(&:to_s) != target.visible_prompt_queue_entries.map { |entry| entry["id"].to_s }
        raise ArgumentError, "Queue changed; refresh and try again"
      end
      if expected_batch_id && expected_batch_id.to_s != target.active_queue_work&.fetch("id", nil).to_s
        raise ArgumentError, "Queue changed; refresh and try again"
      end
    end

    # This capability authorizes one immediate delivery, never a deferred resume.
    # Recheck it under the store lock before changing queue or inquiry state.
    def manual_schedule_queue_action(agent, schedule_states: nil)
      return nil unless agent.scheduled?

      schedule = (schedule_states || ScheduleStore.new.load)[agent.schedule_key.to_s]
      return nil unless schedule && (schedule.paused? || schedule.stopped?)

      blocker = if agent.archived?
                  "Agent is archived"
                elsif agent.running?
                  "Agent is running"
                elsif agent.context_replacement_recovery
                  "Context replacement recovery is pending"
                elsif agent.inquiry_blocking_prompt_queue?
                  "Answer the inquiry or send a new prompt before processing the queue"
                elsif agent.prompt_queue_dispatch_error
                  "Queue dispatch failed. Use Retry queue to recover the retained claim"
                elsif agent.prompt_queue_claim
                  "Queue dispatch recovery is pending"
                elsif !File.directory?(agent.workspace) || !File.readable?(agent.workspace)
                  "Queue workspace is unavailable"
                end
      { "schedule_status" => schedule.status, "blocker" => blocker }
    end

    def process_prompt_queue_entries!(key, entry_ids:, expected_entry_ids:)
      mutate(dispatch_prompt_queues: false) do |agents, _events|
        target = find_agent_in!(agents, key)
        raise ArgumentError, "Agent is running" if target.running?

        current_ids = target.visible_prompt_queue_entries.map { |entry| entry["id"].to_s }
        expected = Array(expected_entry_ids).map(&:to_s)
        unless expected == current_ids
          next({ "status" => "stale", "expected_entry_ids" => expected, "current_entry_ids" => current_ids,
                 "processed_entry_ids" => [], "agent" => target })
        end
        selected_ids = target.validate_queue_entry_ids!(entry_ids)
        manual = manual_schedule_queue_action(target)
        raise ArgumentError, manual["blocker"] if manual && manual["blocker"]

        target.cancel_pending_inquiry! if target.inquiry_blocking_prompt_queue?
        selected = target.prepare_queue_entries_for_processing!(selected_ids)
        dispatch_prompt_queue!(target, agents)
        {
          "status" => target.running? ? "started" : "accepted",
          "processed_entry_ids" => selected,
          "current_entry_ids" => target.visible_prompt_queue_entries.map { |entry| entry["id"].to_s },
          "agent" => target
        }
      end
    end

    def remove_prompt_queue_entries!(key, entry_ids:, expected_entry_ids:, reason: nil, expected_batch_id: nil)
      mutate(dispatch_prompt_queues: false) do |agents, _events|
        target = find_agent_in!(agents, key)
        raise ArgumentError, "Agent is running" if target.running?
        validate_failed_queue_snapshot!(target, nil, expected_batch_id)

        current_ids = target.visible_prompt_queue_entries.map { |entry| entry["id"].to_s }
        expected = Array(expected_entry_ids).map(&:to_s)
        unless expected == current_ids
          next({ "status" => "stale", "expected_entry_ids" => expected, "current_entry_ids" => current_ids,
                 "removed_entry_ids" => [], "agent" => target })
        end
        result = target.remove_queue_entries!(entry_ids, reason:)
        result.merge("status" => "removed", "current_entry_ids" => target.visible_prompt_queue_entries.map do |entry|
          entry["id"].to_s
        end, "agent" => target)
      end
    end

    def read_prompt_queue!(key, read_at: Time.now)
      with_exclusive_lock do
        agents, = load_with_poll_events_unlocked(process_delegations: false, dispatch_prompt_queues: false)
        target = find_agent_in!(agents, key)
        paths = [AGENTS_FILE, DELEGATIONS_FILE, target.memory_path, target.attachments_path]
        result = nil
        FileTransaction.run(paths) do
          claim = target.prompt_queue_claim
          failed_claim = claim && target.prompt_queue_dispatch_error
          raise ArgumentError, "Queued work is already claimed for dispatch" if claim && !failed_claim
          batch = if failed_claim
                    target.queue_work_batch(claim.fetch("id"))
                  else
                    target.active_queue_work || target.open_queue_work_batch!(opened_at: read_at)
                  end
          raise ArgumentError, "No pending queue entries for #{target.key}" unless batch

          result = target.record_queue_read!(batch, created_at: read_at)
          mark_claim_reports_resumed!("entries" => result[:entries]) unless result[:idempotent]
          save_unlocked(agents)
          result[:agent] = target
        end
        result
      end
    end

    def complete_queue_work!(key, batch_id:, dispositions:, completed_at: Time.now)
      with_exclusive_lock do
        agents, = load_with_poll_events_unlocked(process_delegations: false, dispatch_prompt_queues: false)
        target = find_agent_in!(agents, key)
        result = target.complete_queue_work!(batch_id, dispositions, completed_at:)
        save_unlocked(agents)
        result.merge("agent" => target)
      end
    end

    def suspend_inquiry!(key, inquiry_id)
      with_stored_agent(key) do |target|
        raise ArgumentError, "Inquiry has changed; refresh and try again" unless target.suspend_inquiry!(inquiry_id)

        target
      end
    end

    def restore_inquiry!(key, inquiry_id)
      with_stored_agent(key) do |target|
        raise ArgumentError, "Inquiry is no longer restorable; refresh and try again" unless target.restore_inquiry!(inquiry_id)

        target
      end
    end

    def accept_ordinary_prompt!(key, text:, attachments:, actor:, retire_inquiry_id: nil, metadata: nil, event_id: nil)
      mutate(dispatch_prompt_queues: false) do |agents, _events|
        target = find_agent_in!(agents, key)
        accept_ordinary_prompt_unlocked!(
          target, text:, attachments:, actor:, retire_inquiry_id:, metadata:, event_id:
        )
      end
    end

    def answer_inquiry!(key, inquiry_id:, answer:, attachments:, feedback: nil, feedback_embedded: false, metadata: nil, event_id_prefix: nil)
      mutate(dispatch_prompt_queues: false) do |agents, _events|
        target = find_agent_in!(agents, key)
        expected_id = target.latest_inquiry_id.to_s
        if expected_id.empty? || inquiry_id.to_s != expected_id
          raise ArgumentError, "Inquiry has changed; refresh and try again"
        end

        accept_delegation_prompt!(target, owner: "user")
        target.add_user_message!(answer, inquiry_id: expected_id, attachments:, metadata:, event_id: event_id_prefix)
        unless feedback_embedded || feedback.to_s.empty?
          feedback_metadata = { "inquiry_feedback" => true }
          feedback_metadata.merge!(metadata) if metadata.is_a?(Hash)
          feedback_event_id = event_id_prefix.to_s.empty? ? nil : "#{event_id_prefix}:feedback"
          target.add_user_message!(feedback, metadata: feedback_metadata, event_id: feedback_event_id)
        end
        include_pending_queue_work_with_user_input!(target)
        target
      end
    end

    def archive_agent!(key, root: AGENT_ARCHIVE_DIR, expected_work_token: nil)
      expected = expected_work_token.nil? ? nil : { key.to_s => expected_work_token }
      archive_agents!([key], root:, expected_work_states: expected).fetch(key.to_s)
    end

    def archive_context_replacement_source!(key, root: AGENT_ARCHIVE_DIR, replacement: nil,
                                            expected_work_token: nil, archive_unresolved_inquiry: false)
      expected = expected_work_token.nil? ? nil : { key.to_s => expected_work_token }
      archive_agents!([key], root:, context_replacement: true, replacement:, expected_work_states: expected,
                      archive_unresolved_inquiry:).fetch(key.to_s)
    end

    def assert_context_replacement_archive_safe!(key, archive_unresolved_inquiry: false)
      with_exclusive_lock do
        agents, = load_with_poll_events_unlocked(process_delegations: false, dispatch_prompt_queues: false)
        assert_context_replacement_archive_safe_unlocked!(find_agent_in!(agents, key), archive_unresolved_inquiry:)
      end
    end

    def preview_archive(keys)
      with_exclusive_lock do
        agents, = load_with_poll_events_unlocked(process_delegations: false, dispatch_prompt_queues: false)
        roots = Array(keys).map(&:to_s).uniq.sort
        unknown = roots - agents.map(&:key)
        raise ArgumentError, "Unknown agent: #{unknown.first}" unless unknown.empty?

        targets = archive_scope_agents_unlocked(agents, roots)
        { root_keys: roots, member_keys: targets.map(&:key).sort, agents: targets }
      end
    end

    def archive_agents!(keys, root: AGENT_ARCHIVE_DIR, context_replacement: false, replacement: nil,
                        expected_work_states: nil, expected_descendant_scope: nil, archive_unresolved_inquiry: false)
      with_exclusive_lock do
        agents, = load_with_poll_events_unlocked(process_delegations: false, dispatch_prompt_queues: false)
        requested = Array(keys).map(&:to_s).uniq
        if expected_descendant_scope
          roots = expected_descendant_scope.fetch("root_keys")
          expected_members = expected_descendant_scope.fetch("member_keys")
          unknown_roots = roots - agents.map(&:key)
          current_members = archive_scope_agents_unlocked(agents, roots).map(&:key).sort
          unless unknown_roots.empty? && current_members == expected_members.sort
            raise ArchiveScopeChanged, roots.join(",")
          end
          unless (requested - current_members).empty?
            raise ArgumentError, "Archive targets are outside the confirmed descendant scope"
          end
        end
        targets = requested.map do |key|
          agents.find { |agent| agent.key == key } || raise(ArgumentError, "Unknown agent: #{key}")
        end
        if expected_work_states
          expected = expected_work_states.to_h.transform_keys(&:to_s)
          raise ArgumentError, "Archive work confirmation is incomplete" unless expected.keys.sort == requested.sort

          changed = targets.filter_map do |target|
            target.key unless expected[target.key].to_s == target.archive_work_token
          end
          raise ArchiveWorkChanged, changed.join(",") unless changed.empty?
        end
        if context_replacement
          targets.each do |target|
            assert_context_replacement_archive_safe_unlocked!(target, archive_unresolved_inquiry:)
          end
        end
        if replacement && (!context_replacement || targets.length != 1 ||
                           replacement.running? || replacement.run_count.positive? ||
                           agents.any? { |agent| agent.key == replacement.key })
          raise ArgumentError, "Archive replacement must be a new unstarted agent"
        end
        # Response metadata must describe this validated snapshot, not an earlier service read.
        yield targets if block_given?
        source_paths = targets.flat_map(&:log_files)
        transaction = FileTransaction.new([AGENTS_FILE, DELEGATIONS_FILE, *source_paths])
        archive_snapshots = targets.to_h do |target|
          [target.key, Marshal.load(Marshal.dump(target.to_hash))]
        end
        stopped_snapshots = {}
        destinations = targets.to_h do |target|
          run_aborted = target.running?
          target.retire_for_archive!
          if run_aborted
            stopped_snapshots[target.key] = Marshal.load(Marshal.dump(target.to_hash))
          end
          archived_work = target.archive_pending_work!(run_aborted:)
          target.mark_archived_visibility!(!HQ::Visibility.agent_visible?(target, @projects))
          destination = target.archive_logs!(root)
          transaction.on_rollback { remove_failed_archive(destination) }
          reconcile_archived_callbacks(archived_work.fetch(:entries))
          [target.key, destination]
        end
        remaining = agents.reject { |agent| requested.include?(agent.key) }
        remaining.unshift(replacement) if replacement
        save_unlocked(remaining, allow_large_reduction: true)
        destinations
      rescue StandardError => error
        transaction&.rollback
        unless stopped_snapshots.to_h.empty?
          begin
            partial_agents = agents.map do |target|
              snapshot = stopped_snapshots.to_h[target.key] || archive_snapshots.to_h[target.key]
              snapshot ? ManagedAgent.from_hash(snapshot) : target
            end
            stopped_targets = partial_agents.select { |target| stopped_snapshots.key?(target.key) }
            aborted_entries = stopped_targets.flat_map do |target|
              target.archive_pending_work!(run_aborted: true).fetch(:entries)
            end
            save_unlocked(partial_agents, allow_large_reduction: true)
            reconcile_archived_callbacks(aborted_entries)
          rescue StandardError => persistence_error
            raise ArchivePartialFailure.new(
              error, stopped_agent_keys: stopped_snapshots.keys,
              affected_agent_keys: stopped_snapshots.keys, persistence_error:
            ), cause: persistence_error
          end
          raise ArchivePartialFailure.new(
            error, stopped_agent_keys: stopped_snapshots.keys,
            affected_agent_keys: stopped_snapshots.keys
          )
        end
        raise
      end
    end

    def reconcile_archived_callbacks(entries)
      report_ids = Array(entries).flat_map do |entry|
        metadata = entry["message_metadata"] || {}
        reports = Array(metadata["delegation_reports"])
        reports << metadata["delegation_report"] if reports.empty? && metadata["delegation_report"].is_a?(Hash)
        reports.filter_map { |report| report["id"] }
      end
      report_ids.each do |report_id|
        @delegation_coordinator.delegation_store.update_report!(report_id, resume_state: "parent_archived")
      end
    end

    def assert_context_replacement_archive_safe_unlocked!(source, archive_unresolved_inquiry: false)
      raise ArgumentError, "Stop the running agent before context replacement" if source.running?
      if source.inquiry_blocking_prompt_queue? && !archive_unresolved_inquiry
        raise ArgumentError, "Answer or retire the unresolved inquiry before context replacement"
      end
      return unless source.pending_prompts?
      return if source.delegation_callback_prompts_only?

      raise ArgumentError, "Process or remove ordinary queued work before context replacement"
    end
    private :assert_context_replacement_archive_safe_unlocked!

    def delegation_relationships(agent_key)
      @delegation_coordinator.relationships_for(agent_key)
    end

    def set_delegation_connected!(child_key, connected:, now: Time.now)
      with_exclusive_lock do
        agents, = load_with_poll_events_unlocked(process_delegations: false)
        child = agents.find { |agent| agent.key == child_key.to_s }
        raise ArgumentError, "Unknown agent: #{child_key}" unless child
        yield child if block_given?

        relation, counts, changed = @delegation_coordinator.set_connected!(
          child_key: child.key,
          connected:,
          now:
        )
        [child, relation, counts, changed]
      end
    end

    def clone_agent(agent, existing_agents: load)
      now = Time.now
      key = next_agent_key(agent.project_key, existing_agents, now:)
      attach_usage_metrics_store(ManagedAgent.new(
        key: key,
        name: agent.name,
        project_key: agent.project_key,
        project_group: agent.project_group,
        template_key: agent.template_key,
        workspace: agent.workspace,
        prompt: agent.prompt,
        created_at: now,
        sandbox_mode: agent.sandbox_mode,
        agent: agent.agent,
        model: agent.model,
        reasoning_effort: agent.reasoning_effort,
        response_style: agent.response_style,
        skills: agent.skills,
        color_index: next_color_index(existing_agents)
      ))
    end

    def replace_scheduled_target!(source_key, target, schedule_registry:, schedule_store:,
                                  expected_schedule_key: nil, archive_source: false, &prepare)
      schedule_store.with_lock do
        with_exclusive_lock do
          agents, = load_with_poll_events_unlocked(process_delegations: false, dispatch_prompt_queues: false)
          source = find_agent_in!(agents, source_key)
          schedule_key = source.schedule_key.to_s
          raise ArgumentError, "Agent #{source.key} is not connected to a schedule" if schedule_key.empty?
          if expected_schedule_key && schedule_key != expected_schedule_key.to_s
            raise StaleScheduleTarget,
                  "Agent #{source.key} now belongs to schedule #{schedule_key.inspect}, not #{expected_schedule_key.inspect}"
          end
          if archive_source
            assert_context_replacement_archive_safe_unlocked!(source)
          else
            raise ArgumentError, "Stop the running scheduled agent before starting a replacement" if source.running?
            if source.pending_prompts?
              raise ArgumentError, "Scheduled session #{source.key.inspect} has queued work; let it drain before replacing it"
            end
            if source.inquiry_blocking_prompt_queue?
              raise ArgumentError, "Scheduled session #{source.key.inspect} has an unresolved inquiry; answer it before replacing it"
            end
          end

          schedule_registry.reload!
          schedule = schedule_registry.find(schedule_key)
          raise ArgumentError, "Schedule #{schedule_key.inspect} no longer exists" unless schedule

          states = schedule_store.load
          state = states[schedule_key]
          unless state && state.last_target_key.to_s == source.key
            actual = state&.last_target_key.to_s
            detail = actual.empty? ? "has no current target" : "now targets agent #{actual.inspect}"
            raise StaleScheduleTarget, "Schedule #{schedule_key.inspect} #{detail}"
          end

          configured_target = schedule.agent_key.to_s
          unless configured_target.empty? || configured_target == source.key
            raise StaleScheduleTarget,
                  "Schedule #{schedule_key.inspect} configuration now targets agent #{configured_target.inspect}"
          end

          project = project_for(source.project_key)
          paths = [
            AGENTS_FILE,
            schedule_store.path,
            schedule_registry.path,
            target.memory_path,
            target.pull_request_catalog_path
          ]
          begin
            FileTransaction.run(paths) do
              ensure_project_context_prompt!(target, project) if project
              prepare&.call(source, target)
              source.detach_schedule!(template_key: project&.agent_templates&.first&.key)
              adopt_schedule!(
                target,
                schedule_key:,
                name: schedule.name,
                system_message: schedule.system_message,
                created_at: target.created_at || Time.now
              )
              state.previous_target_key = source.key
              state.last_target_key = target.key
              state.last_target_kind = "agent"
              schedule_registry.replace_agent_target(
                schedule_key,
                expected_agent_key: source.key,
                replacement_agent_key: target.key
              ) unless configured_target.empty?
              agents.unshift(target)
              save_unlocked(agents)
              schedule_store.save(states)
            end
          rescue StandardError
            schedule_registry.reload!
            raise
          end
          [source, target, state]
        end
      end
    end

    def ensure_project_context_prompt!(agent, project)
      agent.ensure_project_context_prompt!(project_context_prompt(project), created_at: agent.created_at || Time.now)
    end

    def adopt_schedule!(agent, schedule_key:, name:, system_message: nil, created_at: Time.now)
      prompt = scheduled_system_prompt(schedule_key:, name:, system_message:)
      agent.associate_schedule!(schedule_key)
      agent.ensure_schedule_context_prompt!(prompt, created_at:)
      prompt
    end

    private

    # Archive and delegation writers share the agent-store lock. Include active
    # descendants through archived intermediate nodes, using the same ledger as the UI.
    def archive_scope_agents_unlocked(agents, roots)
      children = @delegation_coordinator.relationship_index.fetch(:children)
      visited = roots.to_h { |key| [key, true] }
      pending = roots.dup
      until pending.empty?
        children.fetch(pending.pop, []).each do |relation|
          key = relation.dig("child", "agent_key")
          next if visited[key]

          visited[key] = true
          pending << key
        end
      end
      agents.select { |agent| visited[agent.key] }
    end

    def accept_active_prompt_unlocked!(target, agents, prompt:, actor:, event_id:, message_metadata:, attachments:,
                                       delayed:, delay:, client_request_id:, source:, retire_inquiry_id:, start:,
                                       parent_server_id:, attachment_importer:, transaction:)
      ensure_prompt_delegation_unlocked!(target, agents, actor:, parent_server_id:)
      if attachment_importer
        attachments = Array(attachment_importer.call(target))
        transaction.on_rollback do
          AgentAttachmentStore.new(target).remove_remote_uploads!(attachments)
        end
        raise ArgumentError, "At least one attachment must be stored" if attachments.empty?
      end
      metadata = message_metadata.is_a?(Hash) ? message_metadata.dup : {}
      metadata["prompt_arrival_event_id"] = event_id unless event_id.to_s.empty?
      metadata["client_request_id"] = client_request_id unless client_request_id.to_s.empty?

      parent = active_prompt_parent_unlocked!(target, agents, actor:)
      origin = delegated_action_origin(parent)
      if delayed
        seconds = prompt_delay_seconds!(delay)
        accepted_at = Time.now
        entry = enqueue_prompt_from_unlocked!(
          target, prompt:, attachments:, actor:, accepted_at:, not_before: accepted_at + seconds,
          id: client_request_id, client_request_id:, message_metadata: metadata,
          source: source || (actor&.internal? ? "internal_continuation" : actor&.parent? ? "parent" : "user"),
          delegated_action_origin: origin
        )
        return { status: :queued, agent: target, entry:, replayed: false }
      end

      if target.running?
        entry = enqueue_prompt_from_unlocked!(
          target, prompt:, attachments:, actor:, id: client_request_id, client_request_id:,
          message_metadata: metadata, source: source || (actor&.parent? ? "parent" : "user"),
          delegated_action_origin: origin
        )
        return { status: :queued, agent: target, entry:, replayed: false }
      end

      accept_ordinary_prompt_unlocked!(
        target, text: prompt, attachments:, actor:, retire_inquiry_id:, metadata:, event_id:
      )
      start_target!(target, agents, run_metadata: nil, delegated_action_origin: origin) if start && !target.running?
      { status: :accepted, agent: target, entry: nil, replayed: false, receipt_metadata: metadata["prompt_receipt"] }
    end

    def accept_prompt_from_unlocked!(target, actor:, now: Time.now)
      target.cancel_pending_sleep_recovery! unless actor&.internal?
      @delegation_coordinator.accept_prompt_from!(child: target, actor:, now:)
    end

    def enqueue_prompt_from_unlocked!(target, prompt:, attachments:, actor:, accepted_at: nil, id: nil,
                                      client_request_id: nil, message_metadata: nil, source: nil, not_before: nil,
                                      delegated_action_origin: nil)
      accept_prompt_from_unlocked!(target, actor:)
      metadata = target.message_author_metadata(actor) || {}
      metadata.merge!(message_metadata) if message_metadata.is_a?(Hash)
      metadata.delete("delegated_action_origin")
      metadata["delegated_action_origin"] = delegated_action_origin if delegated_action_origin
      attributes = {
        prompt:,
        attachments:,
        accepted_at: accepted_at || Time.now,
        not_before:,
        authority: @delegation_coordinator.ownership_stamp(target.key),
        message_metadata: metadata,
        source: source || (actor&.parent? ? "parent" : "user")
      }
      attributes[:id] = id if id
      attributes[:client_request_id] = client_request_id if client_request_id
      if (receipt = metadata["prompt_receipt"])
        receipt["accepted_at"] = attributes[:accepted_at].utc.iso8601(6)
        receipt["authority"] = attributes[:authority]
      end
      target.enqueue_prompt!(**attributes)
    end

    def accept_ordinary_prompt_unlocked!(target, text:, attachments:, actor:, retire_inquiry_id:, metadata:, event_id:)
      target.cancel_pending_sleep_recovery!
      active_id = target.latest_inquiry_id.to_s
      suspended_id = target.suspended_inquiry_id.to_s
      supplied_id = retire_inquiry_id.to_s
      unless active_id.empty?
        raise ArgumentError, "Inquiry has changed; refresh and try again" unless supplied_id.empty?

        target.cancel_pending_inquiry!
      end
      if suspended_id.empty?
        raise ArgumentError, "Inquiry is no longer restorable; refresh and try again" unless supplied_id.empty?
      elsif supplied_id.empty? || supplied_id != suspended_id
        raise ArgumentError, "Inquiry has changed; refresh and try again"
      else
        target.retire_suspended_inquiry!(suspended_id)
      end

      accept_prompt_from_unlocked!(target, actor:)
      if (receipt = metadata&.fetch("prompt_receipt", nil))
        receipt["authority"] = @delegation_coordinator.ownership_stamp(target.key)
      end
      author_metadata = target.message_author_metadata(actor)
      merged = [author_metadata, metadata].select { |value| value.is_a?(Hash) }
                                          .reduce({}) { |result, value| result.merge(value) }
      target.add_user_message!(text, attachments:, metadata: merged, event_id:)
      include_pending_queue_work_with_user_input!(target)
      target
    end

    def delegated_action_origin(parent)
      run = parent&.last_run
      return unless run&.status == "running" && !run.run_id.to_s.empty? && parent.running?

      { "parent_agent_key" => parent.key, "parent_run_id" => run.run_id }
    end

    def record_started_delegated_agent!(target:, agents:, recovering: false)
      run = target.last_run
      return unless run&.metadata.to_h["native_start_acknowledged"]

      origin = run.metadata["delegated_action_origin"]
      return unless origin.is_a?(Hash)

      parent = agents.find { |agent| agent.key == origin["parent_agent_key"] }
      # Queued work belongs to the run that accepted it, never a later run.
      return unless parent
      return unless target.delegation_parent&.fetch("agent_key", nil) == parent.key

      confirmed_at = target.native_start_recorded_at if recovering
      unless delegated_action_origin(parent) == origin
        return unless recovering && confirmed_start_within_parent_run?(parent, origin, confirmed_at)
      end

      AgentMemory.new(parent).append_delegation_event!(
        "Started agent #{target.display_name}",
        event_id: "agent-start:#{target.key}:#{target.last_run.run_id}",
        created_at: confirmed_at || Time.now,
        metadata: {
          "event" => "agent_started",
          "agent_reference" => @delegation_coordinator.delegation_store.relation_for_child(target.key)&.fetch("child", nil)
        }
      )
    end

    def confirmed_start_within_parent_run?(parent, origin, confirmed_at)
      run = parent.last_run
      return false unless run&.status == "running" && run.run_id == origin["parent_run_id"]

      exited_at = parent.run_exit_recorded_at
      # Equal or missing source times cannot prove that the launch preceded exit.
      return false unless confirmed_at && exited_at && run.started_at &&
                          run.started_at <= confirmed_at && confirmed_at < exited_at

      !AgentMemory.new(parent).events.any? do |event|
        event["type"] == "run_summary" && event.dig("metadata", "run_id") == run.run_id
      end
    end

    # A parent-declared prompt is a durable operator action. Keep this event on
    # the parent transcript only after the target has accepted or queued it.
    # The target key scopes the parent event to the same child as prompt replay.
    # This preserves a distinct event when one transport request ID reaches two
    # children, while retries for one child remain idempotent. Older unscoped
    # event IDs stay readable; replay prevents a new event for their old send.
    def record_accepted_agent_send!(parent:, target:, prompt:, event_id:, result:)
      return unless parent

      queued = result.fetch(:status) == :queued
      AgentMemory.new(parent).append_delegation_event!(
        queued ? "Queued message for #{target.display_name}" : "Sent message to #{target.display_name}",
        event_id: "agent-send:#{target.key}:#{event_id}",
        metadata: {
          "event" => "agent_message_sent",
          "delivery_status" => queued ? "queued" : "accepted",
          "agent_reference" => @delegation_coordinator.delegation_store.relation_for_child(target.key)&.fetch("child", nil),
          "message" => prompt.to_s
        }.compact
      )
    end

    def active_prompt_parent_unlocked!(target, agents, actor:)
      return nil unless actor&.parent?

      parent = agents.find { |agent| agent.key == actor.agent_key }
      unless parent && HQ::Visibility.agent_visible?(parent, @projects)
        raise DelegationStore::Error, "Unknown parent agent: #{actor.agent_key}"
      end
      if target.delegation_parent && target.delegation_parent.fetch("agent_key", nil) != actor.agent_key
        raise DelegationStore::Error, "Only the recorded parent can prompt a delegated child"
      end
      parent
    end

    def ensure_prompt_delegation_unlocked!(target, agents, actor:, parent_server_id:)
      return unless actor&.parent?

      relation = @delegation_coordinator.delegation_store.relation_for_child(target.key)
      if relation
        unless relation.dig("parent", "agent_key") == actor.agent_key
          raise DelegationStore::Error, "Only the recorded parent can prompt a delegated child"
        end
      else
        @delegation_coordinator.attach!(
          agents:, child: target, parent_key: actor.agent_key, parent_server_id:
        )
      end
    end

    def validate_archived_prompt_actor_unlocked!(agent, active_agents, actor:)
      return unless actor&.parent?

      parent_key = agent.delegation_parent&.fetch("agent_key", nil)
      unless parent_key == actor.agent_key
        raise DelegationStore::Error, "Parent is not authorized for archived agent: #{agent.key}"
      end
      parent = active_agents.find { |candidate| candidate.key == actor.agent_key }
      unless parent && HQ::Visibility.agent_visible?(parent, @projects)
        raise DelegationStore::Error, "Unknown parent agent: #{actor.agent_key}"
      end
      @delegation_coordinator.delegation_store.validate_agent_prompt!(
        source_key: actor.agent_key, target_key: agent.key
      )
    end

    def record_archived_prompt_unlocked!(key, prompt:, attachments:, actor:, event_id:, metadata:, active_agents:)
      record = AgentArchiveStore.new.find(key)
      raise ArgumentError, "Unknown agent: #{key}" unless record

      agent = record.agent
      validate_archived_prompt_actor_unlocked!(agent, active_agents, actor:)
      memory = AgentMemory.new(agent)
      user_added = memory.append_user_message!(
        prompt, attachments:, metadata:, event_id:
      )
      abort_added = memory.append_assistant_message!(
        ManagedAgent::ARCHIVE_ABORT_MESSAGE,
        metadata: { "archive_aborted_arrival" => true, "event_id" => event_id },
        event_id: "#{event_id}:archive-abort"
      )
      if user_added || abort_added
        AgentArchiveStore.new.save(record)
      end
      { status: :archived, agent:, entry: nil, replayed: !user_added && !abort_added }
    end

    def prompt_replay_unlocked(target, event_id, fingerprint: nil)
      id = event_id.to_s
      return nil if id.empty?

      if fingerprint && (receipt = target.prompt_receipts[id])
        raise ArgumentError, "Message request ID belongs to a different message" unless receipt["fingerprint"] == fingerprint
        return { status: :rejected, agent: target, replayed: true, receipt_metadata: receipt } if receipt["rejected"]
        entry = target.prompt_queue.find { |candidate| candidate.dig("message_metadata", "prompt_arrival_event_id") == id }
        return { status: entry ? :queued : :accepted, agent: target, entry:, replayed: true, receipt_metadata: receipt }
      end
      entries = fingerprint ? target.prompt_queue : target.queued_prompts
      entry = entries.find { |candidate| candidate.dig("message_metadata", "prompt_arrival_event_id") == id }
      recorded = nil
      metadata = entry&.fetch("message_metadata", nil)
      if !entry && fingerprint
        # Queue reads move entries into durable batches, not individual message events.
        delivered = Array(target.queue_work["batches"]).flat_map { |batch| Array(batch["entries"]) }
                         .find { |candidate| candidate.dig("message_metadata", "prompt_arrival_event_id") == id }
        metadata = delivered&.fetch("message_metadata", nil)
      end
      unless entry || metadata
        recorded = AgentMemory.new(target).events.find { |event| event["event_id"].to_s == id }
        metadata = recorded&.fetch("metadata", nil)
      end
      return nil unless entry || metadata || recorded

      receipt = metadata&.fetch("prompt_receipt", nil)
      if fingerprint && receipt&.fetch("fingerprint", nil) != fingerprint
        raise ArgumentError, "Message request ID belongs to a different message"
      end
      { status: entry ? :queued : :accepted, agent: target, entry:, replayed: true, receipt_metadata: receipt }
    end

    def prompt_delay_seconds!(delay)
      seconds = begin
        Float(delay)
      rescue ArgumentError, TypeError
        raise ArgumentError, "Delay must be a non-negative number"
      end
      raise ArgumentError, "Delay must be zero or greater" if seconds.negative?

      seconds
    end

    def materialize_sleep_recovery!(agent, delay: 60, now: Time.now)
      run = agent.last_run
      metadata = run&.metadata
      return false unless metadata.is_a?(Hash) && metadata["sleep_recovery_pending"] == true

      incident = metadata["sleep_circuit_breaker_incident"]
      return false unless incident.is_a?(Hash) && !incident["id"].to_s.empty?

      stamp = @delegation_coordinator.ownership_stamp(agent.key)
      expected_generation = incident["ownership_generation"]
      if !expected_generation.nil? && stamp&.fetch("generation", nil) != expected_generation
        metadata["sleep_recovery_pending"] = false
        metadata["sleep_recovery_cancelled"] = "ownership_generation_changed"
        return true
      end

      incident_id = incident.fetch("id")
      accepted_at = now
      command = "tycho agent send #{Shellwords.escape(agent.key)} \"<continuation>\" --delay 60"
      prompt = "This session was abruptly stopped by Tycho's sleep circuit breaker. " \
               "Continue without blocking waits. Schedule future work with `#{command}` instead of sleeping."
      agent.enqueue_prompt!(
        id: "sleep-recovery:#{incident_id}",
        prompt:,
        accepted_at:,
        not_before: accepted_at + delay,
        authority: stamp,
        source: "sleep_circuit_breaker_recovery",
        message_metadata: {
          "sleep_recovery_for_incident_id" => incident_id,
          "sleep_recovery_ownership_generation" => expected_generation,
          "sleep_recovery_observed_at" => incident["observed_at"],
          "sleep_recovery_threshold" => incident["threshold"],
          "sleep_recovery_blocking_call_count" => incident["blocking_call_count"]
        }.compact
      )
      metadata["sleep_recovery_pending"] = false
      metadata["sleep_recovery_scheduled_at"] = accepted_at.utc.iso8601(6)
      true
    end

    def persist_created_delegation!(agents, child, delegation)
      parent_key = delegation.fetch(:parent_key).to_s
      parent = agents.find { |agent| agent.key == parent_key }
      raise DelegationStore::Error, "Unknown parent agent: #{parent_key}" unless parent

      paths = [AGENTS_FILE, DELEGATIONS_FILE, child.memory_path, parent.memory_path]
      FileTransaction.run(paths) do
        relation, = @delegation_coordinator.attach!(
          agents:, child:, parent_key:, parent_server_id: delegation[:parent_server_id], created_agent: true
        )
        child.associate_parent!(relation.fetch("parent"))
        @delegation_coordinator.accept_prompt_from!(child:, actor: delegation[:actor]) if delegation[:actor]
        agents.unshift(child)
        save_unlocked(agents)
      end
      child
    end

    def find_agent_in!(agents, key)
      agents.find { |agent| agent.key == key.to_s } || raise(ArgumentError, "Unknown agent: #{key}")
    end

    def dispatch_prompt_queues!(agents, schedule_states: ScheduleStore.new.load)
      changed = false
      agents.each do |agent|
        next unless prompt_queue_dispatchable?(agent, schedule_states)

        changed = dispatch_prompt_queue!(agent, agents) || changed
      end
      changed
    end

    def prompt_queue_dispatchable?(agent, schedule_states)
      assert_project_not_deleting!(agent.project_key)
      return false unless agent.prompt_queue_dispatchable?

      schedule = schedule_states[agent.schedule_key.to_s] if agent.scheduled?
      !schedule || schedule.scheduled? || schedule.stopped?
    rescue ArgumentError
      false
    end

    def dispatch_prompt_queue!(agent, agents)
      claim = agent.claim_pending_prompts!
      return false unless claim

      # Persist the claim before preparing or launching so another Tycho
      # process can never claim the same accepted entries.
      save_unlocked(agents)
      if agent.prepare_prompt_queue_claim!(record_read: false)
        save_unlocked(agents)
      end

      baseline = claim["baseline_run_count"].to_i
      run_metadata = {
        "prompt_queue_claim_id" => claim["id"],
        "prompt_queue_entry_ids" => Array(claim["entries"]).map { |entry| entry["id"].to_s }
      }
      accepted = begin
        # The newest entry supplies both batch ownership and the action origin.
        newest = Array(claim["entries"]).last
        stamp = newest&.fetch("authority", nil)
        origin = newest&.dig("message_metadata", "delegated_action_origin")
        start_target!(agent, agents, run_metadata:, delegation_stamp: stamp, delegated_action_origin: origin)
      rescue StandardError => e
        agent.fail_prompt_queue_dispatch!(dispatch_failure_message(e.message))
        save_unlocked(agents)
        return true
      end

      agent.mark_last_run_prompt_queue_claim!(claim["id"]) if agent.run_count > baseline

      if accepted && agent.run_count > baseline
        mark_claim_reports_resumed!(claim)
        agent.complete_prompt_queue_claim!
      else
        detail = agent.last_summary.to_s.strip
        agent.fail_prompt_queue_dispatch!(dispatch_failure_message(detail))
      end
      save_unlocked(agents)
      true
    end

    def dispatch_failure_message(detail)
      suffix = detail.to_s.strip
      suffix = "The agent run was not accepted." if suffix.empty?
      "Queued work was retained. Fix the start failure, then choose Retry queue. #{suffix}"
    end

    def mark_claim_reports_resumed!(claim)
      Array(claim["entries"]).each do |entry|
        reports = Array(entry.dig("message_metadata", "delegation_reports"))
        reports = [entry.dig("message_metadata", "delegation_report")] if reports.empty?
        reports.each do |report|
          report_id = report&.fetch("id", nil)
          @delegation_coordinator.mark_report_resumed!(report_id, now: Time.now) if report_id
        end
      end
    end

    def include_pending_queue_work_with_user_input!(target)
      result = target.include_pending_queue_work_with_user_input!
      mark_claim_reports_resumed!("entries" => result[:entries]) if result && !result[:idempotent]
      result
    end

    # Yields one active agent under the store lock for memory-journal changes.
    # The yielded agent is not saved. Read only the primary file: a backup may
    # contain archived records. Apply the retired ledger even to primary records.
    def with_stored_agent(key)
      with_exclusive_lock do
        record = RequestTiming.measure("record_read") do
          records = File.exist?(AGENTS_FILE) ? JSON.parse(File.read(AGENTS_FILE)) : []
          raise IOError, "Invalid agent store" unless records.is_a?(Array) && records.all? { |candidate| candidate.is_a?(Hash) }

          @recovery.without_retired(records).find { |candidate| candidate["key"] == key.to_s }
        end
        raise ArgumentError, "Unknown agent: #{key}" unless record

        yield attach_usage_metrics_store(ManagedAgent.from_hash(record))
      end
    rescue JSON::ParserError => e
      raise IOError, "Invalid agent store: #{e.class}"
    end

    def with_exclusive_lock(recover: true)
      FileUtils.mkdir_p(File.dirname(AGENTS_FILE))
      File.open("#{AGENTS_FILE}.lock", File::RDWR | File::CREAT, 0o600) do |file|
        RequestTiming.measure("store_lock_wait") { file.flock(File::LOCK_EX) }
        held_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        QueueStore.new.recover! if recover
        yield
      ensure
        if held_at
          RequestTiming.current&.record("store_lock_hold", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - held_at) * 1000)
        end
        file.flock(File::LOCK_UN)
      end
    end

    def remove_failed_archive(destination)
      return unless File.directory?(destination)

      Dir.children(destination).each { |name| FileUtils.rm_f(File.join(destination, name)) }
      Dir.rmdir(destination)
    rescue StandardError => e
      HQ.logger.error("AgentStore") { "Failed to clean rolled-back archive #{destination}: #{e.message}" }
    end

    def attach_usage_metrics_store(agent)
      agent.usage_metrics_store = @usage_metrics_store
      agent
    end

    def schedule_keys_by_agent(schedule_states = ScheduleStore.new.load)
      schedule_states.each_with_object({}) do |(schedule_key, state), result|
        agent_key = state.last_target_key.to_s
        result[agent_key] = schedule_key unless agent_key.empty?
      end
    end

    # Pick the palette slot least represented among existing agents. Ties broken
    # by lowest index so the first N agents fill 0..N-1 deterministically.
    def next_color_index(agents)
      counts = Array.new(PALETTE_SIZE, 0)
      agents.each do |agent|
        next unless agent.color_index.is_a?(Integer)

        slot = agent.color_index % PALETTE_SIZE
        counts[slot] += 1
      end
      counts.each_with_index.min_by { |count, index| [count, index] }.last
    end

    def backfill_color_indexes!(agents)
      missing = agents.reject { |agent| agent.color_index.is_a?(Integer) }
      return false if missing.empty?

      assigned = agents.select { |agent| agent.color_index.is_a?(Integer) }
      missing.each do |agent|
        agent.color_index = next_color_index(assigned)
        assigned << agent
      end
      true
    end

    def backfill_delegation_parents!(agents)
      changed = false
      agents.each do |agent|
        relation = @delegation_coordinator.delegation_store.relation_for_child(agent.key)
        next unless relation
        next if agent.delegation_parent

        agent.associate_parent!(relation.fetch("parent"))
        changed = true
      end
      changed
    end

    def running_for_poll_event?(agent)
      agent.status == "running" || (!!agent.pid && agent.last_run&.status == "running")
    end

    def next_suffix(project_key, agents)
      prefixes = agents.filter_map do |agent|
        match = agent.key.match(/^#{Regexp.escape(project_key)}-agent-(\d+)$/)
        match[1].to_i if match
      end
      project_count = agents.count { |agent| agent.project_key == project_key }
      [prefixes.max || 0, project_count].max + 1
    end

    def next_agent_key(project_key, agents, now: Time.now)
      timestamp = now.utc.strftime("%Y%m%d-%H%M%S-%6N")
      base = "#{project_key}-agent-#{timestamp}"
      existing_keys = agents.map(&:key)
      return base unless existing_keys.include?(base)

      loop do
        candidate = "#{base}-#{SecureRandom.hex(3)}"
        return candidate unless existing_keys.include?(candidate)
      end
    end

    def scheduled_agent_name(project, schedule_key:, name:)
      label = name.to_s.strip
      label.empty? ? "#{project.name} #{schedule_key}" : ManagedAgent.display_name_for(label, scheduled: true)
    end

    def scheduled_system_prompt(schedule_key:, name:, system_message: nil)
      self.class.schedule_system_prompt(schedule_key:, name:, system_message:)
    end

    def template_for(project, template_key)
      templates = project.agent_templates
      templates.find { |template| template.key == template_key } || begin
        requested = template_key.to_s.empty? ? "no template key" : template_key.inspect
        available = templates.map(&:key).join(", ")
        warn("[AgentStore] project #{project.key}: requested #{requested} not found " \
             "(available: #{available}); falling back to #{templates.first&.key.inspect}")
        templates.first
      end
    end

    def backfill_project_context_prompt!(agent)
      project = project_for(agent.project_key)
      return false unless project

      ensure_project_context_prompt!(agent, project)
    end

    def seed_memory_system_prompts!(agent, project, prompt)
      created_at = agent.created_at || Time.now
      memory = HQ::AgentMemory.new(agent)
      return if memory.exists?

      project_context = project_context_prompt(project)
      memory.append_system_prompt!(project_context, created_at:, prompt_role: "project_context")
      memory.append_system_prompt!(prompt.to_s, created_at:, prompt_role: "base") unless prompt.to_s.strip.empty?
    rescue StandardError
      nil
    end

    def system_messages_for(project, prompt)
      created_at = Time.now
      [
        ManagedAgent::AgentMessage.new(role: "system", content: project_context_prompt(project), created_at:),
        ManagedAgent::AgentMessage.new(role: "system", content: prompt.to_s, created_at:)
      ].reject { |message| message.content.to_s.strip.empty? }
    end

    def project_context_prompt(project)
      lines = [
        "Project:",
        "- Key: #{project.key}",
        "- Name: #{project.name}",
        "- Path: #{project.path}"
      ]
      lines.join("\n")
    end

    def project_for(project_key)
      @projects.find { |project| project.key == project_key }
    end
  end
end

require_relative "inquiry_receipts"
