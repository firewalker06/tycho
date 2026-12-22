# frozen_string_literal: true

require "uri"
require_relative "cli_client"

module TnextCliMetrics
  FILTERS = %w[--group --project --agent --harness --model --status].freeze
  QUERY_FLAGS = (%w[--from --to --timezone] + FILTERS).freeze
  FIELDS = {
    "--from" => "TIME", "--to" => "TIME", "--timezone" => "UTC|local", "--group" => "VALUE",
    "--project" => "VALUE", "--agent" => "VALUE", "--harness" => "VALUE", "--model" => "VALUE", "--status" => "VALUE"
  }.freeze
  USAGE = "metrics query [--from TIME] [--to TIME] [--timezone UTC|local] [--group VALUE] [--project VALUE] " \
          "[--agent VALUE] [--harness VALUE] [--model VALUE] [--status VALUE]"
  HELP = <<~TEXT
    Usage: tycho-next #{USAGE} [--server KEY] [--json]
    Reads usage recorded for managed runs on the target host. Filters accept
    comma-separated values and match case-insensitively. --from is inclusive
    and --to is exclusive. --timezone accepts UTC or local; it converts an
    offset-free --from or --to value to its matching instant.
    tycho-next metrics backfill is retired. Metrics are maintained live during
    each run, so there is nothing to backfill. Use metrics query.
  TEXT

  def self.run(args)
    return puts(HELP) if args.empty? || (args.size == 1 && TnextCLI::HELP_FLAGS.include?(args[0]))

    json = TnextCLI.json_requested?(args)
    action, *arguments = args
    if action == "backfill"
      raise TnextCLI::UsageError, "tycho-next metrics backfill is retired. Metrics are maintained live during " \
        "each run, so there is nothing to backfill. Use tycho-next metrics query."
    end
    raise TnextCLI::UsageError, "Unknown metrics command. Use metrics --help." unless action == "query"

    usage = "Usage: tycho-next #{USAGE} [--server KEY] [--json]"
    return puts(usage) if arguments.size == 1 && TnextCLI::HELP_FLAGS.include?(arguments[0])

    options = TnextCLI.parse(arguments, %w[--server --json] + QUERY_FLAGS, fields: FIELDS)
    QUERY_FLAGS.each { |flag| options[flag] = utf8(options[flag]) if options[flag] }
    client = TnextCliClient.new(TnextCLI.server_key(options))
    result = client.request("GET", request_path(options))
    puts(json ? JSON.generate(result) : text_report(result))
    nil
  rescue TnextCLI::UsageError => error
    TnextCLI.failure(error, json, 64)
  rescue TnextCliClient::Error, TnextRuntimeConfig::Error, TnextConnectedServers::Error, SystemCallError, IOError => error
    TnextCLI.failure(error, json, 1)
  end

  def self.utf8(value)
    text = value.dup.force_encoding(Encoding::UTF_8)
    raise TnextCLI::UsageError, "Metrics filter values must be valid UTF-8." unless text.valid_encoding?

    text
  end

  def self.request_path(options)
    pairs = QUERY_FLAGS.filter_map { |flag| [flag.delete_prefix("--"), options[flag]] if options[flag] }
    query = URI.encode_www_form(pairs)
    query.empty? ? "/metrics" : "/metrics?#{query}"
  end

  def self.text_report(result)
    summary = result.fetch("summary")
    [
      "Run starts: #{summary.fetch('run_starts')}",
      "Managed agents: #{summary.fetch('managed_agents')}",
      "Native sessions: #{summary.fetch('distinct_native_sessions')}",
      "Runs without a native session: #{summary.fetch('runs_without_native_session')}",
      "Average runs per session: #{decimal(summary['average_runs_per_session'])}",
      "Known estimated cost: #{cost(summary['known_estimated_cost_usd'])}",
      "Priced / unpriced runs: #{summary.fetch('priced_run_count')} / #{summary.fetch('unpriced_run_count')}",
      "Priced run coverage: #{percent(summary['priced_run_coverage'])}",
      "Range: #{result.dig('query', 'from') || 'unbounded'} <= start < " \
      "#{result.dig('query', 'to') || 'unbounded'} (#{result.dig('query', 'timezone')})",
      "Costs are estimates, not invoices."
    ].join("\n")
  end

  def self.decimal(value)
    value.nil? ? "unknown" : format("%.2f", value)
  end

  def self.cost(value)
    value.nil? ? "unknown" : format("$%.4f estimated", value)
  end

  def self.percent(value)
    value.nil? ? "unknown" : format("%.1f%%", value * 100)
  end
end

TnextCLI.register("metrics --help", "Query usage recorded for managed runs") do |args|
  TnextCliMetrics.run(args)
end
