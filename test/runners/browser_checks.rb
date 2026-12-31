# frozen_string_literal: true

require "json"
require_relative "ci_pool"

evidence = File.expand_path(ARGV.fetch(0))
extended = ARGV.drop(1) == ["--extended"]
abort "Usage: browser_checks.rb EVIDENCE_DIRECTORY [--extended]" unless ARGV.length == 1 || extended
ruby = ENV.fetch("RUBY_PATH")
workers = CiPool.workers
verify = [ruby, "test/runners/verify_host.rb", "--target", "ruby"]
parity = ["node", "test/runners/parity_browser.cjs", "--receipt"]
receipt = File.join(evidence, "parity.json")
FileUtils.rm_f(receipt)
jobs = []
add = ->(name, *command) { jobs << CiPool::Job.new(name: name, command: command) }

add.call("settings", "test/browser/settings_check.cjs", "--ruby", ruby)
add.call("workspace", "test/browser/workspace_check.cjs")
add.call("operator", "test/browser/operator/operator-probes")
if workers == 1
  add.call("parity", *parity, receipt)
else
  fixtures = JSON.parse(File.read("test/runners/parity_browser_fixtures.json")).keys
  fixtures.each do |name|
    FileUtils.rm_f(File.join(evidence, "parity-#{name}.json"))
    add.call("parity-#{name}", *parity, File.join(evidence, "parity-#{name}.json"), "--fixture", name)
  end
end
add.call("main-pages", *verify, "--group", "main-pages")
add.call("conversation-menu", "node", "test/browser/project_changes_browser.cjs", "--ruby", "app/server.rb", "--conversation-menu")
add.call("project-actions", *verify, "--group", "projects", "--fixture", "test/browser/project_actions_browser.cjs")
composer = [*verify, "--group", "composer", "--fixture", "test/browser/composer_browser.cjs"]
add.call("composer", *composer)
%w[desktop phone].each do |screen|
  add.call("draft-#{screen}", "node", "test/browser/draft_attachments_browser.cjs", "--ruby",
           File.expand_path("app/server.rb"), screen, *(extended ? [] : ["--smoke"]))
end
add.call("additional", *verify, "--group", "access", "--group", "focus", "--group", "schedules",
         "--fixture", "test/browser/original_access.cjs", "--fixture", "test/browser/focus_browser.cjs",
         "--fixture", "test/browser/agent_panels_browser.cjs", "--fixture", "test/browser/schedule_browser.cjs")

if workers > 1
  priority = %w[draft-desktop draft-phone main-pages additional parity-visibility parity-project-diff
                parity-switcher parity-startup workspace parity-navigation settings parity-welcome]
  jobs.sort_by! { |job| priority.index(job.name) || priority.size }
end
results = CiPool.run(jobs, workers, evidence)

# Retain the single receipt consumed by local CI. A failed launch must never
# pick up an earlier receipt from the same directory.
if workers > 1 && fixtures.all? { |name| results.fetch("parity-#{name}").zero? }
  parts = fixtures.map do |name|
    part = JSON.parse(File.read(File.join(evidence, "parity-#{name}.json")))
    rows = part.fetch("fixtures")
    abort "Unexpected parity receipt for #{name}" unless rows.size == 1 && rows.first.values_at("fixture", "status") == [name, "passed"]
    part
  end
  headers = parts.map { |part| part.except("fixtures") }.uniq
  abort "Inconsistent parity receipts" unless headers.size == 1
  combined = headers.first.merge("fixtures" => parts.flat_map { |part| part.fetch("fixtures") })
  File.write(receipt, JSON.pretty_generate(combined) + "\n")
end
exit(results.values.all?(&:zero?) ? 0 : 1)
