# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "tmpdir"

CHECK = File.expand_path("../../bin/tnext-delegation-check", __dir__)
FIXTURE = JSON.parse(File.read(File.join(__dir__, "tnext_delegation_audit_worker.json")))
STATUS = FIXTURE.fetch("status")
CREATION = FIXTURE.fetch("creation_receipt")
PARENT = CREATION.fetch("parent")

def check(label, input, expected_exit, expected_output, *args)
  out, err, process = Open3.capture3(RbConfig.ruby, CHECK, "--parent", PARENT, *args, stdin_data: input)
  result = JSON.parse(out)
  fields_match = expected_output.all? do |field, expected|
    expected.is_a?(Regexp) ? expected.match?(result[field]) : result[field] == expected
  end
  unless err.empty? && process.exitstatus == expected_exit && fields_match
    abort "#{label} failed (exit #{process.exitstatus}): #{out}#{err}"
  end
  puts "PASS #{label}"
end

def snapshot(label, status, role, error = nil, *options)
  if error
    check(label, JSON.generate(status), 2, { "status" => "invalid", "error" => error }, "--role", role, *options)
  else
    check(label, JSON.generate(status), 0, { "status" => "verified" }, "--role", role, *options)
  end
end

def audit(label, records, exit_code, expected_output)
  check(label, records.map { |record| JSON.generate(record) }.join("\n"), exit_code, expected_output)
end

Dir.mktmpdir("tnext-delegation-check-") do |dir|
  receipt_path = File.join(dir, "creation.json")
  File.write(receipt_path, JSON.generate(CREATION))
  args = ["--creation-receipt", receipt_path]
  snapshot("recorded audit worker status and creation receipt", STATUS, "code", nil, *args)
  snapshot("missing effort evidence", STATUS, "code", /reasoning_effort/)
  snapshot("conflicting status and creation effort", STATUS.merge("reasoning_effort" => "high"),
           "code", /different reasoning_effort/, *args)
  snapshot("wrong creation identity", STATUS.merge("key" => "other-worker"), "code", /does not match/, *args)
end

sol = STATUS.merge("reasoning_effort" => "xhigh")
sol_high = sol.merge("reasoning_effort" => "high")
astra = sol_high.merge("model" => "gpt-6.2-astra")
%w[code prose judgment].each { |role| snapshot("Sol xhigh for #{role}", sol, role) }
snapshot("Sol high for trivial edits", sol_high, "trivial")
%w[review design].each { |role| snapshot("Astra high for #{role}", astra, role) }
snapshot("Sol high for code", sol_high, "code", /reasoning_effort/)
snapshot("Sol xhigh for trivial edits", sol, "trivial", /reasoning_effort/)
snapshot("Sol instead of Astra", sol_high, "review", /gpt-6.2-astra/)
snapshot("Astra xhigh for design", astra.merge("reasoning_effort" => "xhigh"), "design", /reasoning_effort/)
snapshot("incorrect worker title", sol.merge("name" => "Enforce contracts"), "code", /Worker title/)
snapshot("empty task title", sol.merge("name" => "tnext: "), "code", /Worker title/)
snapshot("different harness", sol.merge("agent" => "claude"), "code", /must use Codex/)
snapshot("archived worker", sol.merge("archived" => true), "code", /active tycho-next worker/)
snapshot("root worker", sol.merge("delegation" => { "parent" => nil }), "code", /delegation parent/)
edge = STATUS.dig("delegation", "parent")
{
  "user took over" => { "owner" => "user" },
  "different parent" => { "agent_key" => "other-parent" },
  "callback disconnected" => { "connected" => false },
  "invalid ownership generation" => { "ownership_generation" => 0 }
}.each do |label, change|
  snapshot(label, sol.merge("delegation" => { "parent" => edge.merge(change) }), "code", /delegation edge/)
end
snapshot("cross-server parent", sol.merge("delegation" => {
  "server_id" => "server-one", "parent" => edge.merge("server_id" => "server-two")
}), "code", /same Tycho server/)

worker = FIXTURE.merge("type" => "worker", "role" => "code")
incident = { "agent_key" => STATUS.fetch("key"), "run_id" => "synthetic-limit-1" }
limit = incident.merge("type" => "provider_limit", "provider_status" => {
  "code" => "usage_limit_reached", "reset_at" => 1
})
receipt = { "version" => 1, "agent_key" => PARENT, "accepted" => true,
            "source" => "user", "client_request_id" => "client-synthetic-resume" }
resume = { "type" => "operator_resume", "run_id" => incident.fetch("run_id"), "receipt" => receipt }
clear = { "status" => "clear" }
blocked = { "status" => "blocked", "provider_limit" => incident.merge("reset_at" => 1) }
invalid_resume = { "status" => "invalid", "error" => /accepted user prompt/ }

audit("synthetic limit at end of audit blocks", [worker, limit], 1, blocked)
audit("synthetic expired reset time still blocks another worker", [worker, limit, worker], 1, blocked)
audit("synthetic later resume does not allow earlier work", [worker, limit, worker, resume], 1, blocked)
audit("synthetic accepted operator resume allows work", [worker, limit, resume, worker], 0, clear)
audit("synthetic repeated limit report stays resolved", [limit, resume, limit, worker], 0, clear)
%w[parent internal_continuation].each do |source|
  audit("synthetic #{source} is not an operator resume",
        [limit, resume.merge("receipt" => receipt.merge("source" => source))], 2, invalid_resume)
end
audit("synthetic user prompt to worker does not resume parent",
      [limit, resume.merge("receipt" => receipt.merge("agent_key" => STATUS.fetch("key")))], 2, invalid_resume)
audit("synthetic stale resume does not open a new limit",
      [limit, limit.merge("run_id" => "synthetic-limit-2"), resume], 2, invalid_resume)
audit("synthetic resume receipt cannot be used twice",
      [limit, resume, limit.merge("run_id" => "synthetic-limit-2"), resume.merge("run_id" => "synthetic-limit-2")],
      2, invalid_resume)
audit("synthetic Codex error preserves provider reset text",
      [limit.merge("provider_status" => { "message" => "You've hit your usage limit. Try again at 2:01 PM." })],
      1, { "status" => "blocked", "provider_limit" => incident.merge("reset_at" => "2:01 PM") })
audit("synthetic limit without a reset time", [limit.merge("provider_status" => { "code" => "usage_limit_reached" })],
      1, { "status" => "blocked", "provider_limit" => incident })
audit("synthetic notice is not a limit",
      [limit.merge("provider_status" => { "code" => "allowed", "reset_at" => 1 })],
      2, { "status" => "invalid", "error" => /Expected a provider usage limit/ })
check("malformed event fails safely", "{bad JSON", 2, { "status" => "invalid", "error" => "Line 1: Invalid JSON" })
