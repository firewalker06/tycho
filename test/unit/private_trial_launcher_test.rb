# frozen_string_literal: true

require "json"
require "net/http"
require "open3"
require "rbconfig"
require "shellwords"
require "timeout"
require "tmpdir"

ROOT = File.expand_path("../..", __dir__)
LAUNCHER = File.join(ROOT, "bin/tycho-next-trial")
PUBLISHED_ORIGIN = "https://trial.example.invalid:9443"
LOGIN_OUTPUT = "fixture provider output"

def check(condition, message)
  raise message unless condition
end

def stop_trial(child)
  return unless child.alive?

  Process.kill("TERM", -child.pid)
  return if child.join(3)

  Process.kill("KILL", -child.pid)
  check(child.join(3), "Trial process did not stop")
rescue Errno::ESRCH
  check(child.join(3), "Trial process did not stop")
end

def with_trial(env, directory, *args)
  Open3.popen2e(env, LAUNCHER, *args, chdir: directory, unsetenv_others: true, pgroup: true) do |input, output, child|
    input.close
    yield output, child
  ensure
    stop_trial(child)
  end
end

def request(port, path, token = nil)
  http = Net::HTTP.new("127.0.0.1", port, nil)
  http.open_timeout = http.read_timeout = 3
  http.get(path, token ? { "Authorization" => "Bearer #{token}" } : {})
end

def verify_host(output, env, origin)
  startup = Timeout.timeout(10) do
    lines = []
    while (line = output.gets)
      lines << line
      break if line.start_with?("Remote UI available at ")
    end
    lines.join
  end

  trial = startup[/^Trial directory (.+)$/, 1]
  port = startup[/^Tycho Next listening on http:\/\/127\.0\.0\.1:([1-9][0-9]*)$/, 1]
  check(trial && File.dirname(trial) == env.fetch("TMPDIR") && port, "Trial did not start on private loopback")
  home = File.join(trial, "home")
  state = File.join(trial, "state")
  token_file = File.join(state, "remote-token")
  check(File.readlines(env.fetch("LOGIN_RECORD"), chomp: true) == [home, env.fetch("EXPECTED_PROFILE")],
        "Login check did not receive the private home and absolute Codex profile")
  [trial, home, state].each do |dir|
    check(File.directory?(dir) && (File.stat(dir).mode & 0o777) == 0o700, "Trial directory mode must be 0700")
  end
  check((File.stat(token_file).mode & 0o777) == 0o600, "Remote token file mode must be 0600")
  token = File.read(token_file).chomp
  check(token.match?(/\A[0-9a-f]{64}\z/), "Expected a generated Remote token")
  check(startup.include?("Use the Remote token from #{token_file}\n"), "Trial did not print the token file path")
  check(!startup.include?(token) && !startup.include?(LOGIN_OUTPUT), "Trial disclosed private output")

  route = "/setup/summary"
  port = Integer(port)
  check(request(port, route).code == "401", "Protected route accepted an anonymous request")
  check(request(port, route, "wrong-token").code == "401", "Protected route accepted an incorrect token")
  response = request(port, route, token)
  check(response.code == "200", "Protected route rejected the trial token")
  setup = JSON.parse(response.body).fetch("setup")
  check(setup.dig("auth", "required") && setup["ui_url"] == "http://127.0.0.1:#{port}/", "Unexpected access settings")
  check(setup["public_ui_url"] == (origin && "#{origin}/"), "Unexpected published origin")
  project = JSON.parse(request(port, "/setup/project-creation", token).body).fetch("project_creation")
  check(project["starter_directory"] == File.join(home, "tycho-projects"), "Host workspace default is outside the trial home")
  token
end

Dir.mktmpdir("tnext-trial-test-") do |directory|
  root = File.realpath(directory)
  operator_home = File.join(root, "operator")
  default_profile = File.join(operator_home, ".codex")
  relative_profile = File.join(root, "custom profile")
  path = File.join(root, "fixture bin")
  tmp = File.join(root, "tmp")
  [operator_home, default_profile, relative_profile, path, tmp].each { |dir| Dir.mkdir(dir) }
  File.symlink(relative_profile, File.join(root, "profile-link"))
  File.symlink(RbConfig.ruby, File.join(path, "ruby"))
  # Apple's system Ruby runs uname when loading rbconfig.
  File.symlink("/usr/bin/uname", File.join(path, "uname"))
  custom_codex = File.join(root, "custom codex")
  File.write(custom_codex, <<~SH)
    #!/bin/sh
    [ "$#" -eq 2 ] && [ "$1" = login ] && [ "$2" = status ] || exit 2
    printf '%s\\n' "$HOME" "$CODEX_HOME" > "$LOGIN_RECORD"
    printf '%s\\n' '#{LOGIN_OUTPUT}'
    printf '%s\\n' '#{LOGIN_OUTPUT}' >&2
    [ "$CODEX_HOME" = "$EXPECTED_PROFILE" ] && [ -d "$HOME" ] && [ "$LOGIN_ALLOWED" = 1 ]
  SH
  File.chmod(0o700, custom_codex)
  compiled = "./compiled host"
  File.write(File.join(root, compiled), <<~SH)
    #!/bin/sh
    printf '%s\\n' "$CODEX_HOME" "$TYCHO_CODEX" > "$HOST_RECORD"
    exec ruby #{Shellwords.escape(File.join(ROOT, "app/server.rb"))}
  SH
  File.chmod(0o700, File.join(root, compiled))

  host_record = File.join(root, "host-record")
  login_record = File.join(root, "login-record")
  env = { "HOME" => operator_home, "PATH" => path, "TMPDIR" => tmp, "LOGIN_RECORD" => login_record,
          "HOST_RECORD" => host_record, "TYCHO_HOST" => "0.0.0.0", "TYCHO_PORT" => "bad-port" }
  custom = env.merge("CODEX_HOME" => "profile-link", "EXPECTED_PROFILE" => relative_profile, "TYCHO_CODEX" => "./custom codex")

  with_trial(custom, root, compiled) do |output, child|
    startup = Timeout.timeout(10) { output.read }
    check(!child.value.success? && startup.include?("Codex login check failed"), "Invalid Codex login did not stop the trial")
    check(File.file?(login_record), "Launcher did not run codex login status")
    check(!File.exist?(host_record) && Dir.empty?(tmp), "Host started or trial files remained after failed login")
    check(!startup.include?(LOGIN_OUTPUT), "Trial printed provider output on failed login")
  end
  File.delete(login_record)

  valid_custom = custom.merge("LOGIN_ALLOWED" => "1", "TYCHO_PUBLIC_URL" => PUBLISHED_ORIGIN)
  compiled_token = with_trial(valid_custom, root, compiled) { |output, _| verify_host(output, valid_custom, PUBLISHED_ORIGIN) }
  check(File.readlines(host_record, chomp: true) == [relative_profile, custom_codex],
        "Explicit executable did not receive the absolute Codex profile and CLI path")

  File.symlink(custom_codex, File.join(path, "codex"))
  valid_default = env.merge("LOGIN_ALLOWED" => "1", "CODEX_HOME" => "", "EXPECTED_PROFILE" => default_profile)
  source_token = with_trial(valid_default, root) { |output, _| verify_host(output, valid_default, nil) }
  check(source_token != compiled_token, "Trials reused a Remote token")
  check(Dir.empty?(default_profile) && Dir.empty?(relative_profile), "Trial changed an operator profile")
end

puts "Private trial launcher passed"
