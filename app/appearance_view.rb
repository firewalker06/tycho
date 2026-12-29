# frozen_string_literal: true

require_relative "backdrop_browser"
require_relative "startup_appearance"

module TnextAppearanceView
  ROLES = %w[canvas surface sunken text muted border accent inverse info success warning danger].freeze
  PALETTES = [
    ["midnight", "Midnight", "dark", %w[17152b 242039 100f20 f4edff c0b5d4 807099 c9a0ff 17152b 88dcf0 9fe3b0 f7cc85 ff929f]],
    ["sandstone", "Sandstone", "light", %w[f4efe6 fffcf5 e4dccc 282d3b 51586b 626879 a9c7e6 282d3b 234f85 b4d4b0 f0d18b a53743]],
    ["builtin:senggigi-beach", "Senggigi Beach", "light", %w[eef5f2 f7fbf5 dce9e7 203b45 334b55 405963 a4d7dd 173b42 235778 adcdb0 efd190 9f3740], "senggigi-beach"],
    ["builtin:depok-city", "Depok City", "dark", %w[121a23 1b2732 0b131c eef4f8 afbdc9 6a8195 b0cbd7 14232e 8bd2eb a9d5b5 eccd91 ff9ca3], "depok-city"],
    ["builtin:waking-up", "Waking Up", "light", %w[f4efe6 fffcf5 e7dece 393329 493f2f 5f5340 d7c49c 352c20 31556b bdd0a6 ebc97f 9c3f35], "waking-up"],
    ["builtin:cyberpunk", "Cyberspace", "dark", %w[0b1323 152139 070d19 e8f4ff a4bfd1 5e8196 66d5df 07121c 73d6f2 a4e6c2 ffd493 ff9cac], "cyberspace"],
    ["builtin:synthwave", "Synthwave Sunset", "dark", %w[17152b 242039 100f20 f4edff c0b5d4 807099 c9a0ff 17152b 88dcf0 9fe3b0 f7cc85 ff929f], "", ["synthwave", "#f6c66e", "#ed4fbd", "#9a9cff", 0.8, "slow"]],
    ["builtin:aurora", "Aurora Night", "dark", %w[0b2029 14303a 081a22 f4edff c0b5d4 648c98 88dec9 0b2029 88dcf0 9fe3b0 f7cc85 ff929f], "", ["aurora", "#175c6e", "#4dba9b", "#8ef3cb", 0.8, "slow"]],
    ["builtin:garden", "Paper Garden", "light", %w[f4efe6 fffcf5 e4dccc 282d3b 51586b 626879 a9c7e6 282d3b 234f85 b4d4b0 f0d18b a53743], "", ["garden", "#88ad91", "#587b66", "#ecc575", 0.7, "none"]],
    ["builtin:coast", "Coastal Morning", "light", %w[edf5f8 f9fdff d8e7ed 233947 49616e 597482 abd6e5 233947 234f85 b4d4b0 f0d18b a53743], "", ["coast", "#77b5cb", "#337f9d", "#f1cd81", 0.7, "slow"]]
  ].freeze
  GUIDE = <<~TEXT
    Create a Tycho dark or light theme. Return JSON with id, name, mode, and colors. Use an id of at most 40 lowercase letters, digits or hyphens, starting with a letter. Use a name of at most 60 characters and mode dark or light. Supply all twelve colors as six-digit hex values: canvas, surface, sunken, text, muted, border, accent, inverse, info, success, warning, danger. Keep text contrast at least 4.5:1 and control borders and focus rings at least 3:1.

    Optional backdrop: {"style":"aurora","colors":["#175c6e","#4dba9b","#8ef3cb"],"intensity":0.8,"motion":"slow"}. The available styles are aurora, synthwave, garden and coast. Set intensity from 0 to 1 and motion to none or slow.

    In Settings, open Configuration, Appearance, then Edit or import theme JSON. Paste the JSON and select Save theme. Select Dark, Light or System. A new ID adds a tile to Themes. A matching ID updates the tile. Use Load dark JSON or Load light JSON to copy or edit a palette. Delete on a custom tile removes it. Dracula and Nord are the fallback palettes. Up to 30 custom themes fit in this browser. Photo themes include their bundled photo. Export creates a palette-only copy of a photo theme.

    Image backdrop uses a library shared by this host. Each browser keeps separate Dark and Light choices. Use Image options to adjust strength, vignette and focal position. Use saved image to show your library choice over a theme photo, or Use theme photo to restore the photo. Images and their settings are separate from theme JSON. Existing browser-only images can be shared with Upload local image. PNG, JPEG and WebP input can be up to 5 MiB, 4096 pixels per side and 12 megapixels.

    The authenticated API supports GET /appearance/images, PUT /appearance/images/ID with {"name":"My backdrop","data":"BASE64_PNG"}, GET /appearance/images/ID/blob and DELETE /appearance/images/ID. Keep credentials and image data out of theme JSON. Refresh library in the same host's Settings, then choose the image for the current color mode.
  TEXT

  def self.palette_data
    PALETTES.map do |row|
      colors = {}
      ROLES.each_with_index { |role, i| colors[role] = "#" + row[3][i] }
      theme = { "id" => row[0], "name" => row[1], "mode" => row[2], "colors" => colors }
      if row.length == 6
        art = row[5]
        theme["backdrop"] = { "style" => art[0], "colors" => [art[1], art[2], art[3]], "intensity" => art[4], "motion" => art[5] }
      elsif row.length == 5
        theme["photo"] = row[4]
      end
      theme
    end
  end

  def self.render
    <<~HTML
      <section id="settings-appearance" aria-labelledby="appearance-heading">
        <h3 id="appearance-heading">Appearance</h3>
        <div class="appearance-guide">
          <div class="settings-control-row">
            <strong>Ask an agent to make a theme</strong>
            <button type="button" data-copy-theme-guide>Copy agent guide</button>
          </div>
          <p data-theme-guide-status role="status"></p>
          <details><summary>Read guide</summary><pre data-theme-guide>#{GUIDE}</pre></details>
        </div>
        <div class="appearance-columns settings-appearance-columns">
          <section aria-labelledby="theme-palette-heading">
            <h4 id="theme-palette-heading">Palette</h4>
            <label for="appearance-preference">Color mode</label>
            <select id="appearance-preference" aria-describedby="appearance-status">
              <option value="dark">Dark</option><option value="light">Light</option><option value="system">System</option>
            </select>
            <p id="appearance-status" role="status"></p>
            <div class="appearance-picks">
              <div><label for="theme-dark">Dark theme</label><select id="theme-dark"><option value="dracula">Dracula (default)</option></select>
                <button type="button" data-theme-remove="dark" aria-label="Delete selected dark theme" disabled>Delete selected theme</button></div>
              <div><label for="theme-light">Light theme</label><select id="theme-light"><option value="nord">Nord (default)</option></select>
                <button type="button" data-theme-remove="light" aria-label="Delete selected light theme" disabled>Delete selected theme</button></div>
            </div>
            <h4 id="theme-gallery-heading">Themes</h4>
            <p>Photo themes include their photo. <a href="/theme-photos/CREDITS.txt" target="_blank" rel="noopener">Photo credits</a></p>
            <div data-theme-gallery role="list" aria-labelledby="theme-gallery-heading"></div>
            <p data-theme-removal-result role="status"></p>
            <details id="custom-theme-editor">
              <summary>Edit or import theme JSON</summary>
              <label for="custom-theme-json">Theme JSON</label>
              <textarea id="custom-theme-json" rows="12" maxlength="10000" spellcheck="false" aria-describedby="custom-theme-result"></textarea>
              <div class="appearance-actions"><button type="button" data-theme-save>Save theme</button>
                <button type="button" data-theme-load="dark">Load dark JSON</button>
                <button type="button" data-theme-load="light">Load light JSON</button></div>
              <p id="custom-theme-result" role="status"></p>
            </details>
          </section>
          #{TnextBackdropBrowser.controls}
        </div>
        #{TnextStartupAppearance::CONTROL}
      </section>
    HTML
  end
end
