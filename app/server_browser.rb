# frozen_string_literal: true

module TnextServerBrowser
  SCRIPT = <<~'JS'
    const peerTokenStore = "hq.remote.serverTokens";

    function reloadHost() {
      const url = new URL(location.href);
      url.searchParams.set("restart", Date.now());
      location.replace(url);
    }

    async function applyHostChange(request, action, instance, waiting) {
      const restart = action === "restart";
      const result = await request(restart ? "/server/restart" : "/update", {
        method: "POST", body: JSON.stringify(restart ? { instance } : {}),
        promptForToken: !restart, redirect: "error"
      });
      if (result?.restarting !== true) throw Error("The host did not confirm the request.");
      waiting?.();
      if ("caches" in window) await caches.keys().then(keys => Promise.all(keys.map(key => caches.delete(key)))).catch(() => {});
      const deadline = performance.now() + 20000;
      while (performance.now() < deadline) {
        await new Promise(resolve => setTimeout(resolve, 500));
        const remaining = Math.floor(deadline - performance.now());
        if (remaining <= 0) break;
        let server;
        try {
          server = (await request("/setup/summary", {
            signal: AbortSignal.timeout(Math.min(remaining, 2000)), promptForToken: !restart
          })).setup?.server;
        } catch (error) {
          if (error.status === 401 || error.status === 403) throw error;
          continue;
        }
        if (server?.instance && server.instance !== instance) {
          reloadHost();
          return;
        }
      }
      throw Error("The host did not reconnect within 20 seconds.");
    }

    function browserPeerTokens() {
      try { return JSON.parse(localStorage.getItem(peerTokenStore)) || {}; }
      catch { return {}; }
    }

    function browserPeerToken(owner) {
      const tokens = browserPeerTokens();
      return typeof tokens[owner] === "string" ? tokens[owner] : "";
    }

    function removeBrowserPeerToken(owner) {
      try {
        const tokens = browserPeerTokens();
        delete tokens[owner];
        if (Object.keys(tokens).length) localStorage.setItem(peerTokenStore, JSON.stringify(tokens));
        else localStorage.removeItem(peerTokenStore);
      } catch {}
    }

    function serverResourceRequest(input, options) {
      const [path, ...query] = input.split("?");
      const parts = path.split("/");
      if (parts[1] === "servers" && /^\/servers\/[a-z0-9][a-z0-9-]{0,79}\//.test(path)) {
        return { path: input, owner: parts[2], options };
      }
      const root = parts[1] === "ui" && parts[2] === "fragments" ? 3 : 1;
      if (!["agents", "projects", "attachments"].includes(parts[root])) return { path: input, options };
      const index = root + 1;
      let body;
      let field;
      let key = parts[index] ? decodeURIComponent(parts[index]) : "";
      if (parts[root] === "agents" && !key && options.method === "POST" && options.body) {
        body = JSON.parse(options.body);
        field = "project_key";
        key = body[field] || "";
      }
      const match = /^([a-z0-9][a-z0-9-]{0,79})\/([^/]+)$/.exec(key);
      if (!match) return { path: input, options };
      const [, owner, resource] = match;
      if (body) options = { ...options, body: JSON.stringify({ ...body, [field]: resource }) };
      else parts[index] = encodeURIComponent(resource);
      const suffix = query.length ? "?" + query.join("?") : "";
      return { path: "/servers/" + owner + parts.join("/") + suffix, owner, options, scoped: true };
    }

    function qualifyServerJSON(data, owner) {
      const qualify = (item, agent) => {
        if (!item || typeof item.key !== "string") return item;
        const next = { ...item, key: owner + "/" + item.key, resource_key: item.key };
        if (agent && item.project_key) next.project_key = owner + "/" + item.project_key;
        return next;
      };
      for (const [field, agent] of [["project", false], ["agent", true]]) {
        if (data[field]) data[field] = qualify(data[field], agent);
        if (Array.isArray(data[field + "s"])) data[field + "s"] = data[field + "s"].map(item => qualify(item, agent));
      }
      for (const field of ["answer_receipt", "answer_rejection"]) {
        const receipt = data[field];
        if (receipt && typeof receipt.agent_key === "string") {
          data[field] = { ...receipt, agent_key: owner + "/" + receipt.agent_key };
        }
      }
      return data;
    }

    function qualifyServerFragment(html, owner, alreadyScoped) {
      const fragment = document.createElement("template");
      fragment.innerHTML = html;
      const allowed = new Set("a abbr article aside b blockquote br button caption circle code datalist dd details dialog div dl dt em fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 header hr i iframe img input label legend li mark nav ol option p path polygon polyline pre rect section select small span strong summary svg table tbody td template textarea th thead time tr ul".split(" "));
      const ownerKey = key => alreadyScoped ? key : owner + "/" + key;
      const ownerFields = ["data-agent", "data-agent-key", "data-project-key", "data-attachment-collection", "data-delegation-change", "data-archive-agent"];
      const mediaPath = /^\/(?:attachments\/[^/]+\/blob|projects\/[^/]+\/workspace\/image)(?:\?|$)/;
      const directMediaPath = new RegExp("^/servers/" + owner + "/attachments/[a-zA-Z0-9_-]+/blob$");
      const attributes = /^(data-[a-z0-9-]+|aria-[a-z0-9-]+|id|class|title|datetime|role|type|name|value|disabled|required|multiple|accept|novalidate|checked|selected|open|hidden|tabindex|for|list|placeholder|autocomplete|rows|maxlength|min|max|step|wrap|alt|width|height|viewbox|d|x|y|cx|cy|r|rx|fill|stroke|stroke-width|stroke-linecap|stroke-linejoin|points|rel|target|colspan|rowspan|autofocus)$/i;

      function sanitize(tree) {
        for (const control of tree.querySelectorAll("[data-local-schedule-control], details[data-refresh-key='schedule-actions'], [data-schedule-command]")) {
          control.remove();
        }
        for (const node of tree.querySelectorAll("*")) {
          if (!allowed.has(node.localName)) { node.remove(); continue; }
          const iframe = node.localName === "iframe" && node.getAttribute("sandbox") === "allow-popups allow-scripts";
          if (node.localName === "iframe" && !iframe) { node.remove(); continue; }
          for (const attr of [...node.attributes]) {
            const name = attr.name.toLowerCase();
            const value = attr.value;
            if (name === "data-attachment-image") {
              if (directMediaPath.test(value)) continue;
              if (!mediaPath.test(value)) node.removeAttribute(name);
              else if (!alreadyScoped) node.setAttribute(name, "/servers/" + owner + value);
            } else if ((ownerFields.includes(name) || (name === "data-key" && node.hasAttribute("data-inquiry-surface"))) && value) {
              node.setAttribute(name, ownerKey(value));
            } else if (name === "value" && node.matches('input[name="selected_delegate"]')) {
              node.setAttribute(name, ownerKey(value));
            } else if (name === "href" && node.localName === "a") {
              const route = /^(#(?:agent|project)\/)([^/?]+)(.*)$/.exec(value);
              if (route) {
                const [suffix, query] = route[3].split("?", 2);
                if (suffix === "/loop") { node.remove(); continue; }
                const params = new URLSearchParams(query);
                for (const field of ["back_to", "return_to"]) {
                  const target = /^#?agent\/(.+)$/.exec(params.get(field) || "");
                  if (target) params.set(field, "agent/" + encodeURIComponent(ownerKey(decodeURIComponent(target[1]))));
                }
                node.setAttribute(name, route[1] + encodeURIComponent(ownerKey(decodeURIComponent(route[2]))) +
                  suffix + (params.size ? "?" + params : ""));
              } else if (/^https?:\/\//i.test(value)) {
                node.setAttribute("rel", "noopener noreferrer");
              } else if (!/^#note-[\w-]+$/.test(value)) node.removeAttribute(name);
            } else if (iframe && ["sandbox", "srcdoc", "referrerpolicy"].includes(name)) {
              continue;
            } else if (name === "popover" && value === "manual" && node.hasAttribute("data-edge-flyout")) {
              continue;
            } else if (node.localName === "form" && name === "method" && value === "dialog") {
              continue;
            } else if (!attributes.test(name)) node.removeAttribute(name);
          }
          if (node.localName === "template") sanitize(node.content);
        }
      }
      sanitize(fragment.content);
      return fragment.innerHTML;
    }

  JS

  SETTINGS = <<~'JS'
    function mountConnectedServers(request, confirmHostChange) {
      const settings = document.getElementById("settings-view");
      let saving = false;
      let lastList;
      let reading = false;
      const section = () => settings.querySelector("#settings-servers");
      const say = (view, message) => { if (view?.isConnected) view.querySelector("[data-server-feedback]").textContent = message; };
      const post = (path, body = {}, method = "POST") => request(path, { method, body: JSON.stringify(body) });
      const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
      const isEditing = view => view.querySelector("form[data-server-form]:not([hidden]), details[open], dialog[open]");

      async function loadList(view, force = false) {
        if (!view?.isConnected || reading) return;
        if (isEditing(view) || (!force && (saving || document.hidden))) return;
        reading = true;
        try {
          const html = await request("/ui/fragments/servers", { accept: "text/html" });
          if (!view.isConnected || isEditing(view) || (saving && !force)) return;
          const list = view.querySelector("[data-server-list]");
          if (html !== lastList || !list.hasAttribute("data-refreshed")) {
            refreshMarkup(list, html);
            list.setAttribute("data-refreshed", "");
            lastList = html;
          }
        } finally { reading = false; }
      }

      function closeForms(view) {
        for (const form of view.querySelectorAll("[data-server-form]:not([hidden])")) {
          form.reset();
          form.hidden = true;
        }
      }

      function confirmAction(view, title, message, label) {
        const dialog = view.querySelector("[data-server-confirm]");
        dialog.querySelector("h3").textContent = title;
        dialog.querySelector("p").textContent = message;
        dialog.querySelector("[data-server-confirm-action]").textContent = label;
        dialog.returnValue = "cancel";
        return new Promise(resolve => {
          dialog.addEventListener("close", () => resolve(dialog.returnValue === "confirm"), { once: true });
          dialog.showModal();
        });
      }

      async function waitForPeer(path, owner, instance) {
        let interrupted = false;
        for (let index = 0; index < 36; index++) {
          await delay(650);
          await post(path + "/resources/refresh");
          await delay(300);
          const { servers } = await request("/servers");
          const peer = servers.find(server => server.key === owner);
          if (!peer) throw Error("The peer was removed.");
          if (peer.status === "token_required") throw Error("The peer requires a valid remote token.");
          if (peer.status !== "online") interrupted = true;
          if (peer.status === "online" && (peer.instance ? peer.instance !== instance : interrupted)) return;
        }
        throw Error("The peer did not reconnect.");
      }

      async function updateServer(view, row, key, path, name) {
        const host = key === "local";
        const target = host ? "this host" : name;
        if (!await confirmAction(view, "Update " + target + "?", "The connection will pause while the server starts again.", "Update Tycho")) return;
        say(view, "Updating " + target + "…");
        const instance = row.dataset.instance;
        if (host) {
          await applyHostChange(request, "update", instance);
        } else {
          await post(path + "/update");
          await waitForPeer(path, key, instance);
          say(view, "");
          announceAction(name + " updated and reconnected.");
        }
      }

      settings.addEventListener("click", async event => {
        const button = event.target.closest("[data-server-action]");
        const view = section();
        if (!button || !view || saving) return;
        const action = button.dataset.serverAction;
        const menu = button.closest("details");
        const row = button.closest("[data-server-row]");
        const key = row?.dataset.serverRow;
        const path = "/servers/" + encodeURIComponent(key || "");
        const name = row?.querySelector(".server-row-info > strong").textContent || "";
        if (menu) {
          menu.open = false;
          menu.querySelector("summary").focus({ preventScroll: true });
        }
        if (action === "cancel-form") {
          closeForms(view);
          (row || view).querySelector("[data-server-menu] summary")?.focus();
          return;
        }
        if (["add", "identity", "token"].includes(action)) {
          closeForms(view);
          say(view, "");
          const form = (row || view).querySelector(`[data-server-form="${action}"]`);
          if (action === "token" && browserPeerToken(key) && !form.querySelector("[data-server-action='promote']")) {
            const promote = document.createElement("button");
            promote.type = "button";
            promote.dataset.serverAction = "promote";
            promote.textContent = "Move saved browser token";
            form.querySelector(".server-form-actions").append(promote);
          }
          form.hidden = false;
          form.querySelector("input").focus();
          return;
        }
        if (action === "restart") {
          confirmHostChange(action, row.dataset.instance);
          return;
        }
        saving = true;
        say(view, "");
        try {
          if (action === "copy") {
            await navigator.clipboard.writeText(button.dataset.serverUrl);
            confirmCopy(button, "URL copied.");
          } else if (action === "refresh-all" || action === "refresh") {
            if (action === "refresh-all") await post("/servers/resources/refresh", { tokens: browserPeerTokens() });
            else await post(path + "/resources/refresh");
            announceAction("Refresh requested.");
          } else if (action === "remove" || action === "forget") {
            const label = action === "remove" ? "Remove server" : "Forget cached data";
            const message = action === "remove"
              ? "This removes the connection and its saved token from this host."
              : "This clears the saved catalog for " + name + ".";
            if (!await confirmAction(view, label + "?", message, label)) return;
            await request(path + (action === "forget" ? "/resources" : ""), { method: "DELETE" });
            if (action === "remove") removeBrowserPeerToken(key);
            announceAction(action === "remove" ? "Server removed." : "Cached data cleared.");
          } else if (action === "promote") {
            await post(path + "/credentials", { token: browserPeerToken(key) });
            removeBrowserPeerToken(key);
            closeForms(view);
            announceAction("Token saved on the host.");
          } else if (action === "update") await updateServer(view, row, key, path, name);
          await loadList(view, action !== "copy");
        } catch (error) { say(view, (action === "update" ? "Update failed. " : "") + error.message); }
        finally { saving = false; }
      });

      settings.addEventListener("submit", async event => {
        const form = event.target.closest("[data-server-form]");
        if (!form) return;
        event.preventDefault();
        if (saving) return;
        const view = section();
        const key = form.closest("[data-server-row]")?.dataset.serverRow;
        const path = "/servers/" + encodeURIComponent(key || "");
        const action = form.dataset.serverForm;
        const submit = form.querySelector("button[type=submit]");
        saving = submit.disabled = true;
        say(view, action === "identity" ? "Saving identity…" : "Checking server…");
        try {
          const values = Object.fromEntries(new FormData(form));
          if (action === "add") await post("/servers", values);
          else if (action === "identity") await post(path, values, "PATCH");
          else {
            await post(path + "/credentials", values);
            removeBrowserPeerToken(key);
          }
          closeForms(view);
          await loadList(view, true);
          say(view, "");
          announceAction(action === "add" ? "Server added." : action === "token" ? "Token saved on the host." : "Identity saved.");
        } catch (error) { say(view, error.message); }
        finally { saving = submit.disabled = false; }
      });

      setInterval(() => { void loadList(section()).catch(() => {}); }, 1200);
    }
  JS
end
