# frozen_string_literal: true

require_relative "../../app/local_state"

module TnextStateFixture
  def self.open(root)
    state = TnextLocalState.new(root)
    state.prepare unless File.file?(File.join(root, TnextLocalState::DATABASE_NAME))
    state
  end
end
