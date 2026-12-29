# frozen_string_literal: true

require "timeout"
require_relative "../support/provider_host"
require_relative "../support/assertions"
include Assertions

class PromptFileHost < ProviderHost
  def initialize(root, command)
    super
    provider = wrapper("prompt-file-provider", File.expand_path("../fixtures/prompt_file_provider.rb", __dir__))
    harness = {key: "prompt-file", adapter: "claude", execution_command: [provider],
      prompt_transport: {version: 1, mode: "file"}}
    TnextStateFixture.open(@state).write("settings", "harnesses", {custom_harnesses: [harness]})
  end

  # Returns after the child of the provider has opened its prompt file.
  def open_run(name)
    File.mkfifo(@workspace / "#{name}.signal")
    agent = create("prompt-file", prompt: "Synthetic #{name} prompt", model: name)
    signal = Timeout.timeout(15) { File.open(@workspace / "#{name}.signal") }
    ready = JSON.parse(Timeout.timeout(15) { signal.gets })
    assert(File.file?(ready["path"]), "The prompt file must exist while the child reads it")
    [agent, signal, ready]
  end

  def prompt_files
    Dir.glob(@state / "agent-runs/**/provider-prompt").map { |path| File.realpath(path) }
  end
end

ARGV.shift if ARGV.first == "--"
abort "Supply a host command" if ARGV.empty?
trap("TERM") { exit 143 }
Dir.mktmpdir("tnext-prompt-file-") do |root|
  PromptFileHost.open(root, ARGV) do |host|
    host.start
    active, active_signal, kept = host.open_run("active")
    stopped, stopped_signal, ready = host.open_run("stopped")
    equal([kept, ready].map { |run| File.realpath(run["path"]) }.sort, host.prompt_files.sort)

    host.request("/agents/#{stopped['key']}/stop", {run_id: stopped["current_run_id"]})
    # The pipe closes only when the child exits.
    equal("", Timeout.timeout(10) { stopped_signal.read })
    row = host.terminal(stopped)
    equal([false, "stopped", "Run stopped."], row.values_at("running", "status", "summary"))
    host.wait_for("stopped provider and worker exit") { ready.values_at("wrapper", "worker").none? { |pid| host.owns?(pid) } }

    equal([File.realpath(kept["path"])], host.prompt_files)
    assert(kept.values_at("reader", "wrapper", "worker").all? { |pid| host.owns?(pid) }, "The other run must stay active")
    equal(true, host.request("/agents/#{active['key']}").dig("agent", "running"))

    FileUtils.touch(host.workspace / "active.release")
    equal("", Timeout.timeout(10) { active_signal.read })
    equal(["succeeded", "Prompt file read"], host.terminal(active).values_at("status", "summary"))
    equal([], host.prompt_files)
  end
end
puts "Prompt file cleanup after a stop passed."
