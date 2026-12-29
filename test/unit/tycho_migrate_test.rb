# frozen_string_literal: true

require "fileutils"
require "set"
require_relative "../support/assertions"
require_relative "../support/isolated_host"
require_relative "../../app/local_state"

include Assertions

def migrate(*options, success: true)
  output, error, status = Open3.capture3({ "TYCHO_STATE_DIR" => @ambient.to_s },
    RbConfig.ruby, File.expand_path("../../bin/migrate", __dir__), "--project", "alpha",
    "--workspace", @workspace, "--source", @source.to_s, "--json", *options)
  assert(status.success? == success, "Unexpected migration result #{output} #{error}")
  assert(!@ambient.exist?, "Used ambient state")
  assert(!output.include?("private prompt") && !error.include?("private prompt"))
  success ? JSON.parse(output) : error
end

def event(type, content, metadata = {})
  @time += 1
  { "type" => type, "content" => content, "created_at" => @time.iso8601, "metadata" => metadata }
end

def archive(name, events, **fields)
  folder = @source / name
  folder.mkdir
  manifest = { "key" => name, "project_key" => "alpha", "workspace" => @workspace,
    "prompt" => "private prompt", "agent" => "codex", "created_at" => "2026-01-01T00:00:00Z",
    "log_path" => "/old/path/example.raw.log", "status" => "running", "pid" => 999,
    "session_id" => "legacy", "queue_entries" => [{ "state" => "pending" }], "delegation_outbox" => [{}] }
  (folder / "agent_manifest.json").write(JSON.generate(manifest.merge(fields)))
  (folder / "example.memory.jsonl").write(events.map { |e| JSON.generate(e) + "\n" }.join)
  folder
end

Dir.mktmpdir do |root|
  IsolatedHost.open(root, [RbConfig.ruby, File.expand_path("../../app/server.rb", __dir__)]) do |host|
    @ambient = host.root / "ambient"
    @source = host.root / "archive"
    @source.mkdir
    @workspace = (host.root / "work").to_s
    Dir.mkdir(@workspace)
    @time = Time.utc(2026)
    first = event("user_message", "private prompt")
    reply = event("assistant_message", "answer")
    links = [{ "type" => "link", "url" => "https://example.org/" },
             { "type" => "file", "path" => "/private/file" }, { "type" => "link", "url" => "javascript:x" }]
    history = [first, reply, event("run_summary", "one", "status" => "success", "attachments" => links),
      event("user_message", "more"), event("tool_summary", "found"), event("assistant_message", "done"),
      event("run_summary", "two", "status" => "running")]
    valid = archive("good", history)
    focus = { "revision" => 7, "updated_at" => @time.iso8601, "sections" => [
      { "title" => "Review", "items" => [{ "title" => "Read", "completed" => true }] }] }
    (valid / "example.focus.json").write(JSON.generate(focus))
    FileUtils.cp_r(valid, @source / "copy")
    fallback = archive("fallback", [reply])
    (fallback / "example.focus.json").write("{")
    archive("other", history, "project_key" => "alpha-dev")
    archive("wrong", history, "workspace" => "/other")
    archive("empty", [first])
    archive("no-user", [reply], "prompt" => nil)
    archive("conflict", history)
    archive("variant", [reply], "key" => "conflict")
    broken = archive("broken", history)
    (broken / "example.memory.jsonl").open("a") { |f| f.write("{") }
    unsafe = archive("unsafe", history) / "example.memory.jsonl"
    unsafe.unlink
    unsafe.make_symlink(valid / "example.memory.jsonl")
    (@source / "unknown").mkdir
    (@source / "linked").make_symlink(valid)
    snapshot = -> { @source.glob("*/*").to_h { |f| [f, f.binread] } }
    original = snapshot.call
    (host.state / "remote-token").unlink
    destination = ["--state-dir", host.state.to_s]
    preview = migrate(*destination)
    equal(["dry-run", 2, 0], preview.values_at("mode", "recoverable", "imported"))
    equal({ "duplicate" => 1, "other project" => 1, "workspace mismatch" => 1, "no assistant reply" => 1,
      "no user prompt" => 1, "ambiguous agent" => 2, "unreadable or invalid archive" => 1,
      "unsafe file" => 1, "unsafe archive link" => 1, "missing manifest" => 1 }, preview["skipped"])
    equal([1, 1, 1], preview["counts"].values_at("manifest_prompts", "focus", "skipped_focus"))
    migrate("--apply", success: false)
    migrate("--apply", "--state-dir", (@source / "output").to_s, success: false)
    assert(!(@source / "output").exist?)
    assert(host.state.empty?)
    apply = ["--apply", *destination]
    equal(2, migrate(*apply)["imported"])
    equal([0, 2], migrate(*apply).values_at("imported", "unchanged"))
    equal(original, snapshot.call)
    db = TnextLocalState.new(host.state.to_s)
    equal([], db.due_agents("9999"))
    equal([], db.delegation_agents)
    records = db.all("agent")
    equal(2, records.size)
    records.each do |record|
      assert(record["archived"] && record["phase"] == "finished")
      assert(record.slice("pid", "session_id", "queue_entries", "delegation_outbox").empty?)
    end
    key = records.find { |r| r["name"] == "good" }.fetch("key")
    (host.state / "remote-token").write(host.token)
    host.start
    equal([], host.response("/agents").last.fetch("agents"))
    archived = host.response("/agents/archived").last.fetch("agents")
    equal(2, archived.size)
    assert(archived.none? { |r| r["unread"] || r["running"] })
    path = "/agents/#{key}"
    equal(409, host.response("#{path}/start", {}).first)
    equal(7, host.response("#{path}/focus").last.dig("focus", "revision"))
    page = host.response("#{path}/conversation").last
    equal(["private prompt", "answer", "more", "found", "done"], page.fetch("conversation").drop(1).map { |b| b["content"] })
    equal(["one", "two"], page["run_summaries"].map { |s| s["content"] })
    equal(["https://example.org/"], page.dig("run_summaries", 0, "metadata", "attachments").map { |a| a["url"] })
    equal("partial", page.dig("run_summaries", 1, "metadata", "status"))
    alternate = records.find { |r| r["name"] == "fallback" }.fetch("key")
    recovered = host.response("/agents/#{alternate}/conversation").last
    equal(["private prompt", "answer"], recovered.fetch("conversation").drop(1).map { |b| b["content"] })
    equal([], recovered["run_summaries"])
    host.stop
    equal(2, migrate(*apply)["unchanged"])
    host.start
    equal([], host.response("/agents").last.fetch("agents"))
    equal(page.values_at("conversation", "run_summaries"),
      host.response("#{path}/conversation").last.values_at("conversation", "run_summaries"))
    host.stop
    equal(original, snapshot.call)
    saved = db.read("focus", key)
    db.write("focus", key, saved.merge("revision" => 8))
    assert(migrate(*apply, success: false).include?("conflict"))
    equal(8, db.read("focus", key)["revision"])
    db.write("focus", key, saved)
    archive("added", history)
    (fallback / "example.memory.jsonl").open("a") { |f| f.puts JSON.generate(reply) }
    assert(migrate(*apply, success: false).include?("conflict"))
    equal(2, db.all("agent").size)
    (fallback / "example.memory.jsonl").write("{")
    mixed = migrate(*apply)
    equal([1, 1], mixed.values_at("imported", "unchanged"))
    equal(2, mixed["skipped"]["unreadable or invalid archive"])
    equal(records.find { |r| r["key"] == alternate }, db.read("agent", alternate))
    equal(%w[added fallback good], db.all("agent").map { |r| r["name"] }.sort)

    @source = host.root / "dates"
    @source.mkdir
    archive("impossible", [first, reply.merge("created_at" => "2026-02-30T12:00:00Z")])
    archive("non-leap", history, "created_at" => "2026-02-29T12:00:00Z")
    archive("leap", [first, reply.merge("created_at" => "2028-02-29T12:00:00Z")])
    dates = migrate(*apply)
    equal(1, dates["imported"])
    equal({ "invalid calendar date" => 2 }, dates["skipped"])
    leap = db.all("agent").find { |r| r["name"] == "leap" }
    equal("2028-02-29T12:00:00.000000Z", leap["transcript"].last["created_at"])
  end
end
puts "PASS Tycho recoverable archive import"
