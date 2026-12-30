# frozen_string_literal: true

require "tmpdir"
require_relative "../../app/agent_runs"
require_relative "../support/assertions"
require_relative "../support/local_state"

# Keep the real run locks and transactions. Capture the final process-spawn call.
module CaptureDelegatedLaunch
  def start_worker(launches, key, _run_id, _log, _lock)
    launches << key
  end
end
TnextAgentRunPlatform.singleton_class.prepend(CaptureDelegatedLaunch)

class DelegatedQueueDispatch
  include Assertions

  def initialize(root)
    @root = root
    @projects = [{ "key" => "fixture", "path" => root }]
    @state = TnextStateFixture.open(root)
    @launched = []
    @runs = TnextAgentRuns.new(root, "", @launched)
    @parent = agent("a-parent")
  end

  def agent(key, **fields)
    key = "#{key}-agent-#{SecureRandom.hex(12)}"
    record = { "key" => key, "project_key" => "fixture", "workspace" => @root, "name" => key,
               "agent" => "codex", "phase" => "idle", "run_count" => 0 }.merge(fields)
    Dir.mkdir(File.join(@root, "agent-runs", key))
    @state.save_agent(record)
    record
  end

  def child(key)
    edge = @runs.send(:new_delegation, @parent.fetch("key"), "agent_created", Time.now.utc.iso8601)
    agent(key, "phase" => "running", "run_count" => 1, "current_run_id" => SecureRandom.uuid,
          "run_delegation" => edge, "delegation_edge" => edge)
  end

  def finish(record)
    @runs.send(:finish, record, "success", "Done")
  end

  def tick
    @runs.dispatch_ready_queues(@projects)
    @state.read("agent", @parent.fetch("key"))
  end

  def around_completion
    @parent.merge!("phase" => "running", "current_run_id" => SecureRandom.uuid, "run_count" => 1)
    @state.save_agent(@parent)
    first = child("first")
    finish(first)
    lock = File.join(@root, "agent-runs", @parent.fetch("key"), "run.lock")
    TnextAgentRunPlatform.lock(lock, File::LOCK_EX) do
      @parent = tick
      equal(["queued"], @parent.fetch("queue_entries").map { |entry| entry["state"] })
      equal([], @launched)
      finish(@parent)
    end
    # A second worker in the same workspace ended before saving its result.
    # Its key sorts after the parent in the due-work index.
    second = child("z-second")
    lock = File.join(@root, "agent-runs", second.fetch("key"), "run.lock")
    TnextAgentRunPlatform.lock(lock, File::LOCK_EX) do
      tick
      equal([], @launched)
    end
    current = tick
    equal([@parent.fetch("key")], @launched)
    equal(2, current.fetch("run_count"))
    entries = current.fetch("queue_entries")
    equal([first, second].map { |record| "delegation:#{record.fetch('current_run_id')}" },
          entries.map { |entry| entry.fetch("client_request_id") })
    equal([entries.map { |entry| entry.fetch("id") }], current.fetch("queue_batches").map { |batch| batch.fetch("entry_ids") })
  end

  def pending_peer
    peer = agent("peer", "phase" => "pending", "current_run_id" => SecureRandom.uuid)
    finish(child("child"))
    TnextAgentRunPlatform.lock(File.join(@root, "agent-runs", peer.fetch("key"), "run.lock"), File::LOCK_EX) do
      tick
      equal([], @launched)
    end
  end

  def protected_parent(state)
    case state
    when :archive
      @parent["archived"] = true
    when :inquiry
      id = SecureRandom.uuid
      @parent.merge!("phase" => "finished", "current_run_id" => id, "result" => "input_required",
                     "inquiry" => { "id" => id, "message" => "Continue?", "fields" => [] })
    end
    @state.save_agent(@parent)
    source = child("child")
    finish(source)
    if state == :takeover
      source["delegation_edge"]["owner"] = "user"
      @state.save_agent(source)
    end
    current = tick
    equal([], @launched)
    states = Array(current["queue_entries"]).map { |entry| entry.fetch("state") }
    equal(state == :inquiry ? ["queued"] : [], states)
    equal("parent_archived", current.fetch("delegation_reports").first.fetch("delivery_state")) if state == :archive
  end

  def available(hold)
    @parent["queue_hold"] = true if hold
    @state.save_agent(@parent)
    finish(child("child"))
    current = tick
    equal(hold ? [] : [@parent.fetch("key")], @launched)
    equal(hold ? "queued" : "dispatching", current.fetch("queue_entries").first.fetch("state"))
  end
end

Dir.mktmpdir { |root| DelegatedQueueDispatch.new(root).around_completion }
Dir.mktmpdir { |root| DelegatedQueueDispatch.new(root).pending_peer }
%i[archive inquiry takeover].each { |state| Dir.mktmpdir { |root| DelegatedQueueDispatch.new(root).protected_parent(state) } }
[false, true].each { |hold| Dir.mktmpdir { |root| DelegatedQueueDispatch.new(root).available(hold) } }
puts "PASS delegated reports wait while busy, batch once on release, and respect the idle queue hold"
