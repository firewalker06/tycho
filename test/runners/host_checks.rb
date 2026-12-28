# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "open3"
require "optparse"
require "rbconfig"
require "tmpdir"
require_relative "ci_pool"

ROOT = File.expand_path("../..", __dir__)

def git(*args)
  output, status = Open3.capture2e("git", "-C", ROOT, *args)
  abort output unless status.success?
  output.strip
end

def check(results, output, env, source, name, *command)
  log = File.join(output, "#{name}.log")
  status = Open3.popen2e(env, *command, chdir: source, unsetenv_others: true) do |input, stream, child|
    input.close
    File.open(log, "wb") { |file| IO.copy_stream(stream, file) }
    child.value
  end
  results[name] = { exit: status.exitstatus, signal: status.termsig, log_sha256: Digest::SHA256.file(log).hexdigest }
  puts "#{name}: #{status.success? ? 'passed' : 'failed'}"
  return if status.success?

  warn File.read(log)
  abort "Failed host check: #{name}"
end

workers = CiPool.workers
output = compiler = nil
options = OptionParser.new do |parser|
  parser.banner = "Usage: ruby test/runners/host_checks.rb --evidence DIRECTORY [--spinel COMPILER]"
  parser.on("--evidence DIRECTORY") { |value| output = File.expand_path(value) }
  parser.on("--spinel COMPILER") { |value| compiler = File.realpath(value) }
end
options.parse!
abort options.to_s unless output && ARGV.empty?
FileUtils.mkdir_p(output)
abort "Use an empty evidence directory" unless Dir.empty?(output)

revision = git("rev-parse", "HEAD^{commit}")
report = { commit: revision, app_tree: git("rev-parse", "#{revision}:app"),
           ruby: RUBY_DESCRIPTION, platform: RUBY_PLATFORM, checks: {} }
ruby = RbConfig.ruby

Dir.mktmpdir("tnext-host-ci-") do |root|
  source = File.join(root, "source")
  home = File.join(root, "home")
  tmp = File.join(root, "tmp")
  [source, home, tmp].each { |directory| Dir.mkdir(directory, 0o700) }
  tools = File.join(root, "tools")
  Dir.mkdir(tools, 0o700)
  node = ENV.fetch("PATH").split(File::PATH_SEPARATOR).map { |dir| File.join(dir, "node") }
            .find { |path| File.file?(path) && File.executable?(path) }
  abort "Node.js is required for the public HTTP fixtures" unless node
  File.symlink(File.realpath(node), File.join(tools, "node"))
  env = { "HOME" => home, "TMPDIR" => tmp, "LANG" => "C.UTF-8",
          "PATH" => [tools, File.dirname(ruby), "/usr/bin", "/bin"].uniq.join(File::PATH_SEPARATOR) }
  archive = File.join(root, "source.tar")
  git("archive", "--output", archive, revision, "app", "test")
  run = ->(name, *command) { check(report.fetch(:checks), output, env, source, name, *command) }
  run.call("export", "tar", "-xf", archive)
  File.write(File.join(source, ".source-commit"), "#{revision}\n")

  jobs = []
  prepare = lambda do |name, *command|
    job_env = env.merge("HOME" => Dir.mktmpdir("h", home), "TMPDIR" => Dir.mktmpdir("t", tmp))
    jobs << CiPool::Job.new(name: name, command: command, env: job_env)
  end
  prepare.call("ruby-syntax", ruby, "-rrbconfig", "-e", <<~RUBY)
    files = Dir.glob("app/**/*.rb").sort
    abort "The app contains no Ruby files" if files.empty?
    files.each { |path| abort path unless system(RbConfig.ruby, "-c", path) }
  RUBY
  entry = File.join(source, "app/server.rb")
  prepare.call("cli-merge", ruby, "test/checks/cli_merge_test.rb")
  prepare.call("host-source", ruby, "test/checks/host_source_test.rb")
  prepare.call("parity-register", ruby, "test/checks/parity_register_test.rb")
  prepare.call("start-retry-identity", ruby, "test/unit/start_retry_identity_test.rb")
  prepare.call("provider-usage", ruby, "test/unit/provider_usage_test.rb")
  prepare.call("minimal-recovery", ruby, "test/unit/minimal_recovery_test.rb")
  prepare.call("windows-harnesses", ruby, "test/unit/windows_harnesses_test.rb")
  prepare.call("memory-handoff-normalize", ruby, "test/unit/memory_handoff_normalize_test.rb")
  prepare.call("sqlite-recovery", ruby, "test/unit/sqlite_recovery_test.rb")
  prepare.call("conversation-search", ruby, "test/unit/conversation_search_test.rb")

  if workers > 1
    priority = %w[windows-harnesses cli-merge ruby-syntax parity-register]
    jobs.sort_by! { |job| priority.index(job.name) || priority.size }
  end
  results = CiPool.run(jobs, workers, output, chdir: source, unsetenv_others: true) do |name, status, log|
    report[:checks][name] = { exit: status.exitstatus, signal: status.termsig, log_sha256: Digest::SHA256.file(log).hexdigest }
  end
  abort "Failed host checks: #{results.reject { |_, code| code.zero? }.keys.join(', ')}" unless results.values.all?(&:zero?)

  run.call("ruby-offline", ruby, "test/runners/verify_host.rb", "--target", "ruby", "--offline",
           "--workers", workers.to_s)

  if compiler
    binary = File.join(output, "tycho-next")
    report[:spinel_sha256] = Digest::SHA256.file(compiler).hexdigest
    run.call("spinel-version", compiler, "--version")
    run.call("spinel-build", compiler, entry, "--require-gate", "--no-inline-hot", "-O", "0", "-o", binary)
    report[:native_binary_sha256] = Digest::SHA256.file(binary).hexdigest
    run.call("native-offline", ruby, "test/runners/verify_host.rb", "--target", "native",
             "--offline", "--binary", binary)

    # app/conversation_search.rb has no route yet, so the host's own HTTP checks above
    # never call it. Compile and run it on its own, with the same flags, so its rebuild
    # and search both run as Spinel-compiled native code, not only under CRuby.
    search_entry = File.join(source, "test/unit/conversation_search_native_smoke.rb")
    search_binary = File.join(output, "conversation-search-smoke")
    run.call("spinel-search-build", compiler, search_entry, "--require-gate", "--no-inline-hot", "-O", "0", "-o", search_binary)
    report[:native_search_binary_sha256] = Digest::SHA256.file(search_binary).hexdigest
    run.call("spinel-search-smoke", search_binary)
  end
ensure
  File.write(File.join(output, "host-checks.json"), JSON.pretty_generate(report) + "\n")
end
