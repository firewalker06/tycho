# frozen_string_literal: true

require "thread"

require_relative "agent_store_recovery"
require_relative "queue_store"

module HQ
  # Thread-safe snapshot of the loaded agent list shared across Remote requests.
  # It is valid only while the agents file keeps the signature seen before the load.
  class AgentListCache
    # max_age bounds staleness for owners that refresh on a timer; 0 disables reuse (no timer to reconcile).
    def initialize(path: AGENTS_FILE, max_age: 0)
      @path = path
      @max_age = max_age
      @replaced_at = nil
      @mutex = Mutex.new
      @records = nil
      @signature = nil
      @readonly_agents = nil
    end

    # Signature of the agents file and its recovery ledger; take it while holding the store lock that guards the load.
    def signature
      stat = File.stat(@path)
      [[stat.ino, stat.size, stat.mtime.to_i, stat.mtime.nsec], AgentStoreRecovery.state_signature(@path), QueueStore.signature]
    rescue SystemCallError
      nil
    end

    def replace!(agents, signature:)
      revision = state_revision(signature)
      records = agents.to_h do |agent|
        agent.store_state_revision = revision
        [agent.key, agent.to_hash.freeze]
      end.freeze
      @mutex.synchronize do
        @records = records
        @signature = signature
        @readonly_agents = nil
        @replaced_at = now
      end
    end

    # Swaps one record after a store write made under the store lock. The snapshot stays valid only if
    # it matched the file before the write (before_signature); otherwise it is dropped.
    def update_record!(record, before_signature:, signature:)
      @mutex.synchronize do
        if @records.nil? || before_signature != @signature
          @records = nil
        else
          @records = @records.merge(record["key"] => Marshal.load(Marshal.dump(record)).freeze).freeze
          @signature = signature
        end
        @readonly_agents = nil
      end
    end

    # Shared agents for read-only use (such as reference payloads); callers must not mutate them.
    # Returns nil when the snapshot is missing or stale.
    def readonly_agents(usage_metrics_store: nil)
      current = signature
      @mutex.synchronize do
        return nil if stale?(current)

        @readonly_agents ||= @records.values.map do |record|
          restore_agent(record, @signature, usage_metrics_store)
        end
      end
    end

    # Returns a private copy of the agent, :unknown when the valid snapshot has no such key,
    # or nil when the snapshot is missing or stale.
    def fetch(key, usage_metrics_store: nil)
      current = signature
      record = @mutex.synchronize do
        return nil if stale?(current)

        @records[key.to_s]
      end
      return :unknown unless record

      restore_agent(record, current, usage_metrics_store)
    end

    private

    def restore_agent(record, signature, usage_metrics_store)
      agent = ManagedAgent.from_hash(Marshal.load(Marshal.dump(record)))
      agent.usage_metrics_store = usage_metrics_store if usage_metrics_store
      agent.store_state_revision = state_revision(signature)
      agent
    end

    # Use the generation of the file that supplied the record. A queue journal
    # can supply an overlay before the new primary file is installed.
    def state_revision(signature)
      store = signature&.first
      return unless store && !signature.dig(2, 1)

      seconds, nanoseconds = store.values_at(2, 3)
      (seconds * 1_000_000_000 + nanoseconds).to_s
    end

    def stale?(current)
      @records.nil? || current.nil? || current != @signature || now - @replaced_at >= @max_age
    end

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
