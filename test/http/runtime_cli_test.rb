# frozen_string_literal: true

require_relative "../support/local_state"
require_relative "../../app/state_logs"
require_relative "../../app/lucide_license"

require "set"
require "zlib"
require_relative "../support/assertions"
require_relative "../support/isolated_host"

include Assertions

ROOT = File.expand_path("../..", __dir__)

def invoke(command, *args, env: {}, status: 0)
  out, err, process = Open3.capture3(env, *command, *args, unsetenv_others: true)
  assert(process.exitstatus == status, "#{args.inspect} exited #{process.exitstatus}, expected #{status}: #{out}#{err}")
  [out, err]
end

def json_result(command, *args, env:, status: 0)
  out, err = invoke(command, *args, "--json", env: env, status: status)
  equal("", err)
  JSON.parse(out)
end

def json_error(command, *args, env:, status: 1)
  result = json_result(command, *args, env: env, status: status)
  equal(false, result.fetch("ok"))
  result.fetch("error")
end

def stop_replacement(host)
  # The lifecycle starts a new PID in the same isolated process session.
  pids = host.owned_processes
  pids.each { |pid| Process.kill("TERM", pid) if host.owns?(pid) }
  assert(host.drain(3).empty?, "Replacement host still running")
rescue Errno::ESRCH
  retry
end

def replaced(host, previous)
  host.wait_for("new host instance", timeout: 10) do
    code, setup = host.response("/setup")
    instance = setup.dig("setup", "server", "instance")
    instance if code == 200 && instance && instance != previous
  rescue RuntimeError => error
    raise unless error.cause.is_a?(SystemCallError) || error.cause.is_a?(IOError)

    nil
  end
end

def isolate_tools(host)
  %w[CODEX CLAUDE OPENCODE PI AGY DSH TAILSCALE GH_BIN].each do |tool|
    host.env["TYCHO_#{tool}"] = (host.root / "no-external-tools").to_s
  end
end

def verify_migration_report(command)
  env = ENV.slice("PATH", "SystemRoot", "WINDIR")
  args = %w[migration report]
  equal("", invoke(command, *args, env: env, status: 64).first)
  assert(json_error(command, *args, "--config", env: env, status: 64).include?("--config"))
  Dir.mktmpdir("tycho-migration-") do |root|
    path = File.join(root, "legacy config.yml")
    source = <<~YAML
      projects:
      - key: alpha
        name: Alpha
        path: /tmp/alpha
        pr_url: https://example.org/pull/1?token=private-review-value
        response_style: /tmp/private-style-path
        hidden: true
      - key: beta
        name: Beta
        path: /tmp/beta
      groups: {}
      custom_harnesses:
      - key: wrapper
        adapter: codex
        execution_command: "env TOKEN=fixture-secret wrapper"
      harness_catalogs:
        codex: {models: [example]}
      quick_agent: {default_project_key: null}
      remote_servers:
      - key: peer
        url: https://example.org
        token: fixture-secret
      - key: other
        token_env: FIXTURE_SECRET_ENV
    YAML
    File.write(path, source)
    credentials = File.join(root, "remote_credentials.json")
    File.write(credentials, '{"token":"fixture-secret"}')
    files = Dir.children(root).sort
    modified = File.mtime(path)
    text, err = invoke(command, *args, "--config", path, env: env)
    equal("", err)
    report = json_result(command, *args, "--config=#{path}", env: env)
    commands = report.fetch("commands")
    equal("tycho serve --daemon", commands.fetch("tycho serve daemon"))
    assert(!commands.key?("tycho serve --daemon"))
    equal("tycho metrics query", commands.fetch("tycho metrics backfill"))
    equal("tycho schedule restart", commands.fetch("tycho schedule reload"))
    equal("Settings > Automation > Claude Code > Check authentication", commands.fetch("tycho doctor --claude"))
    equal(nil, commands.fetch("tycho agent store restore"))
    equal(nil, commands.fetch("tycho queue-work cleanup-migrations"))
    project_options = {
      "--pr-url" => "Add the PR URL on the agent's Review page",
      "--response-style" => "Set the global response style or use the agent's response-style settings",
      "--hidden" => "Change visibility in Settings > Hidden projects"
    }
    %w[create update].each do |action|
      project_options.each do |option, guidance|
        name = "tycho project #{action} PROJECT_KEY #{option}"
        equal(guidance, commands.fetch(name))
        assert(text.lines.include?("#{name} -> #{guidance}\n"))
      end
    end
    commands.each do |name, replacement|
      assert(text.lines.include?("#{name} -> #{replacement || 'Unavailable'}\n"))
    end
    transfers = report.fetch("manual_transfer")
    equal({ "projects" => 2, "custom_harnesses" => 1, "harness_catalogs" => 1, "remote_servers" => 2 },
          transfers.to_h { |row| [row.fetch("section"), row.fetch("count")] })
    transfers.each do |row|
      assert(text.lines.include?("#{row['section']} (#{row['count']}) - #{row.fetch('action')}\n"))
    end
    [text, JSON.generate(report)].each do |output|
      %w[fixture-secret FIXTURE_SECRET_ENV private-review-value private-style-path].each do |value|
        assert(!output.include?(value))
      end
    end
    equal(files, Dir.children(root).sort)
    equal(modified, File.mtime(path))
    equal(source, File.read(path))
    equal('{"token":"fixture-secret"}', File.read(credentials))

    File.write(path, "projects: []\nquick_agent: {default_project_key: ' '}\n")
    equal([], json_result(command, *args, "--config", path, env: env).fetch("manual_transfer"))
    ["projects: [fixture-secret", "projects: scalar", "- fixture-secret"].each do |invalid|
      File.write(path, invalid)
      out, err = invoke(command, *args, "--config", path, env: env, status: 1)
      equal("", out)
      equal(err.strip, json_error(command, *args, "--config", path, env: env))
      assert(!err.include?("fixture-secret"))
    end
    assert(json_error(command, *args, "--config", File.join(root, "missing"), env: env).include?("configuration"))
  end
end

def verify_arguments(command)
  env = ENV.slice("PATH", "SystemRoot", "WINDIR")
  %w[-h --help].each do |flag|
    out, err = invoke(command, flag, env: env)
    assert(out.include?("Start the web host in the foreground"))
    assert(out.start_with?("Usage: tycho "))
    assert(out.include?("serve [--daemon]"))
    assert(out.include?("--icon-licenses"))
    equal("", err)
  end
  [%w[serve], %w[serve restart], %w[update], %w[doctor], %w[harness], %w[harness list],
   %w[migration], %w[migration report],
   %w[settings], %w[settings export],
   %w[appearance], %w[appearance images],
   %w[appearance images list], %w[appearance images upload], %w[appearance images remove]].each do |args|
    assert(invoke(command, *args, "--help", env: env).first.start_with?("Usage:"))
  end
  # The installed executable must provide both notices without the source tree.
  notices, err = invoke(command, "--icon-licenses", env: env)
  equal("", err)
  equal(TnextLucideLicense::TEXT, notices.gsub("\r\n", "\n"))
  default_version = invoke(command, "--version", env: env)
  equal("", default_version.last)
  assert(default_version.first.match?(/\A(?:0[.]18[.]0|[0-9a-f]{8,64})\n\z/))
  # Migration check: legacy service settings alone cannot select a state directory.
  Dir.mktmpdir("tycho-legacy-") do |root|
    legacy = env.merge("TNEXT_STATE_DIR" => root, "TNEXT_VERSION" => "Old", "TYCHO_HOME" => root)
    equal(default_version, invoke(command, "--version", env: legacy))
    assert(json_error(command, "doctor", env: legacy).include?("TYCHO_STATE_DIR"))
    assert(Dir.empty?(root))
  end
  equal(["Fixture 121\n", ""], invoke(command, "-v", env: env.merge("TYCHO_VERSION" => "Fixture 121")))
  [%w[--version extra], %w[unknown], %w[serve --port], %w[serve --port=65536], %w[serve --port=-1],
   %w[serve --port=0x10], %w[serve --host], %w[restart extra], %w[serve --daemon=true],
   %w[serve --daemon --port=65536], %w[serve restart --daemon]].each do |args|
    out, err = invoke(command, *args, env: env, status: 64)
    equal("", out)
    assert(!err.empty?)
  end
  assert(invoke(command, "serve", "--help", env: env).first.include?("--daemon"))
  assert(invoke(command, "serve", "daemon", env: env, status: 64).last.include?("tycho serve --daemon"))
  assert(invoke(command, "serve", "--daemon", env: env, status: 1).last.include?("TYCHO_STATE_DIR"))
  [%w[--host daemon], %w[--host=daemon], %w[--host=localhost.], %w[--host=127.0.0.1], %w[--host=::1],
   %w[--host=192.0.2.255],
   %w[--host=[::1]], %w[--host=::ffff:127.0.0.1]].each do |args|
    equal(["", "Set TYCHO_STATE_DIR to an existing private state directory\n"],
          invoke(command, "serve", *args, "--port", "0", env: env, status: 1))
  end
  Dir.mktmpdir("tnext-invalid-host-") do |root|
    invalid_hosts = %w[http://localhost localhost:7583 127.0.0.999 127.0.0.01
                       ::ffff:127.0.0.01 [::ffff:127.0.0.01] foo..bar [::g] 1::2::3]
    invalid_hosts.each do |value|
      equal(["", "--host must be a hostname or an IP address.\n"],
            invoke(command, "serve", "--host=#{value}", "--port=0", env: env.merge("TYCHO_STATE_DIR" => root), status: 64))
    end
  end
  [%w[debug claude], %w[debug claude --json], %w[debug claude --run-agent]].each do |args|
    equal(["", "Unknown command or option. Use tycho --help.\n"], invoke(command, *args, env: env, status: 64))
  end
  claude_error = "Claude diagnostics are unavailable here. Use Settings > Automation for harness status."
  equal(["", "#{claude_error}\n"], invoke(command, "doctor", "--claude", env: env, status: 64))
  equal(claude_error, json_error(command, "doctor", "--claude", env: env, status: 64))
  equal(claude_error, json_error(command, "doctor", "--claude", "--run-agent", env: env, status: 64))
  equal("Unexpected argument. Use --help for command usage.",
        json_error(command, "doctor", "--run-agent", env: env, status: 64))
  assert(json_error(command, "doctor", "--server", env: env, status: 64).include?("requires KEY"))
  assert(json_error(command, "update", "--server=../other", env: env, status: 64).include?("connected server key"))
  assert(json_error(command, "serve", "restart", "extra", env: env, status: 64).include?("Unexpected argument"))
  assert(json_error(command, "doctor", env: env).include?("TYCHO_STATE_DIR"))
  assert(json_error(command, "harness", "list", env: env).include?("TYCHO_STATE_DIR"))
  [%w[harness], %w[harness other], %w[harness list extra],
   %w[harness list --harness],
   %w[harness list --discover=true], %w[harness list --no-discover],
   %w[harness list --server local]].each do |args|
    assert(!json_error(command, *args, env: env, status: 64).empty?)
  end
  equal(["", "--json takes no value.\n"], invoke(command, "harness", "list", "--json=false", env: env, status: 64))
  [%w[--model], %w[--model=], %w[--model --discover], %w[--model -fixture-model]].each do |filters|
    equal("--model requires MODEL.", json_error(command, "harness", "list", *filters, env: env, status: 64))
  end
end

def verify_settings_export(command)
  Dir.mktmpdir("tycho-settings-") do |root|
    host = IsolatedHost.new(root, command)
    args = %w[settings export --json]
    empty = json_result(command, "settings", "export", env: host.env)
    equal([], empty.fetch("required_credentials"))
    equal([], empty.dig("settings", "peers"))
    assert(!(host.state / TnextLocalState::DATABASE_NAME).exist?)
    invoke(command, "settings", "export", env: host.env, status: 64)
    invoke(command, *args, "--server", "office", env: host.env, status: 64)

    state = TnextStateFixture.open(host.state)
    secrets = Array.new(14) { SecureRandom.hex(24) }
    env = host.env.merge("OFFICE-TOKEN" => secrets[0], "WEB_PUSH_VAPID_PRIVATE_KEY" => secrets[1])
    office = { "key" => "office", "url" => "https://office.example:443", "name" => "Office", "icon" => "computer" }
    saved = { "key" => "saved", "url" => "http://localhost:7584" }
    legacy = { "key" => "legacy", "url" => "http://localhost:7585" }
    peers = [office.merge("token_env" => "OFFICE-TOKEN", "snapshot" => { "token" => secrets[2] }),
             saved.merge("credential" => { "url" => saved["url"], "token" => secrets[3] }),
             legacy.merge("token" => secrets[4])]
    state.write("settings", "connected-servers", { "peers" => peers })
    project = { "key" => "demo", "path" => "/work/demo", "agent" => "custom", "model" => "vendor/model" }
    state.write("settings", "catalog", { "projects" => [project.merge("hooks" => { "env" => { "KEY" => secrets[5] } })],
                                         "quick_agent" => { "default_project_key" => "demo" } })
    loop_settings = { "interval_minutes" => 15, "end_time" => "18:00" }
    state.write("settings", "loop-settings", loop_settings.merge("prompt_templates" => [{ "prompt" => secrets[6] }]))
    profile = { "key" => "custom", "adapter" => "codex" }
    command_line = "env API_KEY='#{secrets[7]} value' OFFICE_TOKEN=#{secrets[8]} missing-tool --token=#{secrets[9]}"
    catalog = { "models" => ["vendor/model"], "reasoning_efforts" => ["high"] }
    state.write("settings", "harnesses", {
      "custom_harnesses" => [profile.merge("execution_command" => command_line)],
      "harness_catalogs" => { "custom" => catalog }
    })
    state.write("settings", "web-push-vapid", { "private_key" => secrets[10] })
    state.write("settings", "push-subscriptions", {
      "browser" => { "endpoint" => "https://push.example/#{secrets[11]}", "auth" => secrets[12], "p256dh" => secrets[13] }
    })
    revision = state.revisions(["settings"])
    out, err = invoke(command, *args, env: env)
    file = File.join(root, "export.json")
    File.write(file, out)
    [out, err, File.read(file)].each do |text|
      assert(secrets.none? { |secret| text.include?(secret) }, "Settings export leaked a secret")
    end
    equal("", err)
    equal(revision, state.revisions(["settings"]))
    result = JSON.parse(out)
    equal(1, result.fetch("schema_version"))
    equal(%w[API_KEY OFFICE-TOKEN OFFICE_TOKEN peer:legacy peer:saved], result.fetch("required_credentials"))
    equal({ "projects" => [project.merge("hidden" => false)], "default_project_key" => "demo", "loop_settings" => loop_settings,
            "peers" => [office, saved, legacy], "custom_harnesses" => [profile],
            "harness_catalogs" => [catalog.merge("key" => "custom")] }, result.fetch("settings"))

    peers.first["url"] = "https://user:#{secrets[0]}@office.example"
    state.write("settings", "connected-servers", { "peers" => peers })
    out, err = invoke(command, *args, env: env, status: 1)
    assert(secrets.none? { |secret| out.include?(secret) || err.include?(secret) })
    equal(false, JSON.parse(out).fetch("ok"))
  end
end

def verify_harness_catalogs(command)
  Dir.mktmpdir("tnext-cli-catalog-") do |root|
    host = IsolatedHost.new(root, command)
    isolate_tools(host)
    database_path = host.state / TnextLocalState::DATABASE_NAME
    builtins = json_result(command, "harness", "list", env: host.env).fetch("harnesses")
    equal(%w[codex claude opencode pi agy dsh], builtins.map { |row| row.fetch("name") })
    claude = builtins.find { |row| row.fetch("name") == "claude" }
    equal(%w[claude-fable-5-2 claude-opus-5-6 claude-opus-5-5 claude-sonnet-5-6 claude-haiku-5-5],
          claude.fetch("models").map { |model| model.fetch("value") })
    assert(!database_path.exist?, "Listing harnesses must leave an empty state directory unchanged")
    state = TnextStateFixture.open(host.state)
    trace = host.root / "catalog-calls"
    tool = host.root / "fixture-tool"
    models = [
      { "slug" => "vendor/Exact:Beta", "display_name" => "Fixture Model", "default_reasoning_level" => "high",
        "supported_reasoning_levels" => %w[high low high].map { |value| { "effort" => value } } },
      { "slug" => "vendor/Other", "supported_reasoning_levels" => [{ "effort" => "max" }] },
      { "slug" => "-fixture-model" },
      { "slug" => "vendor/Hidden", "visibility" => "hide" }
    ]
    tool.write(<<~SH)
      #!/bin/sh
      printf '%s\\n' "$*" >> #{Shellwords.escape(trace.to_s)}
      case "$*" in
        "custom debug models --bundled")
          [ "$PRIVATE_TOKEN" = secret-sentinel ] || exit 3
          printf '%s\\n' #{Shellwords.escape(JSON.generate("models" => models))}
          ;;
        "--help") printf '%s\\n' '--effort <level> (low, high)' >&2 ;;
        "--list-models")
          printf '%s\\n' 'provider model context' '---------------' 'fixture pi-model 8k' \
            'model-lab Exact:Beta 128k' 'Fixture Café 8k'
          ;;
        "models")
          [ "$FIXTURE_OPENCODE_AVAILABLE" = 1 ] || exit 1
          printf '%s\\n' 'MODEL' 'ID model' '---------------' 'provider/Exact:Beta' \
            'fixture/regular' 'gpt-4o@2024-08-06'
          ;;
        "auth list") printf '%s\\n' 'private provider error' >&2; exit 1 ;;
        *) exit 2 ;;
      esac
    SH
    tool.chmod(0o700)
    env = host.env.merge("TYCHO_CLAUDE" => tool.to_s, "TYCHO_OPENCODE" => tool.to_s, "TYCHO_PI" => tool.to_s)
    profile = { "key" => "fixture-codex", "adapter" => "codex",
                "execution_command" => ["env", "PRIVATE_TOKEN=secret-sentinel", tool.to_s, "custom"] }
    catalogs = {
      "fixture-codex" => { "models" => %w[Configured/Exact vendor/Exact:Beta], "reasoning_efforts" => ["turbo"] },
      "opencode" => { "models" => ["Fixture/Retained"] }
    }
    config = { "custom_harnesses" => [profile], "harness_catalogs" => catalogs }
    state.write("settings", "harnesses", config)
    args = %w[harness list]

    offline = json_result(command, *args, env: env)
    equal("offline", offline.fetch("discovery"))
    rows = offline.fetch("harnesses")
    equal(%w[codex claude opencode pi agy dsh fixture-codex], rows.map { |row| row["name"] })
    custom = rows.last
    equal(true, custom["custom"])
    equal("codex", custom["adapter"])
    equal(%w[Configured/Exact vendor/Exact:Beta], custom["models"].map { |model| model["value"] })
    equal(nil, custom["default_model"])
    equal(nil, custom["default_reasoning_effort"])
    equal(%w[minimal low medium high xhigh turbo], custom["reasoning_efforts"])
    text, err = invoke(command, *args, "--harness=fixture-codex", "--model", "Configured/Exact", env: env)
    assert(text.include?("Configured/Exact | reasoning: unknown") && !text.include?("vendor/Exact:Beta"))
    equal("", err)
    [%w[--harness=Fixture-Codex --discover], %w[--model=configured/exact],
     %w[--model=Exact], %w[--harness=claude --model=Configured/Exact]].each do |filters|
      assert(!json_error(command, *args, *filters, env: env, status: 64).empty?)
    end
    assert(!trace.exist?, "Offline queries and unknown harness filters must never execute a probe")

    out, err = invoke(command, *args, "--harness", "fixture-codex", "--model=vendor/Exact:Beta", "--discover", "--json", env: env)
    equal("", err)
    assert(!out.include?("secret-sentinel") && !out.include?(tool.to_s), "Catalog exposed execution configuration")
    discovered = JSON.parse(out)
    equal("local harness commands", discovered.fetch("discovery"))
    row, = discovered.fetch("harnesses")
    equal(1, discovered["harnesses"].size)
    equal("codex debug models + custom catalog", row["catalog_source"])
    equal(%w[low high max turbo], row["reasoning_efforts"])
    equal([{ "value" => "vendor/Exact:Beta", "label" => "Fixture Model", "reasoning_scope" => "model",
             "reasoning_efforts" => %w[low high], "default_reasoning_effort" => "high" }], row["models"])
    equal(["custom debug models", "custom debug models --bundled"], trace.readlines(chomp: true))
    assert(json_error(command, *args, "--harness=fixture-codex", "--model=vendor/Hidden", "--discover",
                      env: env, status: 64).include?("absent"))

    rows = json_result(command, *args, "--discover", env: env).fetch("harnesses").to_h { |item| [item["name"], item] }
    dash_model = rows.fetch("fixture-codex").fetch("models").find { |model| model["value"] == "-fixture-model" }
    assert(dash_model, "Discovery must list the model value that starts with a dash")
    selected = json_result(command, *args, "--harness=fixture-codex", "--model=-fixture-model", "--discover", env: env)
    equal([dash_model], selected.fetch("harnesses").first.fetch("models"))
    assert(json_error(command, *args, "--harness=fixture-codex", "--model=-Fixture-model", "--discover",
                      env: env, status: 64).include?("absent"))
    equal("codex defaults", rows.fetch("codex")["catalog_source"])
    equal([], rows.fetch("codex")["models"])
    equal("claude --help", rows.fetch("claude")["catalog_source"])
    equal(%w[low high], rows.fetch("claude")["reasoning_efforts"])
    equal(nil, rows.fetch("claude")["models"].first["default_reasoning_effort"])
    assert(!rows.fetch("claude")["models"].first.key?("reasoning_efforts"))
    equal("opencode models unavailable + custom catalog", rows.fetch("opencode")["catalog_source"])
    equal(["Fixture/Retained"], rows.fetch("opencode")["models"].map { |model| model["value"] })
    pi = json_result(command, *args, "--model=fixture/pi-model", "--discover", env: env).fetch("harnesses")
    equal(["pi"], pi.map { |item| item["name"] })
    equal("fixture", pi.first["models"].first["provider"])

    pi = rows.fetch("pi")
    equal(["fixture/pi-model", "model-lab/Exact:Beta", "Fixture/Café"], pi["models"].map { |model| model["value"] })
    available = env.merge("FIXTURE_OPENCODE_AVAILABLE" => "1")
    opencode = json_result(command, *args, "--harness=opencode", "--discover", env: available).fetch("harnesses").first
    equal(%w[provider/Exact:Beta fixture/regular gpt-4o@2024-08-06 Fixture/Retained],
          opencode["models"].map { |model| model["value"] })
    [%w[pi model-lab/Exact:Beta], %w[opencode provider/Exact:Beta], %w[opencode gpt-4o@2024-08-06]].each do |key, value|
      selected = json_result(command, *args, "--harness", key, "--model", value, "--discover", env: available)
      equal([value], selected.fetch("harnesses").first["models"].map { |model| model["value"] })
    end

    %w[C en_US.UTF-8].each do |locale|
      localized = env.merge("LC_ALL" => locale)
      ["Fixture/Café", "--model=Fixture/Café"].each do |value|
        filters = value.start_with?("--") ? [value] : ["--model", value]
        selected = json_result(command, *args, "--harness=pi", "--discover", *filters, env: localized)
        equal(["Fixture/Café"], selected.fetch("harnesses").first["models"].map { |model| model["value"] })
      end
      assert(json_error(command, *args, "--harness=pi", "--discover", "--model=fixture/Café",
                        env: localized, status: 64).include?("absent"))
      equal("Unknown harness: invité", json_error(command, *args, "--harness", "invité", env: localized, status: 64))
      calls = trace.read
      [["--harness", "\xff".b], ["--harness=\xc0\xaf".b], ["--model", "\xe2\x82".b], ["--model=\xff".b]].each do |filters|
        equal("Harness list arguments must be valid UTF-8.",
              json_error(command, *args, "--discover", *filters, env: localized, status: 64))
      end
      equal(calls, trace.read)
    end
    equal(config, state.read("settings", "harnesses"))
    equal([], host.state.glob(".harness-*"))

    database = TnextSQLiteDatabase.new(database_path.to_s)
    begin
      update = "UPDATE documents SET body = ? WHERE kind = 'settings' AND key = 'harnesses'"
      ["invalid JSON", "{\"harness_catalogs\":{\"codex\":{\"models\":[\"bad-\xff\"]}}}".b].each do |body|
        database.statement_rows(update, [body])
        equal("Invalid saved harness configuration", json_error(command, *args, env: env))
        equal(["", "Invalid saved harness configuration\n"], invoke(command, *args, env: env, status: 1))
      end
    ensure
      database.close
    end
    state.write("settings", "harnesses", { "harness_catalogs" => { "opencode" => { "models" => ["gpt-4o@2024-08-06"] } } })
    equal("Invalid model ID", json_error(command, *args, "--harness=opencode", env: env))
  end
end

def verify_catalog_probe_headings(command)
  agy_defaults = %w[gemini-3.8-flash-medium gemini-3.8-flash-high gemini-3.8-flash-low
                   claude-sonnet-4-6 claude-opus-4-6-thinking gpt-oss-120b-medium]
  opencode_headings = "Provider: fixture\nMODEL:\nID\n"
  agy_headings = "ID\tName\nMODEL\tLabel\n"
  agy_diagnostics = "error\tNo provider account\nauthentication\tSign in to list models\n"
  cases = {
    "headings" => [
      ["opencode", opencode_headings, "opencode models unavailable", []],
      ["agy", agy_headings, "agy defaults", agy_defaults]
    ],
    "diagnostics" => [
      ["agy", agy_diagnostics, "agy defaults", agy_defaults]
    ],
    "mixed" => [
      ["opencode", opencode_headings + "provider/Exact:Beta\nprovider:fixture/Other\n", "opencode models",
       %w[provider/Exact:Beta provider:fixture/Other]],
      ["agy", agy_headings + agy_diagnostics + "Provider/Exact:Beta\tFixture Model\nmodel-lab\tOther Model\n", "agy models",
       %w[Provider/Exact:Beta model-lab]]
    ]
  }

  cases.each do |fixture, probes|
    Dir.mktmpdir("tnext-cli-#{fixture}-") do |root|
      IsolatedHost.open(root, command) do |host|
        isolate_tools(host)
        probes.each do |key, stdout, _source, _values|
          tool = host.root / key
          tool.write("#!/bin/sh\n[ \"$*\" = models ] || exit 2\nprintf '%s' #{Shellwords.escape(stdout)}\n")
          tool.chmod(0o700)
          host.env["TYCHO_#{key.upcase}"] = tool.to_s
        end

        host.start
        probes.each do |key, _stdout, source, values|
          args = ["harness", "list", "--harness", key, "--discover"]
          row = json_result(command, *args, env: host.env).fetch("harnesses").first
          equal(source, row["catalog_source"])
          equal(values, row.fetch("models").map { |model| model["value"] })
          code, catalog = host.response("/harnesses/#{key}/catalog")
          equal(200, code)
          equal(source, catalog["catalog_source"])
          equal(values, catalog.fetch("model_suggestions").map { |model| model["value"] })
          next if values.empty?

          match = json_result(command, *args, "--model", values.first, env: host.env).fetch("harnesses").first
          equal([values.first], match.fetch("models").map { |model| model["value"] })
          if fixture == "mixed"
            assert(json_error(command, *args, "--model", values.first.swapcase, env: host.env, status: 64).include?("absent"))
          end
        end
      end
    end
  end
end

def verify_worker_logs(command, host, local)
  key = "fixture-agent-0123456789abcdef01234567"
  run_id = "client-interrupted"
  directory = host.state / "agent-runs" / key
  directory.mkdir(0o700)
  path = (directory / "#{run_id}-worker.log").to_s
  state = TnextStateFixture.open(host.state)
  state.save_agent({ "key" => key, "phase" => "finished", "current_run_id" => run_id, "revision" => 1 })
  logs = TnextStateLogs.new(host.state)
  prefix = "Private café\n"
  suffix = "Private résumé\n"
  File.binwrite(path, prefix)
  logs.capture(path)
  File.open(path, "ab") { |file| file.write(suffix) }
  File.open(directory / "run.lock", "wb") do |lock|
    lock.flock(File::LOCK_EX)
    equal([], json_result(command, "doctor", env: local).fetch("uncollected_worker_logs"))
  end

  out, err = invoke(command, "doctor", env: local)
  equal("", err)
  assert(out.include?("SQLite database: #{host.state / 'state.sqlite3'}"))
  assert(out.include?(key) && out.include?(run_id) && out.include?(path))
  assert(out.include?("Saved offset #{prefix.bytesize} bytes") && out.include?("#{suffix.bytesize} bytes remaining"))
  assert(!out.include?("Private"))
  report = json_result(command, "doctor", env: local)
  equal((host.state / "state.sqlite3").to_s, report.dig("database", "path"))
  assert(!JSON.generate(report).include?("Private"))
  equal([{ "agent_key" => key, "run_id" => run_id, "file" => path,
           "saved_offset" => prefix.bytesize, "remaining_bytes" => suffix.bytesize }],
        report.fetch("uncollected_worker_logs"))
  equal(prefix.bytesize, logs.offset(path))

  2.times { logs.capture(path) }
  equal(0, File.size(path) - logs.offset(path))
  chunks = []
  logs.each_chunk(path) { |chunk| chunks << chunk }
  equal([prefix.b, suffix.b], chunks)
  equal([], verify_local_doctor(command, host, local).fetch("uncollected_worker_logs"))
end

def verify_local_doctor(command, host, env)
  path = (host.state / "state.sqlite3").realpath.to_s
  db = TnextSQLiteDatabase.new(path)
  version = db.statement_rows("PRAGMA user_version").first.first.to_i
  db.close
  out, err = invoke(command, "doctor", env: env)
  equal("Tycho Next doctor: local reachable.\nSQLite database: #{path}\nSchema version: #{version}\n", out)
  equal("", err)
  doctor = json_result(command, "doctor", "--server=local", env: env)
  equal({ "path" => path, "user_version" => version }, doctor.fetch("database"))
  doctor
end

def verify_web_daemon(command)
  Dir.mktmpdir("tnext-web-daemon-") do |root|
    IsolatedHost.open(root, [*command, "serve", "--host=127.0.0.1", "--port", "0", "--daemon"]) do |host|
      isolate_tools(host)
      host.env.merge!("TYCHO_HOST" => "192.0.2.1", "TYCHO_PORT" => "invalid")
      host.start(daemon: true)
      begin
        log = host.state / "server.log"
        equal(0o600, log.stat.mode & 0o777)
        assert(!log.read.include?(host.token))
        port = URI(host.origin).port.to_s
        args = ["serve", "--daemon", "--host", "127.0.0.1", "--port", port]
        out, err = invoke(command, *args, env: host.env, status: 1)
        equal("", out)
        assert(err.include?(log.to_s))
        assert(host.state.glob(".server-*.ready").empty?)

        project = { "key" => "atlas", "name" => "Atlas", "path" => File.join(host.env.fetch("HOME"), "atlas") }
        equal(201, host.response("/projects", project).first)
        instance = host.response("/setup/summary").last.dig("setup", "server", "instance")
        2.times do
          body = { "instance" => instance }
          equal(401, host.response("/server/restart", body, token: nil).first)
          equal(202, host.response("/server/restart", body).first)
          instance = replaced(host, instance)
          equal(409, host.response("/server/restart", body).first)
          equal(["atlas"], host.response("/projects").last.fetch("projects").map { |row| row.fetch("key") })
        end
        equal(true, host.response("/setup/summary").last.dig("setup", "server", "restartable"))
      ensure
        stop_replacement(host)
      end

      host.env["TYCHO_ALLOW_RESTART"] = "0"
      host.start(daemon: true)
      begin
        equal(false, host.response("/setup/summary").last.dig("setup", "server", "restartable"))
        equal(409, host.response("/server/restart", {}).first)
      ensure
        stop_replacement(host)
      end
    end
  end
end

def verify_hosts(command)
  first_path = nil
  Dir.mktmpdir("tnext-cli-default-") do |root|
    IsolatedHost.open(root, command) do |host|
      isolate_tools(host)
      # Exercise a service with stale settings and a separate stable installation.
      stable = host.root / "stable"
      stable.mkdir(0o700)
      wrong = stable / "remote-token"
      wrong.write("other-service")
      token = host.root / "next-token"
      (host.state / "remote-token").rename(token)
      schema = host.root / "schema.json"
      schema.write("{}")
      host.env.merge!("TYCHO_HOME" => stable.to_s, "TYCHO_TOKEN_FILE" => token.to_s,
                      "TYCHO_RESULT_SCHEMA_FILE" => schema.to_s,
                      "TNEXT_STATE_DIR" => stable.to_s, "TNEXT_TOKEN_FILE" => wrong.to_s,
                      "TNEXT_PORT" => "invalid", "TNEXT_HOST" => "invalid", "TNEXT_VERSION" => "Old")
      host.start
      assert(json_error(command, "doctor", env: host.env).include?("running host's port"))
      local = host.env.merge("TYCHO_PORT" => URI(host.origin).port.to_s)
      doctor = verify_local_doctor(command, host, local)
      other = host.root / "other"
      other.mkdir(0o700)
      TnextStateFixture.open(other)
      mismatch = local.merge("TYCHO_STATE_DIR" => other.to_s)
      out, err = invoke(command, "doctor", env: mismatch, status: 1)
      equal("", out)
      assert(err.include?("Cannot confirm"))
      assert(json_error(command, "doctor", env: mismatch).include?("Cannot confirm"))
      first_path = doctor.dig("database", "path")
      equal([true, "host connectivity", "local"], doctor.values_at("ok", "doctor", "server"))
      setup = doctor.fetch("setup")
      claude = setup.fetch("harnesses").find { |harness| harness["name"] == "claude" }
      equal(nil, claude.fetch("auth_snapshot"))
      equal(true, setup.dig("auth", "required"))
      equal(invoke(command, "--version", env: host.env).first.chomp, setup.dig("server", "version"))
      equal({ "valid" => true, "path" => schema.to_s }, setup.fetch("schema"))
      verify_worker_logs(command, host, local)
      assert((host.state / "state.sqlite3").file?)
      equal(["remote-token"], stable.children.map { |path| path.basename.to_s })
      equal(401, host.response("/setup", nil, token: wrong.read).first)
      assert(json_error(command, "serve", "restart", env: local).include?("409"))
      assert(json_error(command, "update", env: local).include?("409"))
      wrong_token_file = File.join(root, "wrong-token")
      File.write(wrong_token_file, "different-token")
      error = json_error(command, "doctor", env: local.merge("TYCHO_TOKEN_FILE" => wrong_token_file))
      assert(error.include?("401") && !error.include?("different-token"))
      assert(json_error(command, "doctor", "--server", "missing", env: local).include?("Unknown connected server"))
      host.stop
      assert(json_error(command, "doctor", env: local).include?("Could not reach"))
      malformed = { "peers" => [{ "key" => 1, "url" => host.origin }] }
      TnextStateFixture.open(host.state).write("settings", "connected-servers", malformed)
      equal("Invalid connected server key.", json_error(command, "doctor", "--server", "fixture", env: local))
    end
  end

  Dir.mktmpdir("tnext-cli-lifecycle-") do |root|
    IsolatedHost.open(root, [*command, "serve", "--host", "127.0.0.1", "--port=0"]) do |host|
      isolate_tools(host)
      host.env.merge!("TYCHO_ALLOW_RESTART" => "1", "TYCHO_HOST" => "192.0.2.1", "TYCHO_PORT" => "invalid",
                      "TYCHO_VERSION" => "Fixture 121")
      updater = File.join(root, "updater")
      marker = File.join(root, "updated")
      failure = File.join(root, "fail-update")
      File.write(updater, "#!/bin/sh\n[ ! -f #{Shellwords.escape(failure)} ] || exit 5\nprintf updated > #{Shellwords.escape(marker)}\n")
      File.chmod(0o700, updater)
      override = File.join(root, "schema.json")
      File.write(override, "{}")
      host.env["TYCHO_RESULT_SCHEMA_FILE"] = override
      host.env["TYCHO_UPDATER"] = updater
      host.start
      local = host.env.merge("TYCHO_HOST" => nil, "TYCHO_PORT" => URI(host.origin).port.to_s)
      second_path = verify_local_doctor(command, host, local).dig("database", "path")
      assert(first_path != second_path)
      state = File.join(root, "cli-state")
      Dir.mkdir(state, 0o700)
      peers = [
        { "key" => "fixture", "url" => host.origin, "credential" => { "url" => host.origin, "token" => host.token } },
        { "key" => "fixture-env", "url" => host.origin, "token_env" => "TYCHO_FIXTURE_TOKEN" }
      ]
      TnextStateFixture.open(state).write("settings", "connected-servers", { "peers" => peers })
      remote = local.merge("TYCHO_STATE_DIR" => state, "TYCHO_PORT" => nil)
      begin
        details = json_result(command, "doctor", "--server", "fixture", env: remote)
        remote_text = invoke(command, "doctor", "--server", "fixture", env: remote).first
        [first_path, second_path, host.state.to_s, override].each do |path|
          assert(!JSON.generate(details).include?(path))
          assert(!remote_text.include?(path))
        end
        equal(nil, details["database"])
        equal(true, details["ok"])
        equal("fixture", details["server"])
        assert(!details.key?("uncollected_worker_logs"))
        equal("Fixture 121", details.dig("setup", "server", "version"))
        before = details.dig("setup", "server", "instance")
        assert(json_error(command, "doctor", "--server", "fixture-env", env: remote).include?("token is unavailable"))
        remote["TYCHO_FIXTURE_TOKEN"] = host.token
        equal(true, json_result(command, "doctor", "--server", "fixture-env", env: remote)["ok"])
        equal({ "restarting" => true }, json_result(command, "serve", "restart", "--server", "fixture", env: remote))
        restarted = replaced(host, before)
        File.write(failure, "")
        assert(json_error(command, "update", "--server", "fixture", env: remote).include?("HTTP 502"))
        assert(!File.exist?(marker), "Failed updater wrote a success marker")
        equal(restarted, json_result(command, "doctor", env: local).dig("setup", "server", "instance"))
        File.unlink(failure)
        equal({ "restarting" => true }, json_result(command, "update", "--server", "fixture", env: remote))
        equal("updated", File.read(marker))
        updated = replaced(host, restarted)
        out, err = invoke(command, "restart", env: local)
        equal("Restart accepted.\n", out)
        assert(err.include?("deprecated"))
        replaced(host, updated)
      ensure
        stop_replacement(host)
      end
    end
  end
end

def backdrop_png(width, height, shade)
  chunks = [
    ["IHDR", [width, height, 8, 2, 0, 0, 0].pack("NNCCCCC")],
    ["IDAT", Zlib.deflate(("\0" + shade.chr * width * 3) * height)],
    ["IEND", ""]
  ]
  "\x89PNG\r\n\x1a\n".b + chunks.map do |type, data|
    [data.bytesize].pack("N") + type + data + [Zlib.crc32(type + data)].pack("N")
  end.join
end

def verify_backdrop_arguments(command, root, env, png)
  images = %w[appearance images]
  basename = "Été 藍.png"
  name = "Été 藍"
  file = File.join(root, basename)
  File.binwrite(file, png)
  %w[C en_US.UTF-8].each do |locale|
    localized = env.merge("LANG" => locale)
    arguments = [*images, "upload", "locale-fixture", file]
    saved = json_result(command, *arguments, env: localized).fetch("image")
    equal(basename, saved.fetch("name"))
    saved = json_result(command, *arguments, "--name", name, env: localized).fetch("image")
    equal(name, saved.fetch("name"))
    assert(json_error(command, *images, "remove", "bad-\xff".b, env: localized, status: 64).include?("image ID"))
    assert(json_error(command, *arguments, "--name=bad-\xff".b, env: localized, status: 64).include?("valid UTF-8"))
    equal({ "images" => [saved] }, json_result(command, *images, "list", env: localized))
    json_result(command, *images, "remove", "locale-fixture", env: localized)
  end

  File.binwrite(File.join(root, "-landscape.png"), png)
  File.binwrite(File.join(root, "--json"), png)
  Dir.chdir(root) do
    result = json_result(command, *images, "upload", "dash-fixture", "./-landscape.png", "--name=-Blue", env: env)
    equal("-Blue", result.dig("image", "name"))
    result = invoke(command, *images, "upload", "dash-fixture", "--json", "--", "-landscape.png", env: env)
    equal("", result[1])
    equal("-landscape.png", JSON.parse(result[0]).dig("image", "name"))
    equal(["Uploaded backdrop dash-fixture.\n", ""],
          invoke(command, *images, "upload", "dash-fixture", "--", "--json", env: env))
    equal("--json", json_result(command, *images, "list", env: env).dig("images", 0, "name"))
    json_result(command, *images, "remove", "dash-fixture", env: env)
  end
end

def verify_server_selectors(command, env, image)
  list = %w[appearance images list]
  expected = "--server requires a connected server key."
  %w[C en_US.UTF-8].each do |locale|
    localized = env.merge("LC_ALL" => locale)
    [["--server", "bad-\xff".b], ["--server=bad-\xff".b]].each do |selector|
      equal(expected, json_error(command, *list, *selector, env: localized, status: 64))
      equal(expected, json_error(command, "doctor", *selector, env: localized, status: 64))
      equal(expected, json_error(command, "schedule", "list", *selector, env: localized, status: 64))
    end
    [%w[--server fixture], %w[--server=fixture]].each do |selector|
      equal({ "images" => [image] }, json_result(command, *list, *selector, env: localized))
      equal([], json_result(command, "schedule", "list", *selector, env: localized).fetch("schedules"))
      equal([true, "fixture"], json_result(command, "doctor", *selector, env: localized).values_at("ok", "server"))
    end
  end
end

def verify_appearance(command)
  images = %w[appearance images]
  Dir.mktmpdir("tnext-cli-appearance-") do |root|
    IsolatedHost.open(root, command) do |host|
      isolate_tools(host)
      host.start
      local = host.env.merge("TYCHO_PORT" => URI(host.origin).port.to_s)
      state = File.join(root, "cli-state")
      Dir.mkdir(state, 0o700)
      peers = [{ "key" => "fixture", "url" => host.origin, "token_env" => "TYCHO_FIXTURE_TOKEN" }]
      TnextStateFixture.open(state).write("settings", "connected-servers", { "peers" => peers })
      remote = local.merge("TYCHO_STATE_DIR" => state, "TYCHO_PORT" => nil, "TYCHO_FIXTURE_TOKEN" => host.token)
      wrong = remote.merge("TYCHO_FIXTURE_TOKEN" => "wrong-token")
      target = %w[--server fixture]

      equal(["No backdrop images.\n", ""], invoke(command, *images, "list", env: local))
      equal({ "images" => [] }, json_result(command, *images, "list", *target, env: remote))
      assert(json_error(command, *images, "list", *target, env: wrong).include?("HTTP 401"))
      assert(json_error(command, *images, "list", "--server", "missing", env: remote).include?("Unknown connected server"))
      [%w[other], %w[list extra], %w[list --name name], %w[remove bad/id], %w[remove], %w[upload fixture],
       %w[upload fixture file --name]].each do |args|
        assert(!json_error(command, *images, *args, env: local, status: 64).empty?)
      end
      equal(["", "Usage: tycho appearance images remove ID [--server KEY] [--json]\n"],
            invoke(command, *images, "remove", env: local, status: 64))

      first = File.join(root, "Blue backdrop.png")
      second = File.join(root, "replacement.png")
      bad = File.join(root, "bad.png")
      empty = File.join(root, "empty.png")
      large = File.join(root, "large.png")
      File.binwrite(first, backdrop_png(40, 20, 50))
      File.binwrite(second, backdrop_png(80, 20, 100))
      File.write(bad, "not a PNG")
      File.write(empty, "")
      File.open(large, "wb") { |file| file.truncate(5 * 1024 * 1024 + 1) }
      id = "parity-backdrop"
      upload = json_result(command, *images, "upload", id, first, env: local).fetch("image")
      equal([id, "Blue backdrop.png", "image/png", 40, 20], upload.values_at("id", "name", "mime", "width", "height"))
      assert(upload.fetch("version").match?(/\A[a-f0-9]{64}\z/))
      equal(["#{id}\tBlue backdrop.png\n", ""], invoke(command, *images, "list", *target, env: remote))
      verify_server_selectors(command, remote, upload)
      [empty, large, root, File.join(root, "missing.png")].each do |file|
        assert(json_error(command, *images, "upload", id, file, env: local).include?("5 MiB"))
      end
      assert(json_error(command, *images, "upload", id, bad, env: local).include?("HTTP 422"))
      assert(json_error(command, *images, "upload", id, second, "--name", " ", env: local).include?("HTTP 422"))
      equal({ "images" => [upload] }, json_result(command, *images, "list", env: local))

      equal(["Uploaded backdrop #{id}.\n", ""],
            invoke(command, *images, "upload", "--name=Copper backdrop", id, second, *target, env: remote))
      replaced = json_result(command, *images, "list", "--server=local", env: local).fetch("images")
      equal(1, replaced.size)
      equal([id, "Copper backdrop", 80], replaced[0].values_at("id", "name", "width"))
      assert(replaced[0].fetch("version") != upload.fetch("version"))
      equal(["Removed backdrop #{id}.\n", ""], invoke(command, *images, "remove", id, env: local))
      equal({ "removed" => id }, json_result(command, *images, "remove", id, *target, env: remote))
      equal({ "images" => [] }, json_result(command, *images, "list", env: local))
      verify_backdrop_arguments(command, root, local, File.binread(first))

      # Both command groups use the same authenticated named target. Schedule
      # options can follow a literal key, while backdrop options precede a literal file.
      workspace = Pathname(host.env.fetch("HOME")) / "atlas"
      workspace.mkdir
      equal(201, host.response("/projects", { "key" => "atlas", "name" => "Atlas", "path" => workspace.to_s }).first)
      remote = remote.merge("LC_ALL" => "C")
      key = "-café"
      created = json_result(command, "schedule", "create", "--", key, "--project-key=atlas", "--cron=1 9 * * *",
                            "--message=-Été", *target, env: remote).fetch("schedule")
      equal([key, "-Été"], created.values_at("key", "message"))
      updated = json_result(command, "schedule", "update", "--", key, "--ends-at=", "--name=Revue",
                            "--server=fixture", env: remote).fetch("schedule")
      equal([key, nil, "Revue"], updated.values_at("key", "ends_at", "name"))
      Dir.chdir(root) do
        out, err = invoke(command, *images, "upload", id, "--name=-Blue", *target, "--json", "--", "-landscape.png", env: remote)
        equal("", err)
        equal([id, "-Blue"], JSON.parse(out).fetch("image").values_at("id", "name"))
      end
      equal(id, json_result(command, *images, "remove", id, *target, env: remote).fetch("removed"))
    end
  end
end

def verify_slow_doctor(command)
  Dir.mktmpdir("tnext-cli-slow-") do |root|
    IsolatedHost.open(root, command) do |host|
      isolate_tools(host)
      marker = host.root / "probe-started"
      probe = host.root / "slow-opencode"
      probe.write("#!/bin/sh\n[ ! -e #{Shellwords.escape(marker.to_s)} ] || exit 0\n" \
                  "touch #{Shellwords.escape(marker.to_s)}\nsleep 2\n")
      probe.chmod(0o700)
      profile = { "key" => "slow", "adapter" => "opencode", "execution_command" => probe.to_s }
      TnextStateFixture.open(host.state).write("settings", "harnesses", { "custom_harnesses" => [profile] })
      host.start
      equal(200, host.response("/setup/summary").first)
      assert(!marker.exist?, "Setup summary started harness discovery")

      # Shorten only the detailed request timeout. Both requests still use curl
      # against the real host with a cold harness cache.
      paths = host.root / "diagnostic-paths"
      curl_script = host.root / "timeout-curl.rb"
      curl_script.write(<<~RUBY)
        url = ARGV.fetch(-1)
        File.open(#{paths.to_s.inspect}, "a") { |log| log.puts url }
        if url.end_with?("/setup")
          ARGV[ARGV.index("--max-time") + 1] = "1"
        end
        exec({ "PATH" => #{host.env.fetch("PATH").inspect} }, "curl", *ARGV)
      RUBY
      host.wrapper("curl", curl_script.to_s)
      env = host.env.merge("TYCHO_PORT" => URI(host.origin).port.to_s)
      timed = env.merge("PATH" => "#{root}:#{host.env.fetch('PATH')}")
      equal("The host responded to the setup summary. Detailed setup diagnostics timed out.",
            json_error(command, "doctor", env: timed))
      equal(["#{host.origin}/setup/summary", "#{host.origin}/setup"], paths.readlines(chomp: true))
      assert(marker.exist?, "The detailed setup request did not reach the cold probe")
      equal(200, host.response("/setup/summary").first)
      equal(true, json_result(command, "doctor", env: env)["ok"])
    end
  end
end

def verify_schedule_arguments(command)
  env = ENV.slice("PATH", "SystemRoot", "WINDIR")
  assert(invoke(command, "schedule", "--help", env: env).first.include?("daemon start"))
  assert(invoke(command, "schedule", "create", "--help", env: env).first.include?("--cron"))
  assert(invoke(command, "schedule", "daemon", "start", "--help", env: env).first.include?("--interval"))
  {
    %w[create] => "SCHEDULE_KEY",
    %w[update fixture --cron] => "--cron requires",
    %w[list --include-archived=true] => "takes no value",
    %w[validate extra] => "Unexpected argument",
    %w[run] => "SCHEDULE_KEY",
    %w[archive] => "SCHEDULE_KEY",
    %w[pause] => "SCHEDULE_KEY",
    %w[resume] => "SCHEDULE_KEY",
    %w[daemon --once] => "schedule daemon start",
    %w[daemon start --interval=0] => "positive integer",
    %w[daemon stop --dry-run] => "Unexpected argument",
    %w[restart --server=../other] => "connected server key",
    %w[reload] => "schedule restart"
  }.each do |args, detail|
    assert(json_error(command, "schedule", *args, env: env, status: 64).include?(detail), args.inspect)
  end
  out, err = invoke(command, "schedule", "reload", env: env, status: 64)
  equal("", out)
  assert(err.include?("schedule restart"))
end

def verify_schedule_daemon(command, host, env, clock, workspace, key)
  start = json_result(command, "schedule", "daemon", "start", "--interval", "1", "--dry-run", env: env)
  equal([true, false, 1, true], [start["started"], start["restarted"], start.dig("daemon", "interval"), start.dig("daemon", "dry_run")])
  host.wait_for("dry-run daemon heartbeat") do
    host.response("/schedules").last.dig("daemon", "status") == "running"
  end
  assert(json_error(command, "schedule", "daemon", "start", env: env).include?("HTTP 409"))
  restarted = json_result(command, "schedule", "restart", env: env)
  equal([true, true, 1, true], [restarted["started"], restarted["restarted"], restarted.dig("daemon", "interval"), restarted.dig("daemon", "dry_run")])
  assert(restarted["pid"] != start["pid"])
  assert(json_error(command, "schedule", "reload", env: env, status: 64).include?("schedule restart"))
  equal(restarted["pid"], host.response("/schedules").last.dig("daemon", "pid"))
  stopped = json_result(command, "schedule", "daemon", "stop", env: env)
  equal([true, "stopped"], [stopped["stopped"], stopped.dig("daemon", "status")])
  equal(false, json_result(command, "schedule", "daemon", "stop", env: env)["stopped"])

  clock.write("2026-06-01T02:01:00Z")
  running = json_result(command, "schedule", "daemon", "start", env: env)
  equal(false, running.dig("daemon", "dry_run"))
  host.wait_for("scheduler tick with a paused due schedule") do
    host.response("/schedules").last.dig("daemon", "last_result", "started") == 0
  end
  equal("paused", host.response("/schedules/#{key}").last.dig("schedule", "status"))
  assert(!(workspace / "launches").exist?)
  equal(["Scheduler daemon stopped.\n", ""], invoke(command, "schedule", "daemon", "stop", env: env))
end

def schedule_state(state)
  metadata = state.read("scheduler", "definitions") || {}
  JSON.generate(metadata.merge("schedules" => state.all("schedule")))
end

def write_schedule_state(state, encoded)
  data = JSON.parse(encoded)
  rows = data.delete("schedules")
  state.save_schedules(rows, data)
end

def verify_schedule_overrides(command, host, env, key, definition)
  state = TnextStateFixture.open(host.state)
  before = schedule_state(state)
  { "model" => ["unusable choice", "Invalid Codex model"],
    "reasoning_effort" => ["bogus", "Invalid Codex reasoning effort"] }.each do |field, (value, detail)|
    flag = "--#{field.tr('_', '-')}=#{value}"
    error = json_error(command, "schedule", "update", key, flag, env: env)
    assert(error.include?("HTTP 400") && error.include?(detail), error)
    equal(before, schedule_state(state))
    error = json_error(command, "schedule", "create", "invalid-override", *definition, flag, env: env)
    assert(error.include?("HTTP 400") && error.include?(detail), error)
    equal(before, schedule_state(state))
    equal({ "ok" => true }, json_result(command, "schedule", "validate", env: env))

    # An older host could save this override. Report it without rewriting it.
    data = JSON.parse(before)
    data.fetch("schedules").first[field] = value
    invalid = JSON.generate(data)
    write_schedule_state(state, invalid)
    begin
      error = json_error(command, "schedule", "validate", env: env)
      assert(error.include?("HTTP 400") && error.include?(detail), error)
      equal(invalid, schedule_state(state))
    ensure
      write_schedule_state(state, before)
    end
  end

  status, payload = host.response("/agents", { "project_key" => "atlas", "agent" => "pi", "prompt" => "Saved Pi session" })
  equal(201, status)
  target = payload.fetch("agent").fetch("key")
  adopted = json_result(command, "schedule", "create", "adopted", *definition, "--agent-key", target,
                        "--reasoning-effort=off", env: env).fetch("schedule")
  equal([target, "off"], adopted.values_at("agent_key", "reasoning_effort"))
  assert(json_error(command, "schedule", "update", "adopted", "--agent=codex", env: env).include?("Invalid Codex reasoning effort"))
  equal({ "ok" => true }, json_result(command, "schedule", "validate", env: env))
  json_result(command, "schedule", "archive", "adopted", env: env)
end

def verify_schedule_validation_recovery
  require_relative "../../app/schedule_store"

  Dir.mktmpdir("tnext-cli-validate-recovery-") do |root|
    runs = TnextAgentRuns.new(root, "", [])
    def runs.scheduled_context_candidate(*) = { "key" => "fixture-published" }

    store = TnextScheduleStore.new(root, runs, nil)
    state = TnextStateFixture.open(root)
    records = [{ "key" => "review", "project_key" => "atlas", "cron" => "1 9 * * *",
                 "message" => "Fixture message",
                 "pending_context_replacement" => { "request_id" => "fixture", "options" => [] } }]
    before = JSON.generate("schedules" => records)
    write_schedule_state(state, before)
    begin
      store.validate_definitions([])
      raise "Invalid definition passed validation"
    rescue TnextScheduleStore::Error => error
      equal(400, error.status)
      assert(error.message.include?("references unknown project"))
    end
    equal(before, schedule_state(state))
    store.validate_definitions([{ "key" => "atlas" }])
    equal(before, schedule_state(state))
    store.recover_context([])
    equal(nil, JSON.parse(schedule_state(state)).dig("schedules", 0, "pending_context_replacement"))
  end
end

def start_schedule_fixture(host, locale: "C")
  isolate_tools(host)
  workspace = host.root / "atlas"
  workspace.mkdir
  clock = host.root / "clock"
  clock.write("2026-06-01T02:00:00Z")
  host.env.merge!("TYCHO_CODEX" => host.wrapper("schedule-codex", File.join(ROOT, "test/fixtures/schedule_codex.rb")),
                  "LC_ALL" => locale, "TZ" => "Asia/Jakarta", "TYCHO_SCHEDULE_CLOCK_FILE" => clock.to_s)
  project = { "key" => "atlas", "name" => "Atlas", "path" => workspace.to_s, "agent" => "codex" }
  TnextStateFixture.open(host.state).write("settings", "catalog", { "projects" => [project] })
  host.start
  [host.env.merge("TYCHO_PORT" => URI(host.origin).port.to_s), clock, workspace]
end

def verify_utf8_schedule_key(command, host, env, definition)
  # The key uses UTF-8 bytes even when the CLI runs with a C locale.
  env = env.merge("LC_ALL" => "C")
  key = "café"
  created = json_result(command, "schedule", "create", key, *definition, env: env).fetch("schedule")
  equal(key, created.fetch("key"))
  paused = json_result(command, "schedule", "pause", "--", key, env: env).fetch("schedule")
  equal([key, "paused"], paused.values_at("key", "status"))
  encoded = URI.encode_www_form_component(key)
  status, payload = host.response("/schedules/#{encoded}")
  equal([200, key, "paused"], [status, *payload.fetch("schedule").values_at("key", "status")])
  route = URI.encode_www_form_component("#schedule/#{encoded}/edit")
  equal(200, host.response("/schedule-view?route=#{route}").first)
  assert(json_error(command, "schedule", "pause", "café-missing", env: env).include?("HTTP 404: Unknown schedule: café-missing"))
  ["/schedules/%FF", "/schedules/%C3%28/pause",
   "/schedule-view?route=%23schedule%2F%25FF%2Fedit"].each do |path|
    method = path.end_with?("/pause") ? "POST" : "GET"
    status, payload = host.response(path, method: method)
    equal([400, "Invalid UTF-8 in schedule path"], [status, payload["error"]])
  end
  assert(json_error(command, "schedule", "pause", "\xFF".b, env: env, status: 64).include?("valid UTF-8"))
  equal("scheduled", json_result(command, "schedule", "resume", key, env: env).dig("schedule", "status"))
  run = json_result(command, "schedule", "run", key, env: env)
  target = run.fetch("agent").fetch("key")
  host.wait_for("UTF-8 schedule run to finish") do
    host.response("/agents/#{target}").last.dig("agent", "status") == "succeeded"
  end
  assert(json_result(command, "schedule", "list", env: env).fetch("schedules").any? { |row| row["key"] == key })
  equal("archived", json_result(command, "schedule", "archive", key, env: env).dig("schedule", "status"))
end

def verify_inherited_schedule_settings(command)
  Dir.mktmpdir("tnext-cli-schedule-defaults-") do |root|
    IsolatedHost.open(root, command) do |host|
      env, = start_schedule_fixture(host)
      definition = ["--project-key=atlas", "--cron=1 9 * * *", "--message=Fixture"]
      json_result(command, "schedule", "create", "inherits", *definition, env: env)
      status, payload = host.response("/agents", { "project_key" => "atlas", "prompt" => "Saved Codex session",
                                                  "model" => "fixture-model", "reasoning_effort" => "low" })
      equal(201, status)
      existing = payload.fetch("agent").fetch("key")
      [{ "agent" => "pi", "reasoning_effort" => "off" }, { "agent" => "codex" }].each do |fields|
        equal(200, host.response("/projects/atlas", fields, method: "PATCH").first)
      end

      state = TnextStateFixture.open(host.state)
      before = schedule_state(state)
      [
        ["create", "invalid-default", *definition],
        ["create", "invalid-default", *definition, "--model=fixture-model"],
        ["update", "inherits", "--name=Rejected"],
        ["validate"]
      ].each do |args|
        error = json_error(command, "schedule", *args, env: env)
        assert(error.include?("HTTP 400") && error.include?("Invalid Codex reasoning effort"), error)
        equal(before, schedule_state(state))
      end

      json_result(command, "schedule", "create", "adopts", *definition, "--agent-key", existing, env: env)
      json_result(command, "schedule", "update", "inherits", "--reasoning-effort=high", env: env)
      before = schedule_state(state)
      equal({ "ok" => true }, json_result(command, "schedule", "validate", env: env))
      equal(before, schedule_state(state))

      # Older project files can contain a model that current project edits reject.
      data = state.read("settings", "catalog")
      data.fetch("projects").first["model"] = "unusable choice"
      state.write("settings", "catalog", data)
      [
        ["create", "invalid-model", *definition, "--reasoning-effort=high"],
        ["update", "inherits", "--name=Rejected"],
        ["validate"]
      ].each do |args|
        error = json_error(command, "schedule", *args, env: env)
        assert(error.include?("HTTP 400") && error.include?("Invalid Codex model"), error)
        equal(before, schedule_state(state))
      end

      json_result(command, "schedule", "update", "inherits", "--model=fixture-model", env: env)
      before = schedule_state(state)
      equal({ "ok" => true }, json_result(command, "schedule", "validate", env: env))
      equal(before, schedule_state(state))
      fresh = json_result(command, "schedule", "run", "inherits", env: env).fetch("agent")
      equal(["fixture-model", "high"], fresh.values_at("model", "reasoning_effort"))
      adopted = json_result(command, "schedule", "run", "adopts", env: env).fetch("agent")
      equal([existing, "fixture-model", "low"], adopted.values_at("key", "model", "reasoning_effort"))
      [fresh.fetch("key"), existing].each do |key|
        host.wait_for("fixture schedule run #{key}") do
          host.response("/agents/#{key}").last.dig("agent", "status") == "succeeded"
        end
      rescue RuntimeError => error
        saved = state.read("agent", key)
        raise "#{error.message}. Saved phase #{saved["phase"]}, result #{saved["result"]}, summary #{saved["summary"]}"
      end
    end
  end
end

def verify_archived_schedule_target(command)
  Dir.mktmpdir("tnext-cli-schedule-archived-") do |root|
    IsolatedHost.open(root, command) do |host|
      env, = start_schedule_fixture(host)
      pi = host.wrapper("schedule-pi", File.join(ROOT, "test/fixtures/provider.rb"), "pi")
      profile = { "key" => "schedule-pi", "adapter" => "pi", "execution_command" => [pi],
                  "prompt_transport" => { "version" => 1, "mode" => "stdin" } }
      TnextStateFixture.open(host.state).write("settings", "harnesses", { "custom_harnesses" => [profile] })
      status, payload = host.response("/agents", { "project_key" => "atlas", "agent" => "schedule-pi",
                                                  "prompt" => "Saved Pi session", "reasoning_effort" => "high" })
      equal(201, status)
      target = payload.fetch("agent").fetch("key")
      definition = ["--project-key=atlas", "--cron=1 9 * * *", "--message=Fixture"]
      json_result(command, "schedule", "create", "adopted", *definition, "--agent-key=#{target}",
                  "--reasoning-effort=off", env: env)
      equal({ "ok" => true }, json_result(command, "schedule", "validate", env: env))
      active = json_result(command, "schedule", "run", "adopted", env: env).fetch("agent")
      equal([target, "schedule-pi", "high"], active.values_at("key", "agent", "reasoning_effort"))
      host.wait_for("saved Pi schedule run") do
        host.response("/agents/#{target}").last.dig("agent", "status") == "succeeded"
      end
      equal(200, host.response("/agents/#{target}/archive", {}).first)

      state = TnextStateFixture.open(host.state)
      before = schedule_state(state)
      [
        ["validate"],
        ["update", "adopted", "--name=Rejected"],
        ["create", "invalid", *definition, "--agent-key=#{target}", "--reasoning-effort=off"]
      ].each do |args|
        error = json_error(command, "schedule", *args, env: env)
        assert(error.include?("HTTP 400") && error.include?("Invalid Codex reasoning effort"), error)
        equal(before, schedule_state(state))
      end

      json_result(command, "schedule", "update", "adopted", "--reasoning-effort=low", env: env)
      before = schedule_state(state)
      equal({ "ok" => true }, json_result(command, "schedule", "validate", env: env))
      equal(before, schedule_state(state))
      assert(JSON.parse(before).fetch("schedules").first["last_target_key"] == target)
      fresh = json_result(command, "schedule", "run", "adopted", env: env).fetch("agent")
      equal(["codex", "low"], fresh.values_at("agent", "reasoning_effort"))
      assert(fresh.fetch("key") != target)
      host.wait_for("fresh Codex schedule run") do
        host.response("/agents/#{fresh.fetch('key')}").last.dig("agent", "status") == "succeeded"
      end
    end
  end
end

def verify_schedule_retargeting(command)
  Dir.mktmpdir("tnext-cli-schedule-retarget-") do |root|
    IsolatedHost.open(root, command) do |host|
      env, _, atlas = start_schedule_fixture(host)
      boreal = Pathname(host.env.fetch("HOME")) / "boreal"
      boreal.mkdir
      equal(201, host.response("/projects", { "key" => "boreal", "name" => "Boreal", "path" => boreal.to_s }).first)
      atlas_target, boreal_target = %w[atlas boreal].map do |project|
        status, body = host.response("/agents", { "project_key" => project, "prompt" => "Replacement session",
                                                  "model" => "fixture-model", "reasoning_effort" => "low" })
        equal(201, status)
        body.dig("agent", "key")
      end

      definition = ["--project-key=atlas", "--cron=1 9 * * *", "--message=Hold fixture", "--reasoning-effort=high"]
      json_result(command, "schedule", "create", "retarget", *definition, env: env)
      request = { "client_request_id" => "client-retarget-original" }
      status, original = host.response("/schedules/retarget/run", request)
      equal(200, status)
      original_target = original.dig("agent", "key")
      state = TnextStateFixture.open(host.state)
      before = schedule_state(state)
      error = json_error(command, "schedule", "update", "retarget", "--agent-key=#{atlas_target}", env: env)
      assert(error.include?("HTTP 409") && error.include?("Wait for the scheduled session"), error)
      equal(before, schedule_state(state))
      (atlas / "release-all").write("")
      host.wait_for("original schedule run") { host.response("/agents/#{original_target}").last.dig("agent", "status") == "succeeded" }

      before = schedule_state(state)
      error = json_error(command, "schedule", "update", "retarget", "--project-key=boreal", env: env)
      assert(error.include?("HTTP 400") && error.include?("scheduled session is unavailable for this project"), error)
      equal(before, schedule_state(state))
      ["atlas-agent-missing", boreal_target].each do |invalid|
        [
          ["update", "retarget", "--agent-key=#{invalid}"],
          ["create", "invalid", *definition, "--agent-key=#{invalid}"]
        ].each do |args|
          error = json_error(command, "schedule", *args, env: env)
          assert(error.include?("HTTP 400") && error.include?("scheduled session is unavailable for this project"), error)
          equal(before, schedule_state(state))
        end

        # Validate an older saved definition with an unavailable target without rewriting it.
        seeded = JSON.parse(before)
        seeded.fetch("schedules") << { "key" => "invalid", "project_key" => "atlas", "cron" => "1 9 * * *",
                                       "message" => "Fixture", "agent_key" => invalid }
        write_schedule_state(state, JSON.generate(seeded))
        invalid_bytes = schedule_state(state)
        error = json_error(command, "schedule", "validate", env: env)
        assert(error.include?("HTTP 400") && error.include?("scheduled session is unavailable for this project"), error)
        equal(invalid_bytes, schedule_state(state))
        write_schedule_state(state, before)
      end

      [["atlas", atlas_target, original_target, 2], ["boreal", boreal_target, atlas_target, 3]].each do |project, target, previous, count|
        updated = json_result(command, "schedule", "update", "retarget", "--project-key=#{project}",
                              "--agent-key=#{target}", "--message=Fixture", env: env).fetch("schedule")
        equal([project, target, previous, nil, count - 1],
              updated.values_at("project_key", "agent_key", "previous_target_key", "last_target_key", "run_count"))
        before = schedule_state(state)
        equal({ "ok" => true }, json_result(command, "schedule", "validate", env: env))
        equal(before, schedule_state(state))

        dispatched = json_result(command, "schedule", "run", "retarget", env: env)
        equal([project, target, "low"], dispatched.fetch("agent").values_at("project_key", "key", "reasoning_effort"))
        equal([target, count], dispatched.fetch("schedule").values_at("last_target_key", "run_count"))
        host.wait_for("retargeted schedule run") { host.response("/agents/#{target}").last.dig("agent", "status") == "succeeded" }
        equal(1, host.response("/agents/#{previous}").last.dig("agent", "run_count"))
      end

      # Replaying a completed request uses its original receipt even after a project change.
      status, replay = host.response("/schedules/retarget/run", request)
      equal(200, status)
      equal([original_target, original["run_id"], true], [replay.dig("agent", "key"), replay["run_id"], replay["replayed"]])
      [original_target, atlas_target, boreal_target].each do |target|
        equal([1, false], host.response("/agents/#{target}").last.fetch("agent").values_at("run_count", "archived"))
      end

      updated = json_result(command, "schedule", "update", "retarget", "--agent-key=", env: env).fetch("schedule")
      equal(["", boreal_target, nil], updated.values_at("agent_key", "previous_target_key", "last_target_key"))
      fresh = json_result(command, "schedule", "run", "retarget", env: env).fetch("agent")
      fresh_target = fresh.fetch("key")
      equal(["boreal", "high"], fresh.values_at("project_key", "reasoning_effort"))
      assert(fresh_target != boreal_target)
      host.wait_for("fresh run after detaching") { host.response("/agents/#{fresh_target}").last.dig("agent", "status") == "succeeded" }
      equal(1, host.response("/agents/#{boreal_target}").last.dig("agent", "run_count"))
    end
  end
end

def verify_dispatch_restart(command)
  Dir.mktmpdir("tnext-dispatch-restart-") do |root|
    IsolatedHost.open(root, command) do |host|
      env, clock, workspace = start_schedule_fixture(host)
      attrs = { "key" => "restart", "project_key" => "atlas", "cron" => "* * * * *", "message" => "Fixture message" }
      equal(201, host.response("/schedules", attrs).first)
      host.stop("KILL")
      local = TnextStateFixture.open(host.state)
      schedule = local.read("schedule", "restart")
      request_id = "client-restart-fixture"
      occurrence = "client-schedule-fixture"
      schedule["pending_dispatch"] = {
        "target" => "", "options" => { "project_key" => "atlas", "name" => "Restart fixture" },
        "message" => "Fixture message", "system_message" => "Check the scheduled workspace.", "requested_at" => clock.read.strip,
        "request_id" => occurrence, "manual_id" => request_id, "action" => "run", "automatic" => false
      }
      local.save_schedule(schedule)

      twice = []
      2.times do
        host.start
        status, result = host.response("/schedules/restart/run", { "client_request_id" => request_id })
        equal(200, status)
        key = result.dig("agent", "key")
        twice << result.values_at("occurrence_id", "run_id")
        host.wait_for("recovered schedule result") do
          host.response("/agents/#{key}").last.dig("agent", "status") == "succeeded"
        end
        host.stop
      end
      equal(occurrence, twice.first.first)
      equal(twice.first, twice.last)
      equal(1, (workspace / "launches").read.lines.length)
    end
  end
end

def verify_scheduler_context_recovery(command)
  Dir.mktmpdir("tnext-daemon-cutover-") do |root|
    IsolatedHost.open(root, command) do |host|
      _, clock, workspace = start_schedule_fixture(host)
      http = host.host
      host.stop
      assert(!http.alive?, "The HTTP host must be stopped during scheduler recovery")

      state = TnextStateFixture.open(host.state)
      source = "source-agent-0123456789abcdef01234567"
      target = "target-agent-0123456789abcdef01234567"
      request = "client-daemon-cutover"
      options = [source, false, false, false, "cutover"]
      record = { "phase" => "idle", "revision" => 1, "project_key" => "atlas", "workspace" => workspace.to_s,
                 "agent" => "codex", "prompt" => "Fixture message", "run_count" => 0 }
      state.save_agent(record.merge("key" => source))
      state.save_agent(record.merge("key" => target, "request_id" => request, "context_options" => options,
                                    "context_pending_at" => clock.read))
      due = "2026-06-01T02:02:00Z"
      state.save_schedule({ "key" => "cutover", "project_key" => "atlas", "status" => "scheduled",
                            "agent_key" => source, "last_target_key" => source, "next_due_at" => due,
                            "cron" => "* * * * *", "timezone" => "UTC", "message" => "Fixture message",
                            "pending_context_replacement" => { "request_id" => request, "options" => options } })
      generation = "b" * 32
      state.write("scheduler", "daemon", { "generation" => generation, "requested" => true, "interval" => 1 })
      host.start_process(command + ["--schedule-daemon", generation], root)
      host.wait_for("daemon to publish the pending target", timeout: 15) do
        schedule = state.read("schedule", "cutover")
        schedule["last_target_key"] == target && !schedule["pending_context_replacement"]
      end
      assert(!http.alive?, "The scheduler must recover the target independently")
      equal(nil, state.read("agent", target)["context_pending_at"])
      equal([target, due, nil], state.read("schedule", "cutover").values_at("agent_key", "next_due_at", "last_run_id"))

      clock.write(due)
      host.wait_for("replacement target to finish its due occurrence", timeout: 15) do
        state.read("schedule", "cutover")["last_finished_at"]
      end
      schedule = state.read("schedule", "cutover")
      equal([target, 1], schedule.values_at("last_target_key", "run_count"))
      equal([schedule.fetch("last_run_id"), "success"], state.read("agent", target).values_at("current_run_id", "result"))
      equal(nil, state.read("agent", source)["current_run_id"])
      equal(1, (workspace / "launches").read.lines.length)
      puts "PASS scheduler recovered a pending target and ran its next occurrence with the HTTP host stopped"
    end
  end
end

def verify_utf8_schedule_values(command)
  %w[C en_US.UTF-8].each do |locale|
    Dir.mktmpdir("tnext-cli-schedule-values-") do |root|
      IsolatedHost.open(root, command) do |host|
        env, = start_schedule_fixture(host, locale: locale)
        definition = ["--project-key=atlas", "--cron=1 9 * * *"]
        created = json_result(command, "schedule", "create", "utf8-fields", *definition, "--name", "Révision",
                              "--agent-name=Équipe", "--message=Réviser le résumé", "--system-message", "Contexte révisé",
                              env: env).fetch("schedule")
        equal(["Révision", "Équipe", "Réviser le résumé", "Contexte révisé"],
              created.values_at("name", "agent_name", "message", "system_message"))
        updated = json_result(command, "schedule", "update", "utf8-fields", "--name=日次", "--message", "Résumé corrigé",
                              env: env).fetch("schedule")
        equal(["日次", "Résumé corrigé"], updated.values_at("name", "message"))
        equal(updated, host.response("/schedules/utf8-fields").last.fetch("schedule"))

        state = TnextStateFixture.open(host.state)
        before = schedule_state(state)
        [
          ["--name", ["update", "utf8-fields", "--name", "\xFF".b]],
          ["--message", ["update", "utf8-fields", "--message=\xFF".b]],
          ["--system-message", ["create", "invalid", *definition, "--message=Fixture", "--system-message=\xC3".b]]
        ].each do |flag, args|
          equal("#{flag} must be valid UTF-8.", json_error(command, "schedule", *args, env: env, status: 64))
          equal(before, schedule_state(state))
        end
        equal(["utf8-fields"], json_result(command, "schedule", "list", env: env).fetch("schedules").map { |row| row["key"] })
      end
    end
  end
end

def verify_expired_schedule_time(command)
  Dir.mktmpdir("tnext-cli-expiry-") do |root|
    IsolatedHost.open(root, command) do |host|
      env = start_schedule_fixture(host).first.merge("TZ" => "UTC")
      equal(200, host.response("/settings/display-time-zone", { "time_zone" => "Asia/Jakarta" }, method: "PATCH").first)
      cutoff = "2026-01-01T18:30:00Z"
      json_result(command, "schedule", "create", "weekly-check", "--project-key=atlas", "--cron=0 9 * * *",
                  "--message=Fixture", "--ends-at=#{cutoff}", env: env)
      args = %w[schedule resume weekly-check]
      message = %(Schedule "weekly-check" ended at )
      equal(["", "HTTP 409: #{message}2026-01-02T01:30:00+07:00\n"], invoke(command, *args, env: env, status: 1))
      equal("HTTP 409: #{message}#{cutoff}", json_error(command, *args, env: env))
      status, error = host.response("/schedules/weekly-check/resume", {})
      equal([409, message + cutoff, cutoff], [status, error["error"], error.dig("details", "ends_at")])
    end
  end
end

def verify_schedules(command)
  Dir.mktmpdir("tnext-cli-schedules-") do |root|
    IsolatedHost.open(root, command) do |host|
      env, clock, workspace = start_schedule_fixture(host)
      equal({ "schedules" => [], "daemon" => { "status" => "stopped" } },
            json_result(command, "schedule", "list", env: env))
      key = "morning + check"
      definition = ["--project-key", "atlas", "--cron", "1 9 * * *", "--message=Fixture message"]
      created = json_result(command, "schedule", "create", key, *definition, env: env).fetch("schedule")
      equal([key, "local", "2026-06-01T09:01:00+07:00"],
            created.values_at("key", "timezone", "next_due_at"))
      verify_schedule_overrides(command, host, env, key, definition)
      [%w[--cron=bad], %w[--timezone=Asia/Jakarta], %w[--ends-at=bad], %w[--project-key=missing]].each do |invalid|
        assert(json_error(command, "schedule", "update", key, *invalid, env: env).include?("HTTP 400"))
      end
      assert(json_error(command, "schedule", "create", key, *definition, env: env).include?("Duplicate schedule key"))
      assert(json_error(command, "schedule", "create", "invalid", *definition, "--cron=bad", env: env).include?("invalid cron"))
      %w[update run archive pause resume].each do |action|
        error = json_error(command, "schedule", action, "missing", env: env)
        assert(error.include?("HTTP 404"), "#{action}: #{error}")
      end
      updated = json_result(command, "schedule", "update", key, "--timezone=UTC", "--name", "Morning check",
                            "--ends-at=2026-06-02T10:00:00Z", env: env).fetch("schedule")
      equal(["UTC", "2026-06-01T09:01:00Z", "Fixture message"], updated.values_at("timezone", "next_due_at", "message"))
      equal(["Updated schedule #{key}.\n", ""],
            invoke(command, "schedule", "update", key, "--timezone=local", "--ends-at=", env: env))
      paused = json_result(command, "schedule", "pause", key, env: env).fetch("schedule")
      equal(["paused", nil], paused.values_at("status", "ends_at"))
      assert(invoke(command, "schedule", "list", env: env).first.include?("#{key}\tpaused"))
      equal({ "ok" => true }, json_result(command, "schedule", "validate", env: env))

      encoded = URI.encode_www_form_component(key).gsub("+", "%20")
      verify_schedule_daemon(command, host, env, clock, workspace, encoded)
      resumed = json_result(command, "schedule", "resume", key, env: env).fetch("schedule")
      equal(["scheduled", "2026-06-02T09:01:00+07:00"], resumed.values_at("status", "next_due_at"))
      run = json_result(command, "schedule", "run", key, env: env)
      equal([true, true, false], run.values_at("accepted", "started", "queued"))
      assert(run["run_id"] && run.dig("agent", "key"))
      host.wait_for("fixture agent to finish") do
        host.response("/agents/#{run.dig('agent', 'key')}").last.dig("agent", "status") == "succeeded"
      end
      archived = json_result(command, "schedule", "archive", key, env: env).fetch("schedule")
      equal([key, "archived", 1], archived.values_at("key", "status", "run_count"))
      equal([], json_result(command, "schedule", "list", env: env)["schedules"])

      peer = { "key" => "fixture", "url" => host.origin, "token_env" => "TYCHO_FIXTURE_TOKEN" }
      TnextStateFixture.open(host.state).write("settings", "connected-servers", { "peers" => [peer] })
      named = env.merge("TYCHO_PORT" => nil, "TYCHO_FIXTURE_TOKEN" => host.token)
      result = json_result(command, "schedule", "list", "--include-archived", "--server", "fixture", env: named)
      equal([key, "adopted"].sort, result["schedules"].map { |row| row["key"] }.sort)
      assert(json_error(command, "schedule", "list", "--server", "fixture",
                        env: named.merge("TYCHO_FIXTURE_TOKEN" => "wrong")).include?("HTTP 401"))

      # The validation route must leave the daemon alone and preserve the
      # existing record route for a schedule with the same name.
      (host.state / "schedules").mkdir
      message_file = host.state / "schedules/message.md"
      message_file.write("Fixture file message")
      attrs = { "key" => "validate", "project_key" => "atlas", "cron" => "* * * * *",
                "message_file" => "schedules/message.md" }
      equal(201, host.response("/schedules", attrs).first)
      equal(200, host.response("/schedules/validate").first)
      message_file.unlink
      error = json_error(command, "schedule", "validate", "--server=fixture", env: named)
      assert(error.include?("message_file does not exist"))
      assert(json_error(command, "schedule", "daemon", "start", env: env).include?("message_file does not exist"))
      equal(["Scheduler daemon restart accepted.\nMissing message file for validate: schedules/message.md\n", ""],
            invoke(command, "schedule", "restart", env: env))
      host.wait_for("restart with a missing message file") do
        host.response("/schedules").last.dig("daemon", "status") == "running"
      end
      json_result(command, "schedule", "daemon", "stop", env: env)
      inline = json_result(command, "schedule", "update", "validate", "--message=Recovered inline",
                           "--server=fixture", env: named).fetch("schedule")
      equal(["inline", "Recovered inline"], inline.values_at("message_source", "message"))
      equal({ "ok" => true }, json_result(command, "schedule", "validate", env: env))

      equal("..", json_result(command, "schedule", "create", "..", *definition, env: env).dig("schedule", "key"))
      equal("Dot key", json_result(command, "schedule", "update", "..", "--name=Dot key", env: env).dig("schedule", "name"))
      assert(json_error(command, "schedule", "create", " -example", *definition, env: env, status: 64).include?("Use --"))
      equal("-example", json_result(command, "schedule", "create", "--", " -example", *definition, env: env).dig("schedule", "key"))
      paused = json_result(command, "schedule", "pause", "--", "-example", env: env).fetch("schedule")
      equal(["-example", "paused"], paused.values_at("key", "status"))
      equal("Trimmed", json_result(command, "schedule", "update", " .. ", "--name=Trimmed", env: env).dig("schedule", "name"))

      # A legacy key may also be a CLI option name.
      attrs = { "key" => "--json", "project_key" => "atlas", "cron" => "1 9 * * *", "message" => "Fixture" }
      equal(201, host.response("/schedules", attrs).first)
      equal(["Paused --json.\n", ""], invoke(command, "schedule", "pause", "--", "--json", env: env))
      resumed = json_result(command, "schedule", "resume", "--", "--json", env: env).fetch("schedule")
      equal(["--json", "scheduled"], resumed.values_at("key", "status"))
      updated = json_result(command, "schedule", "update", "--", "--json", "--message=- Item",
                            "--system-message=- Context", env: env).fetch("schedule")
      equal(["- Item", "- Context"], updated.values_at("message", "system_message"))
      verify_utf8_schedule_key(command, host, env, definition)
    end
  end
end

def verify_missing_files_on_restart(command)
  Dir.mktmpdir("tnext-schedule-restart-") do |root|
    IsolatedHost.open(root, command) do |host|
      env, clock, workspace = start_schedule_fixture(host)
      directory = host.state / "schedules"
      directory.mkdir
      %w[missing working other].each do |key|
        (directory / "#{key}.md").write("Original #{key}")
        attrs = { "key" => key, "project_key" => "atlas", "cron" => "* * * * *",
                  "message_file" => "schedules/#{key}.md" }
        equal(201, host.response("/schedules", attrs).first)
      end
      json_result(command, "schedule", "pause", "other", env: env)
      json_result(command, "schedule", "daemon", "start", "--interval", "1", env: env)
      host.wait_for("initial tick") { host.response("/schedules").last.dig("daemon", "last_result") }
      (directory / "missing.md").unlink
      (directory / "other.md").unlink
      restarted = json_result(command, "schedule", "restart", env: env)
      equal(%w[missing other].map { |key| { "key" => key, "path" => "schedules/#{key}.md" } },
            restarted.fetch("missing_message_files").sort_by { |file| file["key"] })
      clock.write("2026-06-01T02:01:00Z")
      rows = host.wait_for("working schedule") do
        rows = host.response("/schedules").last["schedules"].to_h { |row| [row["key"], row] }
        rows if rows["working"]["last_status"] == "succeeded" && rows["missing"]["skip_count"] == 1
      end
      equal(["scheduled", 0, "schedules/missing.md"], rows["missing"].values_at("status", "run_count", "missing_message_file"))
      equal(["paused", 0], rows["other"].values_at("status", "run_count"))
      json_result(command, "schedule", "pause", "working", env: env)
      (directory / "missing.md").write("Restored message")
      clock.write("2026-06-01T02:02:00Z")
      recovered = host.wait_for("restored schedule") do
        row = host.response("/schedules/missing").last["schedule"]
        row if row["last_status"] == "succeeded"
      end
      equal([1, 1, "2026-06-01T09:03:00+07:00"], recovered.values_at("run_count", "skip_count", "next_due_at"))
      json_result(command, "schedule", "daemon", "stop", env: env)
      prompts = (workspace / "schedule-prompts.jsonl").each_line.map { |line| JSON.parse(line) }
      equal(2, prompts.size)
      assert(prompts.first.include?("Original working") && prompts.last.include?("Restored message"))
    end
  end
end

list = ARGV == ["--list-parts"]
ARGV.clear if list
part = ARGV.shift(2).last if ARGV.first == "--part" && ARGV.size == 2
command = case ARGV
when []
  [RbConfig.ruby, File.join(ROOT, "app/server.rb")]
else
  abort "Usage: ruby test/http/runtime_cli_test.rb [--binary PATH | --list-parts | --part NAME]" unless ARGV.length == 2 && ARGV[0] == "--binary"
  [File.realpath(ARGV[1])]
end
checks = {
  "arguments" => lambda do
    verify_arguments(command)
    verify_migration_report(command)
    verify_settings_export(command)
    verify_schedule_arguments(command)
  end,
  "host" => lambda do
    verify_harness_catalogs(command)
    verify_catalog_probe_headings(command)
    verify_web_daemon(command)
    verify_hosts(command)
    verify_appearance(command)
    verify_slow_doctor(command)
  end,
  "schedule" => lambda do
    verify_expired_schedule_time(command)
    verify_schedules(command)
    verify_missing_files_on_restart(command)
    verify_inherited_schedule_settings(command)
    verify_archived_schedule_target(command)
  end,
  "recovery" => lambda do
    verify_schedule_retargeting(command)
    verify_utf8_schedule_values(command)
    verify_schedule_validation_recovery
    verify_dispatch_restart(command)
    verify_scheduler_context_recovery(command)
  end,
}
if list
  puts JSON.generate(checks.keys)
elsif Gem.win_platform?
  checks.fetch("arguments").call
  puts "PASS runtime CLI arguments. Provider and lifecycle fixtures require POSIX."
elsif part
  checks.fetch(part).call
  puts "PASS runtime CLI #{part}"
else
  checks.each_value(&:call)
  puts "PASS runtime CLI: help, version, settings export, harness catalogs, startup, diagnostics, restart, update, backdrop images and schedule lifecycle"
end
