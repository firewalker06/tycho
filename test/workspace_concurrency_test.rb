# frozen_string_literal: true

require "timeout"
require_relative "prompt_queue_test"

module WorkspaceConcurrencyTest
  class FixtureProcesses
    CLIENT_TIMEOUT = 10
    WRITER_TIMEOUT = 10
    TERMINATION_TIMEOUT = 5

    attr_reader :drained

    def initialize(workspace)
      @workspace = workspace
      @reader, @writer = IO.pipe
      @queue_clients = []
      @fork_clients = []
      @monitors = []
    end

    def runner_options
      # The native harness and finalizer inherit this descriptor from the
      # runner. EOF proves that none of them can still write, even if the
      # launch client dies or raises immediately after spawning.
      { @writer.fileno => @writer }
    end

    def runner_environment
      root = File.join(@workspace, "runner-state")
      { "TYCHO_HOME" => root, "TYCHO_LOGS_ROOT" => File.join(root, "logs") }
    end

    def monitor
      Thread.handle_interrupt(Timeout::Error => :never) do
        yield.tap { |thread| @monitors << thread }
      end
    end

    def race_queue_loads(&load)
      Thread.handle_interrupt(Timeout::Error => :never) do
        2.times do
          @queue_clients << Thread.new do
            load.call
            nil
          rescue StandardError => error
            error
          end
        end
      end

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + CLIENT_TIMEOUT
      joined = @queue_clients.map do |client|
        client.join([deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0].max)
      end
      errors = joined.compact.filter_map(&:value)
      raise errors.first unless errors.empty?
      raise Timeout::Error, "Queue load clients timed out (#{joined.count(nil)} unfinished)" if joined.include?(nil)
    end

    def in_process_writers_finished?
      @queue_clients.none?(&:alive?) && @monitors.none?(&:alive?)
    end

    def fork_client(&work)
      Thread.handle_interrupt(Timeout::Error => :never) do
        @fork_clients << fork(&work)
      end
    end

    def wait_for_fork_clients(path)
      finished = wait_until(CLIENT_TIMEOUT) { reap_fork_clients(path:) }
      raise Timeout::Error, "#{path}: race clients timed out (PIDs #{@fork_clients.join(", ")})" unless finished
    end

    def wait
      # If starting or waiting for the race failed, stop the remaining clients
      # before they can start another runner. Their runners retain the pipe.
      @fork_clients.each { |pid| signal("KILL", pid) }
      return if wait_until(WRITER_TIMEOUT) { writers_finished? }

      groups = runner_groups
      message = "Fixture writers timed out in #{@workspace}: runner groups #{groups.inspect}, " \
                "#{@monitors.count(&:alive?)} monitors, #{@queue_clients.count(&:alive?)} queue clients, " \
                "race clients #{@fork_clients.inspect}, runner pipe EOF observed: #{@pipe_eof == true}"
      groups.each { |pid| signal("TERM", -pid) }
      wait_until(TERMINATION_TIMEOUT) { writers_finished? }
      raise Timeout::Error, message
    end

    private

    def wait_until(timeout)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        return true if yield
        return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

        sleep 0.01
      end
    end

    def reap_fork_clients(path: nil)
      failures = []
      @fork_clients.dup.each do |pid|
        # Once wait2 releases the PID, teardown must never signal it.
        waited = Thread.handle_interrupt(Timeout::Error => :never) do
          Process.wait2(pid, Process::WNOHANG).tap do |result|
            @fork_clients.delete(pid) if result
          end
        rescue Errno::ECHILD
          @fork_clients.delete(pid)
          raise
        end
        failures << waited.last if waited && !waited.last.success?
      end
      if path && !failures.empty?
        raise "#{path}: racing start failed: #{failures.inspect}"
      end

      @fork_clients.empty?
    end

    def writers_finished?
      return false unless reap_fork_clients && @queue_clients.none?(&:alive?)

      @writer.close unless @writer.closed?
      @pipe_eof ||= @reader.read_nonblock(1, exception: false).nil?
      return false unless @pipe_eof && @monitors.none?(&:alive?)

      @drained = true
      @reader.close
      @monitors.each(&:join)
      true
    end

    def runner_groups
      Dir.glob(File.join(@workspace, "*.run-*.pid")).filter_map do |path|
        pid = Integer(File.read(path), exception: false)
        pid if pid && pid > 1 && Process.getpgid(pid) == pid
      rescue Errno::ESRCH, Errno::ENOENT
        nil
      end.uniq
    end

    def signal(name, target)
      Process.kill(name, target)
    rescue Errno::ESRCH
      nil
    rescue Errno::EPERM => error
      warn "#{name} to #{target}: #{error.message}"
    end
  end

  module TrackFixtureProcesses
    private

    def spawn(environment, *command, **options)
      processes = WorkspaceConcurrencyTest.fixture_processes
      return super unless processes

      super(environment.merge(processes.runner_environment), *command, **options.merge(processes.runner_options))
    end

    def monitor_agent_process(...)
      processes = WorkspaceConcurrencyTest.fixture_processes
      return super unless processes

      processes.monitor { super }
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
    original = ENV["TYCHO_CODEX_BIN"]
    directory = Dir.mktmpdir("tycho-workspace-concurrency-")
    processes = nil
    # A timed-out thread can still open a store using these constants.
    restore_paths = -> { !processes || processes.in_process_writers_finished? }
    PromptQueueTest.with_queue_store(directory:, restore_paths:) do |registry, workspace|
      self.fixture_processes = processes = FixtureProcesses.new(workspace)
      harness = File.join(workspace, "gated-codex")
      File.write(harness, <<~'CODE')
        #!/usr/bin/env ruby
        require "json"
        require "timeout"
        key = ENV.fetch("TYCHO_AGENT_KEY")
        STDIN.read
        File.open("#{key}.starts", "a") { |file| file.puts(Process.pid) }
        File.write("#{key}.ready", "ready")
        Timeout.timeout(30) { sleep 0.01 until File.exist?("release") }
        result = { "status" => "success", "summary" => "Synthetic work complete" }
        output = ARGV.index("-o")
        File.write(ARGV[output + 1], JSON.generate(result)) if output
        puts JSON.generate("type" => "turn.completed")
      CODE
      File.chmod(0o755, harness)
      ENV["TYCHO_CODEX_BIN"] = harness
      store = HQ::AgentStore.new(registry.projects)
      store.save([agent(workspace, "first"), agent(workspace, "second")])
      Timeout.timeout(30, Timeout::Error, "Workspace concurrency case timed out") do
        yield store, registry, workspace
      end
    ensure
      if processes
        first_failure = $!
        failure = preserve_failure(first_failure) { File.write(File.join(workspace, "release"), "finish") }
        failure = preserve_failure(failure) { processes.wait }
        raise failure if failure && !first_failure
      end
    end
  ensure
    if !processes || processes.drained
      self.fixture_processes = nil
      ENV["TYCHO_CODEX_BIN"] = original
      if directory
        first_failure = $!
        failure = preserve_failure(first_failure) { FileUtils.remove_entry(directory) }
        raise failure if failure && !first_failure
      end
    else
      warn "Retained workspace concurrency fixture at #{directory} because writer shutdown could not be confirmed"
    end
  end

  def preserve_failure(first_failure)
    yield
    first_failure
  rescue StandardError => error
    warn error.full_message(highlight: false) if first_failure
    first_failure || error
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
          fixture_processes.race_queue_loads { HQ::AgentStore.new(registry.projects).load }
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
    4.times do
      fixture_processes.fork_client do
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
    writer.close
    fixture_processes.wait_for_fork_clients(path)
  ensure
    writer&.close unless writer&.closed?
    reader&.close
  end

  def run!
    assert_distinct_agents_progress
    assert_cross_process_start_exclusion
    puts "workspace_concurrency_test: ok"
  end
end

WorkspaceConcurrencyTest.run! if $PROGRAM_NAME == __FILE__
