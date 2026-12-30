# frozen_string_literal: true

require_relative "local_state"
require_relative "runtime_config"

module TnextDisplayTime
  def self.preference(root)
    TnextLocalState.new(root).read("settings", "display_time_zone")
  end

  def self.save(root, zone)
    unless zone.nil? || (zone.is_a?(String) && zone.match?(%r{\A(?:UTC|[A-Za-z_]+(?:/[A-Za-z0-9_+-]+)+)\z}) &&
        (zone == "UTC" || File.file?(File.join("/usr/share/zoneinfo", zone)) || !File.directory?("/usr/share/zoneinfo")))
      raise ArgumentError, "Choose a named time zone or the device default."
    end

    TnextLocalState.new(root).write("settings", "display_time_zone", zone)
  end

  def self.cli(value)
    return value unless value.is_a?(String)

    instant = Time.iso8601(value)
    root = TnextRuntimeConfig.state_dir
    zone = preference(root) if File.file?(File.join(root, TnextLocalState::DATABASE_NAME))
    previous = ENV["TZ"]
    begin
      ENV["TZ"] = zone if zone
      instant.getlocal.iso8601
    ensure
      ENV["TZ"] = previous if zone
    end
  rescue ArgumentError
    value
  end
end
