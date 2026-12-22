# frozen_string_literal: true

require "json"
require "open3"
require "optparse"
require "rbconfig"
require "set"

module ParityRegister
  ROOT = File.realpath(File.expand_path("../..", __dir__))
  DEFAULT = File.join(ROOT, "test/checks/parity_register.json")
  RUNNER = File.join(ROOT, "test/runners/verify_host.rb")
  # Keep the numbered baseline complete. New IDs come from independent filenames.
  BASELINE_IDS = { "A" => 17, "B" => 20, "C" => 12, "D" => 8, "E" => 16 }.flat_map do |prefix, count|
    (1..count).map { |number| format("%s%02d", prefix, number) }
  end.freeze

  def self.checks(catalog)
    catalog.fetch("checks").group_by { |check| check.values_at("group", "fixture") }
  end

  def self.entries(path)
    directory = File.join(File.dirname(path), File.basename(path, ".json"))
    Dir.glob("*.json", base: directory).map do |file|
      id = File.basename(file, ".json")
      raise ArgumentError, "Invalid parity filename: #{file}" unless id.match?(/\A[a-z][a-z0-9]*(?:-[a-z0-9]+)*\z/)

      row = JSON.parse(File.read(File.join(directory, file)))
      unless row.is_a?(Hash) && !row.key?("id")
        raise ArgumentError, "#{file} must contain one requirement without an id"
      end

      row.merge("id" => id)
    end
  end

  def self.read(path)
    record = JSON.parse(File.read(path))
    output, status = Open3.capture2(RbConfig.ruby, RUNNER, "--list-checks")
    raise ArgumentError, "Cannot read the host runner catalog" unless status.success?

    catalog = JSON.parse(output)
    bindings = checks(catalog)
    offline = bindings.select { |_binding, variants| variants.any? { |check| check.fetch("offline") } }.keys.to_set
    unless record.fetch("reference_revision") == catalog.fetch("reference_revision")
      raise ArgumentError, "The parity reference revision differs from the host runner"
    end

    requirements = record.fetch("requirements")
    unless requirements.is_a?(Array) && requirements.all? { |row| row.is_a?(Hash) }
      raise ArgumentError, "requirements must be an array of records"
    end
    ids = requirements.map { |row| row.fetch("id") }
    gap = BASELINE_IDS - ids
    extra = ids - BASELINE_IDS
    duplicates = ids.tally.select { |_id, count| count > 1 }.keys
    unless gap.empty? && extra.empty? && duplicates.empty?
      raise ArgumentError, "Invalid parity IDs (missing #{gap.inspect}, extra #{extra.inspect}, duplicate #{duplicates.inspect})"
    end

    requirements.concat(entries(path))
    linked_offline = Set.new
    requirements.each do |row|
      id = row.fetch("id")
      %w[behavior setup ci_gap].each do |field|
        raise ArgumentError, "#{id} requires #{field}" unless text?(row.fetch(field))
      end
      checks = row.fetch("checks")
      unless checks.is_a?(Array) && !checks.empty? && checks.all? { |check| check.is_a?(Hash) }
        raise ArgumentError, "#{id} requires a list of fixture bindings"
      end
      targets = checks.map { |check| check.values_at("group", "fixture") }
      if targets.uniq != targets
        raise ArgumentError, "#{id} requires unique fixture bindings"
      end
      targets.each { |group, fixture| validate_fixture(id, group, fixture, bindings) }
      linked = offline.intersection(targets)
      scope = row.fetch("ci_scope")
      unless linked.empty? ? scope.nil? : text?(scope)
        raise ArgumentError, "#{id} CI scope must agree with its offline bindings"
      end
      linked_offline.merge(linked)
    end
    unlinked = offline - linked_offline
    raise ArgumentError, "Offline checks missing from the parity register: #{unlinked.to_a.inspect}" unless unlinked.empty?

    [requirements, offline]
  end

  def self.validate_fixture(id, group, fixture, bindings)
    unless text?(group) && text?(fixture)
      raise ArgumentError, "#{id} requires a group and fixture path"
    end
    root = File.join(ROOT, "test") + "/"
    path = File.expand_path(fixture, ROOT)
    unless path.start_with?(root) && File.file?(path) && File.readable?(path) && File.realpath(path).start_with?(root)
      raise ArgumentError, "#{id} missing or invalid fixture: #{fixture}"
    end
    raise ArgumentError, "#{id} fixture #{fixture} is outside host runner group #{group}" unless bindings.key?([group, fixture])
  end

  def self.text?(value)
    value.is_a?(String) && !value.strip.empty?
  end

  def self.run(requirements, offline_bindings, id, offline)
    row = requirements.find { |requirement| requirement.fetch("id") == id }
    raise ArgumentError, "Unknown parity ID: #{id}" unless row

    selected = row.fetch("checks").map { |check| check.values_at("group", "fixture") }
    selected.select! { |binding| offline_bindings.include?(binding) } if offline
    raise ArgumentError, "#{id} has no offline public check" if selected.empty?

    selected.group_by(&:first).each do |group, bindings|
      args = bindings.flat_map { |_group, fixture| ["--fixture", fixture] }
      args << "--offline" if offline
      unless system(RbConfig.ruby, RUNNER, "--target", "ruby", "--group", group, *args, chdir: ROOT)
        abort "#{id} failed a public check in #{group}"
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  path = ParityRegister::DEFAULT
  id = nil
  offline = false
  options = OptionParser.new do |parser|
    parser.banner = "Usage: ruby test/checks/parity_register.rb [--register FILE] [--run ID [--offline]]"
    parser.on("--register FILE") { |value| path = value }
    parser.on("--run ID", "Execute this ID's configured Ruby check fixtures.") { |value| id = value }
    parser.on("--offline", "With --run, execute only the offline HTTP checks.") { offline = true }
  end
  begin
    options.parse!
    abort options.to_s unless ARGV.empty? && (!offline || id)
    requirements, offline_bindings = ParityRegister.read(path)
    puts "Validated #{requirements.size} parity IDs and #{offline_bindings.size} offline HTTP fixture bindings"
    if id
      $stdout.flush
      ParityRegister.run(requirements, offline_bindings, id, offline)
    end
  rescue KeyError, ArgumentError, TypeError, JSON::ParserError, OptionParser::ParseError, SystemCallError => error
    abort "Parity register: #{error.message}"
  end
end
