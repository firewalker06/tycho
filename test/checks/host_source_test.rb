# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../support/assertions"

include Assertions

RUNNER = "test/runners/verify_host.rb"

def run_checks(root, *args)
  Open3.capture2e(RbConfig.ruby, File.join(root, RUNNER), *args)
end

def runtime_fixtures(root, *args)
  output, status = run_checks(root, *args, "--list-checks")
  assert(status.success?, output)
  JSON.parse(output).fetch("checks").select { |row| row.fetch("group") == "runtime" }.map { |row| row.fetch("fixture") }
end

# The runner's own tree and the selected tree each have a CLI fixture that the
# other lacks. Stubs report the tree they ran from.
Dir.mktmpdir("tnext-host-source-") do |directory|
  own, selected = %w[own selected].map do |name|
    root = File.join(File.realpath(directory), name)
    %w[app test/runners].each { |folder| FileUtils.mkdir_p(File.join(root, folder)) }
    FileUtils.cp(RUNNER, File.join(root, RUNNER))
    File.write(File.join(root, "app/server.rb"), "")
    [*runtime_fixtures(root), "test/http/cli/#{name}_test.rb"].each do |fixture|
      path = File.join(root, fixture)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "puts 'Ran #{name}: #{fixture}'\n")
    end
    root
  end

  [[own, [], own, "own"], [own, ["--source", selected], selected, "selected"]].each do |runner, source, tree, name|
    expected = Dir.glob("test/http/**/*_test.rb", base: tree)
    equal(expected.sort, runtime_fixtures(runner, *source).sort)

    output, status = run_checks(runner, *source, "--target", "ruby", "--offline", "--group", "runtime")
    assert(status.success?, output)
    equal(expected.map { |fixture| "Ran #{name}: #{fixture}" }.sort, output.lines(chomp: true).grep(/\ARan /).sort)
  end

  output, status = run_checks(own, "--source", selected, "--target", "ruby", "--group", "runtime",
                              "--fixture", "test/http/cli/own_test.rb")
  assert(!status.success? && output.include?("Fixture has no runnable check"), output)
end
puts "PASS host checks are listed and run from the selected source tree"
