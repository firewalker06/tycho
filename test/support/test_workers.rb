# frozen_string_literal: true

require "fileutils"
require_relative "test_worker_supervisor"

module TestWorkers
  PARALLEL_FILES = %w[
    activity_replacement_race agent_creation agent_header_metadata agent_search
    appearance archive_clone attachment_cache_race attachment_filter
    attachment_preview backdrop_images cold_workspace composer_layout
    context_pressure conversation_animation conversation_loading delegation_lists
    focus_sections harness_logo_parity inquiry_cache inquiry_display
    inquiry_receipts inquiry_recovery interaction_report json_preview
    linked_agents markdown_frontmatter markdown_images mermaid_scope
    notification now_mascot optimistic_archive panel_snapshots
    polling_lifecycle pr_context pr_diff_loading project_metadata_lifecycle
    prompt_queue prompt_receipts queue_result review_queue_focus
    review_queue_navigation route_retry schedule_save schedule_status
    setup_order startup state_reconciliation summary_cost
    summary_delegated_actions summary_freshness summary_links switcher_keyboard
  ].map { |name| "test/remote_ui_#{name}_test.rb" }.freeze

  module_function

  def durations(path)
    return {} if path.nil? || path.empty?

    weights = {}
    File.foreach(path).with_index(1) do |line, number|
      entry = JSON.parse(line)
      raise TypeError, "expected an object" unless entry.is_a?(Hash)
      elapsed = entry["monotonic_elapsed_seconds"]
      if entry["type"] == "test_file" && entry["exit_status"] == 0 && elapsed.is_a?(Numeric) && elapsed.positive? && elapsed.finite?
        weights[entry.fetch("file")] = elapsed
      end
    rescue JSON::ParserError, TypeError, KeyError => error
      abort "Invalid balance file #{path} at line #{number}: #{error.message}"
    end
    weights
  rescue SystemCallError => error
    abort "Cannot read balance file #{path}: #{error.message}"
  end

  def assign(tests, weights)
    parallel, exclusive = tests.partition { |command| PARALLEL_FILES.include?(command.last) }
    lanes = { "worker-1" => [], "worker-2" => [] }
    loads = lanes.transform_values { 0.0 }
    parallel.sort_by { |command| [-weights.fetch(command.last, 1.0), command.last] }.each do |command|
      lane = loads.keys.min_by { |name| loads.fetch(name) }
      lanes.fetch(lane) << command
      loads[lane] += weights.fetch(command.last, 1.0)
    end
    lanes.merge("exclusive" => exclusive)
  end

  def run(checks, tests, &run_command)
    lanes = assign(tests, durations(ENV["TYCHO_TEST_BALANCE_FILE"]))
    lanes.each do |lane, commands|
      files = commands.map(&:last)
      puts "#{lane}: #{files.size} files selected"
      TestTiming.record({ type: "plan", lane: lane, files: files }, stderr: nil)
    end

    root = Dir.mktmpdir("tycho-workers-")
    supervisor = TestWorkerSupervisor.new
    verified = false
    supervisor.with_signals do
      execute = ->(lane, commands, control) { run_lane(commands, lane, root, control, &run_command) }
      preflight = supervisor.run({ "preflight" => checks }, &execute)
      return preflight.exit_status unless preflight.complete && preflight.exit_status.zero?

      exclusive = lanes.delete("exclusive")
      workers = supervisor.run(lanes, &execute)
      unless workers.complete && workers.exit_status.zero?
        warn "Exclusive lane skipped after a worker failed or shutdown could not be verified"
        return workers.exit_status
      end

      result = supervisor.run({ "exclusive" => exclusive }, drain: true, &execute)
      verified = result.drained && (result.exit_status.zero? || supervisor.interruption)
      result.exit_status
    end
  ensure
    if root
      if verified
        FileUtils.remove_entry(root)
      else
        warn "Retained test roots at #{root} because fixture shutdown could not be verified"
      end
    end
  end

  def run_lane(commands, lane, root, control)
    temp = File.join(root, lane)
    Dir.mkdir(temp)
    first_failure = 0
    commands.each do |command|
      break if IO.select([control], nil, nil, 0)

      status = yield command, lane, temp
      first_failure = status if first_failure.zero?
      break if !status.zero? && !lane.start_with?("worker-")
    end
    first_failure
  end
end
