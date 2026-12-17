# frozen_string_literal: true

require_relative "file_store"
require "json"

module HQ
  # Archived raw logs do not change after an archive is complete. Keep the
  # expensive parsed telemetry separate from the manifest, so current agent
  # state still comes from its source files.
  class ArchivedContextPressureIndex
    VERSION = 4
    FILE_NAME = "archived_context_pressure_index.json"
    BASE_RAW_FIELDS = %w[signal run_start session_id has_events].freeze
    RAW_FIELDS = (BASE_RAW_FIELDS + %w[rollout_checked rollout_signal]).freeze
    SIGNAL_FIELDS = %w[
      state level basis summary detail used_tokens post_compaction_tokens limit_tokens utilization source warning stale
    ].freeze

    def initialize(root)
      @root = root
      @path = File.join(File.dirname(File.dirname(root)), FILE_NAME)
    end

    def hydrate!(records, prune: true)
      return records unless File.directory?(@root)

      with_lock do
        index, invalid = read_index
        entries = index.fetch("entries")
        changed = invalid
        valid_paths = {}

        records.each do |record|
          path = relative_path(record.manifest_path)
          valid_paths[path] = true
          source = source_signature(record.agent)
          entry = entries[path]
          if usable_entry?(entry, source)
            record.agent.load_context_pressure_raw_snapshot!(entry.fetch("raw"), verified: true)
            record.agent.archive_inquiry_blocking = entry.fetch("inquiry_blocking")
          else
            record.agent.invalidate_context_pressure_raw_snapshot!
            record.agent.context_pressure_raw_snapshot
            record.agent.archive_inquiry_blocking = record.agent.inquiry_blocking_prompt_queue?
            record.agent.context_pressure
            entries[path] = {
              "source" => source,
              "raw" => record.agent.context_pressure_raw_snapshot,
              "inquiry_blocking" => record.agent.archive_inquiry_blocking
            }
            changed = true
          end
        end

        if prune
          entry_count = entries.length
          entries.delete_if { |path, _| !valid_paths[path] }
          changed = true if entries.length != entry_count
        end
        FileStore.write_json(@path, index) if changed
      end
      records
    rescue StandardError => error
      HQ.logger.warn("ArchivedContextPressureIndex") { "Skipping archive telemetry index: #{error.class} - #{error.message}" }
      records
    end

    private

    def with_lock
      File.open("#{@path}.lock", File::RDWR | File::CREAT, 0o600) do |lock|
        lock.flock(File::LOCK_EX)
        yield
      ensure
        lock.flock(File::LOCK_UN) rescue nil
      end
    end

    def read_index
      return [empty_index, false] unless File.exist?(@path)

      index = JSON.parse(FileStore.read_text(@path))
      return [index, false] if index.is_a?(Hash) && index["version"] == VERSION && index["entries"].is_a?(Hash)

      [empty_index, true]
    rescue JSON::ParserError, EncodingError, SystemCallError, IOError
      [empty_index, true]
    end

    def empty_index
      { "version" => VERSION, "entries" => {} }
    end

    def usable_entry?(entry, source)
      entry.is_a?(Hash) && entry["source"] == source && valid_raw?(entry["raw"]) &&
        [true, false].include?(entry["inquiry_blocking"])
    end

    def valid_raw?(raw)
      return false unless raw.is_a?(Hash) && (raw.keys - RAW_FIELDS).empty?
      return false unless BASE_RAW_FIELDS.all? { |field| raw.key?(field) }
      return false unless [true, false].include?(raw["has_events"])
      return false unless raw["run_start"].nil? || raw["run_start"].is_a?(String)
      return false unless raw["session_id"].nil? || raw["session_id"].is_a?(String)
      return false unless raw["rollout_checked"].nil? || [true, false].include?(raw["rollout_checked"])

      valid_signal?(raw["signal"]) && valid_signal?(raw["rollout_signal"])
    end

    def valid_signal?(signal)
      return true if signal.nil?
      return false unless signal.is_a?(Hash) && (signal.keys - SIGNAL_FIELDS).empty?
      return false unless %w[state level basis summary detail source].all? { |field| signal[field].is_a?(String) }
      return false unless [true, false].include?(signal["stale"])
      return false unless !signal.key?("warning") || [true, false].include?(signal["warning"])

      %w[used_tokens post_compaction_tokens limit_tokens utilization].all? do |field|
        !signal.key?(field) || signal[field].nil? || signal[field].is_a?(Numeric)
      end
    end

    def relative_path(path)
      File.expand_path(path).delete_prefix("#{File.expand_path(@root)}/")
    end

    def source_signature(agent)
      {
        "log" => file_stamp(agent.raw_log_path),
        "agent" => agent.agent,
        "session_id" => agent.session_id,
        "started_at" => agent.started_at&.iso8601(9),
        "last_run_started_at" => agent.last_run&.started_at&.iso8601(9)
      }
    end

    def file_stamp(path)
      stat = File.stat(path)
      [stat.ino, stat.size, stat.mtime.to_i, stat.mtime.nsec] if stat.file?
    rescue SystemCallError
      nil
    end
  end
end
