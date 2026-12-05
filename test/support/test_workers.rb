# frozen_string_literal: true

module TestWorkers
  EXCLUSIVE_FILES = %w[
    test/cli_command_test.rb
    test/delegation_runner_test.rb
    test/remote_server_test.rb
    test/workspace_concurrency_test.rb
  ].freeze

  module_function

  def durations(path)
    return {} if path.nil? || path.empty?

    File.foreach(path).each_with_object({}) do |line, weights|
      entry = JSON.parse(line)
      elapsed = entry["monotonic_elapsed_seconds"]
      if entry["type"] == "test_file" && entry["exit_status"] == 0 && elapsed.is_a?(Numeric) && elapsed.positive? && elapsed.finite?
        weights[entry.fetch("file")] = elapsed
      end
    end
  end

  def assign(tests, weights)
    exclusive, parallel = tests.partition { |command| EXCLUSIVE_FILES.include?(command.last) }
    lanes = { "worker-1" => [], "worker-2" => [] }
    loads = lanes.transform_values { 0.0 }
    parallel.sort_by { |command| [-weights.fetch(command.last, 1.0), command.last] }.each do |command|
      lane = loads.keys.min_by { |name| loads.fetch(name) }
      lanes.fetch(lane) << command
      loads[lane] += weights.fetch(command.last, 1.0)
    end
    lanes.merge("exclusive" => exclusive)
  end

  def run(tests, &run_command)
    lanes = assign(tests, durations(ENV["TYCHO_TEST_BALANCE_FILE"]))
    lanes.each do |lane, commands|
      files = commands.map(&:last)
      puts "#{lane}: #{files.size} files selected"
      TestTiming.record({ type: "plan", lane: lane, files: files }, stderr: nil)
    end

    Dir.mktmpdir("tycho-workers-") do |root|
      exclusive = lanes.delete("exclusive")
      status = run_workers(lanes, root, &run_command)
      exclusive_status = run_lane(exclusive, "exclusive", root, &run_command)
      status.zero? ? exclusive_status : status
    end
  end

  def run_workers(lanes, root, &run_command)
    workers = {}
    lanes.each do |lane, commands|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      pid = fork do
        Process.setpgid(0, 0)
        exit! run_lane(commands, lane, root, &run_command)
      rescue StandardError => error
        warn "[#{lane}] #{error.full_message(highlight: false)}"
        exit! 1
      end
      workers[pid] = [lane, started]
    end

    first_failure = 0
    until workers.empty?
      pid, status = Process.wait2
      lane, started = workers.delete(pid)
      stop_group(pid)
      exit_status = status.exitstatus || 128 + status.termsig
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      warn "[#{lane}] #{status}" unless status.success?
      TestTiming.record({
        type: "worker", lane: lane, pid: pid, wall_time_seconds: elapsed, monotonic_elapsed_seconds: elapsed,
        exit_status: exit_status, signal: status.termsig
      })
      first_failure = exit_status if first_failure.zero?
    end
    first_failure
  ensure
    workers.each_key do |pid|
      stop_group(pid, pending: true)
      Process.wait(pid)
    end
  end

  def stop_group(pid, pending: false)
    Process.kill("KILL", -pid)
  rescue Errno::ESRCH
    begin
      Process.kill("KILL", pid) if pending
    rescue Errno::ESRCH
      nil
    end
  end

  def run_lane(commands, lane, root)
    temp = File.join(root, lane)
    Dir.mkdir(temp)
    commands.reduce(0) do |first_failure, command|
      status = yield command, lane, temp
      first_failure.zero? ? status : first_failure
    end
  end
end
