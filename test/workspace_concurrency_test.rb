# frozen_string_literal: true

require "timeout"
require_relative "prompt_queue_test"

module WorkspaceConcurrencyTest
  class FixtureProcesses
    def initialize(workspace)
      @pid_path = File.join(workspace, "runners")
      @monitors = []
    end

    def record_runner(pid)
      # A racing client can launch the runner and exit before the parent cleans up.
      File.open(@pid_path, "a") { |file| file.write("#{pid}\n") }
    end

    def record_monitor(thread)
      @monitors << thread
    end

    def wait
      pids = File.file?(@pid_path) ? File.readlines(@pid_path).map(&:to_i).uniq : []
      Timeout.timeout(10) { wait_for_writers(pids) }
    rescue Timeout::Error
      remaining = pids.select { |pid| group_alive?(pid) }
      pending = @monitors.count(&:alive?)
      remaining.each do |pid|
        Process.kill("TERM", -pid)
      rescue Errno::ESRCH, Errno::EPERM
        next
      end
      message = "Fixture writers timed out: runner groups #{remaining.inspect}, #{pending} monitor threads"
      Timeout.timeout(5, Timeout::Error, message) { wait_for_writers(pids) }
      raise message
    end

    private

    def wait_for_writers(pids)
      sleep 0.01 while pids.any? { |pid| group_alive?(pid) } || @monitors.any?(&:alive?)
      @monitors.each(&:join)
    end

    def group_alive?(pid)
      Process.kill(0, -pid)
      true
    rescue Errno::ESRCH
      false
    rescue Errno::EPERM
      true
    end
  end

  module TrackFixtureProcesses
    private

    def spawn(...)
      super.tap { |pid| WorkspaceConcurrencyTest.fixture_processes&.record_runner(pid) }
    end

    def monitor_agent_process(...)
      super.tap { |thread| WorkspaceConcurrencyTest.fixture_processes&.record_monitor(thread) }
    end
  end

  HQ::ManagedAgent.prepend(TrackFixtureProcesses)

  class << self
    attr_accessor :fixture_processes
  end

  module_function

  def assert(condition, message)
    raise message unless condition
  end

  def agent(workspace, key)
    now = Time.now
    HQ::ManagedAgent.new(
      key:, name: key, project_key: "web", template_key: "default", workspace:,
      prompt: "Synthetic work", agent: "codex", log_path: File.join(workspace, "#{key}.raw.log"),
      started_at: now, finished_at: now, last_exit_code: 0,
      runs: [HQ::ManagedAgent::AgentRun.new(started_at: now, finished_at: now, exit_code: 0,
                                           status: "success", log_path: File.join(workspace, "#{key}.raw.log"))]
    )
  end

  def fixture
    PromptQueueTest.with_queue_store do |registry, workspace|
      original = ENV["TYCHO_CODEX_BIN"]
      self.fixture_processes = FixtureProcesses.new(workspace)
      harness = File.join(workspace, "gated-codex")
      File.write(harness, <<~'CODE')
        #!/usr/bin/env ruby
        require "json"
        key = ENV.fetch("TYCHO_AGENT_KEY")
        STDIN.read
        File.open("#{key}.starts", "a") { |file| file.puts(Process.pid) }
        File.write("#{key}.ready", "ready")
        sleep 0.01 until File.exist?("release")
        result = { "status" => "success", "summary" => "Synthetic work complete" }
        output = ARGV.index("-o")
        File.write(ARGV[output + 1], JSON.generate(result)) if output
        puts JSON.generate("type" => "turn.completed")
      CODE
      File.chmod(0o755, harness)
      ENV["TYCHO_CODEX_BIN"] = harness
      store = HQ::AgentStore.new(registry.projects)
      store.save([agent(workspace, "first"), agent(workspace, "second")])
      yield store, registry, workspace
    ensure
      failure = $!
      begin
        File.write(File.join(workspace, "release"), "finish")
        # A monitor can recreate a removed status file after its runner exits.
        fixture_processes.wait
      rescue StandardError => cleanup_error
        raise unless failure

        warn cleanup_error.full_message
      ensure
        self.fixture_processes = nil
        ENV["TYCHO_CODEX_BIN"] = original
      end
    end
  end

  def wait_ready(workspace, *keys)
    Timeout.timeout(10) do
      sleep 0.01 until keys.all? { |key| File.exist?(File.join(workspace, "#{key}.ready")) }
    end
  end

  def assert_distinct_agents_progress
    %w[queue manual send schedule].each do |path|
      fixture do |store, registry, workspace|
        store.start_agent!("first")
        wait_ready(workspace, "first")
        case path
        when "queue"
          records = store.load_with_poll_events(process_delegations: false, dispatch_prompt_queues: false).first
          records.last.enqueue_prompt!(id: "due-work", prompt: "Do queued work")
          store.save(records)
          service = HQ::RemoteService.new(registry:)
          payload = service.send(:prompt_queue_payload, records.last)
          assert(payload.dig("processing", "state") == "ready", "running sibling must not block API queue status")
          results = 2.times.map do
            Thread.new do
              HQ::AgentStore.new(registry.projects).load
            rescue StandardError => error
              error
            end
          end.map(&:value)
          error = results.find { |result| result.is_a?(StandardError) }
          raise error if error
        when "manual"
          store.start_agent!("second")
        when "send"
          store.accept_or_abort_prompt!("second", prompt: "Do sent work", actor: nil, event_id: "synthetic-send", start: true)
        when "schedule"
          store.dispatch_scheduled_message!("second", schedule_key: "synthetic", message: "Do scheduled work")
        end
        wait_ready(workspace, "first", "second")
        loaded = store.load_with_poll_events(process_delegations: false, dispatch_prompt_queues: false).first
        assert(loaded.all?(&:running?), "#{path}: both native harnesses must remain running")
        loaded.each do |item|
          assert(File.readlines(File.join(workspace, "#{item.key}.starts")).length == 1,
                 "#{path}: duplicate native start for #{item.key}")
        end
        puts "workspace-concurrency: #{path}: two distinct native harnesses made progress together"
      end
    end
  end

  def assert_cross_process_start_exclusion
    %w[manual queue].each do |path|
      fixture do |store, registry, workspace|
        if path == "queue"
          records = store.load_with_poll_events(process_delegations: false, dispatch_prompt_queues: false).first
          records.first.enqueue_prompt!(id: "raced-work", prompt: "One queued delivery")
          store.save(records)
        end
        race_starts(registry, path)
        wait_ready(workspace, "first")
        loaded = store.load_with_poll_events(process_delegations: false, dispatch_prompt_queues: false).first
        assert(loaded.find { |item| item.key == "first" }.run_count == 2, "racing starts added multiple runs")
        assert(File.readlines(File.join(workspace, "first.starts")).length == 1, "racing starts launched the same agent twice")
        first = loaded.find { |item| item.key == "first" }
        if path == "queue"
          assert(first.active_queue_work["entries"].map { |entry| entry["id"] } == ["raced-work"],
                 "racing queue dispatch lost the claimed entry")
          reads = HQ::AgentMemory.new(first).events.count { |event| event.dig("metadata", "queue_read") }
          assert(reads == 1, "racing queue dispatch duplicated the receipt")
        end
        puts "workspace-concurrency: #{path}: four processes raced; one native harness started"
      end
    end
  end

  def race_starts(registry, path)
    reader, writer = IO.pipe
    children = []
    begin
      4.times do
        children << fork do
          writer.close
          exit! 0 unless reader.read(1)

          client = HQ::AgentStore.new(registry.projects)
          path == "queue" ? client.load : client.start_agent!("first")
          exit! 0
        rescue StandardError => error
          warn error.full_message
          exit! 1
        end
      end
      writer.write("....")
    ensure
      writer.close
      reader.close
      statuses = children.map { |pid| Process.wait2(pid).last }
    end
    assert(statuses.all?(&:success?), "#{path}: racing start failed: #{statuses.inspect}")
  end

  def run!
    assert_distinct_agents_progress
    assert_cross_process_start_exclusion
    puts "workspace_concurrency_test: ok"
  end
end

WorkspaceConcurrencyTest.run! if $PROGRAM_NAME == __FILE__
