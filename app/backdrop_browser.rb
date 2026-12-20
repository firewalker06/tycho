# frozen_string_literal: true

module TnextBackdropBrowser
  def self.controls
    ranges = [["intensity", "Image strength", 1, 0.05], ["fade", "Vignette", 1, 0.05],
              ["x", "Horizontal focal position", 100, 1], ["y", "Vertical focal position", 100, 1]].map do |row|
      key, label, max, step = row
      %(<label class="backdrop-setting"><span>#{label} <output data-backdrop-value="#{key}"></output></span><input type="range" min="0" max="#{max}" step="#{step}" data-backdrop-setting="#{key}" aria-label="#{label}"></label>)
    end.join
    <<~HTML
      <section aria-labelledby="theme-image-heading" id="theme-images">
        <h4 id="theme-image-heading">Image backdrop</h4>
        <p>Server library. Selection applies to this browser and color mode.</p>
        <p data-theme-photo-status role="status"></p>
        <div class="appearance-actions" data-photo-actions hidden>
          <button type="button" data-backdrop-action="saved">Use saved image</button>
          <button type="button" data-backdrop-action="photo">Use theme photo</button>
        </div>
        <label for="theme-image-library">Library image</label>
        <select id="theme-image-library"><option value="">None</option></select>
        <label for="theme-image-file">Upload image</label>
        <input type="file" id="theme-image-file" accept="image/png,image/jpeg,image/webp" aria-describedby="theme-image-status">
        <div data-local-backdrop hidden>
          <p>This image is only in this browser. Upload it to share it with this server.</p>
          <button type="button" data-backdrop-action="migrate">Upload local image</button>
        </div>
        <div class="theme-image-preview" hidden><img alt=""></div>
        <p data-backdrop-description></p>
        <details><summary>Image options</summary>
          #{ranges}
          <p>Vignette fades image edges into the theme background.</p>
          <div class="appearance-actions">
            <button type="button" data-backdrop-action="clear">Clear selection</button>
            <button type="button" data-backdrop-action="download">Download saved image</button>
            <button type="button" data-backdrop-action="refresh">Refresh library</button>
            <button type="button" data-backdrop-action="delete">Delete from server</button>
          </div>
          <p>PNG, JPEG or WebP, up to 5 MiB, 4096 pixels per side and 12 megapixels. Browser uploads are saved as PNG, up to 2560 pixels per side. The shared library holds up to 20 images.</p>
        </details>
        <p id="theme-image-status" role="status"></p>
      </section>
    HTML
  end

  STYLE = <<~'CSS'
    .theme-image-preview { margin-block: 8px; }
    .theme-image-preview img { display: block; width: 100%; height: clamp(120px, 22vw, 210px); object-fit: cover; border-radius: 8px; }
    .backdrop-setting { display: flex; flex-direction: column; margin-block: 8px; }
    .backdrop-setting output { color: var(--muted); }
    .backdrop-setting input { max-width: 300px; width: 100%; accent-color: var(--theme-accent, var(--accent)); }
  CSS

  SCRIPT = <<~'JS'
    function mountBackdropSettings(settings, request) {
      const appearance = TnextAppearance;
      const adjustments = appearance.settingsDefaults;
      const root = document.documentElement;
      const endpoint = "/appearance/images";
      const maxSize = 5 * 1024 * 1024;
      const formats = ["image/png", "image/jpeg", "image/webp"];
      const validId = id => typeof id === "string" && /^[a-z][a-z0-9-]{0,39}$/.test(id);
      const find = selector => settings.querySelector("#theme-images " + selector);
      const records = {};
      const previews = {};
      const busy = new Set();
      let database;
      let library = [];
      let loaded = false;
      let connected = false;
      let denied = false;
      let serverError = "";
      let actionError = "";
      let actionStatus = "";
      let refreshing;
      let pendingRefresh = false;
      let lastRefresh = 0;

      function openStorage() {
        if (database) return database;
        const error = () => new Error("Image storage is unavailable. Allow site storage and retry.");
        database = new Promise((resolve, reject) => {
          const open = indexedDB.open("tycho-backdrop-images", 1);
          open.onupgradeneeded = () => open.result.createObjectStore("backdrops", { keyPath: "mode" });
          open.onerror = open.onblocked = () => reject(error());
          open.onsuccess = () => {
            open.result.onversionchange = () => { open.result.close(); database = null; };
            resolve(open.result);
          };
        }).catch(() => { database = null; throw error(); });
        return database;
      }
      async function transaction(mode, change) {
        const db = await openStorage();
        return new Promise((resolve, reject) => {
          const tx = db.transaction("backdrops", change ? "readwrite" : "readonly");
          const store = tx.objectStore("backdrops");
          const read = mode ? store.get(mode) : store.getAll();
          let result;
          read.onsuccess = () => {
            result = read.result;
            if (!change) return;
            result = change(result);
            if (result === null) store.delete(mode);
            else if (result) store.put(result);
          };
          tx.oncomplete = () => resolve(result);
          tx.onabort = tx.onerror = () => reject(new Error("Could not access saved images. Site storage may be full or blocked."));
        });
      }
      function announce() {
        try { localStorage.setItem("hq.remote.backdrops.changed", crypto.randomUUID()); } catch {}
      }
      function isPermissionError(error) { return error.status === 401 || error.status === 403; }
      function imageRequest(path, options = {}) { return request(path, { promptForToken: false, ...options }); }
      const bytesFor = id => imageRequest(endpoint + "/" + id + "/blob", { accept: "image/*" });

      async function normalize(file) {
        if (!(file instanceof Blob) || !formats.includes(file.type)) throw new Error("Choose a PNG, JPEG or WebP raster image.");
        if (!file.size || file.size > maxSize) throw new Error("Choose an image no larger than 5 MiB.");
        const bytes = new DataView(await file.arrayBuffer());
        const [width, height] = dimensions(bytes, file.type);
        checkDimensions(width, height);
        let bitmap;
        try { bitmap = await createImageBitmap(file); }
        catch { throw new Error("The image could not be decoded. Choose a different file."); }
        try {
          checkDimensions(bitmap.width, bitmap.height);
          const scale = Math.min(1, 2560 / Math.max(bitmap.width, bitmap.height));
          const canvas = document.createElement("canvas");
          canvas.width = Math.max(1, Math.round(bitmap.width * scale));
          canvas.height = Math.max(1, Math.round(bitmap.height * scale));
          canvas.getContext("2d").drawImage(bitmap, 0, 0, canvas.width, canvas.height);
          const png = await new Promise(resolve => canvas.toBlob(resolve, "image/png"));
          if (!png || png.size > maxSize) throw new Error("The saved raster is too large. Choose a smaller image.");
          return png;
        } finally { bitmap.close(); }
      }
      function checkDimensions(width, height) {
        if (!width || !height || width > 4096 || height > 4096 || width * height > 12000000) {
          throw new Error("Image dimensions must be at most 4096 pixels per side and 12 megapixels.");
        }
      }
      function dimensions(view, type) {
        const u8 = i => view.getUint8(i);
        const u16 = (i, little = false) => view.getUint16(i, little);
        const u32 = i => view.getUint32(i);
        const length = view.byteLength;
        if (type === "image/png" && length >= 24 && u32(0) === 0x89504e47 && u32(4) === 0x0d0a1a0a && u32(12) === 0x49484452) {
          return [u32(16), u32(20)];
        }
        if (type === "image/webp" && length >= 30 && u32(0) === 0x52494646 && u32(8) === 0x57454250) {
          const chunk = u32(12);
          if (chunk === 0x56503858) return [1 + u16(24, true) + 65536 * u8(26), 1 + u16(27, true) + 65536 * u8(29)];
          if (chunk === 0x56503820 && u8(23) === 0x9d && u16(24) === 0x012a) return [u16(26, true) & 0x3fff, u16(28, true) & 0x3fff];
          if (chunk === 0x5650384c && u8(20) === 0x2f) return [1 + (u16(21, true) & 0x3fff), 1 + ((u16(22, true) >> 6) | ((u8(24) & 15) << 10))];
        }
        if (type === "image/jpeg" && length >= 4 && u16(0) === 0xffd8) {
          let cursor = 2;
          while (cursor + 4 <= length && u8(cursor++) === 0xff) {
            while (cursor < length && u8(cursor) === 0xff) ++cursor;
            if (cursor + 3 > length) break;
            const marker = u8(cursor++);
            if (marker === 0xda || marker === 0xd9) break;
            if (marker === 1 || (marker >= 0xd0 && marker <= 0xd7)) continue;
            const size = u16(cursor);
            if (size < 2 || cursor + size > length) break;
            const frames = [0xc0, 0xc1, 0xc2, 0xc3, 0xc5, 0xc6, 0xc7, 0xc9, 0xca, 0xcb, 0xcd, 0xce, 0xcf];
            if (frames.includes(marker) && size >= 7) return [u16(cursor + 5), u16(cursor + 3)];
            cursor += size;
          }
        }
        throw new Error("This file is not a supported PNG, JPEG or WebP image.");
      }
      async function validatedBlob(blob) {
        if (!(blob instanceof Blob) || !formats.includes(blob.type) || !blob.size || blob.size > maxSize) {
          throw new Error("Saved image is missing or damaged. Choose another image or clear the selection.");
        }
        const bytes = new DataView(await blob.arrayBuffer());
        checkDimensions(...dimensions(bytes, blob.type));
        const image = await createImageBitmap(blob);
        try { checkDimensions(image.width, image.height); } finally { image.close(); }
        return blob;
      }
      async function verifyMetadata(blob, metadata) {
        if (blob.type !== "image/png" || blob.size !== metadata.bytes) throw new Error("Image library changed. Refresh and try again.");
        if (globalThis.crypto?.subtle) {
          const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", await blob.arrayBuffer()));
          const version = Array.from(hash, byte => byte.toString(16).padStart(2, "0")).join("");
          if (version !== metadata.version) throw new Error("Image library changed. Refresh and try again.");
        }
        return validatedBlob(blob);
      }

      function setPreview(mode, record) {
        const old = previews[mode];
        if (old?.url) URL.revokeObjectURL(old.url);
        delete previews[mode];
        if (!record?.blob) return;
        previews[mode] = { assetId: record.assetId, size: record.blob.size, url: URL.createObjectURL(record.blob) };
      }
      async function loadRecords() {
        const saved = await transaction();
        for (const mode of ["dark", "light"]) {
          const record = saved.find(item => item.mode === mode);
          const keep = record?.blob && previews[mode]?.assetId === record.assetId && previews[mode]?.size === record.blob.size;
          records[mode] = record;
          if (keep) continue;
          try {
            if (record?.blob) await validatedBlob(record.blob);
            setPreview(mode, record);
          } catch { setPreview(mode, null); }
        }
      }
      function withoutImage(record) {
        return { ...record, blob: undefined, serverVersion: "" };
      }
      async function reconcile(record) {
        if (!record?.serverId || busy.has(record.mode)) return;
        const current = library.find(item => item.id === record.serverId);
        if (current?.version === record.serverVersion && record.blob && previews[record.mode]) {
          if (record.name !== current.name) await replace(current, record, record.blob);
          return;
        }
        const same = live => live?.assetId === record.assetId && live?.serverId === record.serverId;
        if (record.blob) {
          await transaction(record.mode, live => same(live) ? withoutImage(live) : undefined);
          if (records[record.mode]?.assetId === record.assetId) {
            records[record.mode] = withoutImage(record);
            setPreview(record.mode, null);
          }
        }
        if (!current) return;
        try {
          const blob = await verifyMetadata(await bytesFor(current.id), current);
          await replace(current, record, blob);
        } catch (error) {
          if (isPermissionError(error)) throw error;
          serverError = "A saved server image could not be loaded. Refresh the library to retry.";
        }

        function replace(entry, before, blob) {
          return transaction(before.mode, live => same(live) ? selection(live, before.mode, entry, blob) : undefined);
        }
      }
      function imageSettings(record) {
        const valid = Object.keys(adjustments).filter(key => {
          const value = record?.[key];
          return Number.isFinite(value) && value >= 0 && value <= (key === "x" || key === "y" ? 100 : 1);
        });
        return { ...adjustments, ...Object.fromEntries(valid.map(key => [key, record[key]])) };
      }
      function selection(before, mode, entry, blob) {
        return { ...imageSettings(before), mode, assetId: entry.version, serverId: entry.id, serverVersion: entry.version,
          name: entry.name, width: entry.width, height: entry.height, blob };
      }

      function refresh() {
        if (!connected) return Promise.resolve();
        if (refreshing) { pendingRefresh = true; return refreshing; }
        refreshing = (async () => {
          try {
            await loadRecords();
            const result = await imageRequest(endpoint);
            if (!Array.isArray(result.images) || result.images.length > 20 || !result.images.every(item =>
              item && validId(item.id) && typeof item.name === "string" && /^[a-f0-9]{64}$/.test(item.version))) {
              throw new Error("Invalid image library response.");
            }
            library = result.images;
            serverError = "";
            denied = false;
            await reconcile(records.dark);
            await reconcile(records.light);
            await loadRecords();
          } catch (error) {
            if (isPermissionError(error)) {
              denied = true;
              library = [];
              serverError = "Authentication required. Reconnect to load server images.";
            } else {
              serverError = !loaded && !database ? error.message : "Server images unavailable. Retry when connected.";
            }
          } finally {
            loaded = true;
            lastRefresh = Date.now();
            sync();
          }
        })().finally(() => {
          refreshing = null;
          if (pendingRefresh) { pendingRefresh = false; void refresh(); }
        });
        return refreshing;
      }
      function view() {
        const mode = appearance.mode();
        const record = records[mode];
        const url = record?.serverId && (denied || !connected) ? undefined : previews[mode]?.url;
        const image = record ? { ...record, ...imageSettings(record), url } : null;
        const photo = appearance.photo();
        const themePhoto = photo && (!photo.overridden || !url) ? photo : null;
        return { mode, image, photo, themePhoto, active: themePhoto || image };
      }
      function sync() {
        const { mode, image, photo, themePhoto, active } = view();
        const use = image?.url && !themePhoto;
        root.toggleAttribute("data-library-backdrop", Boolean(use));
        root.dataset.imageBackdrop = themePhoto ? "theme" : use ? "ready" : loaded ? "none" : "loading";
        const properties = {
          "--library-art": use ? `url("${image.url}")` : "",
          "--library-opacity": use ? image.intensity : "",
          "--library-position": use ? `${image.x}% ${image.y}%` : "",
          "--library-vignette": use ? image.fade : ""
        };
        for (const [key, value] of Object.entries(properties)) {
          if (value === "") root.style.removeProperty(key);
          else root.style.setProperty(key, value);
        }

        const select = find("#theme-image-library");
        if (!select) return;
        const running = busy.has(mode);
        const options = [{ id: "", name: "None" }, ...(image && !image.serverId ? [{ id: "local", name: "Browser-only image" }] : []), ...library];
        if (image?.serverId && !options.some(item => item.id === image.serverId)) options.push({
          id: image.serverId, name: denied ? "Saved server image" : image.url ? image.name : "Missing server image"
        });
        const signature = JSON.stringify(options.map(item => [item.id, item.name]));
        if (select.dataset.options !== signature) {
          select.replaceChildren(...options.map(item => new Option(item.name, item.id)));
          select.dataset.options = signature;
        }
        select.value = image ? image.serverId || "local" : "";
        select.disabled = running || !loaded || denied;
        find("#theme-image-file").disabled = running || !loaded || denied;
        find("[data-local-backdrop]").hidden = !image || Boolean(image.serverId);
        find("[data-photo-actions]").hidden = !photo;
        find("[data-theme-photo-status]").textContent = photo ? themePhoto ? `${photo.name} photo is active. Saved library images are kept.` : "Your saved image is active. The theme photo is available." : "";
        const preview = find(".theme-image-preview");
        preview.hidden = !active?.url;
        const thumb = preview.querySelector("img");
        if (active?.url) {
          if (thumb.getAttribute("src") !== active.url) thumb.src = active.url;
          thumb.alt = `Original ${active.name} image preview`;
          thumb.style.objectPosition = `${active.x}% ${active.y}%`;
        } else thumb.removeAttribute("src");
        const allow = { saved: image?.url && themePhoto, photo: photo?.overridden, clear: image,
          refresh: true, download: image?.url, delete: image?.serverId && !denied, migrate: image?.url && !image.serverId && !denied };
        for (const [action, enabled] of Object.entries(allow)) find(`[data-backdrop-action="${action}"]`).disabled = running || !enabled;
        for (const key of Object.keys(adjustments)) {
          const slider = find(`[data-backdrop-setting="${key}"]`);
          slider.value = active?.[key] ?? adjustments[key];
          slider.disabled = !active?.url;
          showValue(slider);
        }
        find("[data-backdrop-description]").textContent = themePhoto ? `Showing bundled ${themePhoto.name} photo.` :
          image ? `${mode === "dark" ? "Dark" : "Light"}: ${image.name} · ${image.width} × ${image.height}` : `No image for ${mode} mode.`;
        find("#theme-image-status").textContent = actionError || serverError || (running ? "Saving " + mode + " image…" :
          !loaded ? "Loading images…" : actionStatus || (image?.url ? image.serverId ? `Selected for ${mode} mode.` : "Browser-only image." :
            image ? "Saved image is missing or damaged. Choose another image or clear the selection." : ""));
      }
      function showValue(slider) {
        const key = slider.dataset.backdropSetting;
        const format = Math.round(Number(slider.value) * (key === "x" || key === "y" ? 1 : 100)) + "%";
        find(`[data-backdrop-value="${key}"]`).textContent = format;
        if (key === "fade") slider.setAttribute("aria-valuetext", format + " vignette");
      }
      async function upload(file, name, mode, previous) {
        const png = await normalize(file);
        const bytes = new Uint8Array(await png.arrayBuffer());
        let binary = "";
        for (let offset = 0; offset < bytes.length; offset += 8192) binary += String.fromCharCode(...bytes.subarray(offset, offset + 8192));
        const id = "image-" + crypto.randomUUID().replaceAll("-", "");
        const { image } = await imageRequest(endpoint + "/" + id, { method: "PUT", body: JSON.stringify({ name, data: btoa(binary) }) });
        const blob = await verifyMetadata(await bytesFor(image.id), image);
        await transaction(mode, record => previous && record?.assetId !== previous.assetId ? undefined : selection(record, mode, image, blob));
      }
      async function mutate(action, activate = false) {
        const mode = appearance.mode();
        if (busy.has(mode)) return;
        const previousPhoto = appearance.photo(mode)?.id;
        busy.add(mode);
        actionError = "";
        actionStatus = "";
        sync();
        try {
          await action(mode);
          await loadRecords();
          if (activate && previews[mode]?.url) appearance.preferImage(mode, previousPhoto);
          announce();
        } catch (error) {
          if (isPermissionError(error)) { denied = true; library = []; }
          actionError = isPermissionError(error) ? "Permission denied. Reconnect to manage server images." : error.message;
        } finally {
          busy.delete(mode);
          sync();
        }
      }
      settings.addEventListener("input", event => {
        const slider = event.target;
        if (!slider.matches("[data-backdrop-setting]")) return;
        showValue(slider);
        const { themePhoto, image } = view();
        const key = slider.dataset.backdropSetting;
        const value = Number(slider.value);
        const properties = { intensity: "opacity", fade: "vignette", x: "position", y: "position" };
        const active = themePhoto || image;
        if (!active?.url) return;
        const live = key === "x" ? `${value}% ${active.y}%` : key === "y" ? `${active.x}% ${value}%` : value;
        root.style.setProperty(`--${themePhoto ? "theme" : "library"}-${properties[key]}`, live);
        if (key === "x" || key === "y") find(".theme-image-preview img").style.objectPosition = live;
      });
      settings.addEventListener("change", event => {
        const control = event.target;
        if (control.id === "theme-image-file" && control.files.length) {
          const file = control.files[0];
          control.value = "";
          void mutate(async mode => {
            await upload(file, file.name.slice(0, 120), mode);
            actionStatus = "Image uploaded.";
          }, true).then(refresh);
        } else if (control.id === "theme-image-library") {
          const id = control.value;
          if (id === "local") return;
          void mutate(async mode => {
            if (!id) { await transaction(mode, () => null); return; }
            const image = library.find(item => item.id === id);
            if (!image) throw new Error("Image is no longer available. Refresh the library.");
            const blob = await verifyMetadata(await bytesFor(id), image);
            await transaction(mode, previous => selection(previous, mode, image, blob));
          }, Boolean(id));
        } else if (control.matches("[data-backdrop-setting]")) {
          const { mode, themePhoto } = view();
          const key = control.dataset.backdropSetting;
          const value = Number(control.value);
          if (themePhoto) appearance.adjustPhoto(mode, key, value);
          else void transaction(mode, current => current ? { ...current, [key]: value } : undefined)
            .then(updated => { if (updated) records[mode] = updated; announce(); sync(); })
            .catch(error => { actionError = error.message; sync(); });
        }
      });
      settings.addEventListener("click", event => {
        const action = event.target.closest("[data-backdrop-action]")?.dataset.backdropAction;
        if (!action) return;
        const { mode, photo, image } = view();
        if (action === "photo") appearance.preferPhoto(mode);
        else if (action === "saved") appearance.preferImage(mode, photo?.id);
        else if (action === "refresh") {
          actionError = actionStatus = "";
          void refresh();
        } else if (action === "clear") {
          void mutate(target => transaction(target, () => null));
        } else if (action === "download" && image?.url) {
          const link = document.createElement("a");
          const extension = { "image/webp": "webp", "image/jpeg": "jpg", "image/png": "png" }[image.blob.type];
          link.href = image.url;
          link.download = image.name.replace(/\.(?:png|webp|jpe?g)$/i, "") + "." + extension;
          link.click();
        } else if (action === "migrate" && image?.url && !image.serverId) {
          void mutate(async target => {
            await upload(image.blob, image.name, target, image);
            actionStatus = "Local image uploaded to the server.";
          }, true).then(refresh);
        } else if (action === "delete" && validId(image?.serverId) && confirm(`Delete ${image.name} from this server for all users?`)) {
          void mutate(async () => {
            await imageRequest(endpoint + "/" + image.serverId, { method: "DELETE" });
            actionStatus = "Image deleted from server.";
          }).then(refresh);
        }
      });

      document.addEventListener("tycho:appearance-change", () => { actionError = actionStatus = ""; sync(); });
      addEventListener("storage", event => { if (event.key === "hq.remote.backdrops.changed" || event.key === null) void refresh(); });
      const refreshVisible = () => { if (!document.hidden && Date.now() - lastRefresh > 1000) void refresh(); };
      addEventListener("focus", refreshVisible);
      document.addEventListener("visibilitychange", refreshVisible);
      setInterval(refreshVisible, 30000);
      return {
        show(authenticated) {
          const resumed = authenticated && !connected;
          if (authenticated) connected = true;
          sync();
          if (resumed || !loaded || Date.now() - lastRefresh > 1000) void refresh();
        },
        hide() {
          connected = false;
          denied = true;
          sync();
        }
      };
    }
  JS
end
