# frozen_string_literal: true

# The host starts this file again for each worker. Delay its claim until the test releases it.
require "json"
binary, server = JSON.parse(File.read(File.join(__dir__, "worker-config.json")))
require File.join(File.dirname(server), "agent_runs.rb") unless binary
if ARGV.first == "--agent-run-worker"
  File.open("worker-launches.jsonl", "a") do |file|
    file.puts(JSON.generate(pid: Process.pid, parent: Process.ppid, group: Process.getpgrp,
                            run_id: ARGV[2], lock_fd: ARGV[3]))
  end
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 6
  until File.exist?("release-workers")
    abort "Worker claim gate timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
    sleep 0.1
  end
elsif !binary
  module RejectWorkerSpawnArguments
    def spawn(*args, **options)
      if File.exist?("reject-worker-spawn-arguments") && (worker = args.index("--agent-run-worker"))
        File.unlink("reject-worker-spawn-arguments")
        File.write("rejected-worker-run-id", args.fetch(worker + 2))
        raise ArgumentError, "synthetic worker spawn argument error"
      end
      super
    end
  end
  Process.singleton_class.prepend(RejectWorkerSpawnArguments)

  module CountWorkerStarts
    def start_worker(*args)
      @starts = (@starts || 0) + 1
      abort "Fixture limits each host to twelve worker launches" if @starts > 12
      if File.exist?("fail-next-worker")
        File.unlink("fail-next-worker")
        args[0] = [File.expand_path("absent-worker")]
      end
      pid = super
      frames = caller_locations(1, 20).map(&:base_label)
      source = (frames & ["create", "catalog_agents", "dispatch_ready_queues", "resume_pending", "dispatch"]).first
      File.open("host-spawns.jsonl", "a") do |file|
        file.puts(JSON.generate(pid: pid, host: Process.pid, source: source, run_id: args[2]))
      end
      pid
    end
  end
  TnextAgentRunPlatform.singleton_class.prepend(CountWorkerStarts)
end
if binary
  exec([binary, $PROGRAM_NAME], *ARGV, close_others: false)
else
  load server
end
