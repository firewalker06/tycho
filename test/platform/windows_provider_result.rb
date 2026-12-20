# frozen_string_literal: true

require "digest"
require "json"
require "net/http"
require "rbconfig"
require "securerandom"
require "tmpdir"

class ProviderResultReplay
  PROJECT = "release-workbench"
  HARNESS = "journey-fixture"
  PROMPT = "Read the local fixture"
  SUMMARY = "Workspace result provider-result-replay"
  SHARE_READ_WRITE = 3
  SHARE_ALL = 7

  def initialize(root, command, fixture)
    @root, @command = root, command
    @state = File.join(root, "state")
    @home = File.join(root, "fixture home")
    @workspace = File.join(root, "workspace with spaces")
    [@state, @home, @workspace].each { |directory| Dir.mkdir(directory) }
    @token = SecureRandom.hex(32)
    @fixture = File.join(root, "local provider.rb")
    File.write(@fixture, File.binread(fixture))
    failed = File.join(root, "failed provider.rb")
    File.write(failed, "at_exit { exit 7 if $!.nil? }\nload #{@fixture.dump}\n")
    @log = File.join(root, "host.log")
    File.write(File.join(@state, "remote-token"), @token)
    File.write(File.join(@state, "catalog.json"), JSON.generate("projects" => [
      { "key" => PROJECT, "name" => "Release Workbench", "path" => @workspace }
    ]))
    File.write(File.join(@state, "harnesses.json"), JSON.generate("custom_harnesses" => [
      { "key" => HARNESS, "adapter" => "codex", "execution_command" => [RbConfig.ruby, @fixture] },
      { "key" => "#{HARNESS}-failure", "adapter" => "codex", "execution_command" => [RbConfig.ruby, failed] }
    ]))
    File.write(workspace_file("expected-prompt"), PROMPT)
    File.write(workspace_file("proof"), "provider-result-replay")
  end

  def run
    start_host
    errors = []
    success = nil
    begin
      success = create(HARNESS)
      expect_end(success, "succeeded", 0, SUMMARY)
      stop_host
      start_host
      check_summary(success, "success", SUMMARY)
      assert(launches.length == 1, "Restart must preserve the original run")
      report("restart", "summary" => SUMMARY, "launches" => launches.length)
    rescue RuntimeError => error
      errors << error.message
      snapshot("normal", success)
    end

    failed = nil
    begin
      failed = create("#{HARNESS}-failure")
      expect_end(failed, "failed", 7, "Codex exited with code 7")
    rescue RuntimeError => error
      errors << error.message
      snapshot("failure", failed)
    end

    held = nil
    begin
      File.write(workspace_file("hold"), "")
      File.write(workspace_file("hold-child"), "")
      held = create(HARNESS)
      provider = until_found("running provider") { agent(held)["pid"] }
      child = until_found("provider child receipt") do
        path = workspace_file("hold-child.pid")
        Integer(File.read(path), exception: false) if File.file?(path)
      end
      worker = Integer(File.read(workspace_file("hold-worker.pid")))
      pids = [worker, provider, child]
      assert((pids + [@host]).uniq.length == 4 && pids.all? { |pid| alive?(pid) },
             "Host, worker, provider and child must be distinct live processes")
      request("/agents/#{held.fetch("key")}" + "/stop", 200, "run_id" => held.fetch("current_run_id"))
      stopped = terminal(held)
      assert(stopped.values_at("status", "summary", "pid") == ["stopped", "Run stopped.", nil],
             "Stop result was #{stopped.values_at("status", "summary", "pid").inspect}")
      check_summary(held, "stopped", "Run stopped.")
      until_found("provider tree exit") { pids.none? { |pid| alive?(pid) } }
      assert(alive?(@host), "Stop ended the host")
      report("Stop", "exit_code" => stopped["last_exit_code"], "tree_exited" => true)
    rescue RuntimeError => error
      errors << error.message
      snapshot("Stop", held)
    ensure
      File.write(workspace_file("release"), "")
    end

    raise errors.join("\n") unless errors.empty?
  ensure
    stop_host
  end

  def compare_record_readers(strict: false)
    windows = Gem.win_platform?
    require "fiddle" if windows
    start_host
    share_modes = windows ? [nil, SHARE_ALL, SHARE_READ_WRITE] : [nil, SHARE_ALL]
    share_modes.each do |sharing|
      check_reader(sharing, false, strict)
      check_reader(sharing, true, strict) if strict
    end
  ensure
    stop_host
  end

  def self.run_cli
    target = File.realpath(ARGV.fetch(0))
    if ARGV.include?("--ruby")
      command = [RbConfig.ruby, target]
    else
      hash = Digest::SHA256.file(target).hexdigest
      expected_hash = ENV["TNEXT_REPLAY_SHA256"]
      abort "Replay executable digest mismatch" if expected_hash && hash != expected_hash
      puts JSON.generate("sha256" => hash)
      command = [target]
    end
    fixture = ENV.fetch("TNEXT_REPLAY_FIXTURE", File.join(__dir__, "../fixtures/daily_codex.rb"))
    Dir.mktmpdir("tnext-result-replay-") do |root|
      replay = new(File.realpath(root), command, File.realpath(fixture))
      if ARGV.include?("--readers")
        replay.compare_record_readers(strict: true)
      elsif ENV["TNEXT_REPLAY_RECORD_READERS"] == "1"
        replay.compare_record_readers
      else
        replay.run
      end
    end
  end

  private

  def assert(condition, message)
    raise message unless condition
  end

  def check_reader(sharing, nonzero, strict)
    label = { nil => "closed record", SHARE_ALL => "share all", SHARE_READ_WRITE => "deny delete" }.fetch(sharing)
    label += nonzero ? " exit 7" : " exit 0" if strict
    File.delete(workspace_file("release")) if File.exist?(workspace_file("release"))
    File.write(workspace_file("hold"), "")
    before = launches.length
    held = create(nonzero ? HARNESS + "-failure" : HARNESS)
    pid = until_found("gated provider") { agent(held)["pid"] }
    record = record_path(held) + ".json"
    release = -> do
      File.write(workspace_file("release"), "")
      until_found("provider exit while record is open") { !alive?(pid) }
      sleep 0.15
      report(label + " before releasing handle", record_fields(JSON.parse(File.read(record))))
    end
    if !sharing
      release.call
    elsif Gem.win_platform?
      with_windows_reader(record, sharing, &release)
    else
      File.open(record, "rb") { release.call }
    end
    if strict
      check_worker_save(held, label, nonzero, before, pid)
    else
      final = terminal(held)
      report(label, final.slice("status", "summary", "last_exit_code", "state_revision"))
      snapshot(label + " saved record", held)
      expect_end(held, "succeeded", 0, SUMMARY) unless sharing
    end
  rescue RuntimeError
    snapshot(label + " after failed assertion", held)
    raise
  ensure
    File.write(workspace_file("release"), "")
  end

  def check_worker_save(held, label, nonzero, before, pid)
    result, status, code, summary = nonzero ? ["failed", "failed", 7, "Codex exited with code 7"] :
      ["success", "succeeded", 0, SUMMARY]
    # Ask the public API only after the worker saves. A GET can recover a lost worker.
    saved = until_found(label + " worker publication") do
      current = JSON.parse(File.read(record_path(held) + ".json"))
      current if current["phase"] == "finished"
    end
    assert(saved.values_at("result", "last_exit_code", "summary", "run_count") == [result, code, summary, 1],
           "#{label} saved an unexpected worker result: #{record_fields(saved).inspect}")
    worker_log = File.join(record_path(held), "worker.log")
    assert(!File.size?(worker_log), "#{label} wrote a worker error during publication")
    assert(launches.drop(before).map { |launch| launch.fetch("pid") } == [pid], "#{label} must launch the provider once")
    expect_end(held, status, code, summary)
    assert(agent(held)["state_revision"] == saved["revision"], "Reading #{label} must preserve the published revision")
    report(label + " worker saved result", record_fields(saved))
  end

  def record_fields(saved)
    saved.slice("phase", "revision", "result", "last_exit_code", "summary")
  end

  def start_host
    unavailable = File.join(@root, "unavailable.exe")
    env = {
      "HOME" => @home, "USERPROFILE" => @home, "APPDATA" => @home, "LOCALAPPDATA" => @home, "CODEX_HOME" => @home,
      "TEMP" => @root, "TMP" => @root, "TMPDIR" => @root, "TZ" => "UTC",
      "TNEXT_STATE_DIR" => @state, "TNEXT_TOKEN_FILE" => File.join(@state, "remote-token"), "TNEXT_PORT" => "0"
    }
    %w[CODEX CLAUDE OPENCODE PI AGY DSH TAILSCALE GH].each { |tool| env["TNEXT_" + tool] = unavailable }
    system_paths = %w[/usr/bin /bin]
    if Gem.win_platform?
      system_root = ENV.fetch("SystemRoot")
      env["SystemRoot"] = system_root
      system_paths = [File.join(system_root, "System32"), system_root]
      env.delete("TMPDIR")
      env["TEMP"] = @root.tr("/", "\\")
      env.delete("TMP")
    end
    env["PATH"] = ([File.dirname(RbConfig.ruby)] + system_paths).join(File::PATH_SEPARATOR)
    @host = Process.spawn(env, *@command, chdir: @root, unsetenv_others: true, in: File::NULL, out: @log, err: [:child, :out])
    @port = until_found("protected loopback startup") do
      log = File.read(@log)
      match = log.match(%r{^Tycho Next listening on http://127\.0\.0\.1:(\d+)})
      match[1].to_i if match && log.include?("Access: token required")
    end
  end

  def stop_host
    return unless @host

    Process.kill("KILL", @host)
    Process.wait(@host)
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  ensure
    @host = nil
  end

  def alive?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  end

  def with_windows_reader(path, sharing)
    # Reproduce the pinned Spinel reader's GENERIC_READ and share flags.
    kernel = Fiddle.dlopen("kernel32.dll")
    open = Fiddle::Function.new(kernel["CreateFileW"],
      [Fiddle::TYPE_VOIDP, Fiddle::TYPE_LONG, Fiddle::TYPE_LONG, Fiddle::TYPE_VOIDP,
       Fiddle::TYPE_LONG, Fiddle::TYPE_LONG, Fiddle::TYPE_VOIDP], Fiddle::TYPE_INTPTR_T)
    close = Fiddle::Function.new(kernel["CloseHandle"], [Fiddle::TYPE_INTPTR_T], Fiddle::TYPE_INT)
    name = path.tr("/", "\\") + "\0"
    handle = open.call(name.encode(Encoding::UTF_16LE), -2_147_483_648, sharing, 0, 3, 128, 0)
    raise "Could not open the disposable run record" if handle == -1

    yield
  ensure
    close.call(handle) if handle && handle != -1
  end

  def until_found(label)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 12
    loop do
      value = yield
      return value if value
      raise "Timed out waiting for #{label}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep 0.05
    end
  end

  def request(path, expected = 200, body = nil)
    http = Net::HTTP.new("127.0.0.1", @port, nil)
    http.open_timeout = http.read_timeout = 4
    headers = { "Authorization" => "Bearer " + @token, "Connection" => "close" }
    response = body ? http.post(path, JSON.generate(body), headers.merge("Content-Type" => "application/json")) :
      http.get(path, headers)
    payload = JSON.parse(response.body)
    assert(response.code.to_i == expected, "HTTP #{path} returned #{response.code}: #{payload['error']}")
    payload
  end

  def create(harness)
    request("/agents", 201, {
      "project_key" => PROJECT, "name" => "Local release check", "agent" => harness, "prompt" => PROMPT,
      "start" => true, "client_request_id" => SecureRandom.uuid
    }).fetch("agent")
  end

  def agent(created)
    request("/agents/" + created.fetch("key")).fetch("agent")
  end

  def terminal(created)
    until_found("saved outcome") do
      current = agent(created)
      current unless current["running"]
    end
  end

  def expect_end(created, status, code, summary)
    outcome = terminal(created)
    actual = outcome.values_at("status", "last_exit_code", "summary")
    assert(actual == [status, code, summary], "Expected #{status} with exit #{code}, got #{actual.inspect}")
    check_summary(created, status == "succeeded" ? "success" : status, summary)
    report(status, "exit_code" => code, "summary" => summary)
  end

  def check_summary(created, status, summary)
    matches = request("/agents/#{created.fetch("key")}" + "/conversation").fetch("run_summaries").select do |entry|
      entry.dig("metadata", "run_id") == created.fetch("current_run_id")
    end
    saved = matches.first
    assert(matches.length == 1 && saved["content"] == summary && saved.dig("metadata", "status") == status,
           "Saved Summary differs from the run result")
  end

  def workspace_file(name)
    File.join(@workspace, name)
  end

  def record_path(created)
    File.join(@state, "agent-runs", created.fetch("key"))
  end

  def launches
    path = workspace_file("launches.jsonl")
    File.file?(path) ? File.readlines(path).map { |line| JSON.parse(line) } : []
  end

  def snapshot(check, created)
    return report(check, "created" => false) unless created

    key = created.fetch("key")
    run = record_path(created)
    record = JSON.parse(File.read(run + ".json"))
    turn = File.join(run, created.fetch("current_run_id"))
    events = File.join(turn, "events.jsonl")
    result = File.join(turn, "last-message")
    fields = record.slice("phase", "revision", "result", "last_exit_code", "summary")
    fields["events"] = File.file?(events) ? File.readlines(events).map { |line| JSON.parse(line)["type"] } : []
    fields["last_message"] = JSON.parse(File.read(result)).slice("status", "summary") if File.file?(result)
    conversation = request("/agents/#{key}/conversation")
    fields["history"] = conversation.fetch("conversation").map { |block| block.slice("kind", "role") }
    fields["saved_summary"] = conversation.fetch("run_summaries").first&.slice("content")
    fields["launches"] = launches.length
    %w[worker.log stderr.log].zip([run, turn]).each do |name, dir|
      path = File.join(dir, name)
      bytes = File.size?(path) || 0
      fields[name] = { "bytes" => bytes }
      if bytes.positive?
        tail = File.binread(path, 1500, [bytes - 1500, 0].max).force_encoding(Encoding::UTF_8).scrub
        fields[name]["tail"] = tail.gsub(@token, "[redacted]")
      end
    end
    report(check, fields)
  end

  def report(check, fields)
    puts JSON.generate({ "check" => check }.merge(fields))
  end
end

ProviderResultReplay.run_cli if $PROGRAM_NAME == __FILE__
