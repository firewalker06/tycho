# frozen_string_literal: true

require_relative "../../app/memory_handoff"
require_relative "../support/assertions"

include Assertions

VALID = {
  "outcome" => "  Implemented the feature.  ",
  "decisions" => ["  Used module X  ", "Kept the public API"],
  "continuing_context" => "  Pick up documentation next.  ",
  "references" => ["https://example.test/issues/1"]
}.freeze

NORMALIZED = {
  "outcome" => "Implemented the feature.",
  "decisions" => ["Used module X", "Kept the public API"],
  "continuing_context" => "Pick up documentation next.",
  "references" => ["https://example.test/issues/1"]
}.freeze

equal(NORMALIZED, TnextMemoryHandoff.normalize(VALID))
equal(true, TnextMemoryHandoff.valid?(VALID))

with_optional = VALID.merge("lessons" => ["  Keep it short  "], "promotion_candidates" => [])
equal(NORMALIZED.merge("lessons" => ["Keep it short"], "promotion_candidates" => []), TnextMemoryHandoff.normalize(with_optional))

# Optional fields are ignored when explicitly nil.
equal(NORMALIZED, TnextMemoryHandoff.normalize(VALID.merge("lessons" => nil, "promotion_candidates" => nil)))

# Not a Hash.
[nil, "text", [], 1, true].each { |value| equal(nil, TnextMemoryHandoff.normalize(value)) }

# Missing required fields, one at a time.
TnextMemoryHandoff::REQUIRED_FIELDS.each do |field|
  equal(nil, TnextMemoryHandoff.normalize(VALID.reject { |key, _| key == field }))
end

# Unknown extra field, even alongside otherwise-valid required fields.
equal(nil, TnextMemoryHandoff.normalize(VALID.merge("unexpected" => "value")))

# Wrong types for required fields.
equal(nil, TnextMemoryHandoff.normalize(VALID.merge("outcome" => 1)))
equal(nil, TnextMemoryHandoff.normalize(VALID.merge("outcome" => "")))
equal(nil, TnextMemoryHandoff.normalize(VALID.merge("outcome" => "   ")))
equal(nil, TnextMemoryHandoff.normalize(VALID.merge("continuing_context" => nil)))
equal(nil, TnextMemoryHandoff.normalize(VALID.merge("decisions" => "not an array")))
equal(nil, TnextMemoryHandoff.normalize(VALID.merge("decisions" => [1, 2])))
equal(nil, TnextMemoryHandoff.normalize(VALID.merge("references" => [nil])))

# continuing_context accepts an empty string; only outcome requires non-empty text.
equal(NORMALIZED.merge("continuing_context" => ""), TnextMemoryHandoff.normalize(VALID.merge("continuing_context" => "")))

# Invalid optional fields reject the whole value, even though they are optional.
equal(nil, TnextMemoryHandoff.normalize(VALID.merge("lessons" => "not an array")))
equal(nil, TnextMemoryHandoff.normalize(VALID.merge("promotion_candidates" => [1])))

puts "PASS memory handoff normalization: required fields, optional fields, and rejected malformed values"
