# frozen_string_literal: true

require_relative "../lib/hq/domain/managed_prompt_catalog"

module ManagedPromptCatalogTest
  module_function

  def run!
    assert_default_rendering_and_overrides
    assert_legacy_conversion
    assert_unchanged_legacy_defaults
    assert_malformed_legacy_values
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

  def assert_legacy_conversion
    klass = HQ::ManagedPromptCatalog
    [
      { "focus_guidance" => "Custom Focus for %{agent_key}." },
      { "final_output" => "Custom output." },
      { "focus_guidance" => "Custom prefix. " + klass::LEGACY_DEFAULTS.fetch("focus_guidance"),
        "final_output" => klass::LEGACY_DEFAULTS.fetch("final_output") + " Custom suffix." }
    ].each do |legacy|
      catalog = klass.new(legacy.merge("resume" => "Custom resume."))
      expected = klass::LEGACY_DEFAULTS.merge(legacy).values.join("\n\n")
      assert(catalog.to_h.fetch("run_output") == expected, "legacy portions must survive conversion")
      assert(catalog.render("run_output", agent_key: "real-key") == expected.gsub("%{agent_key}", "real-key"), "legacy key must render")
      assert(catalog.to_h.keys == klass.defaults.keys, "Settings must expose canonical keys only")
      assert(klass.new(catalog.to_h).to_h == catalog.to_h, "canonical Settings roundtrip must retain content")
      assert(catalog.render("resume") == "Custom resume.", "other overrides must survive")
    end
    explicit = klass.new("run_output" => "Explicit.", "focus_guidance" => "Legacy.", "final_output" => "Old output.")
    assert(explicit.render("run_output") == "Explicit.", "explicit run_output must win")
    assert(klass.new("run_output" => "Key %{agent_key}").render("run_output", agent_key: "real-key") == "Key real-key", "optional key must render")
  end

  def assert_unchanged_legacy_defaults
    klass = HQ::ManagedPromptCatalog
    old_catalog = klass.defaults.reject { |key, _value| key == "run_output" }.merge(klass::LEGACY_DEFAULTS)
    old_catalog["resume"] = "Only customized field."
    catalog = klass.new(old_catalog)
    assert(catalog.to_h.fetch("run_output") == klass.defaults.fetch("run_output"), "unchanged legacy defaults must use new run_output")
    assert(catalog.render("resume") == "Only customized field.", "unrelated customization must survive full old catalog")
    klass::LEGACY_DEFAULTS.each do |key, value|
      assert(klass.new(key => value).to_h.fetch("run_output") == klass.defaults.fetch("run_output"), "single unchanged legacy default must use new run_output")
    end
    assert(klass.new(catalog.to_h).to_h == catalog.to_h, "converted old defaults must roundtrip")
  end

  def assert_malformed_legacy_values
    klass = HQ::ManagedPromptCatalog
    klass::LEGACY_DEFAULTS.each_key do |key|
      [nil, 42, ["text"], { "text" => "value" }].each do |value|
        [{ key => value }, klass::LEGACY_DEFAULTS.merge(key => value)].each do |supplied|
          begin
            klass.new(supplied)
            raise "malformed legacy value was accepted"
          rescue ArgumentError => e
            assert(e.message.include?("must be text"), "legacy components must be validated before joining")
          end
        end
      end
    end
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
