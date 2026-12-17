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

    def initialize(root)
      @root = root
      @path = File.join(File.dirname(File.dirname(root)), FILE_NAME)
    end

    def hydrate!(records)
      return records unless File.directory?(@root)

      with_lock do
        index = read_index
        entries = index.fetch("entries")
        changed = false
        valid_paths = {}

        records.each do |record|
          path = relative_path(record.manifest_path)
          valid_paths[path] = true
          source = source_signature(record.agent)
          entry = entries[path]
          raw = entry["raw"] if entry.is_a?(Hash) && entry["source"] == source
          inquiry_blocking = entry["inquiry_blocking"] if entry.is_a?(Hash)
          if raw.is_a?(Hash) && !inquiry_blocking.nil?
            record.agent.load_context_pressure_raw_snapshot!(raw, verified: true)
            record.agent.archive_inquiry_blocking = inquiry_blocking
          else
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

        entry_count = entries.length
        entries.delete_if { |path, _| !valid_paths[path] }
        changed = true if entries.length != entry_count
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
      index = FileStore.read_json(@path, fallback: {})
      return index if index["version"] == VERSION && index["entries"].is_a?(Hash)

      { "version" => VERSION, "entries" => {} }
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
