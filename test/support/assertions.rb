# frozen_string_literal: true

module Assertions
  def assert(condition, message = "Assertion failed")
    raise message.to_s unless condition
  end

  def equal(expected, actual)
    assert(expected == actual, "Expected #{expected.inspect}, got #{actual.inspect}")
  end

  def close_amount(actual, expected)
    assert((actual - expected).abs < 1e-8, "Expected #{expected}, got #{actual}")
  end
end
