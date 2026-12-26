# frozen_string_literal: true

require_relative "../support/local_state"

require "set"
require_relative "../support/assertions"
require_relative "../support/isolated_host"

include Assertions

def invoke(command, env, *args, status: 0, input: "", secrets: [])
  out, err, process = Open3.capture3(env, *command, *args, stdin_data: input, unsetenv_others: true)
  secrets.each { |secret| assert(!out.include?(secret) && !err.include?(secret), "CLI exposed a fixture credential") }
  assert(status == process.exitstatus, "#{args.inspect} exited #{process.exitstatus}, expected #{status}: #{out}#{err}")
  [out, err]
end

def server_json(command, env, *args, status: 0, **options)
  out, err = invoke(command, env, "server", *args, "--json", status: status, **options)
  equal("", err)
  result = JSON.parse(out)
  equal(false, result.fetch("ok")) unless status.zero?
  result
end

def check_arguments(command)
  env = ENV.slice("PATH", "SystemRoot", "WINDIR")
  assert(invoke(command, env, "--help").first.include?("server --help"))
  %w[login logout status verify].each do |action|
    assert(invoke(command, env, "server", action, "--help").first.start_with?("Usage: tycho-next server #{action}"))
  end
  [%w[login], %w[logout], %w[verify local], %w[status first second], %w[unknown], %w[verify ../first],
   %w[login first --token secret], %w[login first --no-verify], %w[migrate --all], %w[status --server first],
   ["status", "bad-\xff".b]].each do |args|
    server_json(command, env, *args, status: 64)
  end
end

def with_host(command, &block)
  Dir.mktmpdir("tnext-server-cli-") { |root| IsolatedHost.open(root, command, &block) }
end

def check_incomplete_response(command)
  Dir.mktmpdir("tnext-server-cli-response-") do |state|
    listener = TCPServer.new("127.0.0.1", 0)
    worker = Thread.new do
      2.times do
        client = listener.accept
        while (line = client.gets) && line != "\r\n"
          # Read the request headers before replying.
        end
        client.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 11\r\nConnection: close\r\n\r\n{\"ok\":true}")
        client.close
      end
    end
    env = ENV.slice("PATH", "SystemRoot", "WINDIR").merge("TYCHO_STATE_DIR" => state,
                                                          "TYCHO_PORT" => listener.addr[1].to_s)
    assert(server_json(command, env, "status", "fixture", status: 1).fetch("error").include?("credential metadata"))
    assert(server_json(command, env, "verify", "fixture", status: 1).fetch("error").include?("confirm verification"))
    worker.value
  ensure
    worker&.kill
    listener&.close
  end
end

def check_credentials(command, host, first, second)
  state = TnextStateFixture.open(host.state)
  peers = [
    { "key" => "first", "url" => first.origin, "token_env" => nil },
    { "key" => "second", "url" => second.origin, "token_env" => "FIXTURE_PEER_TOKEN" },
    { "key" => "legacy", "url" => second.origin, "token" => second.token },
    { "key" => "missing", "url" => second.origin, "token_env" => "FIXTURE_MISSING_TOKEN" },
    { "key" => "moved", "url" => second.origin, "credential" => { "url" => first.origin, "token" => first.token } }
  ].map { |peer| { "name" => peer.fetch("key"), "icon" => "server" }.merge(peer) }
  state.write("settings", "connected-servers", { "peers" => peers })
  host.env["FIXTURE_PEER_TOKEN"] = second.token
  host.start
  env = host.env.merge("TYCHO_PORT" => URI(host.origin).port.to_s)
  secrets = [host.token, first.token, second.token]
  cli = ->(*args, **options) { server_json(command, env, *args, secrets: secrets, **options) }

  rows = cli.call("status").fetch("servers")
  equal(%w[first legacy missing moved second], rows.map { |row| row.fetch("key") })
  equal(%w[none inline external none external], rows.map { |row| row.fetch("source") })
  equal(%w[missing configured missing missing configured], rows.map { |row| row.fetch("state") })
  equal(first.origin, cli.call("status", "first").fetch("server").fetch("url"))
  assert(invoke(command, env, "server", "status", "second", secrets: secrets).first.include?("second\texternal"))
  assert(cli.call("status", "unknown", status: 1).fetch("error").include?("HTTP 404"))
  equal(401, host.response("/server/credentials", token: nil).first)
  equal(401, host.response("/servers/first/credentials", method: "DELETE", token: nil).first)

  cli.call("verify", "first", status: 1)
  cli.call("verify", "moved", status: 1)
  assert(cli.call("verify", "missing", status: 1).fetch("error").include?("environment token is unavailable"))
  cli.call("login", "first", input: "", status: 1)
  cli.call("login", "first", input: "bad token\n", status: 1)
  cli.call("login", "first", input: "#{first.token}\n#{second.token}\n", status: 1)
  cli.call("login", "first", input: "#{second.token}\n", status: 1)
  equal("none", cli.call("status", "first").dig("server", "source"))
  equal(true, cli.call("login", "first", input: "#{first.token}\n").fetch("stored"))
  equal(true, cli.call("verify", "first").fetch("verified"))
  cli.call("login", "first", input: second.token, status: 1)
  equal("stored", cli.call("verify", "first").dig("server", "source"))
  equal("first", JSON.parse(invoke(command, env, "doctor", "--server", "first", "--json", secrets: secrets).first).fetch("server"))

  equal("external", cli.call("verify", "second").dig("server", "source"))
  cli.call("login", "second", input: first.token, status: 1)
  result = cli.call("logout", "second")
  equal(false, result.fetch("removed"))
  equal("external", result.dig("server", "source"))
  equal(true, cli.call("verify", "second").fetch("verified"))
  assert(invoke(command, env, "server", "logout", "missing", secrets: secrets).first.include?("Environment credential: missing."))

  equal("inline", cli.call("verify", "legacy").dig("server", "source"))
  cli.call("login", "legacy", input: second.token)
  legacy = state.read("settings", "connected-servers").fetch("peers").find { |peer| peer["key"] == "legacy" }
  equal(false, legacy.key?("token"))
  equal("stored", cli.call("verify", "legacy").dig("server", "source"))
  equal(0o600, (host.state / TnextLocalState::DATABASE_NAME).stat.mode & 0o777)

  equal(true, cli.call("logout", "first").fetch("removed"))
  equal(false, cli.call("logout", "first").fetch("removed"))
  cli.call("verify", "first", status: 1)
  invoke(command, env, "doctor", "--server", "first", "--json", status: 1, secrets: secrets)
  host.stop
  host.start
  env["TYCHO_PORT"] = URI(host.origin).port.to_s
  equal("none", cli.call("status", "first").dig("server", "source"))
  equal(true, cli.call("verify", "legacy").fetch("verified"))
end

command = if ARGV.empty?
            [RbConfig.ruby, File.expand_path("../../app/server.rb", __dir__)]
          elsif ARGV.length == 2 && ARGV[0] == "--binary"
            [File.realpath(ARGV[1])]
          else
            abort "Usage: ruby test/http/server_cli_test.rb [--binary PATH]"
          end
check_arguments(command)
if Gem.win_platform?
  puts "PASS server CLI arguments. Host fixtures require POSIX process sessions."
  exit
end

check_incomplete_response(command)
with_host(command) do |first|
  with_host(command) do |second|
    first.start
    second.start
    with_host(command) { |host| check_credentials(command, host, first, second) }
  end
end
puts "PASS server CLI: selection, authentication, private credential lifecycle and legacy promotion"
