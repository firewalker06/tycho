# frozen_string_literal: true

require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"

abort "Usage: ruby test/platform/windows_filesystem_fixture.rb COMPILED_CLIENT" unless ARGV.size == 1

ruby = RbConfig.ruby
commands = [
  ["CRuby", [ruby, File.expand_path("windows_filesystem_client.rb", __dir__)]],
  ["Spinel", [File.expand_path(ARGV.fetch(0))]]
]
expected = [
  (File::ALT_SEPARATOR&.ord || 0).to_s, File::PATH_SEPARATOR.ord.to_s,
  "Project workspace created and saved",
  "Workspace file read, updated and deleted",
  "Harness executable found in second PATH directory"
]

failed = []
Dir.mktmpdir("tnext-filesystem-") do |scratch|
  commands.each_with_index do |(label, command), index|
    root = File.join(File.realpath(scratch), index.to_s)
    home = File.join(root, "fixture home")
    state = File.join(root, "state")
    first = File.join(root, "first tools")
    second = File.join(root, "second tools")
    FileUtils.mkdir_p([home, state, first, second])
    tool = File.join(second, File::ALT_SEPARATOR ? "fixture-ruby.exe" : "fixture-ruby")
    FileUtils.cp(ruby, tool)
    File.chmod(0o700, tool) unless File::ALT_SEPARATOR

    workspace = File.join(home, "drive workspace")
    input = File::ALT_SEPARATOR ? workspace.tr("/", "\\") : workspace
    if File::ALT_SEPARATOR && !input.match?(/\A[A-Za-z]:\\/)
      raise "Expected an absolute workspace with a Windows drive letter"
    end
    env = { "HOME" => home, "USERPROFILE" => home, "PATH" => [first, second].join(File::PATH_SEPARATOR) }
    output, error, status = Open3.capture3(env, *command, state, input, workspace, tool)
    puts "#{label} (exit #{status.exitstatus})\n#{output}"
    warn error unless error.empty?
    failed << label unless status.success? && output.lines.map(&:chomp) == expected
  end
end

abort "Filesystem check failed on: #{failed.join(", ")}" unless failed.empty?
