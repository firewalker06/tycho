# frozen_string_literal: true

require "fileutils"
require "rbconfig"
require "tmpdir"
require_relative "../../app/harness_registry"
require_relative "../../app/worker_continuation"
require_relative "../support/assertions"

include Assertions

# Exercise the Windows path handling on every CRuby host. No provider is installed.
def with_windows
  original = TnextProcessGroup.method(:windows?)
  TnextProcessGroup.define_singleton_method(:windows?) { true }
  yield
ensure
  TnextProcessGroup.define_singleton_method(:windows?, original)
end

def with_environment(values)
  original = ENV.to_h
  ENV.update(values)
  yield
ensure
  ENV.replace(original)
end

def executable(path)
  FileUtils.mkdir_p(File.dirname(path))
  FileUtils.cp(RbConfig.ruby, path)
  File.chmod(0o700, path) unless File::ALT_SEPARATOR
  path
end

def check_resolution(registry, key, path, source)
  profile = registry.profiles.find { |row| row.fetch("name") == key }
  equal([!path.nil?, !path.nil?, path, source], profile.values_at("ready", "can_run", "path", "source"))
  command, _, execution_source = registry.execution(key)
  equal([path].compact, command)
  equal(source, execution_source)
end

def check_windows_resolution(root)
  home = File.join(root, "fixture home")
  appdata = File.join(home, "AppData", "Roaming")
  npm = File.join(appdata, "npm")
  tools = File.join(root, "other tools")
  native = executable(File.join(npm, "node_modules", "@openai", "codex", "node_modules", "@openai",
    "codex-win32-x64", "vendor", "x86_64-pc-windows-msvc", "bin", "codex.exe"))
  claude = executable(File.join(home, ".local", "bin", "claude.exe"))
  override = executable(File.join(tools, "custom codex.exe"))
  File.write(File.join(npm, "codex.cmd"), "wrapper")
  File.write(File.join(npm, "codex.ps1"), "wrapper")
  search = [File.join(root, "missing"), '"' + tools + '"', npm].map { |path| path.tr("/", "\\") }.join(";")
  with_environment("HOME" => home, "USERPROFILE" => home, "APPDATA" => appdata.tr("/", "\\"),
                   "PATH" => search, "TYCHO_CODEX" => nil, "TYCHO_CLAUDE" => nil) do
    with_windows do
      registry = TnextHarnessRegistry.new(root)
      check_resolution(registry, "codex", native, "fallback")
      check_resolution(registry, "claude", claude, "fallback")
      check_resolution(TnextHarnessRegistry.new(root, override.tr("/", "\\")), "codex", override, "env")
      check_resolution(TnextHarnessRegistry.new(root, "custom codex"), "codex", override, "env")
      check_resolution(TnextHarnessRegistry.new(root, File.join(root, "missing.exe")), "codex", nil, "env")
      with_environment("TYCHO_CLAUDE" => override.tr("/", "\\")) do
        check_resolution(registry, "claude", override, "env")
      end
      with_environment("APPDATA" => nil) do
        check_resolution(registry, "codex", native, "path")
      end
      File.unlink(native)
      hoisted = executable(File.join(npm, "node_modules", "@openai", "codex-win32-x64", "vendor",
        "x86_64-pc-windows-msvc", "bin", "codex.exe"))
      check_resolution(registry, "codex", hoisted, "fallback")
      File.unlink(hoisted)
      check_resolution(registry, "codex", nil, "missing")
      codex_path = executable(File.join(tools, "codex.exe"))
      check_resolution(registry, "codex", codex_path, "path")
      File.unlink(claude)
      claude_path = executable(File.join(tools, "claude.exe"))
      check_resolution(registry, "claude", claude_path, "path")
    end
  end
end

def check_codex_service(root)
  return if File::ALT_SEPARATOR

  TnextLocalState.new(root).prepare
  home = File.join(root, "isolated")
  profile = File.join(root, "authorized home")
  cli = File.join(root, "fixture codex")
  calls = File.join(root, "calls")
  Dir.mkdir(home)
  File.write(cli, <<~SCRIPT)
    #!/bin/sh
    cd -P "$CODEX_HOME" || exit 2
    printf '%s|%s\n' "$PWD" "$*" >> "$CALLS"
    case "$*" in
      "login status")
        echo "private-fixture-value" >&2
        if [ ! -f signed-in ]; then echo "Not logged in" >&2; exit 1; fi
        case "$RESULT" in
          failed) exit 2 ;;
        esac ;;
      "debug models") echo '[]' ;;
      "--version") echo "fixture" ;;
    esac
  SCRIPT
  File.chmod(0o700, cli)
  with_environment("HOME" => home, "PATH" => "/usr/bin:/bin", "CODEX_HOME" => profile,
                   "CALLS" => calls, "RESULT" => nil, "TYCHO_CODEX" => nil) do
    override = File.executable?("/opt/homebrew/bin/codex") || File.executable?("/usr/local/bin/codex")
    registry = TnextHarnessRegistry.new(root, override ? File.join(root, "missing") : "")
    missing = registry.profiles.first
    equal([false, override ? "env" : "missing"], missing.values_at("ready", "source"))
    registry.check_auth("codex")
    snapshot = registry.profiles.first.fetch("auth_snapshot")
    equal("unknown", snapshot["state"])
    assert(snapshot["detail"].include?("TYCHO_CODEX"))

    ENV["TYCHO_CODEX"] = cli
    registry = TnextHarnessRegistry.new(root)
    registry.check_auth("codex")
    row = registry.profiles(true).first
    equal([true, false], row.values_at("ready", "can_run"))
    equal("unknown", row.dig("auth_snapshot", "state"))
    assert(row.dig("auth_snapshot", "detail").include?("CODEX_HOME"))
    assert(!File.exist?(calls) && !File.exist?(profile))

    Dir.mkdir(profile)
    sub = File.join(profile, "sub")
    Dir.mkdir(sub)
    File.symlink(sub, File.join(root, "link"))
    marker = File.join(profile, "signed-in")
    File.write(marker, "")
    Dir.chdir(root) do
      [File.join(root, "link", ".."), "link/.."].each do |configured|
        ENV["CODEX_HOME"] = configured
        registry.refresh
        registry.check_auth("codex")
        row = registry.profiles(true).first
        equal("authenticated", row.dig("auth_snapshot", "state"))
        equal(true, row["can_run"])
        command, env, = registry.execution("codex")
        equal([cli], command)
        assert(File.identical?(profile, env.fetch("CODEX_HOME")))
        equal(["login status", "debug models", "--version"].map { |args| "#{profile}|#{args}" }, File.readlines(calls, chomp: true))
        File.truncate(calls, 0)
      end
    end
    ENV["CODEX_HOME"] = File.join(root, "link", "..")
    File.unlink(marker)
    File.write(File.join(root, "signed-in"), "")
    %w[signed-out failed].each do |result|
      File.write(marker, "") if result == "failed"
      ENV["RESULT"] = result
      registry.check_auth("codex")
      snapshot = registry.profiles.first.fetch("auth_snapshot")
      equal(result == "signed-out" ? "unauthenticated" : "unknown", snapshot["state"])
      assert(snapshot["detail"].include?(result == "signed-out" ? "signed out" : "status failed"))
      assert(!snapshot.to_s.include?("private-fixture-value"))
    end
  end
end

def check_authentication(root)
  discovery = TnextHarnessDiscovery.new(root)
  probe = <<~'SCRIPT'
    expected, status, stream, message = ARGV.shift(4)
    abort "Unexpected check" unless ARGV.join(" ") == expected
    (stream == "stdout" ? $stdout : $stderr).puts(message)
    exit Integer(status)
  SCRIPT
  command = [RbConfig.ruby, "-e", probe, "--"]
  cases = [
    ["codex", "login status", 0, "stderr", "Logged in using ChatGPT", "authenticated"],
    ["codex", "login status", 1, "stderr", "Not logged in", "unauthenticated"],
    ["codex", "login status", 1, "stdout", "Not logged in", "unauthenticated"],
    ["codex", "login status", 1, "stderr", "Error reading credentials", "unknown"],
    ["codex", "login status", 1, "stderr", "", "unknown"],
    ["codex", "login status", 2, "stderr", "error: unexpected argument 'status' found", "unknown"],
    ["codex", "login status", 2, "stderr", "Not logged in", "unknown"],
    ["claude", "auth status", 1, "stderr", "Fixture: no active account", "unauthenticated"],
    ["claude", "auth status", 0, "stdout", "Fixture: active account", "authenticated"],
    ["opencode", "auth list", 0, "stdout", "fixture-provider", "authenticated"],
    ["pi", "--list-models", 0, "stdout", "fixture-provider fixture-model", "authenticated"]
  ]
  cases.each do |adapter, args, status, stream, message, expected|
    result = discovery.auth(adapter, command + [args, status.to_s, stream, message], {})
    equal(expected, result.fetch("state"))
    assert(message.empty? || !result.fetch("detail").include?(message), "Authentication detail contains provider output")
  end
  equal("unknown", discovery.auth("codex", [File.join(root, "missing.exe")], {}).fetch("state"))
end

def check_continuation_directory(root)
  preferred = File.join(root, "preferred temporary files")
  temp = File.join(root, "temporary files")
  tmp = File.join(root, "other temporary files")
  [preferred, temp, tmp].each { |directory| Dir.mkdir(directory, 0o700) }
  unavailable = File.join(root, "missing")
  original_tmpdir = Dir.method(:tmpdir)
  # Simulate a runtime which does not consult TEMP or TMP.
  Dir.define_singleton_method(:tmpdir) { unavailable }
  with_windows do
    [
      [preferred, temp, tmp, preferred],
      [nil, temp, tmp, temp],
      ["", nil, tmp, tmp],
      [unavailable, unavailable, tmp, tmp]
    ].each do |override, temp_value, tmp_value, expected|
      with_environment("TMPDIR" => override&.tr("/", "\\"), "TEMP" => temp_value&.tr("/", "\\"),
                       "TMP" => tmp_value&.tr("/", "\\")) do
        channel = TnextWorkerContinuation.new
        path = channel.environment.fetch(TnextWorkerContinuation::PATH_ENV)
        equal(expected, File.dirname(path))
        assert(File.file?(path + ".request") && File.file?(path + ".response"))
        assert(system(channel.environment, RbConfig.ruby, "-e", <<~'SCRIPT'), "Provider could not access continuation files")
          path = ENV.fetch("TYCHO_CONTINUATION_PATH")
          abort unless File.file?(path + ".request") && File.file?(path + ".response")
        SCRIPT
        channel.close
        assert(!File.exist?(path + ".request") && !File.exist?(path + ".response"))
      ensure
        channel&.close
      end
    end
    with_environment("TMPDIR" => nil, "TEMP" => unavailable, "TMP" => nil) do
      begin
        TnextWorkerContinuation.new
        raise "Expected an unavailable temporary directory error"
      rescue IOError => error
        equal("No usable Windows temporary directory", error.message)
      end
    end
  end
  unless TnextProcessGroup.windows?
    Dir.define_singleton_method(:tmpdir) { preferred }
    with_environment("TMPDIR" => nil, "TEMP" => temp, "TMP" => tmp) do
      channel = TnextWorkerContinuation.new
      equal(preferred, File.dirname(channel.environment.fetch(TnextWorkerContinuation::PATH_ENV)))
    ensure
      channel&.close
    end
  end
ensure
  Dir.define_singleton_method(:tmpdir, original_tmpdir)
end

def check_continuation_creation_fallback(root)
  denied = File.join(root, "directory without create permission")
  usable = File.join(root, "usable temporary files")
  runtime = File.join(root, "runtime temporary files")
  [denied, usable, runtime].each { |directory| Dir.mkdir(directory, 0o700) }
  assert(File.directory?(denied) && File.writable?(denied), "Predicates must pass in this fixture")
  original_open = File.method(:open)
  original_tmpdir = Dir.method(:tmpdir)
  Dir.define_singleton_method(:tmpdir) { runtime }
  with_windows do
    %w[.request .response].product([usable, nil]).each do |suffix, tmp|
      with_environment("TMPDIR" => nil, "TEMP" => denied, "TMP" => tmp) do
        opened = []
        # Windows can report a writable directory even when creation is denied.
        File.define_singleton_method(:open) do |path, *args, **options, &block|
          if File.dirname(path.to_s) == denied && File.basename(path.to_s).start_with?("tnext-continuation-")
            raise Errno::EACCES if path.end_with?(suffix)

            file = original_open.call(path, *args, **options, &block)
            opened << file
            file
          else
            original_open.call(path, *args, **options, &block)
          end
        end
        channel = TnextWorkerContinuation.new
        path = channel.environment.fetch(TnextWorkerContinuation::PATH_ENV)
        expected = tmp || runtime
        equal(expected, File.dirname(path))
        assert(File.file?(path + ".request") && File.file?(path + ".response"))
        equal(suffix == ".response" ? 1 : 0, opened.size)
        assert(opened.all?(&:closed?), "Failed attempt left a file handle open")
        assert(Dir.empty?(denied), "Failed attempt left a continuation file")
        channel.close
        assert(Dir.empty?(expected), "Successful attempt left a continuation file")
      ensure
        channel&.close
      end
    end
  end
ensure
  File.define_singleton_method(:open, original_open)
  Dir.define_singleton_method(:tmpdir, original_tmpdir)
end

def check_runtime_temporary_directory_fallback(root)
  runtime = File.join(root, "runtime temporary directory")
  Dir.mkdir(runtime, 0o700)
  original_tmpdir = Dir.method(:tmpdir)
  Dir.define_singleton_method(:tmpdir) { runtime.tr("/", "\\") }
  with_windows do
    [nil, File.join(root, "missing directory")].each do |value|
      with_environment("TMPDIR" => value, "TEMP" => value, "TMP" => value) do
        channel = TnextWorkerContinuation.new
        path = channel.environment.fetch(TnextWorkerContinuation::PATH_ENV)
        equal(runtime, File.dirname(path))
        assert(File.file?(path + ".request") && File.file?(path + ".response"))
        channel.close
        assert(Dir.empty?(runtime), "Runtime directory left a continuation file")
      ensure
        channel&.close
      end
    end
  end
ensure
  Dir.define_singleton_method(:tmpdir, original_tmpdir)
end

failures = []
[method(:check_windows_resolution), method(:check_codex_service), method(:check_authentication), method(:check_continuation_directory),
 method(:check_continuation_creation_fallback), method(:check_runtime_temporary_directory_fallback)].each do |check|
  Dir.mktmpdir("tnext-windows-harness-") do |root|
    check.call(File.realpath(root))
    puts "PASS #{check.name}"
  end
rescue StandardError => error
  warn "FAIL #{check.name}: #{error.message}"
  failures << check.name
end
abort "Failed checks: #{failures.join(', ')}" unless failures.empty?
