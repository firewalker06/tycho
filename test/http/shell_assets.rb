# frozen_string_literal: true

require "digest"
require "json"
require "net/http"
require_relative "../support/assertions"

include Assertions

# Use the same disposable server as the browser, once for all screen widths.
port = Integer(ARGV.fetch(0))
original = ARGV.fetch(1) == "original"
client = Net::HTTP.new("127.0.0.1", port, nil)
client.open_timeout = client.read_timeout = 5
protected_paths = original ? %w[/setup/summary /setup] : %w[/setup/summary /ui/fragments/settings /schedule-view?route=%23schedules]
protected_paths.each { |path| equal("401", client.get(path).code) }

version = client.get("/").fetch("x-tycho-asset-version")
assets = {
  "/ui.css" => "text/css",
  "/ui.js" => "application/javascript",
  "/ui-helpers.js" => "application/javascript",
  "/favicon.png" => "image/png",
  "/favicon.svg" => "image/svg+xml",
  "/apple-touch-icon.png" => "image/png",
  "/remote-logo.png" => "image/png",
  "/remote-logo-light.png" => "image/png",
  "/remote-logo-horizontal.png" => "image/png",
  "/remote-logo-horizontal-light.png" => "image/png",
  "/now-mascot/d.webp" => "image/webp",
  "/now-mascot/e.webp" => "image/webp",
  "/now-mascot/f.webp" => "image/webp",
  "/harness-logos/antigravity-icon-one-color.svg" => "image/svg+xml",
  "/harness-logos/claude-spark-clay.svg" => "image/svg+xml",
  "/harness-logos/deepseek-icon.svg" => "image/svg+xml",
  "/harness-logos/openai-blossom-dark.svg" => "image/svg+xml",
  "/harness-logos/opencode-logo-dark.svg" => "image/svg+xml",
  "/harness-logos/pi-logo-auto.svg" => "image/svg+xml",
  "/fonts/plus-jakarta-sans/plus-jakarta-sans-v12-latin-wght-normal-153fc85b7029.woff2" => "font/woff2",
  "/fonts/plus-jakarta-sans/plus-jakarta-sans-v12-latin-wght-italic-bb113d8f5be8.woff2" => "font/woff2",
}

fetch = lambda do |path, type|
  response = client.get("#{path}?v=#{version}")
  equal("200", response.code)
  equal(type, response.content_type)
  equal(version, response["x-tycho-asset-version"])
  assert(!response.body.empty?, path)
  response.body
end
manifest = JSON.parse(fetch.call("/manifest.webmanifest", "application/manifest+json"))
equal(["/", "standalone", "Tycho"], manifest.values_at("start_url", "display", "short_name"))
icons = manifest.fetch("icons")
equal(%w[192x192 512x512 512x512], icons.map { |icon| icon.fetch("sizes") })
assert(icons.last.fetch("purpose").include?("maskable"))
icons.each do |icon|
  uri = URI.join("http://127.0.0.1:#{port}/", icon.fetch("src"))
  equal(version, URI.decode_www_form(uri.query).to_h.fetch("v"))
  assets[uri.path] = "image/png"
end

digest = Digest::SHA256.new
assets.each do |path, type|
  bytes = fetch.call(path, type)
  digest.update(bytes) if type.start_with?("image/", "font/")
end
puts JSON.generate(assetVersion: version, checkedAssets: assets.length + 1, originalArtworkAndFontSha256: digest.hexdigest)
