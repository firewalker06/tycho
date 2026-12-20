# frozen_string_literal: true

require "fileutils"
require "json"
require "securerandom"
require "uri"
require_relative "../support/assertions"
require_relative "../support/isolated_host"
require_relative "../support/local_state"
require_relative "../../app/result_schema"

class MemoryHandoffCliFixture
  include Assertions

  VALID_HANDOFF = {
    "outcome" => "Implemented the feature.",
    "decisions" => ["Used the existing project visibility filter."],
    "continuing_context" => "Pick up the follow-up documentation next.",
    "references" => ["https://example.com/issues/1"],
    "lessons" => ["Keep the export close to the existing CLI style."],
    "promotion_candidates" => ["Document the export in onboarding."]
  }.freeze
  # The default agent result schema predates memory handoffs. An operator who
  # wants runs to carry one must add it, as this fixture schema does.
  MEMORY_HANDOFF_PROPERTY = {
    "type" => ["object", "null"], "additionalProperties" => false,
    "properties" => {
      "outcome" => { "type" => "string" },
      "decisions" => { "type" => "array", "items" => { "type" => "string" } },
      "continuing_context" => { "type" => "string" },
      "references" => { "type" => "array", "items" => { "type" => "string" } },
      "lessons" => { "type" => ["array", "null"], "items" => { "type" => "string" } },
      "promotion_candidates" => { "type" => ["array", "null"], "items" => { "type" => "string" } }
    }
  }.freeze
  SCHEMA_WITH_HANDOFF = TnextResultSchema::DEFAULT.merge(
    "properties" => TnextResultSchema::DEFAULT.fetch("properties").merge("memory_handoff" => MEMORY_HANDOFF_PROPERTY),
    "required" => TnextResultSchema::DEFAULT.fetch("required") + ["memory_handoff"]
  ).freeze

  def initialize(command)
    @command = command
  end

  def run
    verify_arguments
    return if Gem.win_platform?

    Dir.mktmpdir("tnext-memory-handoff-cli-") do |root|
      IsolatedHost.open(root, @command) do |host|
        @host = host
        seed_catalog
        seed_schema
        @worker = host.wrapper("memory-handoff-codex", File.expand_path("../fixtures/memory_handoff_codex.rb", __dir__))
        host.env["TNEXT_CODEX"] = @worker
        start_host

        verify_empty
        run_scenarios
        verify_local_handoffs
        verify_named_handoffs
      end
    end
    puts "Memory handoff CLI export, filtering and named-server comparisons passed"
  end

  private

  def workspace(name)
    path = @host.root / "workspaces" / name
    FileUtils.mkdir_p(path)
    path
  end

  def seed_catalog
    @projects = %w[atlas-success-a atlas-success-b atlas-no-handoff atlas-malformed atlas-failed vault].map do |key|
      { "key" => key, "name" => key, "path" => workspace(key).to_s, "agent" => "codex" }
    end
    TnextStateFixture.open(@host.state).write("settings", "catalog", { "projects" => @projects })
  end

  def seed_schema
    TnextStateFixture.open(@host.state).write("settings", "result-schema", SCHEMA_WITH_HANDOFF)
  end

  def start_host
    @host.start
    @env = @host.env.merge("TNEXT_PORT" => URI(@host.origin).port.to_s)
  end

  def invoke(*args, env: @env, status: 0)
    out, err, process = Open3.capture3(env, *@command, "memory", *args, unsetenv_others: true)
    assert(process.exitstatus == status, "#{args.inspect} exited #{process.exitstatus}, expected #{status}: #{out}#{err}")
    [out, err]
  end

  def json(*args, env: @env, status: 0)
    out, err = invoke(*args, "--json", env: env, status: status)
    equal("", err)
    result = JSON.parse(out)
    equal(false, result["ok"]) if status != 0
    result
  end

  def verify_arguments
    env = ENV.slice("PATH", "SystemRoot", "WINDIR")
    out, err = invoke("--help", env: env)
    assert(out.include?("handoffs"), out)
    equal("", err)
    out, err = invoke("handoffs", "--help", env: env)
    assert(out.start_with?("Usage: tycho-next memory handoffs"))
    equal("", err)
    assert(json("bogus", env: env, status: 64).fetch("error").include?("Unknown memory command"))
    assert(json("handoffs", "extra", env: env, status: 64).fetch("error").include?("Unexpected argument"))
    %w[C en_US.UTF-8].each do |locale|
      [["--server", "bad-\xff".b], ["--server=bad-\xff".b]].each do |selector|
        result = json("handoffs", *selector, env: env.merge("LC_ALL" => locale), status: 64)
        equal("--server requires a connected server key.", result.fetch("error"))
      end
    end
  end

  def verify_empty
    result = json("handoffs")
    equal("local", result.fetch("server"))
    equal([], result.fetch("runs"))
    equal(@projects.map { |project| project["key"] }.sort, result.fetch("projects").keys.sort)
    out, err = invoke("handoffs")
    equal("Server: local\nNo memory handoffs found.", out.strip)
    equal("", err)
  end

  def new_agent(project_key, prompt)
    code, created = @host.response("/agents", { "project_key" => project_key, "name" => project_key,
                                                "prompt" => prompt, "start" => true })
    assert(code == 201, created.inspect)
    key = created.dig("agent", "key")
    @host.wait_for("fixture run result for #{project_key}", timeout: 15) do
      @host.response("/agents/#{key}").last.dig("agent", "status") != "running"
    end
    code, agent = @host.response("/agents/#{key}")
    assert(code == 200, agent.inspect)
    agent.fetch("agent")
  end

  def control(project_key, fields)
    workspace(project_key).join("control.json").write(JSON.generate(fields))
  end

  def run_scenarios
    control("atlas-success-a", { "status" => "success", "summary" => "Finished scenario A",
                                  "memory_handoff" => VALID_HANDOFF })
    @included_a = new_agent("atlas-success-a", "Run scenario A")

    control("atlas-success-b", { "status" => "success", "summary" => "Finished scenario B",
                                  "memory_handoff" => VALID_HANDOFF.merge("outcome" => "Finished a second task.") })
    @included_b = new_agent("atlas-success-b", "Run scenario B")

    control("atlas-no-handoff", { "status" => "success", "summary" => "Finished without a handoff" })
    new_agent("atlas-no-handoff", "Run scenario without a handoff")

    control("atlas-malformed", { "status" => "success", "summary" => "Finished with a malformed handoff",
                                  "memory_handoff" => VALID_HANDOFF.reject { |field, _| field == "continuing_context" } })
    new_agent("atlas-malformed", "Run scenario with a malformed handoff")

    control("atlas-failed", { "status" => "failed", "summary" => "Did not finish",
                               "memory_handoff" => VALID_HANDOFF })
    new_agent("atlas-failed", "Run scenario that fails")

    control("vault", { "status" => "success", "summary" => "Finished before the project was hidden",
                        "memory_handoff" => VALID_HANDOFF })
    new_agent("vault", "Run scenario in a project hidden after its run")

    code, hidden = @host.response("/settings/hidden", { "scope" => "project", "key" => "vault", "hidden" => true }, method: "PATCH")
    assert(code == 200, hidden.inspect)
    vault = hidden.dig("hidden", "projects").find { |project| project["key"] == "vault" }
    assert(vault && vault["hidden"] == true, hidden.inspect)
  end

  def verify_local_handoffs
    result = json("handoffs")
    equal("local", result.fetch("server"))
    expected_projects = (@projects.map { |project| project["key"] } - ["vault"]).sort
    equal(expected_projects, result.fetch("projects").keys.sort)
    assert(!result.fetch("projects").key?("vault"), result.fetch("projects").inspect)

    runs = result.fetch("runs")
    equal(2, runs.length)
    equal(%w[atlas-success-a atlas-success-b], runs.map { |run| run["project_key"] }.sort)
    runs.each { |run| equal("success", run["status"]) }
    finished = runs.map { |run| run["finished_at"] }
    equal(finished.sort, finished)
    outcomes = runs.map { |run| run.dig("metadata", "memory_handoff", "outcome") }.sort
    equal(["Finished a second task.", "Implemented the feature."], outcomes)
    run_a = runs.find { |run| run["project_key"] == "atlas-success-a" }
    equal(@included_a.fetch("current_run_id"), run_a.fetch("run_id"))
    equal(VALID_HANDOFF, run_a.dig("metadata", "memory_handoff"))

    out, err = invoke("handoffs")
    equal("", err)
    lines = out.strip.split("\n")
    equal("Server: local", lines[0])
    equal("Run\tFinished\tProject\tOutcome", lines[1])
    equal(4, lines.length)
    assert(lines[2..].join("\n").include?("atlas-success-a"))
  end

  def verify_named_handoffs
    state = @host.root / "cli-state"
    state.mkdir(0o700)
    peers = [{ "key" => "fixture", "url" => @host.origin, "token_env" => "TNEXT_FIXTURE_TOKEN" }]
    TnextStateFixture.open(state).write("settings", "connected-servers", { "peers" => peers })
    env = @env.merge("TNEXT_STATE_DIR" => state.to_s, "TNEXT_PORT" => nil, "TNEXT_FIXTURE_TOKEN" => @host.token)
    assert(json("handoffs", "--server=missing", env: env, status: 1)["error"].include?("Unknown connected server"))
    assert(json("handoffs", "--server=fixture", env: env.merge("TNEXT_FIXTURE_TOKEN" => "wrong"),
                status: 1)["error"].include?("HTTP 401"))
    named = json("handoffs", "--server=fixture", env: env)
    local = json("handoffs")
    equal(local.fetch("runs"), named.fetch("runs"))
    equal(local.fetch("projects"), named.fetch("projects"))
    equal("fixture", named.fetch("server"))
  end
end

ROOT = File.expand_path("../..", __dir__)
command = if ARGV.empty?
            [RbConfig.ruby, File.join(ROOT, "app/server.rb")]
          elsif ARGV.length == 2 && ARGV[0] == "--binary"
            [File.realpath(ARGV[1])]
          else
            abort "Usage: ruby test/http/memory_handoff_cli_test.rb [--binary PATH]"
          end
MemoryHandoffCliFixture.new(command).run
