# frozen_string_literal: true

require_relative "../support/local_state"
require_relative "local_state_migration_test"

require "fileutils"
require "json"
require "net/http"
require "open3"
require "optparse"
require "rbconfig"
require "securerandom"
require "socket"
require "timeout"
require "tmpdir"

ROOT = File.expand_path("../..", __dir__)
TOKEN = "fixture-host-token"
HTML = "text/html; charset=utf-8"
JSON_TYPE = "application/json"

def server_env(state, token_file = nil)
  { "TYCHO_STATE_DIR" => state, "TYCHO_PORT" => "0", "TYCHO_TOKEN_FILE" => token_file,
    "TYCHO_CODEX" => File.join(state, "fixture-codex"), "TYCHO_GITHUB_TOKEN" => nil, "TYCHO_REMOTE_TOKEN" => nil }
end

def stop_server(child)
  # CRuby on Windows supports KILL for child processes.
  if child.alive? && !Gem.win_platform?
    Process.kill("TERM", child.pid)
    return if child.join(3)
  end
  Process.kill("KILL", child.pid) if child.alive?
rescue Errno::ESRCH
  # The child exited between the liveness check and the signal.
ensure
  raise "fixture server #{child.pid} did not exit after cleanup" unless child.join(3)
end

def with_server_process(command, state, token_file)
  env = server_env(state, token_file)
  # A single string is parsed as a command line, including spaces in the install path.
  executable, *args = command
  input, output, child = Open3.popen2e(env, [executable, executable], *args, chdir: state)
  begin
    input.close
    yield output, child
  ensure
    begin
      stop_server(child)
    ensure
      output.close
    end
  end
end

def with_server(command, state, access:, token_file: nil)
  with_server_process(command, state, token_file) do |output, _child|
    startup = Timeout.timeout(10) { output.gets }
    match = %r{\ATycho Next listening on http://127\.0\.0\.1:([0-9]+)\s*\z}.match(startup.to_s)
    raise "server did not start: #{startup.inspect}" unless match

    mode = Timeout.timeout(10) { output.gets }
    raise "unexpected access mode: #{mode.inspect}" unless mode == "Access: #{access}\n"

    yield Integer(match[1])
  end
end

def request(port, path, authorization: nil, method: Net::HTTP::Get, body: nil)
  http = Net::HTTP.new("127.0.0.1", port, nil)
  http.open_timeout = 3
  http.read_timeout = 3
  http.max_retries = 0
  request = method.new(path)
  request["Authorization"] = authorization if authorization
  if body
    request["Content-Type"] = JSON_TYPE
    request.body = body
  end
  http.request(request)
end

def expect_response(label, response, status, type, body = nil)
  raise "#{label}: expected #{status}, got #{response.code}" unless response.code.to_i == status
  raise "#{label}: unexpected Content-Type #{response['Content-Type'].inspect}" unless response["Content-Type"] == type

  bytes = response.body.bytesize
  raise "#{label}: Content-Length does not match #{bytes} body bytes" unless response["Content-Length"] == bytes.to_s

  actual = type == JSON_TYPE ? JSON.parse(response.body) : response.body.dup.force_encoding("UTF-8")
  raise "#{label}: unexpected response body" unless body.nil? || body == actual

  actual
end

def expect_raw_error(port, input, status, message, request_body: nil)
  head, body = TCPSocket.open("127.0.0.1", port) do |socket|
    socket.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1) if request_body
    socket.write(input)
    if request_body
      # Let the host read the headers before sending the body.
      sleep 0.01
      socket.write(request_body)
    end
    Timeout.timeout(5) { socket.read }.split("\r\n\r\n", 2)
  end
  raise "expected raw HTTP #{status}" unless head&.start_with?("HTTP/1.1 #{status} ")
  raise "expected JSON error" unless head.include?("\r\nContent-Type: application/json\r\n")
  raise "expected complete error body" unless body && head[/\r\nContent-Length: (\d+)\r\n/, 1] == body.bytesize.to_s
  raise "unexpected raw error body" unless JSON.parse(body) == { "error" => message }
end

def fixture(state)
  workspaces = File.join(state, "workspaces")
  paths = %w[delta café empty ignored].to_h do |name|
    path = File.join(workspaces, name)
    FileUtils.mkdir_p(path)
    [name, path]
  end
  catalog = {
    "groups" => { "Quiet" => { "hidden" => true } },
    "projects" => [
      { "key" => "delta", "name" => "Delta", "path" => paths.fetch("delta"), "group" => "  Design  " },
      { "key" => "quiet", "path" => paths.fetch("ignored"), "group" => "Quiet" },
      { "key" => "cafe", "name" => nil, "path" => paths.fetch("café") },
      { "key" => "empty", "path" => paths.fetch("empty"), "group" => "Quiet", "hidden" => false },
      { "key" => "hidden", "path" => paths.fetch("ignored"), "hidden" => true }
    ],
    "agents" => [
      { "project_key" => "delta", "unread" => true, "running" => true },
      { "project_key" => "delta", "unread" => false, "running" => true },
      { "project_key" => "delta", "unread" => true },
      { "project_key" => "cafe" },
      { "project_key" => "quiet", "running" => true }
    ]
  }
  expected = {
    "projects" => [
      {
        "key" => "delta", "name" => "Delta", "group" => "Design", "path" => paths.fetch("delta"),
        "status" => "configured", "agent_count" => 3, "unread_agent_count" => 2, "running_agent_count" => 2
      },
      {
        "key" => "cafe", "name" => "café", "group" => nil, "path" => paths.fetch("café"),
        "status" => "configured", "agent_count" => 1, "unread_agent_count" => 0, "running_agent_count" => 0
      },
      {
        "key" => "empty", "name" => "empty", "group" => "Quiet", "path" => paths.fetch("empty"),
        "status" => "configured", "agent_count" => 0, "unread_agent_count" => 0, "running_agent_count" => 0
      }
    ]
  }
  [catalog, expected]
end

def assert_protected(port, state, catalog, expected, shell)
  unauthorized = { "error" => "Unauthorized" }
  valid = "Bearer #{TOKEN}"

  root = expect_response("first request /", request(port, "/"), 200, HTML, shell)
  unless root.lstrip.match?(/\A<!doctype html>/i) && root.include?("<title>Tycho - Factorio for Agents</title>")
    raise "expected the committed Remote UI shell"
  end
  expect_response("anonymous shell /ui", request(port, "/ui"), 200, HTML, root)
  expect_response("anonymous shell /ui/", request(port, "/ui/"), 200, HTML, root)
  expect_response("public shell with an invalid token", request(port, "/ui/?fixture=1", authorization: "Bearer wrong"), 200, HTML, root)

  wrong = TOKEN.sub("host", "fake")
  { "no header" => nil, "invalid bearer token" => "Bearer #{wrong}",
    "invalid bare token" => wrong, "wrong scheme" => "Basic #{TOKEN}" }.each do |label, header|
    expect_response(label, request(port, "/projects", authorization: header), 401, JSON_TYPE, unauthorized)
    expect_response("restart with #{label}", request(port, "/server/restart", authorization: header,
                    method: Net::HTTP::Post, body: "{}"), 401, JSON_TYPE, unauthorized)
  end
  expect_response("token in query", request(port, "/projects?token=#{TOKEN}"), 401, JSON_TYPE, unauthorized)
  expect_response("non-GET shell needs auth", request(port, "/ui", method: Net::HTTP::Post), 401, JSON_TYPE, unauthorized)
  expect_response("restart disabled", request(port, "/server/restart", authorization: valid,
                  method: Net::HTTP::Post, body: "{}"), 409, JSON_TYPE)
  expect_response("authorized unknown route", request(port, "/missing", authorization: valid), 404, JSON_TYPE, { "error" => "Not found" })
  expect_response("project list", request(port, "/projects", authorization: valid), 200, JSON_TYPE, expected)
  expect_response("valid bare token", request(port, "/projects", authorization: TOKEN), 200, JSON_TYPE, expected)
  expect_response("case-insensitive Bearer scheme", request(port, "/projects/?fixture=1", authorization: "bEaReR #{TOKEN}"), 200, JSON_TYPE, expected)
  split_post = "POST /missing HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n"
  expect_raw_error(port, split_post + "\r\n", 401, "Unauthorized", request_body: "{}")
  expect_raw_error(port, split_post + "Authorization: #{valid}\r\n\r\n", 404, "Not found", request_body: "{}")

  post = { method: Net::HTTP::Post, body: "{}" }
  expect_response("unknown JSON POST needs auth", request(port, "/missing", **post), 401, JSON_TYPE, unauthorized)
  expect_response("authorized unknown JSON POST", request(port, "/missing", authorization: valid, **post), 404, JSON_TYPE, { "error" => "Not found" })

  start = "GET /projects HTTP/1.1\r\nHost: localhost\r\n"
  expect_raw_error(port, start + "Authorization: #{valid}\r\nAuthorization: #{valid}\r\n\r\n", 400, "Bad request")
  expect_raw_error(port, start + "Content-Length: 0\r\nContent-Length: 0\r\n\r\n", 400, "Bad request")
  expect_raw_error(port, start + "Authorization: #{valid}\x00\r\n\r\n", 401, "Unauthorized")
  padding = "a" * (64 * 1024)
  expect_raw_error(port, start + "X-Padding: #{padding}\r\n\r\n", 413, "Content Too Large")
  expect_raw_error(port, start, 408, "Request Timeout")

  state.write("settings", "catalog", "{")
  expect_response("catalog is read after auth", request(port, "/projects"), 401, JSON_TYPE, unauthorized)
  expect_response("malformed catalog", request(port, "/projects", authorization: valid), 500, JSON_TYPE, { "error" => "Internal server error" })
  state.write("settings", "catalog", { "projects" => [] })
  expect_response("empty refreshed catalog", request(port, "/projects", authorization: valid), 200, JSON_TYPE, { "projects" => [] })
  state.write("settings", "catalog", catalog)
  root
end

def expect_startup_failure(command, state, message, token_file = nil)
  with_server_process(command, state, token_file) do |output, child|
    result = Timeout.timeout(10) { output.read }
    raise "server did not exit after a startup failure" unless child.join(3)
    unless child.value.exitstatus == 1 && result.strip == message
      raise "expected startup exit 1 with #{message.inspect}, got #{child.value.inspect} and #{result.inspect}"
    end
  end
end

def update_prompt_defaults(app, defaults)
  catalog = File.join(app, "managed_prompts.rb")
  source = File.read(catalog)
  defaults.each do |key, value|
    source.sub!(/^    "#{key}" => .+,$/, "    #{key.dump} => #{value.dump},")
  end
  File.write(catalog, source)
end

def verify_prompt_defaults(entry, state)
  path = "/settings/managed-prompts"
  read = lambda do |port|
    expect_response("managed prompts", request(port, path), 200, JSON_TYPE).fetch("managed_prompts")
  end
  save = lambda do |port, revision, prompts, status = 200|
    body = JSON.generate("revision" => revision, "prompts" => prompts)
    response = request(port, path, method: Net::HTTP::Patch, body: body)
    expect_response("save managed prompts", response, status, JSON_TYPE)
  end
  overrides = { "resume" => "Continue here.", "delegated_reports" => "Child results" }
  edited = with_server([RbConfig.ruby, entry], state, access: "anonymous loopback") do |port|
    save.call(port, read.call(port).fetch("revision"), overrides).fetch("managed_prompts")
  end

  # Only the hidden default changes. The open editor still has the old text and revision.
  app = File.join(File.dirname(state), "updated-app")
  FileUtils.cp_r(File.dirname(entry), app)
  command = [RbConfig.ruby, File.join(app, "server.rb")]
  update_prompt_defaults(app, "resume" => "Changed resume default")
  with_server(command, state, access: "anonymous loopback") do |port|
    save.call(port, edited.fetch("revision"), { "resume" => edited.dig("defaults", "resume") }, 409)
    current = read.call(port)
    raise "Stale reset changed the prompts" unless current.fetch("prompts") == edited.fetch("prompts")
    raise "Missing changed default" unless current.dig("defaults", "resume") == "Changed resume default"
    save.call(port, current.fetch("revision"), "resume" => current.dig("defaults", "resume"))
  end
  stored = TnextStateFixture.open(state).read("settings", "managed-prompts")
  raise "Expected only the remaining override" unless stored == overrides.except("resume")

  # Restart the same database with a new version of the prompt catalog.
  defaults = { "resume" => "New resume default", "delegated_reports" => "New report default" }
  update_prompt_defaults(app, defaults)
  with_server(command, state, access: "anonymous loopback") do |port|
    current = read.call(port)
    defaults.each do |key, value|
      raise "Expected updated default for #{key}" unless current.dig("defaults", key) == value
    end
    raise "Reset prompt did not follow the new default" unless current.dig("prompts", "resume") == defaults["resume"]
    raise "Lost report override" unless current.dig("prompts", "delegated_reports") == overrides["delegated_reports"]
  end
end

def create_recovery_agent(port, prompt, parent: nil, start: false)
  body = { "project_key" => "delta", "prompt" => prompt, "start" => start }
  body["parent_agent_key"] = parent if parent
  response = request(port, "/agents", method: Net::HTTP::Post, body: JSON.generate(body))
  expect_response("create agent", response, 201, JSON_TYPE).fetch("agent").fetch("key")
end

def verify_agent_recovery(command, state, local)
  provider = File.join(ROOT, "test/fixtures/worker_provider.rb")
  File.write(File.join(state, "fixture-codex"), "#!#{RbConfig.ruby}\nload #{provider.dump}\n", perm: 0o700)
  parent = nil
  keys = with_server(command, state, access: "anonymous loopback") do |port|
    parent = create_recovery_agent(port, "parent", start: true)
    Timeout.timeout(10) { sleep 0.05 until local.read("agent", parent)["phase"] == "finished" }
    %w[queue agent focus complete legacy].map { |prompt| create_recovery_agent(port, prompt) }
  end
  queue, agent, focus, complete, legacy = keys
  keys.each do |key|
    record = local.read("agent", key)
    record.merge!("revision" => 7, "queue_revision" => 3)
    if key == queue
      record.merge!("queue_hold" => false,
                    "queue_entries" => [{ "id" => SecureRandom.uuid, "source" => "user", "state" => "queued",
                                          "prompt" => "queue", "accepted_queued" => true }])
    else
      record.merge!("phase" => "pending", "run_count" => 1, "current_run_id" => SecureRandom.uuid,
                    "started_at" => record.fetch("created_at"))
      Dir.mkdir(File.join(state, "agent-runs", key), 0o700)
    end
    local.write("focus", key, { "revision" => 2, "sections" => [] })
    local.save_agent(record)
  end
  # Restore one older component per interrupted operation.
  local.write("agent", queue, local.read("agent", queue).merge("queue_revision" => 2))
  local.write("agent", agent, local.read("agent", agent).merge("revision" => 6))
  local.write("focus", focus, { "revision" => 1, "sections" => [] })
  local.write("focus", complete, { "revision" => 4, "sections" => [] })
  # Earlier versions saved pending work without a recovery checkpoint.
  local.delete("agent-recovery", legacy)
  expected = { queue => "Queue revision mismatch", agent => "Agent revision mismatch", focus => "Focus revision moved back" }
  saved = expected.keys.to_h { |key| [key, local.read("agent", key)] }
  launches = File.join(state, "workspaces", "delta", "provider-launches.jsonl")
  2.times do |restart|
    with_server(command, state, access: "anonymous loopback") do |port|
      create_recovery_agent(port, "child", parent: parent, start: true) if restart.zero?
      Timeout.timeout(10) do
        sleep 0.05 until [complete, legacy].all? { |key| local.read("agent", key)["phase"] == "finished" }
        loop do
          current = local.read("agent", parent)
          break if current["run_count"] == 2 && current["phase"] == "finished"
          sleep 0.05
        end
      end
      replies = local.read("agent", parent).fetch("queue_entries").select { |entry| entry["source"] == "delegation_callback" }
      raise "parent did not complete exactly one reply" unless replies.map { |entry| entry["state"] } == ["completed"]
      expected.each_key do |key|
        expect_response("read held agent", request(port, "/agents/#{key}"), 200, JSON_TYPE)
      end
      expect_response("held agent rejects new work", request(port, "/agents/#{agent}/messages",
                      method: Net::HTTP::Post, body: JSON.generate("prompt" => "more work")), 409, JSON_TYPE)
      env = server_env(state).merge("TYCHO_PORT" => port.to_s, "TYCHO_HOST" => "127.0.0.1")
      out, err, status = Open3.capture3(env, *command, "doctor", "--json")
      raise "doctor failed: #{err}" unless status.success?
      holds = JSON.parse(out).dig("setup", "agent_recovery_holds")
      prompts = File.readlines(launches).map { |line| JSON.parse(line).fetch("prompt").lines.first.strip }
      expected_prompts = ["parent", "complete", "legacy", "child", "[TYCHO QUEUE WORK CONTRACT]"]
      raise "unexpected provider launches: #{prompts.inspect}" unless prompts.sort == expected_prompts.sort
      actual = holds.to_h { |hold| hold.values_at("agent_key", "reason") }
      raise "unexpected recovery holds: #{holds.inspect}" unless actual == expected
      saved.each { |key, record| raise "interrupted run changed" unless local.read("agent", key) == record }
    end
  end
end

def verify_runtime(command, state, shell)
  local = TnextStateFixture.open(state)
  token_file = File.join(state, "remote-token")
  catalog, expected = fixture(state)
  local.write("settings", "catalog", catalog)
  File.write(token_file, "#{TOKEN}\n", perm: 0o600)

  actual_shell = with_server(command, state, access: "token required") do |port|
    assert_protected(port, local, catalog, expected, shell)
  end

  File.write(token_file, "\n")
  expect_startup_failure(command, state, "The private token file must contain one token")
  File.unlink(token_file)

  with_server(command, state, access: "anonymous loopback") do |port|
    expect_response("anonymous project list", request(port, "/projects"), 200, JSON_TYPE, expected)
  end

  explicit_file = File.join(state, "explicit-token")
  expect_startup_failure(command, state, "Cannot read the configured token file", explicit_file)
  Dir.mkdir(explicit_file)
  expect_startup_failure(command, state, "Cannot read the configured token file", explicit_file)
  Dir.rmdir(explicit_file)
  File.symlink(explicit_file, token_file)
  expect_startup_failure(command, state, "Cannot read the configured token file")
  File.unlink(token_file)

  File.write(explicit_file, "#{TOKEN}\n", perm: 0o600)
  with_server(command, state, access: "token required", token_file: explicit_file) do |port|
    expect_response("explicit token requires auth", request(port, "/projects"), 401, JSON_TYPE, { "error" => "Unauthorized" })
    expect_response("explicit token accepted", request(port, "/projects", authorization: TOKEN), 200, JSON_TYPE, expected)
  end
  # The synthetic provider uses a shebang and Process.getpgrp.
  if Gem.win_platform?
    puts "Agent recovery fixture requires POSIX process groups."
  else
    verify_agent_recovery(command, state, local)
  end
  actual_shell
end

compiler = nil
binary = nil
shell_revision = nil
OptionParser.new do |options|
  options.banner = "Usage: ruby test/http/host_runtime_test.rb [--shell-revision COMMIT] [--spinel COMPILER | --binary FILE]"
  options.on("--shell-revision COMMIT") { |revision| shell_revision = revision }
  options.on("--spinel COMPILER") { |path| compiler = File.expand_path(path) }
  options.on("--binary FILE") { |path| binary = File.realpath(path) }
end.parse!
abort "Unexpected argument: #{ARGV.first}" unless ARGV.empty?
abort "Choose one of --spinel and --binary" if compiler && binary

Dir.mktmpdir("tnext-host-") do |tmp|
  entry = File.join(ROOT, "app/server.rb")
  if shell_revision
    commit, status = Open3.capture2e("git", "rev-parse", "--verify", "--end-of-options", "#{shell_revision}^{commit}", chdir: ROOT)
    abort "Cannot resolve --shell-revision to a local commit" unless status.success?

    shell_source, status = Open3.capture2e("git", "show", "#{commit.strip}:app/remote_ui.rb", chdir: ROOT)
    abort "Commit does not contain app/remote_ui.rb" unless status.success?

    FileUtils.cp_r(File.join(ROOT, "app"), tmp)
    entry = File.join(tmp, "app/server.rb")
    File.binwrite(File.join(tmp, "app/remote_ui.rb"), shell_source)
    puts "Shell provider: #{commit.strip}:app/remote_ui.rb"
  else
    abort "Integrate app/remote_ui.rb or supply --shell-revision COMMIT" unless File.file?(File.join(ROOT, "app/remote_ui.rb"))

    puts "Shell provider: app/remote_ui.rb"
  end

  state = File.join(tmp, "ruby-state")
  Dir.mkdir(state, 0o700)
  ruby_shell = verify_runtime([RbConfig.ruby, entry], state, nil)
  prompt_state = File.join(tmp, "prompt-state")
  Dir.mkdir(prompt_state, 0o700)
  TnextStateFixture.open(prompt_state).write("settings", "catalog", { "projects" => [] })
  verify_prompt_defaults(entry, prompt_state)
  puts "PASS Ruby #{RUBY_VERSION}: first request, auth modes, project catalog and HTTP timeouts"

  if compiler
    binary = File.join(tmp, "tycho-next")
    abort "Spinel compilation failed" unless system(compiler, entry, "--require-gate", "--no-inline-hot", "-O", "0", "-o", binary)
  end

  if binary
    state = File.join(tmp, "native-state")
    Dir.mkdir(state, 0o700)
    verify_runtime([binary], state, ruby_shell)
    puts "PASS Spinel: first request, auth modes, project catalog and HTTP timeouts"
  end
end
