# frozen_string_literal: true

require "base64"
require_relative "local_state"

# Child processes write to files that the host can recover after an interruption.
# The offset and each committed chunk advance in the same database transaction.
class TnextStateLogs
  CHUNK_BYTES = 64 * 1024

  def initialize(state_dir)
    @root = File.expand_path(state_dir)
    @state = TnextLocalState.new(state_dir)
  end

  def capture(path, finished: false)
    return unless File.file?(path)

    key = log_key(path)
    return if !finished && File.size(path) <= @state.log_offset(key)

    File.open(path, "rb") do |file|
      transaction = @state.begin_write
      begin
        offset = @state.log_offset(key)
        file.seek(offset)
        remaining = file.stat.size - offset
        while remaining > 0
          bytes = file.read([CHUNK_BYTES, remaining].min)
          break if !bytes || bytes.empty?

          @state.append_log_chunk(key, offset, Base64.strict_encode64(bytes), bytes.bytesize)
          offset += bytes.bytesize
          remaining -= bytes.bytesize
        end
        @state.commit_write(transaction)
      ensure
        @state.finish_write(transaction)
      end
    end
    File.unlink(path) if finished && !@state.write_transaction_open?
  rescue Errno::ENOENT
    nil
  end

  def recorded?(path)
    offset(path) > 0
  end

  def offset(path)
    @state.log_offset(log_key(path))
  end

  def each_chunk(path, offset = nil)
    @state.log_chunks(log_key(path), offset).each { |encoded| yield Base64.strict_decode64(encoded) }
  end

  def count(prefix)
    @state.log_keys(prefix).length
  end

  def paths(prefix)
    @state.log_keys(log_key(prefix).delete_suffix("/") + "/").map { |key| File.join(@root, key) }
  end

  def remove_agent(key)
    @state.remove_logs("agent-runs/#{key}/")
  end

  private

  def log_key(path)
    File.expand_path(path).delete_prefix(@root + "/")
  end
end
