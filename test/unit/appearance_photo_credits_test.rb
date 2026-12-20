# frozen_string_literal: true

require "digest"
require "json"
require_relative "../../app/remote_ui"

def photo_asset(name)
  TnextUI.asset("/theme-photos/#{name}")
end

credits = photo_asset("CREDITS.txt").fetch(1)
records = JSON.parse(photo_asset("provenance.json").fetch(1))
themes = TnextAppearanceView.palette_data.select { |theme| theme.key?("photo") }
errors = []

unless records.map { |record| record.fetch("file") }.sort == themes.map { |theme| "#{theme.fetch('photo')}.webp" }.sort
  errors << "Photo provenance does not match the gallery"
end

licenses = {
  "CC BY 3.0" => ["CC-BY-3.0.txt", "Attribution 3.0 Unported"],
  "CC BY-SA 4.0" => ["CC-BY-SA-4.0.txt", "Attribution-ShareAlike 4.0 International"]
}

records.each do |record|
  name = record.fetch("name")
  file = record.fetch("file")
  type, bytes = photo_asset(file)
  digest = record.fetch("sha256")
  unless type == "image/webp" && bytes.bytesize == record.fetch("bytes") && Digest::SHA256.hexdigest(bytes) == digest
    errors << "#{file} does not match its provenance"
  end
  section = credits.split("\n\n").find { |block| block.lines.first.to_s.start_with?(name) }.to_s
  license = record.fetch("license")
  unless section.lines.map(&:chomp).include?("License: #{license}") && section.include?("SHA-256: #{digest}")
    errors << "#{name} credits do not identify the shipped bytes and their license"
  end
  if licenses.key?(license)
    filename, title = licenses.fetch(license)
    type, text = photo_asset(filename)
    unless type == "text/plain; charset=utf-8" && text.include?(title) &&
           section.include?("License file: #{filename}") && section.include?(record.fetch("license_url"))
      errors << "#{name} credits do not match the bundled license"
    end
  end
end

obsolete = %w[cyberpunk.webp legacy-cyberpunk-provenance.json legacy/senggigi-beach.webp legacy/depok-city.webp legacy/provenance.json]
obsolete.each { |name| errors << "Unexpected obsolete asset #{name}" if photo_asset(name) }
%w[cyberpunk.webp legacy-cyberpunk-provenance.json legacy/].each do |name|
  if credits.include?(name) || records.any? { |record| record.fetch("compatibility", "").include?(name) }
    errors << "Packaged records still refer to obsolete asset #{name}"
  end
end

theme = themes.find { |entry| entry.fetch("id") == "builtin:cyberpunk" }
errors << "The saved Cyberpunk theme must resolve to Cyberspace" unless theme && theme.fetch("photo") == "cyberspace"

abort errors.join("\n") unless errors.empty?
puts "Verified bundled photo credits, provenance, licenses, and saved theme compatibility"
