# frozen_string_literal: true

require_relative "../lib/hq/domain/managed_prompt_catalog"

module ManagedPromptCatalogTest
  module_function

  def run!
    assert_default_rendering_and_overrides
    assert_placeholder_validation
    puts "managed_prompt_catalog_test: ok"
  end

  def assert_default_rendering_and_overrides
    catalog = HQ::ManagedPromptCatalog.new("resume" => "Resume safely.")
    assert(catalog.render("resume") == "Resume safely.", "expected configured prompt text")
    assert(catalog.render("schedule", title: "Nightly").include?("Nightly"), "expected required generated data")
    assert(HQ::ManagedPromptCatalog.new("resume" => "Keep 80% capacity.").render("resume") == "Keep 80% capacity.",
           "expected literal percent text to round-trip")
  end

  def assert_placeholder_validation
    begin
      HQ::ManagedPromptCatalog.new("schedule" => "Hello %{missing}")
      raise "unknown placeholder was accepted"
    rescue ArgumentError => e
      assert(e.message.include?("unknown placeholders"), "expected placeholder validation")
    end
    begin
      HQ::ManagedPromptCatalog.new("unknown" => "text")
      raise "unknown key was accepted"
    rescue ArgumentError => e
      assert(e.message.include?("Unknown managed prompt keys"), "expected unknown key validation")
    end
  end

  def assert(value, message)
    raise message unless value
  end
end

ManagedPromptCatalogTest.run! if $PROGRAM_NAME == __FILE__
