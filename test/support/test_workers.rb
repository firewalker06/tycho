# frozen_string_literal: true

require "fileutils"
require "json"

module TestWorkers
  RECORDED_DURATIONS = {
    "test/cli_command_test.rb" => 71,
    "test/delegation_runner_test.rb" => 38,
    "test/remote_server_test.rb" => 33,
    "test/prompt_queue_test.rb" => 25,
    "test/custom_prompt_transport_test.rb" => 21,
    "test/pi_rpc_transport_test.rb" => 18,
    "test/managed_agent_test.rb" => 12,
    "test/agent_focus_test.rb" => 9,
    "test/workspace_concurrency_test.rb" => 8,
    "test/agent_prompt_transport_test.rb" => 7,
    "test/custom_prompt_file_lifecycle_test.rb" => 7,
    "test/structured_output_validation_test.rb" => 6,
    "test/scheduler_test.rb" => 6,
    "test/queue_migration_cleanup_cli_test.rb" => 4,
    "test/harness_catalog_test.rb" => 4
  }.freeze

  module_function

  def support_error
    return "parallel test supervision requires macOS" unless RUBY_PLATFORM.include?("darwin")

    require_relative "test_worker_supervisor"
    TestProcessSession.verify!
    nil
  rescue LoadError => error
    "macOS process identity checks are unavailable (#{error.message})"
  rescue Fiddle::DLError => error
    "macOS process identity checks are unavailable (#{error.message})"
  rescue TestProcessSession::Unavailable => error
    error.message
  end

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

  def assign(tests, weights, worker_count:)
    lanes = Array.new([worker_count, tests.size].min) { [] }
    loads = Array.new(lanes.size, 0.0)
    durations = RECORDED_DURATIONS.merge(weights)
    tests.sort_by { |command| [-durations.fetch(command.last, 0.5), command.last] }.each do |command|
      index = loads.each_index.min_by { |candidate| loads[candidate] }
      lanes[index] << command
      loads[index] += durations.fetch(command.last, 0.5)
    end
    lanes.each_with_index.to_h { |commands, index| ["worker-#{index + 1}", commands] }
  end

  def run(checks, tests, worker_count:, &run_command)
    lanes = assign(tests, durations(ENV["TYCHO_TEST_BALANCE_FILE"]), worker_count:)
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
      return preflight unless preflight.zero?

      status = supervisor.run(lanes, &execute)
      verified = status.zero?
      status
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
      break unless TestWorkerSupervisor.permit?(control)

      status = yield command, lane, temp
      first_failure = status if first_failure.zero?
      break if !status.zero? && lane == "preflight"
    end
    first_failure
  end
end
