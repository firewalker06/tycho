# frozen_string_literal: true

module TnextAppearanceBrowser
  HEAD = <<~'JS'
    const TnextAppearance = (() => {
      const modeKey = "hq.remote.appearance";
      const themeKey = "hq.remote.themes.v1";
      const defaults = { dark: "dracula", light: "nord" };
      const modes = ["dark", "light"];
      const roles = Object.keys(appearancePalettes[0].colors);
      const builtins = appearancePalettes.slice(2);
      const root = document.documentElement;
      const media = window.matchMedia?.("(prefers-color-scheme: light)");
      const settingsDefaults = { intensity: 0.2, fade: 0.5, x: 50, y: 50 };
      const hex = color => typeof color === "string" && /^#[a-f0-9]{6}$/i.test(color);
      const plain = value => value && typeof value === "object" && !Array.isArray(value);
      const hasOnly = (value, fields) => plain(value) && Object.keys(value).every(key => fields.includes(key));
      let preference = "dark";
      let state = emptyState();
      let modePersistent = true;
      let themePersistent = true;
      function emptyState() {
        return { selected: { ...defaults }, custom: [], photoOverrides: {}, photoSettings: {} };
      }
      const mode = () => preference === "system" ? (media?.matches ? "light" : "dark") : preference;
      const validMode = value => [...modes, "system"].includes(value) ? value : "dark";
      const theme = (id, source = state) => builtins.find(item => item.id === id) || source.custom.find(item => item.id === id);

      function validate(value) {
        if (!hasOnly(value, ["id", "name", "mode", "colors", "backdrop"])) throw new Error("Unknown theme fields. Use the template color roles.");
        if (typeof value.id !== "string" || !/^[a-z][a-z0-9-]{0,39}$/.test(value.id) || Object.values(defaults).includes(value.id)) {
          throw new Error("Use a unique theme id with lowercase letters, digits or hyphens. Start with a letter and use at most 40 characters.");
        }
        if (typeof value.name !== "string" || !value.name.trim() || value.name.length > 60) throw new Error("Use a theme name with 1 to 60 characters.");
        if (!modes.includes(value.mode)) throw new Error("Theme mode must be dark or light.");
        if (!hasOnly(value.colors, roles) || roles.some(role => !hex(value.colors[role]))) throw new Error("Each color role must contain a six-digit hex color.");
        const clean = { id: value.id, name: value.name.trim(), mode: value.mode, colors: value.colors };
        if (Object.hasOwn(value, "backdrop")) {
          const art = value.backdrop;
          if (!hasOnly(art, ["style", "colors", "intensity", "motion"]) ||
              !["synthwave", "aurora", "garden", "coast"].includes(art.style) ||
              !Array.isArray(art.colors) || art.colors.length !== 3 || !art.colors.every(hex) ||
              !Number.isFinite(art.intensity) || art.intensity < 0 || art.intensity > 1 || !["none", "slow"].includes(art.motion)) {
            throw new Error("Backdrop needs a supported style, three hex colors, intensity from 0 to 1, and motion none or slow.");
          }
          clean.backdrop = art;
        }
        return clean;
      }

      function validAdjustment(key, value) {
        return Object.hasOwn(settingsDefaults, key) && Number.isFinite(value) && value >= 0 && value <= (key === "x" || key === "y" ? 100 : 1);
      }
      function readThemes(raw) {
        try {
          const data = JSON.parse(raw);
          if (!Array.isArray(data?.custom) || data.custom.length > 30) return emptyState();
          const next = emptyState();
          next.custom = data.custom.map(validate);
          if (new Set(next.custom.map(item => item.id)).size !== next.custom.length) return emptyState();
          for (const variant of modes) {
            const id = data.selected?.[variant];
            const entry = theme(id, next);
            if (entry?.mode === variant) next.selected[variant] = id;
            if (entry?.photo && next.selected[variant] === id && data.photoOverrides?.[variant] === id) next.photoOverrides[variant] = id;
          }
          for (const { id, photo } of builtins) {
            if (!photo) continue;
            const values = Object.entries(data.photoSettings?.[id] || {}).filter(([key, value]) => validAdjustment(key, value));
            next.photoSettings[id] = Object.fromEntries(values);
          }
          return next;
        } catch { return emptyState(); }
      }
      try {
        preference = validMode(localStorage.getItem(modeKey));
        state = readThemes(localStorage.getItem(themeKey));
      } catch { modePersistent = themePersistent = false; }

      function artwork({ style, colors }, canvas) {
        const [a, b, c] = colors;
        const shapes = {
          synthwave: `<circle cx="1160" cy="440" r="220" fill="url(#sky)"/><path d="M0 770L300 580 530 780 790 490 1080 820 1380 600 1600 730V1000H0Z" fill="${canvas}" stroke="${c}" stroke-width="5"/><path d="M0 840H1600 M0 900H1600 M0 970H1600 M600 1000L900 825 M1140 1000L1020 825 M1560 1000L1150 825" stroke="${b}" stroke-width="4"/>`,
          aurora: `<path d="M-40 460Q200 20 650 325T1670 40V285Q1340 655 750 465T-40 660Z" fill="url(#sky)"/><path d="M-50 530Q240 65 700 365T1650 130" fill="none" stroke="${c}" stroke-width="10"/><path d="M0 910L240 690 480 860 780 595 1080 865 1300 690 1600 870V1000H0Z" fill="${a}"/>`,
          garden: `<circle cx="1230" cy="280" r="175" fill="${c}"/><path d="M0 880Q410 690 810 875T1600 820V1000H0Z" fill="${a}"/><g fill="${b}">${Array.from({ length: 10 }, (_, i) => `<ellipse cx="${1340 + (i % 2) * 105}" cy="${475 + i * 45}" rx="110" ry="24" transform="rotate(${i % 2 ? -22 : 24} ${1340 + (i % 2) * 105} ${475 + i * 45})"/>`).join("")}</g>`,
          coast: `<circle cx="1260" cy="260" r="145" fill="${c}"/><path d="M0 610Q430 435 810 590T1600 560V1000H0Z" fill="${a}"/><path d="M0 760Q310 575 850 740T1600 660V1000H0Z" fill="${b}"/><path d="M0 925Q420 720 920 900T1600 820V1000H0Z" fill="${c}"/>`
        };
        const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1600 1000"><defs><linearGradient id="sky" x2=".8" y2="1"><stop stop-color="${a}"/><stop offset="1" stop-color="${b}"/></linearGradient></defs>${shapes[style]}</svg>`;
        return `url("data:image/svg+xml,${encodeURIComponent(svg)}")`;
      }

      const photoURL = entry => "/theme-photos/" + entry.photo + ".webp?v=" + appearanceArtVersion;
      function preview(entry) {
        const { canvas, surface, accent } = entry.colors;
        if (entry.photo) return `url("${photoURL(entry)}")`;
        if (entry.backdrop) return artwork(entry.backdrop, canvas);
        return `linear-gradient(90deg,${accent} 18%,transparent 18%), linear-gradient(135deg,${surface} 50%,${canvas} 50%)`;
      }
      function photo(variant = mode()) {
        const entry = theme(state.selected[variant]);
        return entry?.photo ? { ...settingsDefaults, ...state.photoSettings[entry.id], name: entry.name,
          id: entry.id, url: photoURL(entry), overridden: state.photoOverrides[variant] === entry.id } : null;
      }

      const properties = {
        canvas: "--canvas", surface: "--panel", sunken: "--sunken", text: "--ink", muted: "--muted",
        border: "--border", accent: "--theme-accent", inverse: "--theme-inverse",
        info: "--theme-info", success: "--theme-success", warning: "--theme-warning", danger: "--theme-danger"
      };
      function apply() {
        const variant = mode();
        const id = state.selected[variant];
        const entry = theme(id);
        root.dataset.appearance = variant;
        root.dataset.theme = id;
        root.style.colorScheme = variant;
        for (const [role, property] of Object.entries(properties)) {
          if (entry) root.style.setProperty(property, entry.colors[role]);
          else root.style.removeProperty(property);
        }
        if (entry) {
          root.style.setProperty("--accent", entry.colors[variant === "light" ? "text" : "accent"]);
          root.style.setProperty("--boot-mark", entry.colors.text);
          root.style.setProperty("--boot-muted", entry.colors.muted);
        } else {
          for (const key of ["--accent", "--boot-mark", "--boot-muted"]) root.style.removeProperty(key);
        }
        const art = photo(variant);
        root.style.setProperty("--theme-art", entry && (entry.photo || entry.backdrop) ? preview(entry) : "none");
        root.style.setProperty("--theme-opacity", String(art?.intensity ?? entry?.backdrop?.intensity ?? 0));
        root.style.setProperty("--theme-position", art ? `${art.x}% ${art.y}%` : "75% center");
        root.style.setProperty("--theme-vignette", String(art?.fade ?? 0));
        root.dataset.backdrop = entry?.photo ? "photo" : entry?.backdrop?.style || "none";
        root.dataset.backdropMotion = entry?.backdrop?.motion || "none";
        document.querySelector('meta[name="theme-color"]').content = entry?.colors.canvas || (variant === "light" ? "#e5e9f0" : "#282a36");
        logos();
        document.dispatchEvent(new Event("tycho:appearance-change"));
      }
      function logos() {
        document.querySelectorAll(".header-mark source, .onboarding picture source").forEach(source => {
          source.media = mode() === "light" ? "all" : "not all";
        });
      }
      function saveThemes() {
        try { localStorage.setItem(themeKey, JSON.stringify(state)); themePersistent = true; }
        catch { themePersistent = false; }
        apply();
      }
      function choose(variant, id, activate = false) {
        if (id !== defaults[variant] && theme(id)?.mode !== variant) return;
        state.selected[variant] = id;
        delete state.photoOverrides[variant];
        if (activate) saveMode(variant);
        saveThemes();
      }
      function saveMode(value) {
        preference = validMode(value);
        try { localStorage.setItem(modeKey, preference); modePersistent = true; }
        catch { modePersistent = false; }
      }
      function remove(id) {
        const entry = state.custom.find(item => item.id === id);
        if (!entry) return null;
        state.custom = state.custom.filter(item => item.id !== id);
        if (state.selected[entry.mode] === id) state.selected[entry.mode] = defaults[entry.mode];
        saveThemes();
        return entry;
      }
      function importTheme(raw) {
        if (raw.length > 10000) throw new Error("Theme JSON must contain at most 10,000 characters.");
        let value;
        try { value = JSON.parse(raw); }
        catch { throw new Error("Enter valid JSON. Use the template below."); }
        const entry = validate(value);
        const previous = theme(entry.id);
        if (previous && previous.mode !== entry.mode) throw new Error("Use a different id when you change the theme mode.");
        if (!previous && state.custom.length >= 30) throw new Error("Remove a custom theme before adding another (30 maximum).");
        state.custom = state.custom.filter(item => item.id !== entry.id).concat(entry);
        choose(entry.mode, entry.id);
        return entry;
      }
      function exportTheme(variant) {
        const entry = theme(state.selected[variant]);
        if (!entry) return appearancePalettes[modes.indexOf(variant)];
        if (!entry.id.startsWith("builtin:")) return entry;
        const { id, name, mode, colors, backdrop } = entry;
        return { id: id.slice(8) + "-copy", name: name + " copy", mode, colors, ...(backdrop ? { backdrop } : {}) };
      }

      addEventListener("storage", event => {
        if (event.storageArea !== localStorage) return;
        if (event.key !== null && event.key !== modeKey && event.key !== themeKey) return;
        if (!event.key || event.key === modeKey) preference = validMode(localStorage.getItem(modeKey));
        if (!event.key || event.key === themeKey) state = readThemes(localStorage.getItem(themeKey));
        apply();
      });
      media?.addEventListener("change", () => { if (preference === "system") apply(); });
      document.addEventListener("DOMContentLoaded", logos, { once: true });
      apply();
      return {
        mode, preview, theme, choose, remove, importTheme, exportTheme, photo, settingsDefaults,
        get preference() { return preference; }, get selected() { return state.selected; },
        get persistent() { return themePersistent && modePersistent; },
        get gallery() { return [...state.custom].reverse().concat(builtins.filter(item => item.photo)); },
        choices(variant) {
          const builtin = { id: defaults[variant], name: variant === "dark" ? "Dracula (default)" : "Nord (default)" };
          return [builtin, ...builtins.filter(item => item.mode === variant && (item.photo || item.id === state.selected[variant])),
            ...state.custom.filter(item => item.mode === variant)];
        },
        setMode(value) { saveMode(value); apply(); },
        preferImage(variant, id) {
          if (photo(variant)?.id === id && id) { state.photoOverrides[variant] = id; saveThemes(); }
        },
        preferPhoto(variant) { delete state.photoOverrides[variant]; saveThemes(); },
        adjustPhoto(variant, key, value) {
          const active = photo(variant);
          if (!active || !validAdjustment(key, value)) return;
          state.photoSettings[active.id] = { ...state.photoSettings[active.id], [key]: value };
          saveThemes();
        }
      };
    })();
  JS

  SETTINGS = <<~'JS'
    function mountAppearanceSettings(settings) {
      const appearance = TnextAppearance;
      const area = () => settings.querySelector("#settings-appearance");
      const find = selector => area()?.querySelector(selector);
      let gallerySignature = "";
      function sync() {
        const section = area();
        if (!section) return;
        find("#appearance-preference").value = appearance.preference;
        const mode = appearance.mode();
        const palette = appearance.theme(appearance.selected[mode])?.name || (mode === "dark" ? "Dark (Dracula)" : "Light (Nord)");
        const status = appearance.preference === "system" ? palette + " is active." : "";
        find("#appearance-status").textContent = [status, appearance.persistent ? "" : "Browser storage is unavailable. Changes last for this tab only."]
          .filter(Boolean).join(" ");
        for (const variant of ["dark", "light"]) {
          const select = find("#theme-" + variant);
          const choices = appearance.choices(variant);
          if (JSON.stringify(choices.map(item => [item.id, item.name])) !== JSON.stringify([...select.options].map(item => [item.value, item.text]))) {
            select.replaceChildren(...choices.map(item => new Option(item.name, item.id)));
          }
          select.value = appearance.selected[variant];
          find(`[data-theme-remove="${variant}"]`).disabled = !choices.some(item => item.id === select.value && item.colors && !item.id.startsWith("builtin:"));
        }
        const gallery = find("[data-theme-gallery]");
        const signature = JSON.stringify(appearance.gallery);
        if (gallerySignature !== signature || !gallery.childElementCount) {
          const active = gallery.contains(document.activeElement) ? document.activeElement : null;
          const top = gallery.scrollTop;
          gallery.replaceChildren(...appearance.gallery.map(tile));
          gallerySignature = signature;
          gallery.scrollTop = top;
          if (active) {
            const same = [...gallery.querySelectorAll("button")].find(button => button.getAttribute("aria-label") === active.getAttribute("aria-label"));
            (same || find("#theme-" + mode)).focus({ preventScroll: true });
          }
        }
        gallery.querySelectorAll("[data-theme-example]").forEach(button => {
          button.setAttribute("aria-pressed", String(button.dataset.themeExample === appearance.selected[mode]));
        });
        const editor = find("#custom-theme-json");
        if (!editor.dataset.ready) {
          editor.value = JSON.stringify(appearancePalettes[0], null, 2);
          editor.dataset.ready = "";
        }
      }
      function tile(entry) {
        const item = document.createElement("div");
        item.setAttribute("role", "listitem");
        item.dataset.themeGalleryItem = entry.id;
        const use = document.createElement("button");
        use.type = "button";
        use.dataset.themeExample = entry.id;
        use.setAttribute("aria-label", `Use ${entry.name} (${entry.mode})`);
        const art = document.createElement("span");
        art.className = "theme-tile-art";
        art.style.backgroundColor = entry.colors.canvas;
        art.style.backgroundImage = appearance.preview(entry);
        const name = document.createElement("span");
        name.textContent = entry.name;
        const description = document.createElement("small");
        description.textContent = `${entry.mode === "dark" ? "Dark" : "Light"} · ${entry.photo ? "Photo" : entry.backdrop ? "Backdrop" : "Palette"}`;
        use.append(art, name, description);
        item.append(use);
        if (!entry.id.startsWith("builtin:")) {
          const remove = document.createElement("button");
          remove.type = "button";
          remove.dataset.themeDelete = entry.id;
          remove.setAttribute("aria-label", `Delete ${entry.name} (${entry.mode}, ${entry.id})`);
          remove.textContent = "Delete";
          item.append(remove);
        }
        return item;
      }
      settings.addEventListener("change", event => {
        const control = event.target;
        if (control.id === "appearance-preference") appearance.setMode(control.value);
        else if (["theme-dark", "theme-light"].includes(control.id)) appearance.choose(control.id.slice(6), control.value);
      });
      settings.addEventListener("click", async event => {
        const control = event.target.closest("#settings-appearance button");
        if (!control) return;
        const action = control.dataset;
        if (action.themeExample) {
          const entry = appearance.theme(action.themeExample);
          appearance.choose(entry.mode, entry.id, true);
        } else if (action.themeDelete || action.themeRemove) {
          const entry = appearance.remove(action.themeDelete || appearance.selected[action.themeRemove]);
          if (entry) announceAction("Deleted " + entry.name + ".");
        } else if (Object.hasOwn(action, "themeSave")) {
          const result = find("#custom-theme-result");
          try {
            const entry = appearance.importTheme(find("#custom-theme-json").value);
            result.textContent = "";
            announceAction("Saved " + entry.name + " for " + entry.mode + " mode.");
          } catch (error) { result.textContent = error.message; }
        } else if (action.themeLoad) {
          find("#custom-theme-json").value = JSON.stringify(appearance.exportTheme(action.themeLoad), null, 2);
          find("#custom-theme-result").textContent = "";
          announceAction("Loaded " + action.themeLoad + " theme JSON.");
        } else if (Object.hasOwn(action, "copyThemeGuide")) {
          const result = find("[data-theme-guide-status]");
          try {
            await navigator.clipboard.writeText(find("[data-theme-guide]").textContent.trim());
            result.textContent = "";
            confirmCopy(control, "Agent guide copied.");
          } catch { result.textContent = "Could not copy the guide. Open Read guide to select the text."; }
        }
      });
      document.addEventListener("tycho:appearance-change", sync);
      return sync;
    }
  JS

  STYLE = <<~'CSS'
    :root[data-theme]:not([data-theme=dracula], [data-theme=nord]) {
      --selected: color-mix(in srgb, var(--theme-accent) 30%, var(--sunken));
      --subtle-border: color-mix(in srgb, var(--border) 70%, var(--panel));
      --danger: var(--theme-danger);
      --error: var(--theme-danger);
    }
    :root[data-theme]:not([data-theme=dracula], [data-theme=nord]) .schedule-pill[data-status] {
      background: var(--theme-status, var(--theme-info)); color: var(--theme-inverse);
    }
    :root[data-theme] .schedule-pill[data-status=paused] { --theme-status: var(--theme-warning); }
    :root[data-theme] .schedule-pill[data-status=stopped] { --theme-status: var(--theme-danger); }
    :root[data-theme] .schedule-pill[data-status=scheduled] { --theme-status: var(--theme-success); }
    #settings-appearance { margin-block: 16px 8px; }
    #settings-appearance h3, #settings-appearance h4 { margin: 0 0 8px; }
    #settings-appearance h4:not(:first-child) { margin-top: 16px; }
    .appearance-guide { padding-block-end: 4px; border-block-end: 1px solid var(--border); }
    .appearance-guide pre { white-space: pre-wrap; font: inherit; }
    .appearance-columns { display: grid; gap: 18px; grid-template-columns: minmax(0, 1fr); }
    @media (min-width: 850px) { .appearance-columns:has(> section + section) { grid-template-columns: minmax(0, 1fr) minmax(0, 1fr); } }
    .appearance-actions, .appearance-picks { display: flex; flex-wrap: wrap; gap: 8px; margin-block: 8px; }
    .appearance-picks > div { flex: 1 1 150px; min-width: 0; }
    #settings-appearance #appearance-preference { max-width: 22rem; }
    .appearance-picks button { width: 100%; }
    @media (max-width: 560px) {
      .appearance-picks { display: grid; grid-template-columns: minmax(0, 1fr); }
    }
    #settings-appearance select, #settings-appearance textarea, #settings-appearance input[type=file] {
      box-sizing: border-box; display: block; max-width: 100%; width: 100%; min-height: 40px; margin-block: 3px 6px; padding: 6px 8px;
      color: var(--ink); background: var(--panel); border: 1px solid var(--border); border-radius: 8px; font: inherit;
    }
    #settings-appearance textarea { resize: vertical; }
    #settings-appearance p[role=status]:empty { display: none; }
    [data-theme-gallery] { display: grid; grid-template-columns: repeat(auto-fill, minmax(min(128px, 100%), 1fr)); gap: 8px; max-height: 340px; overflow: auto; padding: 4px; }
    [data-theme-gallery-item] { display: flex; flex-direction: column; min-width: 0; gap: 4px; }
    [data-theme-example] { display: grid; height: 100%; text-align: start; padding: 6px; gap: 4px; }
    [data-theme-example][aria-pressed=true] { background: var(--selected); border-color: var(--accent); }
    .theme-tile-art { display: block; height: 72px; border-radius: 4px; background-size: cover; background-position: center; }
    #appearance-backdrop { position: fixed; inset: 0; pointer-events: none; overflow: clip; }
    #appearance-backdrop::before, #appearance-backdrop::after { content: ""; position: absolute; inset: 0; }
    #appearance-backdrop::before { background: var(--library-art, var(--theme-art, none)) var(--library-position, var(--theme-position, center)) / cover no-repeat; opacity: var(--library-opacity, var(--theme-opacity, 0)); }
    #appearance-backdrop::after { background: radial-gradient(ellipse, transparent 34%, var(--canvas) 100%); opacity: var(--library-vignette, var(--theme-vignette, 0)); }
    #app { position: relative; }
    @keyframes appearance-drift { to { transform: scale(1.06) translateX(-1%); } }
    @media (prefers-reduced-motion: no-preference) {
      :root[data-backdrop-motion=slow]:not([data-library-backdrop]) #appearance-backdrop::before {
        animation: appearance-drift 28s ease-in-out infinite alternate;
      }
    }
  CSS
end
