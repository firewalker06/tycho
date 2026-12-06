# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "stringio"
require "tmpdir"
require_relative "support/test_environment"
require_relative "support/test_timing"

ROOT = File.expand_path("..", __dir__)
PROBE = 'puts JSON.generate(ENV.to_h.select { |name, _| name.start_with?("TYCHO_") || name == "HOME" || ["GH_TOKEN", "GITHUB_TOKEN", "OPENAI_API_KEY", "ANTHROPIC_API_KEY", "WEB_PUSH_VAPID_PUBLIC_KEY", "WEB_PUSH_VAPID_PRIVATE_KEY", "WEB_PUSH_VAPID_SUBJECT"].include?(name) })'

# Simulates the environment a managed agent gives to a command it runs.
def inherited_environment(extra = {})
  TestEnvironment::INHERITED_RUN_VARIABLES.to_h { |name| [name, "/inherited/#{name}"] }
                                          .merge("TYCHO_CONFIG_PATH" => "/inherited/hq.yml")
                                          .merge(TestEnvironment::CREDENTIALS.to_h { |name| [name, "SYNTHETIC_SECRET"] })
                                          .merge("HOME" => "/inherited/home", "TYCHO_SKILLS_HOME" => "/inherited/skills")
                                          .merge(extra)
end

def probe(env, *ruby_args)
  out, status = Open3.capture2(env, RbConfig.ruby, *ruby_args, "-rjson", "-e", PROBE, chdir: ROOT)
  raise "probe failed: #{status.inspect}" unless status.success?

  JSON.parse(out)
end

# 1. The environment bin/test gives each command drops every inherited variable.
Dir.mktmpdir("tycho-bin-test-env-") do |home|
  seen = probe(inherited_environment.merge(TestEnvironment.command_env(home)))
  leaked = seen.keys & (TestEnvironment::INHERITED_RUN_VARIABLES + TestEnvironment::CONFIG_OVERRIDES + TestEnvironment::CREDENTIALS - ["TYCHO_SKILLS_HOME"])
  raise "bin/test leaked #{leaked.sort.join(", ")}" unless leaked.empty?
  raise "missing logs root" unless seen["TYCHO_LOGS_ROOT"] == File.join(home, "logs")
  raise "missing home" unless seen["TYCHO_HOME"] == home
  raise "operator HOME leaked" unless seen["HOME"] == home
  raise "operator skills leaked" unless seen["TYCHO_SKILLS_HOME"] == home
end

# 2. Standalone runs that preload the shared support also drop them.
seen = probe(inherited_environment, "-r", File.join(ROOT, "test/support/push_safety.rb"))
leaked = seen.keys & TestEnvironment::INHERITED_RUN_VARIABLES
raise "push_safety leaked #{leaked.sort.join(", ")}" unless leaked.empty?

# 3. Variables a test sets for itself after the helper loads are kept.
code = 'ENV["TYCHO_AGENT_KEY"] = "intentional"; ' + PROBE
out, status = Open3.capture2(inherited_environment, RbConfig.ruby, "-rjson", "-r",
                             File.join(ROOT, "test/support/push_safety.rb"), "-e", code, chdir: ROOT)
raise "probe failed" unless status.success?
raise "intentional variable was cleared" unless JSON.parse(out)["TYCHO_AGENT_KEY"] == "intentional"

# 4. bin/test uses the shared environment, and every spawn-time variable is listed.
raise "bin/test does not use TestEnvironment.command_env" unless
  File.read(File.join(ROOT, "bin/test")).include?("TestEnvironment.command_env")
spawned = File.read(File.join(ROOT, "lib/hq/domain/managed_agent.rb"))
                .scan(/"(TYCHO_[A-Z_]+)" => (?:status_path|pid_path|@key|File\.join|File\.expand_path|@log_path|memory_path|harness_adapter|run\.run_id|sleep_incident_file_path|native_\w+|Process\.pid)/)
                .flatten
missing = spawned - TestEnvironment::INHERITED_RUN_VARIABLES
raise "managed_agent.rb sets unlisted variables: #{missing.join(", ")}" unless missing.empty?
raise "spawn-variable scan found nothing" if spawned.empty?

# 5. Git metadata stays with the checkout that contains bin/test, even when
# the caller uses another directory and sets repository-discovery overrides.
expected_metadata = TestTiming.git_metadata(ROOT)
git_overrides = {
  "GIT_DIR" => "/wrong/.git",
  "GIT_WORK_TREE" => "/wrong",
  "GIT_COMMON_DIR" => "/wrong/common",
  "GIT_INDEX_FILE" => "/wrong/index",
  "GIT_CEILING_DIRECTORIES" => ROOT,
  "GIT_DISCOVERY_ACROSS_FILESYSTEM" => "false",
  "GIT_CONFIG_COUNT" => "1",
  "GIT_CONFIG_KEY_0" => "core.worktree",
  "GIT_CONFIG_VALUE_0" => "/wrong"
}
original_git_environment = git_overrides.keys.to_h { |name| [name, ENV[name]] }
actual_metadata = begin
  ENV.update(git_overrides)
  Dir.chdir(Dir.tmpdir) { TestTiming.git_metadata(ROOT) }
ensure
  original_git_environment.each do |name, value|
    value ? ENV[name] = value : ENV.delete(name)
  end
end
%i[revision working_tree_dirty working_tree_root].each do |field|
  raise "Git metadata changed under overrides: #{field}" unless actual_metadata[field] == expected_metadata[field]
end
missing_git_overrides = git_overrides.keys - actual_metadata.fetch(:cleared_git_environment)
raise "Git metadata did not clear #{missing_git_overrides.join(", ")}" unless missing_git_overrides.empty?

# 6. Optional timing output must not raise when its destination cannot open or
# when a write fails after the destination opens.
timing_record = { type: "test_file", file: "test/example_test.rb", wall_time_seconds: 0.1,
                  monotonic_elapsed_seconds: 0.1, exit_status: 37 }
Dir.mktmpdir("tycho-test-timing-") do |directory|
  TestTiming.record(timing_record, destination: File.join(directory, "missing", "timing.jsonl"), stderr: StringIO.new)
  TestTiming.record(timing_record, destination: directory, stderr: StringIO.new)
  denied_opener = ->(_path, _mode, &_block) { raise Errno::EACCES }
  TestTiming.record(timing_record, destination: File.join(directory, "denied.jsonl"), stderr: StringIO.new,
                    file_opener: denied_opener)

  failed_io = Object.new
  failed_io.define_singleton_method(:write) do |_value|
    raise IOError, "controlled write failure"
  end

  failed_write_opener = ->(_path, _mode, &block) { block.call(failed_io) }
  TestTiming.record(timing_record, destination: File.join(directory, "partial.jsonl"), stderr: StringIO.new,
                    file_opener: failed_write_opener)
  failed_stderr = Object.new
  failed_stderr.define_singleton_method(:puts) { |_value| raise IOError, "controlled stderr failure" }
  TestTiming.record(timing_record, destination: File.join(directory, "stderr.jsonl"), stderr: failed_stderr)
  written = JSON.parse(File.read(File.join(directory, "stderr.jsonl")))
  raise "timing record changed after stderr failure" unless written["exit_status"] == 37
end

require_relative "support/test_workers"

commands = %w[a b c d e f g h].map { |name| ["test/#{name}_test.rb"] }
weights = commands.first(6).map(&:last).zip([8, 7, 6, 5, 4, 3]).to_h
lanes = TestWorkers.assign(commands.reverse, weights, worker_count: 3)
expected = {
  "worker-1" => %w[test/a_test.rb test/f_test.rb test/g_test.rb],
  "worker-2" => %w[test/b_test.rb test/e_test.rb test/h_test.rb],
  "worker-3" => %w[test/c_test.rb test/d_test.rb]
}
raise "incorrect duration-balanced assignment: #{lanes.inspect}" unless lanes.transform_values { |files| files.map(&:last) } == expected

capped = TestWorkers.assign(commands, weights, worker_count: 20)
raise "worker cap created empty or duplicate lanes" unless capped.values == commands.map { |command| [command] }
raise "empty test set created workers" unless TestWorkers.assign([], weights, worker_count: 3).empty?

puts "bin_test_environment_test: ok"
