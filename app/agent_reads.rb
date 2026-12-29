# frozen_string_literal: true

require "digest"
require_relative "local_state"

class TnextAgentReads
  def initialize(state_dir)
    @state = TnextLocalState.new(state_dir)
  end

  def read?(key, run_id)
    @state.read("agent-read", receipt(key, run_id)) == true
  end

  def acknowledge(key, run_id)
    @state.write("agent-read", receipt(key, run_id), true) unless read?(key, run_id)
  end

  def remove(key, run_id)
    @state.delete("agent-read", receipt(key, run_id))
  end

  private

  def receipt(key, run_id)
    Digest::SHA256.hexdigest("#{key}:#{run_id}")
  end
end
