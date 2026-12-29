# frozen_string_literal: true

require "fileutils"
require "set"
require_relative "../support/assertions"
require_relative "../support/isolated_host"

include Assertions

ROOT = File.expand_path("../..", __dir__)

def git(directory, *args)
  env = ENV.slice("PATH", "SystemRoot", "WINDIR").merge("HOME" => directory)
  out, err, status = Open3.capture3(env, "git", "-C", directory, "-c", "user.name=Fixture",
                                    "-c", "user.email=fixture@example.invalid", *args, unsetenv_others: true)
  assert(status.success?, err)
  out.strip
end

Dir.mktmpdir("tycho-launcher-") do |root|
  install = File.join(root, "install")
  bin = File.join(install, "bin")
  FileUtils.mkdir_p(bin)
  launcher = File.join(bin, "tycho")
  if ARGV.empty?
    FileUtils.cp(File.join(ROOT, "bin/tycho"), launcher)
    FileUtils.cp_r(File.join(ROOT, "app"), install)
    dotenv = File.join(install, ".env")
  else
    abort "Usage: ruby test/unit/tycho_launcher_test.rb [--binary PATH]" unless ARGV.length == 2 && ARGV.first == "--binary"
    FileUtils.cp(ARGV.last, launcher)
    dotenv = File.join(bin, ".env")
  end
  IsolatedHost.open(root, %w[tycho serve --daemon --host 127.0.0.1 --port 0]) do |host|
    env = host.env
    env["PATH"] = [bin, File.dirname(RbConfig.ruby), env.fetch("PATH")].join(File::PATH_SEPARATOR)
    env.delete("TYCHO_PORT")
    env.delete("TYCHO_STATE_DIR")
    (host.root / ".env").write("TYCHO_VERSION=unrelated\n")
    version = lambda do |overrides|
      out, err, status = Open3.capture3(env.merge(overrides), "tycho", "--version", chdir: root, unsetenv_others: true)
      assert(status.success?, err)
      equal("", err)
      out.chomp
    end
    equal("Tycho Next Alpha", version.call({}))
    marker = File.join(install, ".source-commit")
    File.write(marker, "bad revision\n")
    equal("Tycho Next Alpha", version.call({}))
    File.write(marker, "0123456789" * 4 + "\n")
    equal("01234567", version.call({}))
    git(install, "init", "-q")
    equal("Tycho Next Alpha", version.call({}))
    git(install, "commit", "--allow-empty", "-m", "First version")
    git(install, "pack-refs", "--all")
    head = git(install, "rev-parse", "--short=8", "HEAD")
    equal(head, version.call("GIT_DIR" => File.join(root, "unrelated")))
    File.write(dotenv, <<~ENV)
      # Local CLI settings
      export TYCHO_STATE_DIR = '#{host.state}'
      TYCHO_VERSION = "local #1=test" # Keep the quoted hash.
      TYCHO_HOST=192.0.2.1
      TYCHO_PORT=invalid
      TYCHO_ALLOW_RESTART=1 # Allow the browser to restart the server.
      INVALID LINE
      UNUSED=$(touch unexpected)
    ENV
    equal("local #1=test", version.call({}))
    equal("shell", version.call("TYCHO_VERSION" => "shell"))
    equal(head, version.call("TYCHO_VERSION" => ""))
    assert(!(host.root / "unexpected").exist?)
    next if Gem.win_platform?

    File.write(dotenv, File.readlines(dotenv).reject { |line| line.start_with?("TYCHO_VERSION") }.join)
    host.start(daemon: true)
    begin
      server = host.response("/setup/summary").last.dig("setup", "server")
      equal(head, server.fetch("version"))
      equal(true, server.fetch("restartable"))
      File.open(dotenv, "a") { |file| file.puts "TYCHO_HOST=127.0.0.1", "TYCHO_PORT=#{URI(host.origin).port}" }
      out, err, status = Open3.capture3(env, "tycho", "doctor", "--json", chdir: root, unsetenv_others: true)
      assert(status.success?, err)
      equal(server.fetch("instance"), JSON.parse(out).dig("setup", "server", "instance"))
      git(install, "checkout", "--detach", "-q")
      git(install, "commit", "--allow-empty", "-m", "Second version")
      new_head = git(install, "rev-parse", "--short=8", "HEAD")
      equal(new_head, version.call({}))
      equal(head, host.response("/setup/summary").last.dig("setup", "server", "version"))
      equal(202, host.response("/server/restart", { "instance" => server.fetch("instance") }).first)
      replacement = host.wait_for("daemon restart", timeout: 10) do
        current = host.response("/setup/summary").last.dig("setup", "server")
        current if current && current["instance"] != server["instance"]
      rescue RuntimeError => error
        raise unless error.cause.is_a?(SystemCallError) || error.cause.is_a?(IOError)
      end
      equal(new_head, replacement.fetch("version"))
    ensure
      host.owned_processes.each { |pid| Process.kill("TERM", pid) if host.owns?(pid) }
    end
  end
end
puts "PASS Tycho launcher loads local defaults, respects overrides and reads Git HEAD on restart"
