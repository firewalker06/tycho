# frozen_string_literal: true

require "json"
require_relative "harness_registry"

module TnextCliHarnessList
  HELP = <<~TEXT
    Usage: tycho-next harness list [--harness KEY] [--model MODEL] [--discover] [--json]
    Read local harness catalogs. Filters match exact keys and model values.
    Use --model=VALUE when the model value starts with a dash.
    Use --discover to run local catalog commands, which can contact providers.
  TEXT
  LIMITATIONS = "Catalog suggestions do not verify provider availability or model support. " \
                "The harness selects unspecified defaults. Project and template overrides are omitted."
  UNKNOWN_DEFAULT = "unknown (harness decides)"

  def self.rows(catalogs, model_filter)
    catalogs.filter_map do |catalog|
      suggestions = catalog.fetch("model_suggestions")
      suggestions = suggestions.select { |model| model["value"] == model_filter } if model_filter
      next if model_filter && suggestions.empty?

      models = suggestions.map do |model|
        row = { "value" => model["value"], "label" => model["label"],
                "default_reasoning_effort" => model["default_reasoning_effort"] }
        if model.key?("reasoning_efforts")
          row["reasoning_efforts"] = model["reasoning_efforts"]
          row["reasoning_scope"] = "model"
        else
          row["reasoning_scope"] = "harness suggestions; model support unverified"
        end
        row["provider"] = model["provider"] if model.key?("provider")
        row
      end
      name = catalog.fetch("name")
      { "name" => name, "adapter" => catalog.fetch("adapter"), "custom" => !TnextHarnessRegistry::BUILTINS.include?(name),
        "catalog_source" => catalog.fetch("catalog_source"), "models" => models,
        "reasoning_efforts" => catalog.fetch("reasoning_effort_suggestions"),
        "default_model" => nil, "default_reasoning_effort" => nil }
    end
  end

  def self.write(rows, discover, json)
    if json
      puts JSON.pretty_generate({ "discovery" => discover ? "local harness commands" : "offline",
                                  "limitations" => LIMITATIONS, "harnesses" => rows })
    else
      puts LIMITATIONS
      rows.each do |row|
        puts "\n#{row['name']} (adapter: #{row['adapter']}; #{row['custom'] ? 'custom' : 'built-in'})"
        puts "  Source: #{row['catalog_source']}"
        puts "  Default model: #{UNKNOWN_DEFAULT}"
        puts "  Default reasoning: #{UNKNOWN_DEFAULT}"
        puts "  Harness reasoning suggestions: #{row['reasoning_efforts'].join(', ')}"
        puts "  Models: unknown. Configure Settings > Automation or use --discover." if row["models"].empty?
        row["models"].each do |model|
          efforts = model["reasoning_efforts"]
          reasoning = efforts && !efforts.empty? ? efforts.join(", ") : "unknown (see harness suggestions)"
          puts "  #{model['value']} | reasoning: #{reasoning} | default reasoning: #{model['default_reasoning_effort'] || UNKNOWN_DEFAULT}"
        end
      end
    end
  end
end
