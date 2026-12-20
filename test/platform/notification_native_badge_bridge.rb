# frozen_string_literal: true

require "base64"
require "digest"
require "fileutils"
require "json"
require "net/http"
require "open3"
require "securerandom"
require "timeout"
require "tmpdir"

abort "Usage: ruby #{__FILE__} MAC_BINARY LINUX_BROWSER_DIR EVIDENCE_DIR" unless ARGV.length == 3
abort "The native badge check requires a macOS host" unless RUBY_PLATFORM.include?("darwin")
binary, browser = ARGV.first(2).map { |file| File.realpath(file) }
output = File.expand_path(ARGV.fetch(2))
source = File.realpath("../..", __dir__)
FileUtils.mkdir_p(output)

# Reuse the prior successful Linux browser origin and profile name. The Mac
# server uses a fresh kernel-assigned port in a different network namespace.
browser_port = "43075"
prefix = "TNEXT_BRIDGE "
hop_headers = %w[connection keep-alive proxy-authenticate proxy-authorization te trailer transfer-encoding upgrade content-length]

def relay(port, message, hop_headers)
  path = message.fetch("path")
  method = message.fetch("method")
  raise ArgumentError unless path.start_with?("/") && !path.start_with?("//") && %w[GET HEAD POST PUT].include?(method)

  payload = Base64.strict_decode64(message.fetch("body"))
  headers = message.fetch("headers").reject { |name, _| hop_headers.include?(name.downcase) }
  headers["accept-encoding"] = "identity"
  request = Net::HTTPGenericRequest.new(method, !payload.empty?, method != "HEAD", path, headers)
  request.body = payload unless payload.empty?
  response = Net::HTTP.start("127.0.0.1", port, nil, open_timeout: 4, read_timeout: 15) { |http| http.request(request) }
  { id: message.fetch("id"), status: response.code.to_i,
    headers: response.to_hash.reject { |name, _| hop_headers.include?(name) },
    body: Base64.strict_encode64(response.body.to_s) }
rescue ArgumentError, IOError, SystemCallError, Timeout::Error => error
  warn "bridge request failed (#{error.class})"
  { id: message.fetch("id"), status: 502, headers: {}, body: "" }
end

exit_code = 1
Dir.mktmpdir("tnext-native-badge-") do |root|
  state = File.join(root, "state")
  workspace = File.join(root, "workspace")
  FileUtils.mkdir_p([state, workspace])
  token = SecureRandom.hex(24)
  File.write(File.join(state, "remote-token"), token, perm: 0o600)
  File.write(File.join(state, "catalog.json"), JSON.generate(projects: [
    { key: "fixture", name: "Desktop fixture", path: workspace, agent: "codex" }
  ]))
  File.write(File.join(workspace, "expected-prompt"), "Disposable launcher badge fixture")
  File.write(File.join(workspace, "proof"), "launcher fixture")
  codex = File.join(root, "codex")
  FileUtils.cp(File.join(__dir__, "../fixtures/daily_codex.rb"), codex)
  File.chmod(0o700, codex)

  native_env = { "HOME" => root, "TMPDIR" => root, "PATH" => ENV.fetch("PATH"),
    "LC_ALL" => "en_US.UTF-8", "TNEXT_HOST" => "127.0.0.1", "TNEXT_PORT" => "0",
    "TNEXT_PUBLIC_URL" => "http://127.0.0.1:#{browser_port}", "TNEXT_STATE_DIR" => state, "TNEXT_CODEX" => codex }
  Open3.popen3(native_env, binary, chdir: root, unsetenv_others: true) do |native_in, native_out, native_err, native|
    native_in.close
    err = Thread.new { IO.copy_stream(native_err, $stderr) }
    port = Timeout.timeout(12) do
      native_out.each_line do |line|
        match = line.match(/listening on http:\/\/127\.0\.0\.1:(\d+)/)
        break match[1].to_i if match
      end
    end
    abort "The native fixture did not start on loopback" unless port.is_a?(Integer)
    puts JSON.generate(phase: "native-host", binary_sha256: Digest::SHA256.file(binary).hexdigest,
      host: "macOS Spinel", host_bound_loopback: true, browser_origin: "http://127.0.0.1:#{browser_port}",
      transport: "Docker stdin/stdout, network none", authentication: "disposable fixture token")
    $stdout.flush

    docker_env = { "TNEXT_BRIDGE_BROWSER_PORT" => browser_port, "TNEXT_BRIDGE_TOKEN" => token }
    docker = %W[docker --context orbstack run --rm -i --network none --shm-size=256m
      -e TNEXT_BRIDGE_BROWSER_PORT -e TNEXT_BRIDGE_TOKEN -e TNEXT_TEST_CHROMIUM=/browser/chrome
      --mount type=bind,source=#{browser},target=/browser,readonly
      --mount type=bind,source=#{source},target=/src,readonly
      --mount type=bind,source=#{output},target=/evidence
      tnext-notification-desktop:launcher dbus-run-session --
      node /src/test/browser/notification_desktop.cjs /src /evidence --badge-only --require-badge]
    Open3.popen2(docker_env, *docker) do |container_in, container_out, container|
      lock = Mutex.new
      requests = []
      container_out.each_line do |line|
        unless line.start_with?(prefix)
          puts line
          $stdout.flush
          next
        end
        request = JSON.parse(line.delete_prefix(prefix))
        requests << Thread.new(request) do |message|
          response = relay(port, message, hop_headers)
          lock.synchronize { container_in.puts(JSON.generate(response)); container_in.flush }
        rescue Errno::EPIPE
          nil
        end
      end
      requests.each(&:value)
      container_in.close
      exit_code = container.value.exitstatus || 1
    end

    launches = File.join(workspace, "launches.jsonl")
    completions = File.exist?(launches) ? File.readlines(launches).length : 0
    abort "Expected two local worker invocations" if exit_code.zero? && completions != 2

    puts JSON.generate(phase: "native-worker", fixture_invocations: completions, external_provider: false,
      container_exit: exit_code)
  ensure
    Process.kill("TERM", native.pid) if native&.alive?
    err&.join
  end
end
exit exit_code
