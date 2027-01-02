# frozen_string_literal: true

require "digest"
require "json"
require "securerandom"
require "time"
require_relative "agent_reads"
require_relative "agent_ledger"
require_relative "harness_registry"
require_relative "harness_adapters"
require_relative "attachments"
require_relative "message_attachments"
require_relative "persistence"
require_relative "local_state"
require_relative "state_logs"
require_relative "process_group"
require_relative "agent_run_platform"

require_relative "project_defaults"
require_relative "project_catalog"
require_relative "response_style"
require_relative "managed_prompts"
require_relative "agent_hooks"
require_relative "skills"
require_relative "agent_run_history"
require_relative "agent_run_metrics"
require_relative "agent_context"
require_relative "scheduled_context_agent"
require_relative "agent_inquiries"
require_relative "inquiry_attachments"
require_relative "prompt_queue"
require_relative "prompt_queue_actions"
require_relative "prompt_queue_batches"
require_relative "agent_lifecycle"
require_relative "agent_delegation"
require_relative "provider_run_events"
require_relative "provider_context"
require_relative "provider_result_validation"
require_relative "provider_wait_circuit"
require_relative "result_schema"
require_relative "memory_handoff"
require_relative "worker_continuation"

class TnextAgentRuns
  include TnextAgentRunHistory
  include TnextAgentRunMetrics
  include TnextAgentContext
  include TnextScheduledContextAgent
  include TnextAgentInquiries
  include TnextInquiryAttachments
  include TnextPromptQueue
  include TnextMessageAttachments
  include TnextPromptQueueActions
  include TnextPromptQueueBatches
  include TnextAgentLifecycle
  include TnextAgentDelegation
  include TnextProviderRunEvents
  include TnextProviderResultValidation
  include TnextProviderCircuitRecovery
  KEY = /\A[a-z0-9][a-z0-9-]{0,47}-agent-[0-9a-f]{24}\z/
  REQUEST_ID = /\A(?:client-[a-z0-9-]{1,100}|[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12})\z/i
  MAX_PROMPT = 128 * 1024
  MAX_RESULT = 64 * 1024
  MAX_EVENT = 512 * 1024

  class RequestError < StandardError
    attr_reader :status, :rejected, :details

    def initialize(status, message, rejected = false, details = nil)
      super(message)
      @status = status
      @rejected = rejected
      @details = details
    end
  end
  class Busy < RequestError; end
  class ScheduleSkip < RequestError
    attr_reader :reason, :operator_status, :summary, :input_count

    def initialize(reason, operator_status = nil, summary = nil, input_count = nil)
      @reason, @operator_status, @summary, @input_count = reason, operator_status, summary, input_count
      super(409, "Schedule did not start: skipped")
    end
  end

  attr_reader :harnesses, :result_schema, :logs, :hooks

  def initialize(state_dir, codex_path, worker_command)
    raise ArgumentError, "Agent runs require an existing private state directory" unless directory_available?(state_dir)

    @state = TnextLocalState.new(state_dir)
    @prompts = TnextManagedPrompts.new(@state)
    @hooks = TnextAgentHooks.new(state_dir)
    @logs = TnextStateLogs.new(state_dir)
    @catalog_path = File.join(state_dir, "catalog.json")
    @response_style = TnextResponseStyle.new(state_dir)
    @root = File.join(File.expand_path(state_dir), "agent-runs")
    @reads = TnextAgentReads.new(state_dir)
    @harnesses = TnextHarnessRegistry.new(state_dir, codex_path)
    @result_schema = TnextResultSchema.new(state_dir)
    @attachments = TnextAttachments.new(state_dir)
    @worker_command = worker_command
    @recovery_holds = {}
    make_directory(@root)
  end

  def self.handles?(method, path)
    return %w[GET POST].include?(method) if path == "/agents" || path == "/agents/"

    parts = path.split("/")
    return false unless parts[1] == "agents"

    return method == "GET" && parts.length == 3 if parts[2] == "archived"
    return true if TnextAgentLifecycle.lifecycle_route?(method, parts)
    return false if parts[2] == "archive"

    if parts[3] == "prompt-queue"
      action = parts[4]
      return method == "GET" if parts.length == 4 || (parts.length == 5 && action == "notice")
      return false unless parts.length == 5
      return %w[process remove retry discard read resume].include?(action) if method == "POST"

      return %w[PUT PATCH DELETE].include?(method) && action.match?(QUEUE_ENTRY_ID)
    end
    if parts[3] == "message-receipts"
      return method == "GET" && parts.length == 5 && parts[4].match?(REQUEST_ID)
    end
    if parts[3] == "queue-work"
      return method == "POST" && parts.length == 6 && parts[4].match?(QUEUE_ENTRY_ID) && parts[5] == "complete"
    end

    if method == "GET" && parts[3] == "conversation" && parts[4] == "blocks"
      return parts.length == 6 && parts[5].match?(/\A[0-9]{1,9}\z/)
    end
    return parts.length == 3 || (parts.length == 4 && parts[3] == "conversation") if method == "GET"

    return false unless method == "POST"

    return %w[acknowledge dismiss].include?(parts[4]) if parts.length == 5 && parts[3] == "context-pressure"
    return %w[retry clear].include?(parts[4]) if parts.length == 5 && parts[3] == "context-replacement-recovery"

    TnextAgentInquiries::ROUTE.match?(path) || (parts.length == 4 && %w[start stop messages prompt].include?(parts[3]))
  end

  # The transport authenticates and parses the request before it calls this method.
  def dispatch(method, path, body, projects, query, schedules = nil)
    if method == "POST" && path.end_with?("/clone") && body.is_a?(Hash) &&
        (body.key?("context_handoff") || body["replace_schedule_target"] == true) &&
        (body.key?("archive_unresolved_inquiry") || body.key?("expected_work_token"))
      raise RequestError.new(409, "Confirmation applies only to Clone and archive.")
    end
    return nil unless TnextAgentRuns.handles?(method, path)

    parts = path.split("/")
    if method == "POST" && parts.length == 4 && parts[3] == "clone" && body.is_a?(Hash) &&
        (body.key?("context_handoff") || body["replace_schedule_target"] == true)
      source = accessible_record!(parts[2], projects)
      if body["replace_schedule_target"] == true && schedules
        return [201, schedules.replace_scheduled_context(source, body, projects)]
      end
      if schedules && body["archive_source"] == true
        schedules.require_context_archive_safe(source["key"])
      end
      if schedules && (body["context_handoff"] == true || body["archive_source"] == true)
        schedule = schedules.schedule_for_agent(source["key"], source["project_key"])
      end
      if schedule && body["archive_source"] == true
        raise RequestError.new(409, "A schedule target replacement requires the expected schedule key.")
      end
      return [201, with_lifecycle_lock { clone_context(source, body, projects, schedule && schedule["key"]) }]
    end
    if TnextAgentLifecycle.lifecycle_route?(method, parts)
      return lifecycle_request(method, parts, body, projects, schedules)
    end

    if parts.length == 2 || parts[2] == "archived"
      return [201, { "agent" => agent_with_links(with_lifecycle_lock { create(body, projects) }, projects) }] if method == "POST"

      if parts[2] == "archived" && !query.empty?
        return [200, archive_page(projects, query)]
      end
      return [200, { "agents" => catalog_agents(projects, parts[2] == "archived") }]
    end

    key = parts[2]
    access = method == "GET" || parts[3] == "stop" ? :read : :write
    record = accessible_record!(key, projects, access)

    if %w[prompt-queue queue-work].include?(parts[3])
      return [200, queue_request(record, method, parts[3..-1], body)]
    end
    if method == "POST"
      if %w[context-pressure context-replacement-recovery].include?(parts[3]) && !body.is_a?(Hash)
        raise RequestError.new(400, "Expected a JSON object")
      end
      return [200, set_context_pressure(key, parts[4], body, projects)] if parts[3] == "context-pressure"
      return [200, recover_context(key, parts[4], projects)] if parts[3] == "context-replacement-recovery"
      if parts[3] == "inquiries"
        return with_lifecycle_lock do
          result = change_inquiry(key, parts[4], parts[5], body, projects)
          prune_delegated_queue(read_record(key).dig("delegation_edge", "parent_key"))
          result
        end
      end

      if %w[messages prompt].include?(parts[3])
        receipt = with_lifecycle_lock do
          value = accept_message(key, body, "user", "", nil, projects)
          prune_delegated_queue(read_record(key).dig("delegation_edge", "parent_key"))
          value
        end
        return [receipt["queued"] ? 202 : 200, receipt]
      end
      result = with_lifecycle_lock do
        value = change_run(key, parts[3], body, projects)
        prune_delegated_queue(read_record(key).dig("delegation_edge", "parent_key"))
        value
      end
      return [200, result]
    end

    return [200, read_message_receipt(record, parts[4])] if parts[3] == "message-receipts"
    record = reconcile(record)
    if parts[3] == "conversation"
      if parts[4] == "blocks"
        block = run_blocks(record, projects)[parts[5].to_i]
        return block ? [200, { "block" => block }] : [404, { "error" => "Conversation block not found." }]
      end
      return [200, conversation(record, query, projects)]
    end

    children = @state.catalog_children([record["key"]], status: true)
    [200, { "agent" => agent_with_links(record, projects, children, live_run_events(record), references: :status) }]
  rescue RequestError => error
    payload = { "error" => error.message }
    payload["details"] = error.details if error.details
    payload["details"] = { "creation_rejected" => true } if error.rejected
    [error.status, payload]
  rescue JSON::ParserError, SystemCallError, IOError
    [503, { "error" => "Could not read or save agent runs. Try again." }]
  end

  def saved_agent?(key)
    key.is_a?(String) && @state.agent_exists?(key)
  end

  def catalog_agents(projects, archived = false)
    visible_keys = projects.to_h { |project| [project["key"], true] }
    selected = @state.catalog_records(archived).select do |record|
      visible_keys[record["project_key"]] && !record["clone_pending"] && !record["project_hidden_at_archive"]
    end
    selected.sort_by! { |agent| [agent["created_at"].to_s, agent["key"]] }
    catalog_links(selected.reverse, projects)
  end

  def archive_revision
    @state.revisions(["archive"]).first.to_i
  end

  def archive_page(projects, query)
    size = query.fetch("per_page", TnextAgentLedger::PAGE_SIZE).to_i.clamp(1, TnextAgentLedger::PAGE_SIZE)
    page = [query["page"].to_i, 1].max
    offset = (page - 1) * size
    keys, total, more = @state.archive_keys(projects, query, size, offset, include_total: query["include_total"] != "false")
    visible = projects.to_h { |project| [project["key"], true] }
    agents = keys.filter_map do |key|
      record = read_record(key)
      record if record && record["archived"] && visible[record["project_key"]] &&
                !record["clone_pending"] && !record["project_hidden_at_archive"]
    end
    { "agents" => catalog_links(agents, projects),
      "pagination" => { "page" => page, "per_page" => size, "total" => total,
                        "next_page" => more ? page + 1 : nil }.compact }
  end

  def catalog_links(selected, projects)
    # A child can be archived, hidden or on another page. Load only the
    # direct links of the selected parents, regardless of their state.
    children = @state.catalog_children(selected.map { |record| record["key"] })
    selected.map { |record| agent_with_links(reconcile(record), projects, children, references: :catalog) }
  end
  private :catalog_links

  def stored_run_count
    records.sum { |record| record["run_count"].to_i }
  rescue JSON::ParserError, SystemCallError, IOError
    nil
  end

  def project_visibility_activity
    records.reject { |record| record["clone_pending"] }.map do |saved|
      record = reconcile(saved)
      phase = record["phase"]
      unread = operator_unread?(record)
      { "key" => record["key"], "project_key" => record["project_key"], "archived" => record["archived"],
        "running" => ACTIVE_PHASES.include?(phase), "unread" => unread }
    end
  end

  # Successful Second Brain handoffs across visible projects, active or archived.
  def memory_handoffs(projects)
    visible_keys = projects.to_h { |project| [project["key"], true] }
    # Filter first. Spinel types an early `next []` in flat_map as an integer array.
    visible = records.select do |saved|
      visible_keys[saved["project_key"]] && !saved["clone_pending"] && !saved["project_hidden_at_archive"]
    end
    runs = visible.flat_map do |saved|
      record = reconcile(saved)
      all_runs(record).filter_map do |run|
        handoff = TnextMemoryHandoff.normalize(run.dig("result_details", "memory_handoff"))
        run_id = run["current_run_id"].to_s
        next unless !run_id.empty? && run["finished_at"] && run["result"] == "success" && handoff

        { "run_id" => run_id, "finished_at" => run["finished_at"], "status" => run["result"],
          "project_key" => record["project_key"], "metadata" => { "memory_handoff" => handoff } }
      end
    end
    { "projects" => projects.to_h { |project| [project["key"], project["group"]] },
      "runs" => runs.sort_by { |run| [run["finished_at"], run["run_id"]] } }
  end

  def project_deletion_agents(project_key)
    with_lifecycle_lock do
      records.select { |record| record["project_key"] == project_key }.map { |record| record.fetch("key") }
    end
  end

  def purge_project_agent(project_key, key)
    raise IOError unless key.match?(KEY)

    with_state(key) do |record|
      next unless record
      raise IOError unless record["project_key"] == project_key && record["archived"] == true && !ACTIVE_PHASES.include?(record["phase"])

      paths = [run_file(key, ""), @attachments.project_agent_uploads(key)]
      paths.each { |path| yield path }
      all_runs(record).each { |run| @reads.remove(key, run["current_run_id"]) }
      @state.delete("focus", key)
      @logs.remove_agent(key)
      @state.delete_agent(key)
    end
  end

  def notification_targets(projects)
    visible = projects.to_h { |project| [project["key"], true] }
    records.select { |record| visible[record["project_key"]] && !record["project_hidden_at_archive"] }.map do |record|
      # Notifications need state and identity, not file indexes or context previews.
      queue = queue_projection(record)
      failure = if queue["dispatch_error"] && !parent_owned_run?(record)
                  queue.fetch("queue_work").slice("id", "unresolved_entry_ids").merge(
                    "message" => queue["dispatch_error"]["message"], "run_id" => record["current_run_id"],
                    "failed_at" => record["finished_at"])
                end
      record.slice("key", "name", "project_key", "summary", "run_count", "current_run_id").merge(
        "session_id" => agent_session(record), "status" => agent_status(record), "unread" => operator_unread?(record),
        "sessions" => all_runs(record).map { |run| run["session_id"] }.compact.uniq,
        "harness" => record["agent"], "target_state" => record["archived"] == true ? "archived" : "active",
        "queue_failure" => failure
      )
    end
  end

  def notification_unread_count(projects)
    visible = projects.to_h { |project| [project["key"], true] }
    records.count do |record|
      visible[record["project_key"]] && !record["archived"] && operator_unread?(record)
    end
  end

  def acknowledge(key, run_id, projects)
    record = read_record(key)
    unless agent_project(record, projects, :write)
      return [404, { "error" => "Unknown agent: #{key}" }]
    end
    unless run_id.is_a?(String) && !run_id.empty?
      return [400, { "error" => "Specify the run you read." }]
    end
    unless record["phase"] == "finished" && record["current_run_id"] == run_id
      return [409, { "error" => "The selected run has changed." }]
    end

    @reads.acknowledge(key, run_id) unless record["archived"] || record["archive_requested_at"]
    [200, { "agent" => agent_with_links(record, projects) }]
  rescue JSON::ParserError, SystemCallError, IOError
    [503, { "error" => "Could not save the read acknowledgement. Try again." }]
  end

  def skill_workspace(key, projects)
    record = read_record(key)
    unless agent_project(record, projects)
      return [404, { "error" => "Agent not found." }]
    end

    [200, [record["workspace"], record["agent"]]]
  rescue JSON::ParserError, SystemCallError, IOError
    [503, { "error" => "Could not read the selected workspace." }]
  end

  # Use one reconciled record for the fragment so completion cannot split across
  # separate agent and conversation reads.
  def result_view_data(key, projects, hidden_access = nil)
    record = read_record(key)
    project = agent_project(record, projects, hidden_access)
    return [404, { "error" => "Agent not found." }] unless project

    record = reconcile(record)
    events = live_run_events(record)
    snapshot = records
    agent = agent_with_links(record, projects, snapshot, events)
    agent["template_name"] = TnextProjectDefaults.template(project, record["template_key"])&.fetch("name")
    agent["inquiry_fields_by_id"] = {}
    all_runs(record).each do |run|
      inquiry = run["inquiry"]
      agent["inquiry_fields_by_id"][inquiry["id"]] = inquiry["fields"] if inquiry.is_a?(Hash) && inquiry["id"]
    end
    @attachments.add_file_sizes(agent["attachments"], record["workspace"])
    [200, [agent, run_blocks(record, projects, events, snapshot), project["name"] || project["key"]]]
  rescue JSON::ParserError, SystemCallError, IOError
    [503, { "error" => "Could not read agent results. Try again." }]
  end

  def agent_status(record, inquiry = active_inquiry(record), pending = nil)
    return "running" if ACTIVE_PHASES.include?(record["phase"].to_s)
    return "idle" if record["phase"] == "idle"
    return "succeeded" if %w[success no_action_needed].include?(record["result"])
    return "awaiting-input" if inquiry && !inquiry["dismissed"]
    return "inquiry-dismissed" if inquiry
    pending = pending_inquiry_answer(record) if pending.nil?
    return "awaiting-input" if pending

    record["result"].to_s
  end

  def attachment_data(id, projects, key = nil)
    return nil unless id.match?(/\A[0-9a-f]{32}\z/)

    candidates = key ? [read_record(key)].compact : records
    candidates.each do |record|
      project = project_for(projects, record["project_key"])
      next unless attachment_project?(record, project)

      items = @attachments.index(record, all_runs(record))
      item = items.find { |entry| entry["id"] == id }
      return [item, record, project, items] if item
    end
    nil
  end

  def attachment_navigation(key, projects)
    record = read_record(key)
    project = record && project_for(projects, record["project_key"])
    return nil unless record && attachment_project?(record, project)

    [record, @attachments.index(record, all_runs(record))]
  end

  attr_reader :attachments

  def remove_attachment(id, projects)
    target = attachment_data(id, projects)
    return [404, { "error" => "Attachment not found." }] unless target

    owner = target[1]["key"]
    cleanup = nil
    response = with_state(owner) do |record|
      project = record && project_for(projects, record["project_key"])
      if !record || !attachment_project?(record, project)
        return [404, { "error" => "Attachment not found." }]
      end
      if record["archived"] || record["archive_requested_at"]
        return [403, { "error" => "Archived attachments are read-only." }]
      end

      item = @attachments.index(record, all_runs(record)).find { |entry| entry["id"] == id }
      return [404, { "error" => "Attachment not found." }] unless item

      cleanup = @attachments.remove(item)
      [200, { "deleted" => true, "attachment_id" => id, "agent_key" => owner }]
    end
    @attachments.finish_removal(cleanup) if cleanup
    response
  end

  def focus_document(key, projects, method, body, render:, intent:)
    record = read_record(key)
    access = method == "PUT" ? :write : :read
    return [404, { "error" => "Agent not found." }] unless agent_project(record, projects, access)

    store = TnextFocusStore.new(@state, key)
    operation = TnextFocusOperation.new(body) if intent
    if method == "PUT"
      focus = with_state(key) do |current|
        raise RequestError.new(404, "Agent not found.") unless current
        if current["archived"] || current["archive_requested_at"]
          raise RequestError.new(409, "Archived agent is read-only: #{key}")
        end

        replacement = operation ? operation.replacement(store.read) : body
        store.replace(replacement, public_agent(current)["attachments"])
      end
      return [503, { "error" => "Could not lock Focus. Try again." }] unless focus
    else
      focus = store.read
    end
    payload = if render
                TnextFocusViews.new(focus, public_agent(record), attachment_service: @attachments).payload
              else
                { "focus" => focus }
              end
    payload["target"] = operation.target if operation
    payload["chainable_check"] = true if operation&.chainable_check
    [200, payload]
  rescue RequestError => error
    [error.status, { "error" => error.message }]
  rescue TnextFocusStore::Conflict, TnextFocusOperation::Conflict => error
    [409, { "error" => error.message }]
  rescue TnextFocusStore::Invalid, TnextFocusOperation::Invalid => error
    [422, { "error" => error.message }]
  rescue JSON::ParserError, SystemCallError, IOError
    [503, { "error" => "Could not read or save Focus. Try again." }]
  end

  def schedule_turn(target, options, projects, request_id, prompt, system_message, interaction_boundary = nil, interaction_resume_at = nil)
    if target.to_s.empty?
      current = create(options.merge("client_request_id" => request_id, "start" => true,
                                     "prompt" => prompt), projects, system_message)
      accepted = all_runs(current).find { |run| run["run_request_id"] == request_id }
      return [public_agent(current), accepted.fetch("current_run_id")]
    end

    current = schedule_session(target, options["project_key"], 409)
    reconcile(current)
    run_id = nil
    current = with_state(target) do |record|
      require_writable_session(record)
      require_replacement_ready(record)
      if ACTIVE_PHASES.include?(record["phase"]) && !system_message
        raise ScheduleSkip.new("overlap")
      end
      if (status = schedule_operator_status(record))
        raise Busy.new(409, "Resolve the current result before starting a loop.") if system_message

        raise ScheduleSkip.new("awaiting_input", status, record["summary"], schedule_input_entries(record).length)
      end
      if interaction_boundary && interactive_schedule_turn?(record, interaction_boundary, interaction_resume_at)
        raise ScheduleSkip.new("interactive")
      end
      if system_message && (ACTIVE_PHASES.include?(record["phase"]) || queue_entries(record).any? { |entry| queue_visible?(entry) })
        raise Busy.new(409, "Wait for the session and its queue to finish before starting a loop.")
      end
      unless directory_available?(record["workspace"].to_s)
        raise RequestError.new(400, "The scheduled workspace is unavailable.")
      end
      agent = record["agent"] || TnextProjectDefaults::HARNESS
      ensure_executable(agent, harness_execution(agent))
      raise RequestError.new(400, "Enter a prompt within the size limit.") if prompt.empty? || prompt.bytesize > MAX_PROMPT

      begin_turn(record, prompt, request_id, nil, nil, system_message)
      run_id = record["current_run_id"]
      advance(record)
      record
    end
    [public_agent(reconcile(current)), run_id]
  end

  def schedule_inputs(key)
    return [] if key.empty?

    schedule_input_entries(read_record(key))
  end

  def schedule_operator_status(record)
    return "blocked" if record["result"] == "blocked"
    return "awaiting-input" if record["result"] == "input_required" && record["inquiry"] && !record["inquiry"]["dismissed"]

    nil
  end

  def schedule_input_entries(record)
    return [] unless record

    queue_entries(record).select { |entry| %w[user inquiry_answer].include?(entry["source"]) }
  end
  private :schedule_input_entries

  def interactive_schedule_turn?(record, boundary, resumed_at)
    inputs = schedule_input_entries(record).select { |entry| entry["source"] == "user" }
    if resumed_at
      return inputs.any? do |entry|
        (entry["first_run_id"] || entry["run_id"]) && entry["accepted_at"].to_s[0, 19] >= resumed_at[0, 19]
      end
    end

    run_ids = inputs.filter_map { |entry| entry["first_run_id"] || entry["run_id"] }
    all_runs(record).any? { |run| run["run_count"].to_i > boundary && run_ids.include?(run["current_run_id"]) }
  end
  private :interactive_schedule_turn?

  def scheduled_run(key, run_id)
    record = read_record(key.to_s)
    return nil unless record

    current = reconcile(record)
    all_runs(current).find { |run| run["current_run_id"] == run_id }
  end

  def schedule_receipt(target, request_id)
    record = if target.to_s.empty?
               records.find { |agent| agent["request_id"] == request_id }
             else
               read_record(target)
             end
    return nil unless record

    run = all_runs(record).find { |entry| entry["run_request_id"] == request_id }
    [public_agent(reconcile(record)), run["current_run_id"]] if run
  end

  def scheduled_queue_entry(key, schedule_key, request_id, entry_id)
    record = read_record(key)
    return nil unless record

    entry = find_scheduled_entry(record, schedule_key, request_id)
    if entry && entry["id"] == entry_id
      entry.slice("state", "first_run_id", "run_id")
    end
  end

  def scheduled_acceptance(key, schedule_key, request_id)
    record = read_record(key)
    return nil unless record

    entry = find_scheduled_entry(record, schedule_key, request_id)
    queue_message_receipt(record, entry, true) if entry
  end

  def acknowledge_schedule_result(key, project_key, schedule_key)
    return unless key.match?(KEY)

    with_state(key) do |record|
      next unless record && record["project_key"] == project_key && !record["archived"] && !record["archive_requested_at"]
      next if ACTIVE_PHASES.include?(record["phase"])

      entry = current_queue_entry(record)
      if entry && entry["source"] == "schedule" && entry["source_key"] == schedule_key &&
         !entry["accepted_queued"] && %w[failed stopped].include?(entry["state"])
        settle_queue_entry(record, entry, "completed")
        release_queue_hold(record)
        advance_queue(record)
      end
    end
  end

  def agent_for_schedule(key, projects)
    record = read_record(key.to_s)
    return nil unless record && project_for(projects, record["project_key"])

    public_agent(reconcile(record))
  end

  def validate_schedule_overrides(target, project, overrides)
    template = creation_template(project, "")
    unless target.empty?
      record = schedule_session(target, project["key"], 400)
      return unless overrides.key?("model") || overrides.key?("reasoning_effort")

      # An existing session keeps its own settings instead of inheriting project defaults.
      template = { "agent" => record["agent"] || TnextProjectDefaults::HARNESS }
    end
    agent, model, effort = creation_harness_settings(overrides, template)
    validate_model(model, agent)
    validated_harness(agent, effort)
  end

  def archived_schedule_target(key, project_key)
    record = read_record(key)
    return nil unless record && record["project_key"] == project_key && record["archived"]

    record
  end

  def schedule_session_count(key, project_key)
    record = read_record(key)
    return nil unless record && record["project_key"] == project_key && !record["archived"]

    record["run_count"].to_i
  end

  def schedule_target_busy?(key, project_key, schedule_key)
    record = read_record(key)
    return false unless record && record["project_key"] == project_key && !record["archived"]

    ACTIVE_PHASES.include?(record["phase"]) || queue_entries(record).any? do |entry|
      entry["source"] == "schedule" && entry["source_key"] == schedule_key && queue_visible?(entry)
    end
  end

  def with_idle_schedule_agent(key, project_key)
    record = read_record(key)
    if record && record["project_key"] == project_key
      reconcile(record)
      with_state(key) do |current|
        if ACTIVE_PHASES.include?(current["phase"])
          raise Busy.new(409, "The scheduled session is running. Stop it before archiving this schedule.")
        end
        yield
      end
    else
      yield
    end
  end

  def archive_schedule_agent(key, project_key, wait_for_queue = false)
    record = read_record(key.to_s)
    return false unless record && record["project_key"] == project_key

    with_state(key) do |current|
      unless current["archived"] || current["archive_requested_at"]
        if wait_for_queue && (current_inquiry(current) || !archive_pending_entries(current).empty?)
          raise Busy.new(409, "Resolve queued work and unanswered inquiries before refreshing this session.")
        end
        current["archive_requested_at"] = timestamp
        if ACTIVE_PHASES.include?(current["phase"]) && !current["stop_requested_at"]
          request_stop(current, "")
        else
          advance(current)
        end
      end
    end
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3.0
    loop do
      current = reconcile(read_record(key))
      break unless ACTIVE_PHASES.include?(current["phase"])

      if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        raise RequestError.new(409, "The scheduled session is still stopping. Try again.")
      end
      sleep 0.05
    end
    with_state(key) do |current|
      archive_record(current, nil) unless current["archived"]
    end
    true
  end

  def agent_recovery_holds
    @recovery_holds.values
  end

  def check_agent_recovery
    @recovery_holds = @state.agent_recovery_holds.to_h { |hold| [hold.fetch("agent_key"), hold] }
  end

  def launch_scheduled_run(key)
    record = read_record(key)
    launch(record) if record && record["phase"] == "pending"
  end

  # Call once before accepting HTTP requests when the server opens existing state.
  def resume_pending
    check_agent_recovery
    @attachments.recover_removals
    recover_lifecycle
    recover_worker_logs
    records.each { |record| launch(record) if record["phase"] == "pending" }
  end

  # The server entry point calls this in a separate process before opening HTTP.
  def work(key, run_id, inherited_fd = nil)
    return unless key.match?(KEY)

    unless TnextProcessGroup.windows?
      return unless Process.getpgrp == Process.pid

      # A caught signal resets on exec, so Codex still receives TERM. The
      # worker stays in its own group to keep the group ID reserved.
      Signal.trap("TERM") {}
    end
    claimed = nil
    completed = TnextAgentRunPlatform.with_worker_lock(run_file(key, "run.lock"), inherited_fd) do |lock|
      claimed = with_state(key) do |record|
        if record && record["phase"] == "pending" && record["current_run_id"] == run_id
          next if @state.agent_recovery_reason(record)

          # Commit the claim before starting the provider. A lost worker must never replay it.
          record["phase"] = "claimed"
          advance(record)
          record
        end
      end
      next unless claimed

      begin
        execute(claimed, lock)
      rescue StandardError => error
        warn "#{error.class}: #{error.message}"
        fail_turn(key)
      end
    end
    # Handlers can wait or submit a follow-up. They must not hold the provider's run lock.
    finalize_hooks(completed) if completed && completed["current_run_id"] == run_id && completed["finished_at"]
    @hooks.drain
  ensure
    @logs.capture(worker_log(key, run_id), finished: true) if claimed
  end

  def self.uncollected_worker_logs(state_dir)
    root = File.join(File.expand_path(state_dir), "agent-runs")
    logs = TnextStateLogs.new(state_dir)
    gaps = []
    each_worker_log(root) do |path, key, run_id|
      next unless File.lstat(path).file? && File.lstat(File.dirname(path)).directory?

      lock_path = File.join(root, key, "run.lock")
      lock = File.open(lock_path, "rb") if File.exist?(lock_path)
      next if lock && !lock.flock(File::LOCK_SH | File::LOCK_NB)

      offset = logs.offset(path)
      remaining = File.size(path) - offset
      next unless remaining.positive?

      gaps << { "agent_key" => key, "run_id" => run_id, "file" => path,
                "saved_offset" => offset, "remaining_bytes" => remaining }
    rescue Errno::ENOENT
      next
    ensure
      lock.close if lock
    end
    gaps
  end

  def self.each_worker_log(root)
    Dir.glob(File.join(root, "*", "*-worker.log")).each do |path|
      key = File.basename(File.dirname(path))
      run_id = File.basename(path).delete_suffix("-worker.log")
      next unless key.match?(KEY) && run_id.match?(REQUEST_ID)

      yield path, key, run_id
    end
  end

  private

  def recover_worker_logs
    self.class.each_worker_log(@root) do |path, key, run_id|
      TnextAgentRunPlatform.lock(run_file(key, "run.lock"), File::LOCK_EX | File::LOCK_NB) do
        record = read_record(key)
        if !record || record["current_run_id"] != run_id || !ACTIVE_PHASES.include?(record["phase"])
          @logs.capture(path, finished: true)
        end
      end
    rescue JSON::ParserError, SystemCallError, IOError
      next
    end
  end

  def schedule_session(key, project_key, status)
    record = read_record(key)
    unless record && record["project_key"] == project_key
      raise RequestError.new(status, "The scheduled session is unavailable for this project")
    end

    record
  end

  def find_scheduled_entry(record, schedule_key, request_id)
    queue_entries(record).find do |entry|
      entry["source"] == "schedule" && entry["source_key"] == schedule_key && entry["client_request_id"] == request_id
    end
  end

  def attachment_project?(record, project)
    project && !record["project_hidden_at_archive"] && record["workspace"] == File.expand_path(project["path"])
  end

  def create(body, projects, system_message = nil, context_options = nil)
    raise RequestError.new(400, "Expected a JSON object") unless body.is_a?(Hash)

    request_id = body["client_request_id"].to_s.strip
    if body.key?("client_request_id") && !request_id.match?(REQUEST_ID)
      raise RequestError.new(400, "Invalid creation request ID")
    end

    project = creation_project(body, projects)

    fingerprint_data = system_message ? [body.sort.to_h, system_message] : body.sort.to_h
    fingerprint_data = [fingerprint_data, context_options] if context_options
    fingerprint = request_id.empty? ? nil : Digest::SHA256.hexdigest(JSON.generate(fingerprint_data))
    existing = nil
    transaction = @state.begin_write
    begin
      existing = request_id.empty? ? nil : records.find { |entry| entry["request_id"] == request_id }
      record = if existing
        unless existing["fingerprint"] == fingerprint
          raise RequestError.new(409, "This creation request was already used with different options")
        end
        unless project_for(projects, existing["project_key"])
          raise RequestError.new(404, "Creation request is unavailable")
        end
        existing
      else
        parent = check_delegate_parent(nil, body, projects)
        record = build_saved_record(body, project, request_id, fingerprint, system_message, parent, context_options)
        save_record(record)
        record
      end
      @state.commit_write(transaction)
    ensure
      @state.finish_write(transaction)
    end
    unless existing
      event = context_options ? "agent.cloned" : "agent.created"
      fields = record.slice("name", "workspace", "template_key", "agent", "model", "reasoning_effort")
      fields["source_agent_key"] = context_options.first if context_options
      @hooks.publish(event, record, fields)
    end
    reconcile(record)
  end

  def creation_project(body, projects)
    key = body["project_key"].to_s
    project = project_for(projects, key)
    if %w[true yes on 1].include?(body["quick_agent"].to_s.downcase)
      if key.empty?
        saved = TnextProjectCatalog.quick_agent_default(TnextProjectCatalog.read_state(@catalog_path))
        eligible = projects.select { |entry| directory_available?(entry["path"].to_s) && File.readable?(entry["path"]) }
        project = project_for(eligible, saved) || eligible.first
      end
      unless project && directory_available?(project["path"].to_s) && File.readable?(project["path"])
        raise RequestError.new(400, "Choose a visible project with an available workspace")
      end
    elsif !project
      raise RequestError.new(404, "Unknown project: #{key}")
    end
    project
  end

  def build_saved_record(body, project, request_id, fingerprint, system_message, parent, context_options = nil)
    project_key = project["key"].to_s
    workspace = project["path"].to_s
    template = creation_template(project, body["template_key"].to_s.strip)

    prompt = body.fetch("prompt", template["prompt"]).to_s
    name = body["name"].to_s.strip
    sandbox = body["sandbox_mode"].to_s.strip
    sandbox = template["sandbox_mode"] if sandbox.empty?
    agent, model, effort = creation_harness_settings(body, template)
    start = %w[true yes on 1].include?(body["start"].to_s.downcase)
    style_mode, style = creation_style(body["response_style_mode"], template["response_style"])

    validate_creation(body, workspace, prompt, sandbox, model, effort, agent)
    execution = validated_harness(agent, effort)
    workspace = File.expand_path(workspace)
    ensure_executable(agent, execution, true) if start

    default_name = "#{project["name"] || project_key} #{template.fetch("name").downcase} agent" if name.empty?
    settings = {
      "template_key" => template.fetch("key"),
      "name" => default_name || name,
      "workspace" => workspace, "prompt" => prompt, "sandbox_mode" => sandbox,
      "response_style_mode" => style_mode, "response_style" => style,
      "agent" => agent, "model" => model.empty? ? nil : model, "reasoning_effort" => effort.empty? ? nil : effort
    }
    record = build_agent_record(settings, project, request_id, fingerprint, start)
    record["auto_name_default"] = default_name if default_name
    # A saved agent keeps this choice only until its first run starts.
    record["run_minimal"] = true if lifecycle_flag?(body["minimal"])
    if context_options
      record["context_options"] = context_options
      record["context_pending_at"] = record["created_at"] if context_options[1] || context_options[4]
      if context_options[4]
        record["context_schedule_prompt"] = system_message
        if start
          record["run_prompt"] = body["handoff_prompt"]
        else
          record["context_handoff_prompt"] = body["handoff_prompt"]
        end
      end
    end
    if system_message
      record["run_request_id"] = request_id
      record["run_system_message"] = system_message
    end
    if parent
      record["delegation_edge"] = new_delegation(parent, "agent_created", record.fetch("created_at"))
      record["delegation_creation_run_id"] = delegated_action_run(parent)
      if start
        record["run_delegation"] = delegated_run_stamp(record)
        record["delegation_start_run_id"] = record["delegation_creation_run_id"]
      end
    end
    record
  end

  def build_agent_record(settings, project, request_id, fingerprint, start)
    project_key = project.fetch("key")
    prefix = project_key.downcase.gsub(/[^a-z0-9-]/, "-").sub(/\A-+/, "")[0, 48]
    prefix = "project" if prefix.empty?
    key = "#{prefix}-agent-#{SecureRandom.hex(12)}"
    now = timestamp
    make_directory(File.join(@root, key)) if start
    settings.merge(
      "key" => key, "project_key" => project_key, "request_id" => request_id,
      "project_context" => { "name" => project["name"], "path" => settings["workspace"] },
      "fingerprint" => fingerprint, "phase" => start ? "pending" : "idle",
      "created_at" => now, "started_at" => start ? now : nil, "updated_at" => now,
      "run_count" => start ? 1 : 0, "current_run_id" => start ? SecureRandom.uuid : nil,
      "revision" => 1, "session_id" => nil, "pid" => nil, "finished_at" => nil, "last_exit_code" => nil,
      "summary" => start ? "Run in progress" : "No runs yet"
    )
  end

  def creation_style(mode, configured)
    value = TnextResponseStyle.normalize(configured)
    case mode.to_s.strip.downcase
    when "global" then ["global", nil]
    when "disabled" then ["disabled", false]
    when "template" then ["template", value]
    when "" then [value.nil? ? "global" : "template", value]
    else raise RequestError.new(400, "Unsupported response style mode", true)
    end
  end

  def validate_creation(body, workspace, prompt, sandbox, model, effort, agent, require_workspace = true)
    blank = prompt.strip.empty?
    if blank || prompt.bytesize > MAX_PROMPT
      reason = blank ? "Prompt is required" : "Prompt is too large"
      raise RequestError.new(400, reason, true)
    end
    if require_workspace && !directory_available?(workspace)
      raise RequestError.new(400, "Project workspace is unavailable", true)
    end
    requested_workspace = body["workspace"].to_s.strip
    if !requested_workspace.empty? && (requested_workspace.include?("\0") || File.expand_path(requested_workspace) != File.expand_path(workspace))
      raise RequestError.new(400, "Use the configured project workspace", true)
    end
    validate_sandbox(sandbox)
    validate_model(model, agent)
    unless effort.empty? || effort.match?(TnextHarnessRegistry::EFFORT)
      raise RequestError.new(400, agent == "codex" ? "Invalid Codex reasoning effort" : "Invalid harness reasoning effort", true)
    end
  end

  def validate_sandbox(mode)
    raise RequestError.new(400, "Unsupported sandbox mode: #{mode}", true) unless TnextProjectDefaults::SANDBOX_MODES.key?(mode)
  end

  def creation_template(project, key)
    templates = TnextProjectDefaults.templates(project)
    template = templates.find { |entry| entry["key"] == (key.empty? ? "custom" : key) }
    template ||= templates.first if key.empty? || key == "custom"
    raise RequestError.new(400, "Unknown agent template: #{key}", true) unless template

    template
  end

  def creation_harness_settings(body, template)
    agent = (body["agent"] || template["agent"] || TnextProjectDefaults::HARNESS).to_s.strip.downcase
    inherit = agent == template["agent"].to_s.downcase
    model = body.fetch("model", inherit ? template["model"] : nil).to_s.strip
    effort = body.fetch("reasoning_effort", inherit ? template["reasoning_effort"] : nil).to_s.strip.downcase
    [agent, model, effort]
  end

  def validate_model(model, agent)
    return if model.empty? || model.match?(TnextHarnessRegistry::MODEL)

    raise RequestError.new(400, agent == "codex" ? "Invalid Codex model" : "Invalid harness model", true)
  end

  def directory_available?(path)
    !path.empty? && !path.include?("\0") && File.directory?(path)
  end

  def harness_execution(agent, rejected = false)
    @harnesses.execution(agent)
  rescue TnextHarnessRegistry::Error => error
    raise RequestError.new(400, error.message, rejected)
  end

  def validated_harness(agent, effort)
    execution = harness_execution(agent, true)
    unless @harnesses.valid_effort?(agent, effort)
      message = agent == "codex" ? "Invalid Codex reasoning effort" : "Invalid harness reasoning effort"
      raise RequestError.new(400, message, true)
    end
    execution
  end

  def ensure_executable(agent, execution, rejected = false)
    command, env, _, supported, adapter = execution
    unless supported
      raise RequestError.new(400, "Run execution is unavailable for the #{agent} harness on this host", rejected)
    end
    if command.empty?
      message = agent == "codex" ? "Configure TYCHO_CODEX with the path to an executable Codex CLI" :
        "Configure an executable for the #{agent} harness"
      raise RequestError.new(400, message, rejected)
    end
    if adapter == "codex"
      problem = TnextHarnessDiscovery.codex_problem(command, env)
      raise RequestError.new(400, problem, rejected) if problem
    end
  end

  def launch(record)
    return if record["clone_pending"] || @recovery_holds.key?(record["key"])
    return if @state.write_transaction_open?

    key = record["key"].to_s
    TnextAgentRunPlatform.lock(run_file(key, "run.lock"), File::LOCK_EX | File::LOCK_NB) do |lock|
      with_state(key) do |current|
        if current && current["phase"] == "pending"
          begin
            run_id = current["current_run_id"].to_s
            log = worker_log(key, run_id)
            @logs.capture(log)
            TnextAgentRunPlatform.start_worker(@worker_command, key, run_id, log, lock)
          rescue SystemCallError, IOError
            finish(current, "failed", "Could not start the agent run worker")
          end
        end
      end
    end
  end

  def reconcile(record)
    reconcile_context_replacement(reconcile_run(record))
  end

  def reconcile_run(record)
    key = record["key"].to_s
    return record if @recovery_holds.key?(key)

    if record["phase"] == "pending"
      launch(record)
      return read_record(key)
    end
    return record unless %w[claimed running].include?(record["phase"])

    latest = TnextAgentRunPlatform.lock(run_file(key, "run.lock"), File::LOCK_EX | File::LOCK_NB) do
      with_state(key) do |current|
        if current["current_run_id"] != record["current_run_id"] || !ACTIVE_PHASES.include?(current["phase"])
          current
        elsif current["phase"] == "claimed"
          current["phase"] = "pending"
          advance(current)
        elsif current["phase"] == "running"
          recover_turn(current)
        end
        current
      end
    end
    latest || record
  end

  def recover_turn(record)
    events_path = provider_attempt_file(record, "events.jsonl")
    events = read_events(events_path, run_adapter(record))
    TnextHarnessAdapters.clean_files(turn_file(record, ""))
    unless record["wait_incident"] || record["stop_requested_at"]
      incident = TnextProviderWaitCircuit.new(run_adapter(record)).scan(events_path, MAX_EVENT)
      record_wait_incident(record, incident) if incident
    end
    output = provider_attempt_file(record, "last-message")
    confirmed = events["completed"] || events["failed"]
    code = record["stop_escalated_at"] ? 137 : 0
    @logs.capture(events_path, finished: true)
    @logs.capture(provider_attempt_file(record, "stderr.log"), finished: true)
    @logs.capture(worker_log(record["key"], record["current_run_id"]), finished: true)
    finish_provider_outcome(record, events, output, code, confirmed)
  end

  def managed_input(record, prompt, system_message)
    key = record["key"]
    parent = record.dig("delegation_edge", "parent_key")
    parent_context = parent ? "- Your delegating parent agent key: #{parent}" : "- This agent has no delegating parent."
    context = @prompts.render("agent_context", "agent_key" => key, "parent_context" => parent_context)
    adapter = harness_execution(record["agent"]).fetch(4)
    skills = TnextSkills.discover(record["workspace"], adapter)["skills"]
    skill = @prompts.render("tycho_skill") if skills.any? { |entry| entry["name"] == "tycho" }
    project = project_context_text(record) unless record["session_id"]
    title = @prompts.render(record["run_count"] == 1 ? "first_run_title" : "later_run_title")
    output = record["run_minimal"] ? "Keep the reply brief." : @prompts.render("run_output", "agent_key" => key)
    prompt = @prompts.render("resume") if prompt.empty? && record["session_id"]
    [system_message, prompt, project, context, skill, title, output].compact.reject(&:empty?).join("\n\n")
  end

  def execute(record, lock)
    key = record["key"].to_s
    directory = turn_file(record, "")
    make_directory(directory)
    schema = turn_file(record, "schema.json")
    prompt = write_inquiry_attachments(record, (record["run_prompt"] || record["prompt"]).to_s)
    prompt = message_prompt_with_attachments(record, prompt)
    system_message = record["run_system_message"].to_s
    if system_message.empty? && record["session_id"].to_s.empty?
      system_message = record["context_schedule_prompt"].to_s
    end
    prompt = managed_input(record, prompt, system_message)
    override = TnextResponseStyle.saved_override(record)
    styled_prompt, style_source = @response_style.apply(prompt, override, @prompts)
    File.write(schema, JSON.generate(@result_schema.read))

    circuit = nil
    limit = correction_limit
    loop do
      input = provider_attempt_file(record, "prompt")
      output = provider_attempt_file(record, "last-message")
      events_path = provider_attempt_file(record, "events.jsonl")
      errors = provider_attempt_file(record, "stderr.log")
      File.write(input, styled_prompt)
      continuation = TnextWorkerContinuation.new
      begin
        launched = start_turn(key, schema, output, input, events_path, errors, lock, style_source, continuation)
        return launched if launched.is_a?(Hash)

        pid, adapter = launched
        circuit ||= TnextProviderWaitCircuit.new(adapter)
        circuit.next_attempt
        exit_code = wait_for_provider(pid, key, record["current_run_id"], events_path, adapter, circuit, continuation)
      ensure
        continuation.close
      end
      if (incident = circuit.scan(events_path, MAX_EVENT))
        with_state(key) { |current| record_wait_incident(current, incident) }
      end
      events = read_events(events_path, adapter)
      if adapter != "codex" && exit_code != 0 && File.file?(errors)
        TnextHarnessAdapters.authentication(events, File.read(errors, 8192).to_s.scrub)
      end
      @logs.capture(events_path, finished: true)
      @logs.capture(errors, finished: true)
      TnextHarnessAdapters.clean_files(directory)
      record, styled_prompt = finish_turn(key, events, output, exit_code, limit)
      return record unless styled_prompt
    end
  rescue TnextResultSchema::Unavailable, TnextProcessGroup::TerminationError => error
    fail_turn(key, error.message)
  rescue SystemCallError, IOError, ArgumentError
    fail_turn(key)
  ensure
    TnextHarnessAdapters.clean_files(directory) if directory
  end

  def start_turn(key, schema, output, input, events_path, errors, lock, style_source, continuation)
    prepared = with_state(key) do |current|
      if current["stop_requested_at"]
        finish(current, "stopped", "Run stopped.")
        current
      else
        agent = current["agent"] || "codex"
        execution = harness_execution(agent)
        ensure_executable(agent, execution)
        prefix, env, _, _, adapter, transport = execution
        if current["session_id"] && (current["session_adapter"] || "codex") != adapter
          raise RequestError.new(409, "The configured adapter changed. Use its previous adapter to continue this session.")
        end
        current["provider_resumed"] = !!current["session_id"] if current["run_attempt"].to_i == 0
        current["run_adapter"] = adapter
        current["response_style_source"] = style_source
        if adapter == "codex"
          home = env["CODEX_HOME"].to_s
          current["provider_codex_home"] = home.empty? ? File.expand_path("~/.codex") : home
        end
        turn = TnextHarnessAdapters::Turn.new(current, schema, output, input, transport, @prompts)
        validate_sandbox(turn.sandbox)
        command, stdin = turn.launch(adapter, prefix, @worker_command)
        current["phase"] = "running"
        current["attempt_output_started_at"] = timestamp
        current["output_started_at"] ||= current["attempt_output_started_at"]
        advance(current)
        [command, stdin, turn.workspace, env, adapter]
      end
    end
    return prepared if prepared.is_a?(Hash)

    command, stdin, workspace, env, adapter = prepared
    environment = provider_environment(env).merge("TYCHO_AGENT_KEY" => key, "TYCHO_STATE_DIR" => File.dirname(@root))
    environment.merge!(continuation.environment)
    child = TnextAgentRunPlatform.start_provider(command, environment, workspace,
                                                 stdin, events_path, errors, lock)
    running = with_state(key) do |current|
      current["pid"] = child
      if current["run_attempt"].to_i == 0
        mark_queue_delivery(current)
        if (recovery = current["run_wait_recovery"])
          (current["provider_notices"] ||= []) << provider_notice(
            "circuit_breaker_recovery", recovery["instruction"], recovery.merge("resumed_at" => timestamp)
          )
        end
        # Conversation sorts by time. The output must follow the prompt or notice delivered above.
        current["output_started_at"] = current["attempt_output_started_at"] = timestamp
      end
      advance(current)
      current
    end
    @hooks.publish("agent.run.started", running, "workspace" => workspace, "session_id" => running["session_id"], "pid" => child)
    [child, adapter]
  rescue RequestError => error
    fail_turn(key, error.message)
  end

  def provider_environment(env)
    cleared = {}
    %w[BUNDLE_BIN_PATH BUNDLE_GEMFILE BUNDLER_SETUP BUNDLER_VERSION GEM_HOME GEM_PATH RUBYLIB RUBYOPT].each do |key|
      cleared[key] = nil if ENV[key]
    end
    cleared.merge!(env)
    %w[TYCHO_GITHUB_TOKEN TYCHO_REMOTE_TOKEN].each { |key| cleared[key] = nil if ENV[key] || env.key?(key) }
    cleared
  end

  def finalize_hooks(record)
    key = record["key"]
    run_id = record["current_run_id"]

    outcome = { "status" => record["result"], "exit_code" => record["last_exit_code"] }
    @hooks.publish("agent.run.finished", record, outcome)
    if record["result_details"]
      @hooks.publish("agent.memory.captured", record, "status" => record["result"])
    end
    @hooks.publish("agent.message.assistant_added", record, "content" => record["summary"])
    if record["session_id"] && !record["provider_resumed"]
      @hooks.publish("agent.session.captured", record, "session_id" => record["session_id"])
    end
    @hooks.publish("agent.run.finalized", record, outcome.merge("summary" => record["summary"], "structured_result" => record["result_details"]))
    inquiry = current_inquiry(record)
    return unless inquiry && !inquiry["dismissed"]

    result = @hooks.publish("agent.inquiry.available", record, "inquiry_message" => inquiry["message"],
                            "inquiry_fields" => inquiry["fields"], "inquiry_requested_schema" => inquiry["requested_schema"])
    return unless result

    answer = result["answer"]
    answer = { inquiry["fields"].first["key"] => answer } if answer.is_a?(String) && inquiry["fields"].length == 1
    return unless answer.is_a?(Hash)

    body = { "client_request_id" => run_id, "expected_server_id" => inquiry_server_id,
             "intent_created_at" => timestamp, "answer" => answer, "start" => true }
    change_inquiry(key, run_id, "answer", body, TnextProjectCatalog.work_projects(@catalog_path))
  rescue RequestError, SystemCallError, IOError
    nil
  end

  def finish_turn(key, events, output, exit_code, limit)
    with_state(key) do |record|
      validation = provider_validation(record, events, output, exit_code) unless
        record["wait_incident"] || record["stop_requested_at"] || invalid_session?(record, events)
      errors = validation && validation.last
      attempt = record["run_attempt"].to_i
      if errors && !errors.empty? && attempt < limit && (record["session_id"] || events["session_id"])
        retain_session(record, events)
        acknowledge_queue_reports(record, events)
        save_retry_usage(record, events)
        record["retry_transcript"] = Array(record["retry_transcript"]) + attempt_transcript(record, events)
        record["attachment_fallback"] ||= validation if attachment_errors?(errors)
        add_validation_notice(record, errors, limit, true)
        record["run_attempt"] = attempt + 1
        record["pid"] = nil
        advance(record)
        [record, correction_feedback(errors, attempt + 1, limit)]
      else
        finish_provider_outcome(record, events, output, exit_code, true, validation, limit)
        [record, nil]
      end
    end
  end

  def finish_provider_outcome(record, events, output, exit_code, confirmed, validation = nil, limit = correction_limit)
    record["last_exit_code"] = exit_code
    invalid = invalid_session?(record, events)
    save_provider_events(record, events) unless invalid
    if record["phase"] == "running" && !record["stop_requested_at"] && !events["started"] && !events["completed"] && !events["failed"] &&
       (!confirmed || exit_code > 128)
      mark_queue_delivery_interrupted(record)
    end
    if record["wait_incident"] && !record["stop_requested_at"]
      settle_wait_incident(record, invalid)
    elsif record["stop_requested_at"]
      finish(record, "stopped", "Run stopped.")
    elsif record["attachment_fallback"] && (invalid || !confirmed)
      publish_attachment_fallback(record, limit)
    elsif invalid
      finish(record, "failed", "#{provider_label(record)} returned a different native session")
    elsif !confirmed
      notice = record["run_attempt"].to_i > 0 ?
        "The worker ended during structured output correction. Review the conversation before continuing." :
        "The agent run worker ended before it saved the outcome"
      finish(record, "failed", notice)
    else
      mark_queue_delivery(record) unless record["pid"] || record["run_attempt"].to_i > 0
      validation ||= provider_validation(record, events, output, exit_code)
      if record["attachment_fallback"] && !valid_attachment_correction?(record, validation)
        publish_attachment_fallback(record, limit)
      elsif validation && attachment_errors?(validation.last)
        add_validation_notice(record, validation.last, limit, false)
        complete(record, events, validation.first, exit_code)
      elsif validation && !validation.last.empty?
        raw, errors = validation
        if record["session_id"].nil? && record["run_attempt"].to_i < limit
          errors << result_error("session_unavailable", "$", "Native session ID was not available for correction")
        end
        add_validation_notice(record, errors, limit, false)
        TnextAgentRunPlatform.replace(turn_file(record, "invalid-structured-output"), raw)
        record["assistant"] = nil
        record["last_exit_code"] = 65
        finish(record, "failed", "Structured output validation failed. Review the validation details before continuing.")
      else
        candidate = validation ? validation.first : read_last_message(output)
        complete(record, events, candidate, exit_code)
      end
    end
  end

  def publish_attachment_fallback(record, limit = correction_limit)
    candidate, errors = record.fetch("attachment_fallback")
    record["transcript"] ||= record["retry_transcript"]
    add_validation_notice(record, errors, limit, false)
    complete(record, {}, candidate, 0)
  end

  def add_validation_notice(record, errors, limit, retrying)
    attempt = record["run_attempt"].to_i + 1
    if attachment_errors?(errors)
      content = retrying ? "Tycho asked the agent to correct the file attachments." : "Tycho kept the result with unavailable files."
    else
      content = retrying ? "The worker requested a corrected result in the same native session." :
        "The provider did not return a valid structured result."
    end
    notice = provider_notice("validation_retry", content, {
      "response_attempt" => attempt, "next_correction_attempt" => retrying ? attempt : nil,
      "correction_limit" => limit, "will_retry" => retrying, "errors" => errors
    })
    notice["transcript_index"] = Array(record[retrying ? "retry_transcript" : "transcript"]).length
    (record["provider_notices"] ||= []) << notice
  end

  def invalid_session?(record, events)
    previous = record["session_id"]
    session = events["session_id"]
    events["session_changed"] || (previous && session && previous != session)
  end

  def fail_turn(key, message = nil)
    with_state(key) do |current|
      message ||= "Could not start or read the configured #{provider_label(current)} process. Check the executable and workspace."
      if current["attachment_fallback"] && !current["stop_requested_at"]
        publish_attachment_fallback(current)
      else
        finish(current, "failed", message)
      end
      current
    end
  end

  def wait_for_provider(pid, key, run_id, events_path, adapter, circuit, continuation)
    if TnextProcessGroup.windows?
      # Spinel on Windows signals the group leader only. Stop the provider tree by PID.
      status = TnextProcessGroup.wait_on_windows(pid) do
        poll_continuation(continuation, key, run_id)
        provider_stop_requested?(key, events_path, circuit)
      end
      return TnextAgentRunPlatform.exit_code(status)
    end

    watcher = Thread.new { watch_stop(key, events_path, adapter, circuit) }
    TnextAgentRunPlatform.wait(pid) { poll_continuation(continuation, key, run_id) }
  ensure
    if watcher
      watcher.kill
      watcher.join
    end
  end

  def poll_continuation(continuation, key, run_id)
    continuation.poll do |request|
      begin
        { "result" => enqueue_worker_continuation(key, run_id, request) }
      rescue RequestError => error
        { "error" => error.message }
      rescue TnextProjectCatalog::InvalidData, SystemCallError, IOError
        { "error" => "The host could not save the continuation." }
      end
    end
  end

  def provider_stop_requested?(key, events_path, circuit)
    return true if read_record(key)["stop_requested_at"]
    return false unless (incident = circuit.scan(events_path, MAX_EVENT))

    with_state(key) { |record| record_wait_incident(record, incident) }
    true
  end

  def watch_stop(key, events_path, adapter, circuit)
    sleep 0.05 until provider_stop_requested?(key, events_path, circuit)
    group = Process.pid
    TnextAgentRunPlatform.signal_group("TERM", group)
    sleep 1
    with_state(key) do |record|
      events = read_events(events_path, adapter)
      save_provider_events(record, events) unless invalid_session?(record, events)
      record["stop_escalated_at"] = timestamp
      advance(record)
    end
    TnextAgentRunPlatform.signal_group("KILL", group)
  end

  def retain_session(record, events)
    session = events["session_id"]
    if !record["session_id"] && session && !events["session_changed"]
      record["session_id"] = session
      record["session_adapter"] = run_adapter(record)
    end
  end

  def save_provider_events(record, events)
    previous = record["session_id"]
    retain_session(record, events)
    acknowledge_queue_reports(record, events) if !previous || previous == events["session_id"]
    record["assistant"] = events["assistant"]
    record["provider_turn_completed"] = events["provider_turn_completed"] == true
    record["transcript"] = Array(record["retry_transcript"]) + attempt_transcript(record, events)
    record.merge!(provider_usage_state(record, events))
    record["context_signal"] = events["context_signal"] || provider_rollout_context(record, events) || record["context_signal"]
  end

  def run_adapter(record)
    record["run_adapter"] || "codex"
  end

  def provider_label(record)
    TnextHarnessRegistry::LABELS.fetch(run_adapter(record))
  end

  def read_events(path, adapter, offset = nil)
    @logs.capture(path) unless offset
    events = { "transcript" => [] }
    each_saved_event_line(path, offset) do |line|
      event = parse_object(line)
      TnextHarnessAdapters.consume(adapter, event, events)
      TnextProviderUsage.consume(adapter, event, events)
      TnextProviderContext.consume(events, event)
      project_history_event(events, event)
    end
    events["assistant"] = limited_text(events["assistant"], MAX_RESULT) if events["assistant"]
    events
  end

  def each_saved_event_line(path, offset = nil)
    pending = +"".b
    discard = false
    @logs.each_chunk(path, offset) do |chunk|
      start = 0
      while (ending = chunk.index("\n", start))
        length = ending - start + 1
        if !discard && pending.bytesize + length <= MAX_EVENT + 1
          line = pending + chunk.byteslice(start, length)
          yield line.dup.force_encoding(Encoding::UTF_8)
        end
        pending = +"".b
        discard = false
        start = ending + 1
      end
      tail = chunk.byteslice(start, chunk.bytesize - start)
      unless discard
        discard = pending.bytesize + tail.bytesize > MAX_EVENT
        pending += tail unless discard
      end
    end
    yield pending.dup.force_encoding(Encoding::UTF_8) unless discard || pending.empty?
  end

  def project_history_event(events, event)
    case event["type"]
    when "item.completed"
      item = event["item"]
      block = provider_block(item) if item.is_a?(Hash)
      events["transcript"] << block if block
    when "turn.completed"
      events["provider_turn_completed"] = true
    when "validation_retry", "circuit_breaker_recovery", "system_notice"
      details = event["metadata"].is_a?(Hash) ? event["metadata"] : {}
      block = message("system", limited_text(event["content"], MAX_RESULT), nil)
      block["kind"] = event["type"]
      block["metadata"] = details
      events["transcript"] << block
    end
  end

  def provider_block(item)
    # Codex gives items stable identifiers. Older adapters without an item ID
    # still supply the most recent assistant message as a live preview.
    return nil if item["id"].to_s.empty?

    case item["type"]
    when "agent_message"
      text = limited_text(item["text"], MAX_RESULT)
      message("assistant", text, nil) unless text.empty? || structured_result?(parse_object(text))
    when "command_execution"
      text = limited_text(item["aggregated_output"], MAX_RESULT)
      command = limited_text(item["command"], MAX_RESULT)
      { "kind" => "tool_result", "tool_name" => "Command", "content" => [command, text].reject(&:empty?).join("\n\n") }
    when "mcp_tool_call", "web_search", "file_change"
      result = item["result"] || item["error"] || item["changes"] || item["query"] || item["arguments"]
      text = result.is_a?(String) ? result : JSON.generate(result)
      name = limited_text(item["tool"] || item["type"].tr("_", " "), 256)
      { "kind" => "tool_result", "tool_name" => name, "content" => limited_text(text, MAX_RESULT) }
    end
  end

  def provider_rollout_context(record, events)
    return unless run_adapter(record) == "codex" && !invalid_session?(record, events)

    TnextProviderContext.codex_rollout(record["provider_codex_home"], events["session_id"] || record["session_id"],
                                     record["started_at"], MAX_EVENT)
  end

  def read_last_message(path)
    return "" unless File.file?(path)

    limited_text(File.read(path, MAX_RESULT + 1).force_encoding(Encoding::UTF_8), MAX_RESULT)
  end

  def complete(record, events, last_message, exit_code)
    if exit_code != 0 || events["failed"]
      record["assistant"] = nil if run_adapter(record) != "codex" || structured_result?(parse_object(record["assistant"].to_s))
      label = provider_label(record)
      message = limited_text(events["message"], 4096).strip
      message = "#{label} authentication failed. Check the configured credentials." if events["auth_error"]
      message = "#{label} exited with code #{exit_code}" if message.empty? && exit_code != 0
      message = "#{label} reported a failed turn" if message.empty?
      finish(record, "failed", message)
      return
    end

    candidate = last_message.strip.empty? ? events["assistant"].to_s : last_message
    if candidate.strip.empty? || (!events["completed"] && last_message.strip.empty?)
      finish(record, "failed", "#{provider_label(record)} exited without a completed result")
      return
    end

    result = parse_object(candidate)
    if structured_result?(result)
      apply_title_suggestion(record, result["agent_title_suggestion"])
      status = result["status"]
      summary = result["summary"]
      if status == "input_required"
        inquiry = TnextInquiryFields.normalize(result["inquiry"])
        if inquiry
          record["inquiry"] = inquiry.merge("id" => record["current_run_id"], "dismissed" => false)
        else
          status = "blocked"
          summary = "The run asked for input without an inquiry. #{summary}"
        end
      end
      record["result_details"] = {
        "attachments" => result["attachments"], "summary_sections" => result["summary_sections"],
        "memory_handoff" => result["memory_handoff"]
      }
    else
      status = "success"
      summary = candidate
    end
    record["assistant"] = summary
    finish(record, status, summary)
  end

  def apply_title_suggestion(record, suggestion)
    default_name = record["auto_name_default"]
    return unless default_name && record["name"] == default_name
    return unless suggestion.is_a?(String) && !suggestion.match?(/[[:cntrl:]]/)

    title = suggestion.strip
    return if title.length >= 40 || title.split(/[[:space:]]+/).length > 3
    return unless title.match?(/\p{L}/)

    record["name"] = title
    record.delete("auto_name_default")
  end

  def structured_result?(result)
    TnextResultSchema::STATUSES.include?(result["status"]) && result["summary"].is_a?(String)
  end

  def parse_object(text)
    parsed = JSON.parse(text)
    parsed.is_a?(Hash) ? parsed : {}
  rescue JSON::ParserError
    {}
  end

  def limited_text(value, limit)
    return "" unless value.is_a?(String)
    return value.scrub if value.bytesize <= limit

    "#{value.byteslice(0, limit).scrub}\n[truncated]"
  end

  def finish(record, result, summary, recovery: nil)
    record["phase"] = "finished"
    record.delete("stop_escalated_at")
    record["result"] = result
    record["summary"] = summary
    record["pid"] = nil
    record["finished_at"] = timestamp
    record.delete("attachment_fallback")
    finish_queue_turn(record, result)
    record["queue_resume_pending"] = record["run_queue_batch_id"] && !next_queue_entries(record).empty?
    save_delegated_result(record, recovery)
    advance(record)
  end

  def advance(record)
    record["revision"] = record["revision"].to_i + 1
    record["updated_at"] = timestamp
    save_record(record)
  end

  def live_run_events(record, offset = nil)
    return {} unless record["phase"] == "running"

    path = provider_attempt_file(record, "events.jsonl")
    events = read_events(path, run_adapter(record), offset)
    events["context_signal"] ||= provider_rollout_context(record, events)
    events
  end

  def active_inquiry(record)
    current_inquiry(record) unless record["archived"] || record["archive_requested_at"]
  end

  def parent_owned_run?(record)
    stamp = record["run_delegation"]
    edge = record["delegation_edge"]
    stamp && edge && stamp["owner"] == "parent" && edge["owner"] == "parent" &&
      stamp["ownership_generation"].is_a?(Integer) && stamp["ownership_generation"] == edge["ownership_generation"]
  end

  def operator_unread?(record)
    record["phase"] == "finished" && record["result"] != "no_action_needed" && !parent_owned_run?(record) &&
      (!record["queue_resume_pending"] || next_queue_entries(record, cancel_stale_recovery: false).empty?) &&
      !record["pending_inquiry_answer_id"] && !@reads.read?(record["key"], record["current_run_id"])
  end

  def agent_session(record, events = nil)
    session = record["session_id"]
    return session unless session.to_s.empty?

    events ||= live_run_events(record)
    candidate = events["session_id"].to_s
    candidate.match?(/\A[a-zA-Z0-9][a-zA-Z0-9._-]{0,255}\z/) ? candidate : session
  end

  def public_agent(record, events = nil)
    events ||= live_run_events(record)
    phase = record["phase"].to_s
    result = record["result"].to_s
    running = ACTIVE_PHASES.include?(phase)
    inquiry = active_inquiry(record)
    waiting = inquiry && !inquiry["dismissed"]
    status = agent_status(record, inquiry)
    label = case status
    when "running" then "in progress"
    when "idle" then "never run"
    when "awaiting-input" then "awaiting input"
    when "inquiry-dismissed" then "inquiry dismissed"
    else result == "no_action_needed" ? "no action" : result
    end
    record.reject { |field, _| PRIVATE_FIELDS.include?(field) }.merge(
      "sandbox_mode" => TnextProjectDefaults.saved_sandbox(record),
      "session_id" => agent_session(record, events), "context_pressure" => context_pressure(record, events),
      "context_replacement_pending" => !record["context_pending_at"].nil?,
      "status" => status, "running" => running, "last_result" => label, "archived" => record["archived"] == true,
      "stoppable" => running && !record["stop_requested_at"], "stopping" => running && !record["stop_requested_at"].nil?,
      "answer_saved" => !pending_inquiry_answer(record).nil?,
      "awaiting_input" => waiting == true, "blocked" => status == "blocked",
      "latest_inquiry" => waiting ? visible_inquiry(inquiry) : nil,
      "suspended_inquiry" => inquiry && !waiting ? visible_inquiry(inquiry) : nil,
      "inquiry_receipt_version" => 1, "inquiry_server_id" => inquiry || record["inquiry_receipts"] ||
        queue_entries(record).any? { |entry| entry["source"] == "inquiry_answer" } ? inquiry_server_id : nil,
      "unread" => operator_unread?(record),
      "archive_work_token" => archive_work_token(record),
      "state_revision" => record["revision"], "prompt_queue" => queue_projection(record),
      "attachments" => @attachments.index(record, all_runs(record))
    )
  end

  def conversation(record, query, projects = nil)
    # Active output can grow between reads of the same saved agent revision.
    if record["phase"] == "running"
      path = provider_attempt_file(record, "events.jsonl")
      @logs.capture(path)
      offset = @logs.offset(path)
    end
    sources = @state.revisions(projects ? %w[agent removed-attachment] : %w[removed-attachment])
    version = Digest::SHA256.hexdigest(JSON.generate([7, record["revision"], projects, sources, offset]))
    page = read_conversation_page(record, query, version)
    return page if page

    live = live_run_events(record, offset) if offset
    blocks, summaries = run_blocks(record, projects, live).partition { |block| block["kind"] != "run_summary" }
    digest = Digest::SHA256.hexdigest(JSON.generate(blocks))
    @state.index_conversation(record["key"], version, blocks, summaries, digest)
    page = read_conversation_page(record, query, version)
    return page if page

    total = blocks.length
    limit = query["limit"].to_i
    limit = limit > 0 ? [limit, 2000].min : 50
    ending = [total - [query["before"].to_i, 0].max, 0].max
    first = [ending - limit, 0].max
    {
      "conversation" => blocks[first...ending], "conversation_revision" => record["revision"],
      "conversation_block_count" => total, "conversation_digest" => digest,
      "conversation_window_start" => first, "conversation_has_older" => first > 0, "run_summaries" => summaries
    }
  end

  def read_conversation_page(record, query, version)
    limit = query["limit"].to_i
    limit = limit > 0 ? [limit, 2000].min : 50
    page = @state.conversation_page(record["key"], version, [query["before"].to_i, 0].max, limit)
    page && page.merge("conversation_revision" => record["revision"])
  end

  def message(role, text, when_created)
    { "kind" => "message", "role" => role, "content" => text, "created_at" => when_created, "tool_name" => nil, "metadata" => nil }
  end

  def records
    @state.all("agent")
  end

  def read_record(key)
    return nil unless key.match?(KEY)

    record = @state.read("agent", key)
    raise IOError, "Invalid agent run record" if record && (!record.is_a?(Hash) || record["key"] != key)

    record
  end

  def save_record(record)
    if @recovery_holds.key?(record["key"])
      raise RequestError.new(409, "Agent recovery is on hold. Check doctor --json.")
    end
    @state.save_agent(record)
  end

  def run_file(key, name)
    File.join(@root, key, name)
  end

  def worker_log(key, run_id)
    run_file(key, "#{run_id}-worker.log")
  end

  def turn_file(record, name)
    run_file(record["key"].to_s, File.join(record["current_run_id"].to_s, name))
  end

  def provider_attempt_file(record, name)
    attempt = record["run_attempt"].to_i
    turn_file(record, attempt.zero? ? name : "#{attempt}-#{name}")
  end

  def make_directory(path)
    Dir.mkdir(path, 0o700)
  rescue Errno::EEXIST
    raise unless File.directory?(path)
  end

  # A direct agent address can resolve a hidden active project. Keep the
  # caller's visible projects for relationship redaction and project actions.
  def agent_project(record, projects, hidden_access = nil)
    return nil unless record && !record["clone_pending"] && !record["project_hidden_at_archive"]

    key = record["project_key"]
    project = project_for(projects, key)
    return project if project || !hidden_access || record["archived"]

    state = TnextProjectCatalog.read_state(@catalog_path)
    return nil if hidden_access == :write && TnextProjectCatalog.deleting?(state, key)

    configured = TnextProjectCatalog.hidden_project(state, key)
    return nil unless configured

    TnextProjectCatalog.projects({ "projects" => [configured] }, []).first
  end

  def project_for(projects, key)
    projects.find { |project| project["key"] == key }
  end

  def timestamp
    Time.now.utc.iso8601(6)
  end
end
