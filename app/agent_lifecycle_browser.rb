# frozen_string_literal: true

module TnextAgentLifecycleBrowser
  SCRIPT = <<~'JS'
    function mountAgentLifecycle({ request, agentChanged, invalidateArchive, refreshAgent, title, subtitle }) {
      const byId = id => document.getElementById(id);
      const view = byId("agent-lifecycle-view");
      const fragment = view.querySelector("[data-lifecycle-fragment]");
      const modelTemplate = byId("agent-lifecycle-model-template");
      const cloneGuidance = byId("agent-lifecycle-clone-guidance");
      const status = view.querySelector("[data-lifecycle-status]");
      const catalog = byId("catalog");
      const menu = byId("agent-catalog-actions");
      const selectionToggle = byId("agent-select-toggle");
      const selectionLabel = byId("agent-selection");
      const result = byId("agent-bulk-result");
      const dialog = byId("agent-archive-confirmation");
      const confirmation = dialog.querySelector("form");
      const delegateDialog = byId("agent-delegation-confirmation");
      let disconnectIntent;
      const selection = new Set();
      const saving = new Set();
      const segment = encodeURIComponent;
      const write = (path, body, method = "POST") => request(path, { method, body: JSON.stringify(body) });
      let current = "";
      let fragmentRequest = 0;
      let guardTimer;
      let lastFragment = "";
      let catalogRequest = 0;
      let modelProfile;
      let selecting = false;
      let prepared;
      let pendingPreview = false;

      function readRoute(ready) {
        const match = ready && location.hash.match(routePattern);
        view.hidden = !match;
        const next = match ? location.hash : "";
        if (next === current) {
          if (match) title.textContent = fragment.querySelector("[data-lifecycle-guard]") ? "Agent is running" : labels[match[2]];
          return Boolean(match);
        }
        clearTimeout(guardTimer);
        ++fragmentRequest;
        current = next;
        if (dialog.open) dialog.close();
        if (!match) return false;

        fragment.replaceChildren();
        lastFragment = "";
        title.textContent = labels[match[2]];
        subtitle.textContent = "";
        status.textContent = "Loading agent…";
        void readFragment(match);
        return true;
      }

      async function readFragment(match) {
        const [hash, key, action] = match;
        const sequence = ++fragmentRequest;
        try {
          const html = await request("/ui/fragments/agents/" + key + "/" + action, { accept: "text/html" });
          if (sequence !== fragmentRequest || hash !== location.hash) return;
          if (html !== lastFragment) {
            fragment.innerHTML = html;
            lastFragment = html;
            const form = fragment.querySelector("[data-agent-settings]");
            if (form) {
              // Older peers serve forms without the model chooser.
              if (!form.querySelector("[data-lifecycle-model-choices]")) {
                form.elements.model.closest("label").after(modelTemplate.content.cloneNode(true));
              }
              if (action === "clone") {
                const legacyGuidance = form.querySelector(":scope > p:not([data-clone-guidance]):has(+ [data-lifecycle-error])");
                legacyGuidance?.replaceWith(cloneGuidance.content.cloneNode(true));
              }
              void loadModelCatalog(form);
            }
          }
          const guarded = fragment.querySelector("[data-lifecycle-guard]");
          title.textContent = guarded ? "Agent is running" : labels[action];
          status.textContent = "";
          if (guarded) guardTimer = setTimeout(() => void readFragment(match), 600);
        } catch (error) {
          if (sequence === fragmentRequest && hash === location.hash) status.textContent = error.message;
        }
      }

      const routePattern = /^#agent\/([^/]+)\/(edit|clone|archive)$/;
      const labels = { edit: "Edit agent", clone: "Clone agent", archive: "Archive agent" };
      const inputs = () => [...catalog.querySelectorAll("[data-agent-select]")];
      const visibleInputs = () => inputs().filter(input => !input.disabled && !input.closest("details:not([open])") && input.getClientRects().length);
      const bulkTrigger = () => visibleInputs()[0] || selectionToggle;

      function syncDisclosure(tree) {
        const toggle = tree.querySelector(":scope > summary");
        toggle.setAttribute("aria-expanded", String(tree.open));
        toggle.setAttribute("aria-label", (tree.open ? "Hide " : "Show ") + toggle.dataset.label);
      }

      catalog.addEventListener("toggle", event => {
        if (event.target.matches(".catalog-delegates")) syncDisclosure(event.target);
      }, true);

      function syncSelection() {
        catalog.querySelectorAll(".catalog-delegates[open]").forEach(syncDisclosure);
        for (const input of inputs()) {
          input.checked = selection.has(input.value);
        }
        catalog.toggleAttribute("data-selecting", selecting);
        selectionToggle.setAttribute("aria-pressed", String(selecting));
        menu.hidden = !selecting;
        menu.querySelector('[data-lifecycle="preview"]').disabled = selection.size === 0 || pendingPreview || confirmArchive.disabled;
        selectionLabel.hidden = !selecting;
        selectionLabel.textContent = selection.size + " selected";
      }

      function setSelecting(active) {
        selecting = active;
        selection.clear();
        syncSelection();
      }

      selectionToggle.addEventListener("click", () => setSelecting(!selecting));
      catalog.addEventListener("click", event => {
        if (selecting && event.target.closest('[data-catalog-tab]:not([data-catalog-tab="agents"])')) setSelecting(false);
      });

      catalog.addEventListener("change", event => {
        const input = event.target;
        if (input.matches("[data-agent-select]")) {
          if (input.checked) selection.add(input.value);
          else selection.delete(input.value);
          syncSelection();
        }
      });

      menu.addEventListener("click", event => {
        const action = event.target.closest("button")?.dataset.lifecycle;
        if (!action) return;
        if (action === "visible") {
          for (const input of visibleInputs()) selection.add(input.value);
          syncSelection();
        } else if (action === "end" || action === "clear") {
          setSelecting(action === "clear");
          (selecting ? bulkTrigger() : selectionToggle).focus();
        } else if (selection.size) {
          bulkTrigger().focus({ preventScroll: true });
          void preview([...selection], "bulk", []);
        }
      });

      const reviewPath = "/ui/fragments/agents/archive-review";
      const confirmArchive = confirmation.querySelector("[type=submit]");
      const cancelArchive = confirmation.querySelector('[data-lifecycle="cancel"]');
      const archiveStatus = confirmation.querySelector("[data-archive-status]");
      const archivePreview = confirmation.querySelector("[data-archive-preview]");

      async function preview(keys, mode, delegates) {
        if (pendingPreview || confirmArchive.disabled) return;
        pendingPreview = true;
        const hash = location.hash;
        const failure = mode === "bulk" ? result : fragment.querySelector("[data-lifecycle-error]");
        const button = mode === "bulk" ? menu.querySelector('[data-lifecycle="preview"]') :
          fragment.querySelector("[data-archive-agent] button");
        const label = button.textContent;
        const delegatesToLock = [...fragment.querySelectorAll('[data-archive-agent] input[name="selected_delegate"]:enabled')];
        delegatesToLock.forEach(input => input.disabled = true);
        button.disabled = true;
        button.textContent = "Preparing archive…";
        failure.textContent = "";
        try {
          const data = await write(reviewPath, { keys, mode, delegates, tokens: browserPeerTokens() });
          if (hash !== location.hash) return;
          prepared = { id: data.review_id, mode, hash };
          archivePreview.innerHTML = data.html;
          confirmation.querySelector("[data-archive-error]").textContent = "";
          dialog.showModal();
          archivePreview.scrollTop = 0;
        } catch (error) {
          if (hash === location.hash) failure.textContent = error.message;
        } finally {
          pendingPreview = false;
          delegatesToLock.forEach(input => input.disabled = false);
          button.textContent = label;
          button.disabled = false;
          if (mode === "bulk") syncSelection();
        }
      }

      cancelArchive.addEventListener("click", () => dialog.close());
      dialog.addEventListener("cancel", event => {
        if (confirmArchive.disabled) event.preventDefault();
      });
      confirmation.addEventListener("submit", async event => {
        event.preventDefault();
        if (!prepared || confirmArchive.disabled) return;
        const { id, mode, hash } = prepared;
        const ignore = confirmation.querySelector("[data-archive-ignore-inquiry]");
        const descendants = confirmation.querySelector("[data-archive-descendants]");
        const errorNode = confirmation.querySelector("[data-archive-error]");
        const intent = {
          review_id: id, tokens: browserPeerTokens(),
          ignore_questions: ignore?.checked ?? true, include_descendants: descendants?.checked ?? true
        };
        const controls = [confirmArchive, cancelArchive, ignore, descendants].filter(Boolean);
        confirmation.focus({ preventScroll: true });
        controls.forEach(control => control.disabled = true);
        archiveStatus.textContent = "Archiving agents…";
        errorNode.textContent = "";
        try {
          const reply = await write(reviewPath + "/confirm", intent);
          if (reply.archived.length) {
            invalidateArchive();
            agentChanged();
            announceAction("Archive complete.");
            if (hash !== location.hash) refreshAgent();
          }
          if (hash !== location.hash) return;
          dialog.close();
          const messages = reply.messages.join(" ");
          if (mode === "single" && reply.archived.length === 0) {
            fragment.querySelector("[data-lifecycle-error]").textContent = messages;
            return;
          }
          selection.clear();
          for (const key of reply.failed_keys) selection.add(key);
          selecting = selection.size > 0;
          result.textContent = messages;
          syncSelection();
          if (mode === "single") {
            location.hash = "#agents";
          } else {
            const failed = visibleInputs().find(input => input.checked);
            (failed || selectionToggle).focus({ preventScroll: true });
          }
        } catch (error) {
          if (hash !== location.hash) return;
          if (error.status === 409) {
            dialog.close();
            const node = mode === "bulk" ? result : fragment.querySelector("[data-lifecycle-error]");
            node.textContent = error.message;
          } else errorNode.textContent = error.message;
        } finally {
          archiveStatus.textContent = "";
          controls.forEach(control => control.disabled = false);
          syncSelection();
          if (dialog.open && document.activeElement === confirmation) confirmArchive.focus({ preventScroll: true });
        }
      });

      fragment.addEventListener("click", async event => {
        const stop = event.target.closest("[data-lifecycle-stop]");
        const match = location.hash.match(routePattern);
        if (!stop || stop.disabled || !match) return;
        clearTimeout(guardTimer);
        const sequence = ++fragmentRequest;
        stop.disabled = true;
        stop.textContent = "Stopping…";
        status.textContent = "";
        try {
          await write("/agents/" + segment(stop.dataset.agentKey) + "/stop", { run_id: stop.dataset.lifecycleStop });
          if (sequence === fragmentRequest && match[0] === location.hash) void readFragment(match);
        } catch (error) {
          if (sequence !== fragmentRequest || match[0] !== location.hash) return;
          stop.disabled = false;
          stop.textContent = "Stop agent";
          status.textContent = error.message;
        }
      });

      function modelChoice(form) {
        return modelProfile?.model_suggestions.find(item => item.value === form.elements.model.value.trim());
      }

      function syncModelFields(form, preserveEffort) {
        const selected = modelChoice(form);
        form.querySelector("[data-lifecycle-model-suggestion]").value = selected?.value || "";
        const effort = form.elements.reasoning_effort;
        const allowed = selected?.effort_options.allowed ?? modelProfile.reasoning_effort_suggestions;
        const current = effort.value;
        const value = preserveEffort || allowed.includes(current) ? current : selected?.effort_options.default || "";
        effort.replaceChildren(new Option("Default", ""), ...allowed.map(item => new Option(item, item)));
        if (value && !allowed.includes(value)) effort.add(new Option(value + " · Saved", value));
        effort.value = value;
      }

      async function loadModelCatalog(form) {
        const sequence = ++catalogRequest;
        const choices = form.querySelector("[data-lifecycle-model-choices]");
        const select = choices.querySelector("select");
        choices.hidden = true;
        modelProfile = null;
        const [owner, resource] = form.dataset.agentKey.split("/");
        const prefix = resource ? "/servers/" + owner : "";
        try {
          const data = await request(prefix + "/harnesses/" + segment(form.elements.agent.value) + "/catalog");
          if (!form.isConnected || sequence !== catalogRequest) return;
          modelProfile = data;
          const help = form.querySelector("[data-sandbox-help]");
          if (help) help.textContent = data.sandbox_help || "";
          const placeholder = new Option("Choose a model", "");
          placeholder.disabled = true;
          select.replaceChildren(placeholder, ...data.model_suggestions.map(item =>
            new Option(item.label || item.value, item.value)));
          syncModelFields(form, true);
          choices.hidden = !data.model_suggestions.length;
        } catch {
          // A catalog failure leaves the model field and current effort usable.
        }
      }

      fragment.addEventListener("input", event => {
        const field = event.target;
        if (modelProfile && field.name === "model" && field.form?.hasAttribute("data-agent-settings")) {
          syncModelFields(field.form, false);
        }
      });

      fragment.addEventListener("change", event => {
        const field = event.target;
        const form = field.form;
        if (!form?.hasAttribute("data-agent-settings")) return;
        if (field.name === "template_key") {
          const option = form.elements.response_style_mode.querySelector('option[value="template"]');
          option.textContent = field.selectedOptions[0].dataset.styleLabel;
          return;
        }
        if (field.name === "agent") {
          form.elements.model.value = "";
          form.elements.reasoning_effort.replaceChildren(new Option("Default", ""));
          void loadModelCatalog(form);
        } else if (modelProfile && field.hasAttribute("data-lifecycle-model-suggestion") && field.value) {
          form.elements.model.value = field.value;
          syncModelFields(form, false);
        }
      });

      async function confirmClone(path, data, hash) {
        const { agent } = await request(path);
        if (location.hash !== hash) return false;
        if (!agent.latest_inquiry && !agent.suspended_inquiry) return true;
        const modal = byId("agent-clone-confirmation");
        modal.returnValue = "cancel";
        modal.showModal();
        await new Promise(resolve => modal.addEventListener("close", resolve, { once: true }));
        if (modal.returnValue !== "archive" || location.hash !== hash) return false;
        data.archive_unresolved_inquiry = true;
        data.expected_work_token = agent.archive_work_token;
        return true;
      }

      fragment.addEventListener("submit", async event => {
        event.preventDefault();
        const form = event.target;
        if (form.matches("[data-archive-agent]")) {
          void preview([form.dataset.archiveAgent], "single", new FormData(form).getAll("selected_delegate"));
          return;
        }
        const key = form.dataset.agentKey;
        if (!key || saving.has(key)) return;
        const hash = location.hash;
        const editing = form.dataset.agentSettings === "edit";
        const data = Object.fromEntries(new FormData(form));
        if (!editing) {
          data.archive_source = !event.submitter?.hasAttribute("data-clone-only");
          const receiptKey = "tycho.clone." + key;
          const intent = JSON.stringify(data);
          let previous;
          try { previous = JSON.parse(sessionStorage.getItem(receiptKey)); } catch {}
          data.client_request_id = previous?.intent === intent ? previous.id : crypto.randomUUID();
          try { sessionStorage.setItem(receiptKey, JSON.stringify({ intent, id: data.client_request_id })); } catch {}
        }
        const buttons = [...form.querySelectorAll('button[type="submit"]')];
        const submitter = event.submitter || buttons.at(-1);
        const label = submitter.textContent;
        const fields = [...form.querySelectorAll("input:enabled, textarea:enabled, select:enabled")];
        saving.add(key);
        const controls = buttons.concat(fields);
        controls.forEach(control => control.disabled = true);
        submitter.setAttribute("aria-live", "polite");
        submitter.textContent = editing ? "Saving…" : "Cloning…";
        const errorNode = form.querySelector("[data-lifecycle-error]");
        errorNode.textContent = "";
        try {
          const path = "/agents/" + segment(key);
          if (data.archive_source && !await confirmClone(path, data, hash)) return;
          const reply = await write(editing ? path : path + "/clone", data, editing ? "PATCH" : "POST");
          if (reply.archived) invalidateArchive();
          agentChanged();
          if (!editing) {
            try { sessionStorage.removeItem("tycho.clone." + key); } catch {}
          }
          if (hash === location.hash) location.hash = "#agent/" + segment(editing ? key : reply.agent.key);
          else refreshAgent();
        } catch (error) {
          errorNode.textContent = error.message;
        } finally {
          saving.delete(key);
          submitter.textContent = label;
          controls.forEach(control => control.disabled = false);
        }
      });

      async function updateDelegation(control) {
        control.disabled = true;
        const errorNode = control.closest(".agent-linked-actions").querySelector("[data-delegation-error]");
        errorNode.textContent = "";
        try {
          await write("/agents/" + segment(control.dataset.delegationChange) + "/delegation",
            { connected: control.dataset.connected === "true" }, "PATCH");
          refreshAgent();
        } catch (error) {
          errorNode.textContent = error.message;
          control.disabled = false;
        }
      }

      byId("task-agent-fragment").addEventListener("click", event => {
        const control = event.target.closest("[data-delegation-change]");
        if (!control || control.disabled) return;
        if (control.dataset.connected === "true") {
          void updateDelegation(control);
        } else {
          disconnectIntent = { hash: location.hash, key: control.dataset.delegationChange, surface: control.closest(".agent-linked-actions").id };
          delegateDialog.returnValue = "cancel";
          delegateDialog.showModal();
        }
      });
      delegateDialog.addEventListener("close", () => {
        const intent = disconnectIntent;
        disconnectIntent = null;
        if (delegateDialog.returnValue !== "disconnect" || !intent || location.hash !== intent.hash) return;
        const control = byId(intent.surface)?.querySelector(
          `[data-delegation-change="${CSS.escape(intent.key)}"][data-connected="false"]`);
        if (control && !control.disabled) void updateDelegation(control);
      });
      return { readRoute, syncSelection };
    }
  JS
end
