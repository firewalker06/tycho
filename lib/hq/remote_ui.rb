# frozen_string_literal: true

require "digest"
require "erb"
require "json"

module HQ
  class RemoteUI
    ROOT = File.expand_path("remote_ui", __dir__)
    TEMPLATE_PATH = File.join(ROOT, "templates", "index.html.erb")
    DESIGN_SYSTEM_CSS_PATH = File.join(ROOT, "assets", "design_system.css")
    CSS_PATH = File.join(ROOT, "assets", "app.css")
    LIGHT_CSS_PATH = File.join(ROOT, "assets", "light.css")
    APPEARANCE_JS_PATH = File.join(ROOT, "assets", "appearance.js")
    BACKDROP_IMAGES_JS_PATH = File.join(ROOT, "assets", "backdrop_images.js")
    STARTUP_JS_PATH = File.join(ROOT, "assets", "startup.js")
    HELPERS_JS_PATH = File.join(ROOT, "assets", "app_helpers.js")
    REVIEW_QUEUE_JS_PATH = File.join(ROOT, "assets", "review_queue.js")
    TURBO_STREAMS_PATH = File.join(ROOT, "assets", "vendor", "turbo-8.0.23.js")
    JS_PATH = File.join(ROOT, "assets", "app.js")
    NOW_MASCOT_JS_PATH = File.join(ROOT, "assets", "now_mascot.js")
    NOW_MASCOT_ASSETS = %w[d e f].to_h do |id|
      ["/now-mascot/#{id}.webp", File.join(ROOT, "assets", "now-mascot", "#{id}.webp")]
    end.freeze
    PROMPT_SUBMISSIONS_PATH = File.join(ROOT, "assets", "prompt_submissions.js")
    INQUIRY_SUBMISSIONS_PATH = File.join(ROOT, "assets", "inquiry_submissions.js")
    LOGO_PATH = File.join(ROOT, "assets", "tycho-logo.png")
    HORIZONTAL_LOGO_PATH = File.join(ROOT, "assets", "tycho-logo-horizontal.png")
    APPLE_TOUCH_ICON_PATH = File.join(ROOT, "assets", "apple-touch-icon.png")
    PWA_ICON_192_PATH = File.join(ROOT, "assets", "pwa-icon-192.png")
    PWA_ICON_512_PATH = File.join(ROOT, "assets", "pwa-icon-512.png")
    PWA_ICON_MASKABLE_512_PATH = File.join(ROOT, "assets", "pwa-icon-maskable-512.png")
    NOTIFICATION_TRACE_PATH = File.join(ROOT, "assets", "notification_trace.js")
    HARNESS_LOGO_ROOT = File.join(ROOT, "assets", "harness-logos")
    SERVICE_WORKER_PATH = File.join(ROOT, "assets", "service-worker.js")
    PLUS_JAKARTA_SANS_ROOT = File.join(ROOT, "assets", "fonts", "plus-jakarta-sans")
    PLUS_JAKARTA_SANS_LICENSE_PATH = File.join(PLUS_JAKARTA_SANS_ROOT, "LICENSE.md")
    PLUS_JAKARTA_SANS_PROVENANCE_PATH = File.join(PLUS_JAKARTA_SANS_ROOT, "README.md")
    FONT_ASSETS = {
      "/fonts/plus-jakarta-sans/plus-jakarta-sans-v12-latin-wght-normal-153fc85b7029.woff2" =>
        File.join(PLUS_JAKARTA_SANS_ROOT, "plus-jakarta-sans-v12-latin-wght-normal-153fc85b7029.woff2"),
      "/fonts/plus-jakarta-sans/plus-jakarta-sans-v12-latin-wght-italic-bb113d8f5be8.woff2" =>
        File.join(PLUS_JAKARTA_SANS_ROOT, "plus-jakarta-sans-v12-latin-wght-italic-bb113d8f5be8.woff2")
    }.freeze
    PNG_ASSETS = {
      "focus-zen" => File.join(ROOT, "assets", "focus-zen.png"),
      "remote-logo" => LOGO_PATH,
      "remote-logo-horizontal" => HORIZONTAL_LOGO_PATH,
      "remote-logo-light" => File.join(ROOT, "assets", "tycho-logo-light.png"),
      "remote-logo-horizontal-light" => File.join(ROOT, "assets", "tycho-logo-horizontal-light.png"),
      "apple-touch-icon" => APPLE_TOUCH_ICON_PATH,
      "pwa-icon-192" => PWA_ICON_192_PATH,
      "pwa-icon-512" => PWA_ICON_512_PATH,
      "pwa-icon-maskable-512" => PWA_ICON_MASKABLE_512_PATH
    }.freeze
    HARNESS_LOGO_ASSETS = {
      "/harness-logos/antigravity-icon-one-color.svg" => File.join(HARNESS_LOGO_ROOT, "antigravity-icon-one-color.svg"),
      "/harness-logos/claude-spark-clay.svg" => File.join(HARNESS_LOGO_ROOT, "claude-spark-clay.svg"),
      "/harness-logos/opencode-logo-dark.svg" => File.join(HARNESS_LOGO_ROOT, "opencode-logo-dark.svg"),
      "/harness-logos/pi-logo-auto.svg" => File.join(HARNESS_LOGO_ROOT, "pi-logo-auto.svg"),
      "/harness-logos/openai-blossom-dark.svg" => File.join(HARNESS_LOGO_ROOT, "openai-blossom-dark.svg"),
      "/harness-logos/deepseek-icon.svg" => File.join(HARNESS_LOGO_ROOT, "deepseek-icon.svg")
    }.freeze
    THEME_PHOTO_ROOT = File.join(ROOT, "assets", "theme-photos")
    THEME_PHOTO_ASSETS = %w[senggigi-beach.webp depok-city.webp waking-up.webp cyberspace.webp cyberpunk.webp CREDITS.txt CC-BY-3.0.txt CC-BY-SA-4.0.txt provenance.json].to_h do |name|
      ["/theme-photos/#{name}", File.join(THEME_PHOTO_ROOT, name)]
    end.freeze
    ASSET_VERSION_PATHS = [
      TEMPLATE_PATH,
      DESIGN_SYSTEM_CSS_PATH,
      CSS_PATH,
      LIGHT_CSS_PATH,
      APPEARANCE_JS_PATH,
      BACKDROP_IMAGES_JS_PATH,
      STARTUP_JS_PATH,
      HELPERS_JS_PATH,
      JS_PATH,
      TURBO_STREAMS_PATH,
      REVIEW_QUEUE_JS_PATH,
      NOW_MASCOT_JS_PATH,
      *NOW_MASCOT_ASSETS.values,
      PROMPT_SUBMISSIONS_PATH,
      INQUIRY_SUBMISSIONS_PATH,
      SERVICE_WORKER_PATH,
      NOTIFICATION_TRACE_PATH,
      *FONT_ASSETS.values,
      *HARNESS_LOGO_ASSETS.values,
      *THEME_PHOTO_ASSETS.values,
      *PNG_ASSETS.values
    ].freeze
    FAVICON_SVG = <<~SVG
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
        <path d="M7 27a25 25 0 0 1 20-20" fill="none" stroke="#ff8a00" stroke-width="5" stroke-linecap="butt"/>
        <path d="M37 7a25 25 0 0 1 20 20" fill="none" stroke="#f3f1ea" stroke-width="5" stroke-linecap="butt"/>
        <path d="M57 37a25 25 0 0 1-20 20" fill="none" stroke="#f3f1ea" stroke-width="5" stroke-linecap="butt"/>
        <path d="M27 57A25 25 0 0 1 7 37" fill="none" stroke="#9c9c9c" stroke-width="5" stroke-linecap="butt"/>
        <rect x="30" y="24" width="4" height="4" fill="#f3f1ea"/>
        <rect x="30" y="30" width="4" height="4" fill="#f3f1ea"/>
        <rect x="30" y="38" width="4" height="4" fill="#f3f1ea"/>
      </svg>
    SVG

    ASSET_CONTENTS = ASSET_VERSION_PATHS.to_h do |path|
      [path, File.binread(path).freeze]
    end.freeze
    ASSET_VERSION = begin
      digest = Digest::SHA256.new
      ASSET_VERSION_PATHS.each { |path| digest.update(ASSET_CONTENTS.fetch(path)) }
      digest.hexdigest[0, 12].freeze
    end

    def self.index
      ERB.new(asset_content(TEMPLATE_PATH)).result(binding)
    end

    def self.css
      [asset_content(DESIGN_SYSTEM_CSS_PATH), asset_content(CSS_PATH),
       asset_content(LIGHT_CSS_PATH).gsub("__TYCHO_ASSET_VERSION__", asset_version)].join("\n")
    end

    def self.appearance_js
      [asset_content(APPEARANCE_JS_PATH).gsub("__TYCHO_PHOTO_VERSION__", asset_version), asset_content(BACKDROP_IMAGES_JS_PATH)].join("\n")
    end

    def self.startup_js
      asset_content(STARTUP_JS_PATH)
    end

    def self.turbo_streams_js
      ASSET_CONTENTS.fetch(TURBO_STREAMS_PATH)
    end

    def self.js
      [asset_content(PROMPT_SUBMISSIONS_PATH), asset_content(INQUIRY_SUBMISSIONS_PATH),
       asset_content(NOW_MASCOT_JS_PATH), asset_content(REVIEW_QUEUE_JS_PATH), asset_content(JS_PATH)].join("\n")
    end

    def self.now_mascot_asset(route)
      asset_content(NOW_MASCOT_ASSETS.fetch(route))
    end

    def self.helpers_js
      [notification_trace_js, asset_content(HELPERS_JS_PATH)].join("\n")
    end

    def self.service_worker_js
      [notification_trace_js, asset_content(SERVICE_WORKER_PATH)].join("\n")
    end

    def self.notification_trace_js
      asset_content(NOTIFICATION_TRACE_PATH).gsub("__TYCHO_TRACE_BUILD__", asset_version)
    end

    def self.manifest_json
      version = asset_version
      JSON.pretty_generate(
        {
          name: "Tycho - Factorio for Agents",
          short_name: "Tycho",
          description: "Remote control for managed HQ agents and projects.",
          id: "/",
          start_url: "/",
          scope: "/",
          display: "standalone",
          background_color: "#282a36",
          theme_color: "#282a36",
          icons: [
            {
              src: "/pwa-icon-192.png?v=#{version}",
              sizes: "192x192",
              type: "image/png"
            },
            {
              src: "/pwa-icon-512.png?v=#{version}",
              sizes: "512x512",
              type: "image/png"
            },
            {
              src: "/pwa-icon-maskable-512.png?v=#{version}",
              sizes: "512x512",
              type: "image/png",
              purpose: "any maskable"
            }
          ]
        }
      )
    end

    def self.png_asset(name)
      asset_content(PNG_ASSETS.fetch(name))
    end

    def self.font_asset(route)
      asset_content(FONT_ASSETS.fetch(route))
    end

    def self.font_asset_route?(route)
      FONT_ASSETS.key?(route)
    end

    def self.harness_logo_asset(route)
      asset_content(HARNESS_LOGO_ASSETS.fetch(route))
    end

    def self.harness_logo_route?(route)
      HARNESS_LOGO_ASSETS.key?(route)
    end

    def self.theme_photo_route?(route)
      THEME_PHOTO_ASSETS.key?(route)
    end

    def self.theme_photo_asset(route)
      asset_content(THEME_PHOTO_ASSETS.fetch(route))
    end

    def self.asset_version
      ASSET_VERSION
    end

    def self.favicon_svg
      FAVICON_SVG
    end

    def self.asset_content(path)
      ASSET_CONTENTS.fetch(path)
    end
    private_class_method :asset_content
  end
end
