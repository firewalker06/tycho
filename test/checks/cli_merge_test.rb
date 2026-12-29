# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../support/assertions"

include Assertions

# The union driver is only safe for independent imports, not Ruby logic.
imports = File.readlines("app/cli_commands.rb", chomp: true).reject { |line| line.empty? || line.start_with?("#") }
equal(imports.uniq, imports)
imports.each { |line| assert(line.match?(/\Arequire_relative "[a-z0-9_\/]+"\z/), line) }

# Exercise the contributor workflow with a real three-way merge. Never use the
# contributor's index, Git configuration, hooks or working tree for the merge.
Dir.mktmpdir("tnext-cli-merge-") do |root|
  FileUtils.cp_r(%w[app test], root)
  env = { "PATH" => ENV.fetch("PATH"), "HOME" => root, "LANG" => "C.UTF-8", "GIT_CONFIG_NOSYSTEM" => "1" }
  run = lambda do |*args|
    out, status = Open3.capture2e(env, *args, chdir: root, unsetenv_others: true)
    assert(status.success?, "#{args.join(' ')} failed: #{out}")
    out
  end
  git = ->(*args) { run.call("git", *args) }
  commit = lambda do |message|
    git.call("add", "app", "test")
    git.call("commit", "-qm", message)
  end
  git.call("init", "-q", "-b", "main")
  git.call("config", "user.name", "Merge test")
  git.call("config", "user.email", "test@example.invalid")
  commit.call("base")

  commands = %w[first second]
  commands.each do |name|
    git.call("switch", "-qc", name, "main")
    File.write(File.join(root, "app/cli_#{name}.rb"), <<~CODE)
      # frozen_string_literal: true

      TnextCLI.register("#{name} ARG", "Test #{name}") { |args| puts "#{name}: " + args.join(" ") }
    CODE
    File.open(File.join(root, "app/cli_commands.rb"), "a") { |file| file.puts %(require_relative "cli_#{name}") }
    FileUtils.mkdir_p(File.join(root, "test/http/cli"))
    fixture = "test/http/cli/#{name}_test.rb"
    File.write(File.join(root, fixture), <<~CODE)
      # frozen_string_literal: true

      require "open3"
      require "rbconfig"

      output, status = Open3.capture2e(RbConfig.ruby, "app/server.rb", "#{name}", "one", "two")
      abort output unless status.success? && output == "#{name}: one two\\n"
      puts "Checked #{name}"
    CODE
    entry = { "behavior" => "Run #{name}", "setup" => "CLI", "ci_scope" => "Dispatch", "ci_gap" => "None",
              "checks" => [{ "group" => "runtime", "fixture" => fixture }] }
    folder = File.join(root, "test/checks/parity_register")
    FileUtils.mkdir_p(folder)
    File.write(File.join(folder, "cli-#{name}.json"), JSON.generate(entry))
    commit.call(name)
  end

  git.call("switch", "-q", "main")
  git.call("merge", "--ff-only", commands.first)
  git.call("switch", "-q", commands.last)
  git.call("merge", "--no-edit", "main")
  ruby = RbConfig.ruby
  help = run.call(ruby, "app/server.rb", "--help")
  commands.each do |name|
    equal(1, help.lines.count { |line| line.match?(/\A\s+#{name} ARG\s+Test #{name}$/) })
    equal("#{name}: one two\n", run.call(ruby, "app/server.rb", name, "one", "two"))
    output = run.call(ruby, "test/checks/parity_register.rb", "--run", "cli-#{name}", "--offline")
    assert(output.include?("Checked #{name}"), output)
  end

  # A real collision must not silently override an existing command.
  File.open(File.join(root, "app/cli_second.rb"), "a") do |file|
    file.puts 'TnextCLI.register("first OTHER", "Duplicate") { |args| puts args }'
  end
  output, status = Open3.capture2e(env, ruby, "app/server.rb", "--help", chdir: root, unsetenv_others: true)
  assert(!status.success? && output.include?("Duplicate CLI command: first"), output)
end
puts "PASS merged independent CLI commands, help, parity entries and runtime fixtures"
