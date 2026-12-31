# frozen_string_literal: true

require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../support/assertions"

include Assertions

SHA = "a" * 40
CONTEXTS = %w[tycho-next-ci tycho-bin-test].freeze

Dir.mktmpdir("ci-signoff-") do |root|
  # Run the actual CLI in a disposable checkout. Only the stubs can receive writes.
  FileUtils.mkdir_p(["#{root}/bin", "#{root}/test/runners"])
  FileUtils.cp("bin/ci", "#{root}/bin")
  FileUtils.cp("test/runners/ci_pool.rb", "#{root}/test/runners")
  stub = <<~'RUBY'
    #!/usr/bin/env ruby
    case File.basename($PROGRAM_NAME)
    when "git"
      puts Dir.pwd if ARGV.include?("--show-toplevel")
      puts ENV.fetch("SHA") if ARGV.include?("HEAD")
      exit 1 if ARGV.first == "fetch" && ENV["FAIL"] == "fetch"
    when "node"
      puts "v26.0.0"
    when "gh"
      exit 0 if ARGV == ["--version"]
      if ARGV == %w[signoff version]
        puts "gh-signoff 0.4.1"
        exit 0
      end
      File.open("calls", "a") { |file| file.puts ARGV.join(" ") }
      exit 1 if ARGV.include?(ENV["FAIL"])
    when "npx"
      puts File.join(ENV.fetch("HOME"), "chrome")
    when "chrome"
      puts "Google Chrome for Testing 149.0.7827.155"
    end
  RUBY
  %w[git gh node npm npx chrome].each do |name|
    File.write("#{root}/#{name}", stub, perm: 0o755)
  end
  File.write("#{root}/test/runners/verify_host.rb", "exit 7 if ENV.fetch(\"FAIL\", nil) == \"runtime\"\n")
  File.write("#{root}/test/runners/offline_checks.sh", "#!/bin/sh\nexit 0\n", perm: 0o755)
  File.write("#{root}/test/runners/browser_checks.sh", <<~SH, perm: 0o755)
    #!/bin/sh
    if [ "$EXPECT_EXTENDED" = "1" ]; then
      [ "$#" -eq 2 ] && [ "$2" = "--extended" ]
    else
      [ "$#" -eq 1 ]
    fi
  SH

  run = lambda do |failure, expected, *flags|
    File.write("#{root}/calls", "")
    env = { "PATH" => "#{root}:#{File.dirname(RbConfig.ruby)}:/usr/bin:/bin", "HOME" => root, "SHA" => SHA,
            "FAIL" => failure, "TEST_WORKERS" => "1", "EXPECT_EXTENDED" => flags.include?("--extended") ? "1" : "0" }
    output, status = Open3.capture2e(env, RbConfig.ruby, "bin/ci", "--commit", SHA, *flags,
                                    chdir: root, unsetenv_others: true)
    assert(status.exitstatus == expected, output)
    File.readlines("#{root}/calls", chomp: true)
  end

  writes = CONTEXTS.map { |name| "signoff --commit #{SHA} #{name}" }
  query = "signoff status --commit #{SHA}"
  equal(writes + [query], run.call(nil, 0))
  failed = CONTEXTS.map do |name|
    "signoff fail --commit #{SHA} #{name} --description Local suites failed: runtime. " \
      "chrome-headless-shell 149.0.7827.155. See local output."
  end
  equal(failed + [query], run.call("runtime", 7))
  equal([], run.call(nil, 0, "--no-signoff"))
  equal([], run.call("runtime", 7, "--no-signoff"))
  equal(writes + [query], run.call(nil, 0, "--extended"))
  equal([], run.call(nil, 0, "--extended", "--no-signoff"))
  equal([], run.call("fetch", 2))
  CONTEXTS.each { |name| equal(writes, run.call(name, 2)) }
  equal(writes + [query], run.call("status", 2))
end
