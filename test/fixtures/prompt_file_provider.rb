# frozen_string_literal: true

# A Claude-compatible wrapper. Its child keeps the temporary prompt file open
# until the run stops or the test releases it. The model names the run.
require "json"
require "rbconfig"

if ARGV.first == "--reader"
  path, run = ARGV.drop(1)
  File.open(path) do |prompt|
    prompt.read
    # The test sees the end of this pipe only when the process exits.
    File.open("#{run}.signal", "w") do |signal|
      signal.puts JSON.generate(reader: Process.pid, wrapper: Process.ppid, worker: Process.getpgrp, path: path)
      signal.flush
      # Longer than the total of the waits in the test. It ends the process if the test is killed.
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 180
      until File.exist?("#{run}.release")
        abort "Fixture release timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

        sleep 0.05
      end
    end
  end
  exit
end

def option(name)
  ARGV.fetch(ARGV.index(name) + 1)
end

session = option("--session-id")
Process.wait(spawn(RbConfig.ruby, __FILE__, "--reader", option("--tycho-prompt-file"), option("--model")))
puts JSON.generate(type: "system", subtype: "init", session_id: session)
puts JSON.generate(type: "result", subtype: "success", is_error: false, session_id: session,
                   structured_output: { status: "success", summary: "Prompt file read" })
