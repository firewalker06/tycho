# frozen_string_literal: true

require "tmpdir"
require_relative "asset_backup"
require_relative "local_state"
require_relative "project_catalog"

module TnextBackup
  DATABASE = TnextLocalState::DATABASE_NAME

  def self.create(state, destination)
    TnextAssetBackup.create(state, destination)
    source = File.join(state, DATABASE)
    return unless File.exist?(source) || File.symlink?(source)
    raise "Unsafe file #{DATABASE}" unless File.file?(source) && !File.symlink?(source)

    # SQLite takes a consistent snapshot even when the host is writing.
    db = TnextSQLiteDatabase.new(source)
    db.statement_rows("VACUUM INTO ?", [File.expand_path(File.join(destination, DATABASE))])
  ensure
    db.close if db
  end

  def self.with_verified_stage(source)
    raise "Unsafe backup directory" if File.symlink?(source)

    Dir.mktmpdir("tnext-restore-") do |stage|
      [DATABASE, TnextAssetBackup::MANIFEST].each do |name|
        file = File.join(source, name)
        raise "Missing #{name}" unless File.exist?(file) || File.symlink?(file)
        raise "Unsafe file #{name}" unless File.file?(file) && !File.symlink?(file)

        File.open(file, "rb") do |input|
          File.open(File.join(stage, name), "wb", 0o600) { |output| IO.copy_stream(input, output) }
        end
      end
      TnextAssetBackup.copy_assets(source, stage)
      manifest = TnextAssetBackup.verify(stage)
      verify_database(File.join(stage, DATABASE), manifest)
      yield stage
    end
  end

  def self.verify_database(path, manifest)
    db = TnextSQLiteDatabase.new(path)
    db.statement_rows("PRAGMA trusted_schema = OFF")
    raise "Invalid #{DATABASE}" unless db.statement_rows("PRAGMA integrity_check") == [["ok"]]

    version = db.statement_rows("PRAGMA user_version").first.first.to_i
    raise "Unsupported #{DATABASE} schema version #{version}" unless version.between?(1, TnextLocalState::SCHEMA_VERSION)

    tables = db.statement_rows("SELECT name FROM sqlite_schema WHERE type = 'table'").flatten
    TnextLocalState::MIGRATIONS.first(version).flatten.each do |statement|
      next unless statement.start_with?("CREATE TABLE ")

      name = statement.split[2]
      raise "Missing table #{name}" unless tables.include?(name)
    end
    verify_records(db, manifest)
  rescue TnextSQLiteDatabase::Error
    raise "Invalid #{DATABASE}"
  ensure
    db.close if db
  end

  def self.verify_records(db, manifest)
    records = {}
    removed = {}
    db.statement_rows("SELECT kind, key, body FROM documents").each do |kind, key, body|
      record = JSON.parse(body)
      case kind
      when "settings"
        records["settings/#{key}"] = record
      when "removed-attachment"
        removed[key] = true
      when "agent", "schedule"
        raise "Invalid #{kind}/#{key}" unless record.is_a?(Hash) && record["key"] == key

        records["#{kind}/#{key}"] = record
      when "backdrop-image"
        raise "Invalid #{kind}/#{key}" unless record.is_a?(Hash) && record["id"] == key

        path = "backdrop_images/#{key}-#{record['version']}.png"
        raise "Missing #{path}" unless manifest.key?(path)
        unless manifest[path]["bytes"] == record["bytes"] && manifest[path]["sha256"] == record["version"]
          raise "Changed #{path}"
        end
      end
    rescue JSON::ParserError
      raise "Invalid #{kind}/#{key}"
    end

    raise "Missing settings/result-schema" unless records.key?("settings/result-schema")
    raise "Invalid settings/result-schema" unless records["settings/result-schema"].is_a?(Hash)

    managed = records.select { |name, _| name.start_with?("agent/", "schedule/") }
    verify_work(db, managed)
    verify_catalog(records, managed)

    managed.each do |name, record|
      verify_uploads(record, removed, manifest) if name.start_with?("agent/")
    end
  end

  def self.verify_work(db, records)
    work = {}
    { "agent_work" => "agent", "delegation_work" => "agent", "schedule_work" => "schedule" }.each do |table, kind|
      work[table] = {}
      db.statement_rows("SELECT #{kind}_key FROM #{table}").each do |key,|
        raise "Missing #{kind}/#{key}" unless records.key?("#{kind}/#{key}")

        work[table][key] = true
      end
    end

    records.each do |name, record|
      key = record["key"]
      if name.start_with?("agent/")
        raise "Missing agent_work/#{key}" if TnextLocalState.next_agent_work(record) && !work["agent_work"][key]
        raise "Missing delegation_work/#{key}" if TnextLocalState.delegation_work?(record) && !work["delegation_work"][key]
      else
        raise "Missing schedule_work/#{key}" if TnextLocalState.next_schedule_work(record) && !work["schedule_work"][key]
      end
    rescue ArgumentError, TypeError, NoMethodError
      raise "Invalid #{name}"
    end
  end

  def self.verify_catalog(records, managed)
    return if managed.empty? && !records.key?("settings/catalog")
    raise "Missing settings/catalog" unless records.key?("settings/catalog")

    catalog = TnextProjectCatalog.validate_state(records["settings/catalog"])
    projects = TnextProjectCatalog.projects(catalog, catalog.fetch("agents", []))
    keys = projects.to_h { |project| [project["key"], true] }
    managed.each do |name, record|
      next if record["archived"]

      key = record["project_key"]
      raise "Invalid #{name}" unless key.is_a?(String) && !key.empty?
      raise "Missing project/#{key}" unless keys.key?(key)
    end
  rescue TnextProjectCatalog::InvalidData
    raise "Invalid settings/catalog"
  end

  def self.verify_uploads(agent, removed, manifest)
    error = "Invalid agent/#{agent['key']}"
    Array(agent["queue_entries"]).each do |entry|
      raise error unless entry.is_a?(Hash)
      next unless entry["source"] == "user" && !%w[removed discarded].include?(entry["state"])

      Array(entry["message_uploads"]).each do |upload|
        raise error unless upload.is_a?(Hash) && upload["id"].is_a?(String)

        id = upload["id"]
        next if removed.key?(id)

        path = "message-attachments/#{agent['key']}/#{id}"
        raise "Missing #{path}" unless manifest.key?(path)
        raise "Changed #{path}" unless manifest[path]["bytes"] == upload["size_bytes"]
      end
    end
  end
end
