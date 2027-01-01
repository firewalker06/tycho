# frozen_string_literal: true

require "rbconfig"
require_relative "ci_pool"

evidence = File.expand_path(ARGV.fetch(0))
workers = CiPool.workers
ruby = RbConfig.ruby
jobs = []
add = ->(name, *command) { jobs << CiPool::Job.new(name: name, command: command) }
add.call("parity-map", "node", "test/runners/parity_browser.cjs", "--check-map")
add.call("ci-pool", ruby, "test/unit/ci_pool_test.rb")
add.call("ci-signoff", ruby, "test/unit/ci_signoff_test.rb")
add.call("fixture-chrome", "node", "--test", "test/unit/fixture_chrome_test.cjs")
add.call("observations", "node", "--test", "test/unit/observation_test.cjs")
add.call("queue", "node", "test/http/queue_http.cjs", ruby, File.expand_path("app/server.rb"))
add.call("agent-titles", ruby, "test/http/agent_titles_test.rb")
add.call("inquiry-answer-view", ruby, "test/unit/inquiry_answer_view_test.rb")
add.call("server-profiler", ruby, "test/http/server_profiler_test.rb")
add.call("project-creation", ruby, "test/http/project_creation_test.rb")
# Keep diagnostic output out of the machine-readable observations.
add.call("lifecycle", "sh", "-c", 'exec "$1" test/http/lifecycle.rb --observe > "$2"',
         "lifecycle", ruby, File.join(evidence, "lifecycle.jsonl"))
%w[notification_attention push_delivery delegated_queue_dispatch delegation_disconnect delegation_report_view attachment_eligibility summary_attachment_numbers tycho_launcher unix_install skills tycho_migrate appearance_photo_credits].each do |name|
  add.call(name, ruby, "test/unit/#{name}_test.rb")
end

if workers > 1
  priority = %w[lifecycle agent-titles queue project-creation tycho_launcher]
  jobs.sort_by! { |job| priority.index(job.name) || priority.size }
end
results = CiPool.run(jobs, workers, evidence)
exit(results.values.all?(&:zero?) ? 0 : 1)
