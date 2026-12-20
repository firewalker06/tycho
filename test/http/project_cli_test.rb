# frozen_string_literal: true

require_relative "../support/local_state"

require "fileutils"
require "find"
require "set"
require_relative "../support/assertions"
require_relative "../support/isolated_host"

include Assertions

ROOT = File.expand_path("../..", __dir__)

def invoke(command, *args, env: {}, status: 0, **options)
  out, err, process = Open3.capture3(env, *command, "project", *args, unsetenv_others: true, **options)
  assert(status == process.exitstatus, "#{args.inspect} exited #{process.exitstatus}, expected #{status}: #{out}#{err}")
  [out, err]
end

def json(command, *args, status: 0, **options)
  out, err = invoke(command, *args, "--json", status: status, **options)
  equal("", err)
  result = JSON.parse(out)
  equal(false, result["ok"]) if status != 0
  result
end

def workspace_snapshot(path)
  Find.find(path.to_s).to_h do |name|
    stat = File.lstat(name)
    content = if stat.symlink?
                File.readlink(name)
              elsif stat.file?
                File.binread(name)
              end
    [name, [stat.ftype, stat.mode, content]]
  end
end

def check_usage(command)
  env = ENV.slice("PATH", "SystemRoot", "WINDIR")
  assert(invoke(command, "--help", env: env).first.include?("archive PROJECT_KEY"))
  %w[create list show update archive].each do |action|
    assert(invoke(command, action, "-h", env: env).first.start_with?("Usage: tycho-next project #{action}"))
  end
  [[], %w[other], %w[show], %w[show one two], %w[show ../other], %w[show ..], %w[list key],
   %w[list --server ../other], %w[archive key --remove-data], %w[update key], %w[update key --path /other],
   %w[update key --model], %w[update key --group --harness codex],
   %w[update key --harness codex --agent claude], %w[update key --pr-url https://example.test/pull/1],
   %w[create key --hidden true], %w[create key --response-style style.md]].each do |args|
    assert(!json(command, *args, env: env, status: 64).fetch("error").empty?)
  end
  out, err = invoke(command, "archive", env: env, status: 64)
  equal("", out)
  assert(err.include?("PROJECT_KEY"))
  %w[C en_US.UTF-8].each do |locale|
    [["--server", "bad-\xff".b], ["--server=bad-\xff".b]].each do |selector|
      result = json(command, "list", *selector, env: env.merge("LC_ALL" => locale), status: 64)
      equal("--server requires a connected server key.", result.fetch("error"))
    end
  end
end

def prepare_workspace(host)
  workspace = Pathname(host.env.fetch("HOME")) / "project with spaces"
  workspace.mkdir(0o700)
  (workspace / ".keep").binwrite("original\x00\xff\r\n".b)
  %w[init add commit].zip([%w[-q -b fixture], %w[.keep], %w[-qm initial]]).each do |action, args|
    assert(system(host.env, "git", "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", action, *args,
                  chdir: workspace, unsetenv_others: true))
  end
  (workspace / "untracked").mkdir
  (workspace / "untracked/data").binwrite("\x00\xff\x01".b)
  (workspace / "untracked/empty").mkdir
  (workspace / "link").make_symlink(".keep")
  workspace
end

def check_project_inputs(command)
  Dir.mktmpdir("tnext-project-inputs-") do |root|
    IsolatedHost.open(root, command) do |host|
      workspace = Pathname(host.env.fetch("HOME")) / "workspace"
      (workspace / "nested").mkpath
      backslash_folder = "team\\repo"
      (workspace / backslash_folder).mkdir(0o700)
      host.start
      local_state = TnextStateFixture.open(host.state)
      %w[C en_US.UTF-8].each_with_index do |locale, index|
        env = host.env.merge("LC_ALL" => locale, "TNEXT_PORT" => URI(host.origin).port.to_s)
        context = { chdir: workspace, env: env }
        key = "accented-#{index}"
        created = json(command, "create", key, "--name=Équipe", **context)
        equal("Équipe", created["name"])
        updated = json(command, "update", key, "--name", "Équipe révisée", "--group=Réseau", **context)
        equal(["Équipe révisée", "Réseau"], updated.values_at("name", "group"))
        saved = json(command, "show", key, **context)
        equal(updated.values_at("name", "group"), saved.values_at("name", "group"))

        [[".", "workspace", workspace], ["nested/.", "nested", workspace / "nested"]].each do |path, name, resolved|
          project = json(command, "create", "#{name}-#{index}", "--path", path, **context)
          equal([name, resolved.to_s], project.values_at("name", "path"))
        end

        project = json(command, "create", "backslash-#{index}", "--path", backslash_folder, **context)
        equal([backslash_folder, (workspace / backslash_folder).to_s], project.values_at("name", "path"))

        before = local_state.read("settings", "catalog")
        bad = "bad-\xff".b
        [
          ["create", bad, "--name=Invalid"],
          ["show", bad],
          ["create", "bad-name", "--name=#{bad}"],
          ["create", "bad-harness", "--harness", bad],
          ["update", key, "--name", bad],
          ["update", key, "--harness=#{bad}"],
          ["create", "bad-path", "--path", bad]
        ].each do |args|
          result = json(command, *args, status: 64, **context)
          equal({ "ok" => false, "error" => "Project arguments must be valid UTF-8." }, result)
        end
        traversal = json(command, "create", "traversal", "--path=nested/..", status: 1, **context)
        assert(traversal.fetch("error").include?("parent traversal is not allowed"))
        equal(before, local_state.read("settings", "catalog"))
      end
    end
  end
end

def check_local(command)
  Dir.mktmpdir("tnext-project-cli-") do |root|
    IsolatedHost.open(root, command) do |host|
      workspace = prepare_workspace(host)
      host.env["TNEXT_CODEX"] = host.wrapper("fixture-codex", File.join(ROOT, "test/fixtures/lifecycle_codex.rb"))
      host.start
      env = host.env.merge("TNEXT_PORT" => URI(host.origin).port.to_s)
      equal([], json(command, "list", env: env))
      equal(["No projects found.\n", ""], invoke(command, "list", env: env))

      before = workspace_snapshot(workspace)
      bad_path = workspace.parent / "invalid workspace"
      error = json(command, "create", "invalid", "--path", bad_path.to_s, "--model=bad model", env: env, status: 1)
      equal("HTTP 400: Invalid Codex model", error["error"])
      assert(!bad_path.exist?, "Invalid defaults created a workspace")
      assert(json(command, "create", "outside", "--path", root, env: env, status: 1)["error"].include?("server user home"))
      created = json(command, "create", "cli-project", "--name", "CLI Fixture", "--group=Example",
                     "--agent=codex", "--model=fixture-model", "--reasoning-effort=low", chdir: workspace, env: env)
      equal(["cli-project", "CLI Fixture", "Example", workspace.to_s, "codex", "fixture-model", "low"],
            created.values_at("key", "name", "group", "path", "harness", "model", "reasoning_effort"))
      assert(json(command, "create", "cli-project", "--path", workspace.to_s, env: env, status: 1)["error"].include?("HTTP 409"))
      equal([created.slice("key", "name", "group", "path").merge("status" => "configured")],
            json(command, "list", "--server=local", env: env))

      shown = json(command, "show", "cli-project", env: env)
      equal(created.reject { |key, _| key == "git" }, shown.reject { |key, _| key == "git" })
      equal(["fixture", 2, true], shown.fetch("git").values_at("branch", "dirty_files", "metadata_known"))
      assert(shown["git"]["commit"].match?(/\A[0-9a-f]{7}\z/))
      out, err = invoke(command, "show", "cli-project", env: env)
      assert(out.include?("Name: CLI Fixture") && out.include?("Branch: fixture"))
      equal("", err)

      [%w[--name=], ["--model=bad model"], %w[--reasoning-effort=bogus], %w[--agent=unregistered]].each do |bad|
        error = json(command, "update", "cli-project", "--name=Never written", *bad, env: env, status: 1)
        assert(error["error"].include?("HTTP 400"))
        equal(shown, json(command, "show", "cli-project", env: env))
      end
      out, err = invoke(command, "show", "absent", env: env, status: 1)
      equal("", out)
      assert(err.include?("HTTP 404"))
      token_file = host.root / "incorrect-token"
      token_file.write("incorrect-token")
      bad_env = env.merge("TNEXT_TOKEN_FILE" => token_file.to_s)
      assert(json(command, "update", "cli-project", "--name=Denied", env: bad_env, status: 1)["error"].include?("HTTP 401"))
      updated = json(command, "update", "cli-project", "--name=Renamed", "--group=", "--harness=CODEX",
                     "--agent=codex", "--model", "", "--reasoning-effort=high", env: env)
      equal(["Renamed", nil, "codex", nil, "high"], updated.values_at("name", "group", "harness", "model", "reasoning_effort"))
      equal(before, workspace_snapshot(workspace))

      code, created_agent = host.response("/agents", { "project_key" => "cli-project", "name" => "History",
                                                       "prompt" => "Project archive history fixture", "start" => true })
      assert(code == 201, created_agent.inspect)
      agent = created_agent.dig("agent", "key")
      agent_path = "/agents/#{agent}"
      host.wait_for("fixture run result", timeout: 15) do
        host.response(agent_path).last.dig("agent", "status") == "succeeded"
      end
      code, conversation = host.response("#{agent_path}/conversation")
      equal(200, code)
      assert(conversation.fetch("conversation").any? { |entry| entry["content"] == "Project archive history fixture" })
      project_log = host.state / "logs/projects/cli-project/action.log"
      FileUtils.mkdir_p(project_log.dirname)
      log_bytes = "project log\x00\r\n".b
      project_log.binwrite(log_bytes)
      archived_workspace = workspace_snapshot(workspace)

      result = json(command, "archive", "cli-project", env: env)
      equal("cli-project", result.dig("project", "key"))
      equal(["cli-project", "completed", false], result.fetch("deletion").values_at("project_key", "status", "remove_data"))
      equal([], json(command, "list", env: env))
      assert(json(command, "show", "cli-project", env: env, status: 1)["error"].include?("HTTP 404"))
      assert(json(command, "archive", "cli-project", env: env, status: 1)["error"].include?("HTTP 404"))
      assert(!project_log.exist?)
      archived_logs = Dir.glob((host.state / "project-deletions/*.logs/action.log").to_s)
      equal([log_bytes], archived_logs.map { |file| File.binread(file) })
      equal(true, host.response(agent_path).last.dig("agent", "archived"))
      code, archived_conversation = host.response("#{agent_path}/conversation")
      equal(200, code)
      equal(conversation.slice("conversation", "conversation_digest"),
            archived_conversation.slice("conversation", "conversation_digest"))
      summary = archived_conversation.fetch("run_summaries").first
      equal(conversation.fetch("run_summaries").first["content"], summary["content"])
      equal([true, true], summary.dig("metadata", "attachments", 0).values_at("archived", "read_only"))
      host.stop
      host.start
      equal([200, archived_conversation], host.response("#{agent_path}/conversation"))
      equal(archived_workspace, workspace_snapshot(workspace))
    end
  end
end

def check_named(command)
  Dir.mktmpdir("tnext-project-cli-peer-") do |root|
    IsolatedHost.open(root, command) do |host|
      host.start
      state = host.root / "cli-state"
      state.mkdir(0o700)
      peers = [{ "key" => "fixture", "url" => host.origin, "token_env" => "TNEXT_FIXTURE_TOKEN" }]
      TnextStateFixture.open(state).write("settings", "connected-servers", { "peers" => peers })
      env = host.env.merge("TNEXT_STATE_DIR" => state.to_s, "TNEXT_PORT" => nil, "TNEXT_FIXTURE_TOKEN" => host.token)
      assert(json(command, "list", "--server=missing", env: env, status: 1)["error"].include?("Unknown connected server"))
      assert(json(command, "list", "--server=fixture", env: env.merge("TNEXT_FIXTURE_TOKEN" => "wrong"),
                  status: 1)["error"].include?("HTTP 401"))
      equal([], json(command, "list", "--server=fixture", env: env))
      target = %w[--server fixture]
      rejected = json(command, "create", "unknown-home", "--path", "~tnext_review_no_such_user/workspace",
                      *target, env: env, status: 1)
      equal("HTTP 400: Use ~/ or an absolute server folder path", rejected.fetch("error"))
      equal([], json(command, "list", *target, env: env))

      target_home = Pathname(host.env.fetch("HOME"))
      folder = "remote\\workspace"
      (target_home / folder).mkdir(0o700)
      project = json(command, "create", "remote-path", "--path", "~/#{folder}/.", *target,
                     env: env.merge("HOME" => state.to_s))
      equal([folder, (target_home / folder).to_s], project.values_at("name", "path"))
      json(command, "archive", "remote-path", *target, env: env)

      out, err = invoke(command, "create", "peer-project", *target, env: env)
      assert(out.start_with?("Created project peer-project\n"))
      equal("", err)
      records = json(command, "list", *target, env: env)
      equal([File.join(host.env.fetch("HOME"), "tycho-projects/peer-project")], records.map { |row| row.fetch("path") })
      equal("peer-project", json(command, "show", "peer-project", *target, env: env)["name"])
      equal("Peer rename", json(command, "update", "peer-project", "--name=Peer rename", *target, env: env)["name"])

      # Make one real retention job fail while moving project logs, then resume
      # that same job after correcting the disposable fixture path.
      logs = host.state / "logs/projects"
      FileUtils.mkdir_p(logs)
      link = logs / "peer-project"
      external = host.root / "external"
      external.mkdir
      (external / "keep").write("untouched")
      link.make_symlink(external)
      json(command, "archive", "peer-project", *target, env: env, status: 1)
      failed = host.response("/projects/peer-project/deletion").last.fetch("deletion")
      equal(["failed", false], failed.values_at("status", "remove_data"))
      equal("untouched", (external / "keep").read)
      link.unlink
      result = json(command, "archive", "peer-project", *target, env: env)
      equal(["completed", failed["request_id"]], result.fetch("deletion").values_at("status", "request_id"))
      equal([], json(command, "list", *target, env: env))
      equal(nil, TnextStateFixture.open(state).read("settings", "catalog"))
    end
  end
end

command = if ARGV.empty?
            [RbConfig.ruby, File.join(ROOT, "app/server.rb")]
          elsif ARGV.length == 2 && ARGV[0] == "--binary"
            [File.realpath(ARGV[1])]
          else
            abort "Usage: ruby test/http/project_cli_test.rb [--binary PATH]"
          end
check_usage(command)
if Gem.win_platform?
  puts "PASS project CLI arguments. Host fixtures require POSIX process sessions."
  exit
end
check_project_inputs(command)
check_local(command)
check_named(command)
puts "PASS project CLI: UTF-8 arguments, relative paths, local lifecycle and exact workspace retention, archived history, named fixtures and errors"
