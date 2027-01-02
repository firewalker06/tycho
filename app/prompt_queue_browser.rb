# frozen_string_literal: true

module TnextPromptQueueBrowser
  SCRIPT = <<~'JS'
    window.mountPromptQueue = ({ target, request, refresh, fallbackFocus }) => {
      const errorText = target.querySelector("[data-queue-error]");
      const retry = target.querySelector("[data-queue-retry-action]");
      const discard = target.querySelector("[data-queue-discard-action]");
      const store = (name, value, owner = key) => {
        const storageKey = `tycho-next.queue.${name}:${owner}`;
        try {
          if (value === undefined) return JSON.parse(sessionStorage.getItem(storageKey));
          if (value === null) sessionStorage.removeItem(storageKey);
          else sessionStorage.setItem(storageKey, JSON.stringify(value));
        } catch {}
        return null;
      };
      const fullQueue = () => target.querySelector("[data-task-queue]");
      const row = node => node?.closest("[data-queue-entry]");
      const rows = () => [...target.querySelectorAll("[data-queue-entry]")];
      const id = node => node?.dataset.queueEntry;
      let key = "";
      let markup = "";
      let view = {};
      let attempt = null;
      const pending = new Set();
      const awaitingRefresh = new Set();
      const actionsLocked = () => pending.has(key) || awaitingRefresh.has(key) || Boolean(attempt);

      function restoreFocus(control) {
        if (control?.disabled) control = row(control)?.querySelector("[data-queue-edit] > summary");
        control ||= fullQueue()?.querySelector(":scope > summary");
        if (!control) {
          fallbackFocus();
          return;
        }
        control.focus({ preventScroll: true });
        // A preceding row may have changed height or position during the refresh.
        (control.closest("form") || control).scrollIntoView({ block: "nearest", inline: "nearest" });
      }

      // Native details toggle events can arrive after a refresh or navigation.
      function saveDisclosures() {
        const panel = fullQueue();
        if (!key || !panel) return;
        view.open = panel.open;
        view.expanded = Object.fromEntries(rows().map(entry =>
          [id(entry), entry.querySelector("[data-queue-row]").open]));
        store("view", view);
      }

      window.addEventListener("pagehide", saveDisclosures);

      function setKey(next) {
        if (key === next) return;
        saveDisclosures();
        fullQueue()?.remove();
        key = next || "";
        markup = "";
        view = key && store("view") || { open: false, selected: [], edits: {} };
        attempt = key && store("attempt") || null;
        errorText.textContent = "";
        controls();
      }

      function controls() {
        const focused = document.activeElement;
        const sending = pending.has(key);
        const locked = actionsLocked();
        const inputs = [...target.querySelectorAll("[data-queue-select]")];
        const selected = inputs.filter(input => input.checked);
        const panel = fullQueue();
        const blocked = panel?.dataset.blockedByInquiry === "true" || panel?.dataset.selectionRestricted === "true";
        const availability = {
          "process-selected": !blocked && selected.length > 0,
          "remove-selected": selected.length > 0 && selected.every(input => row(input).dataset.protected !== "true"),
          "remove-all": !panel?.dataset.batch && inputs.length > 0 && inputs.every(input => row(input).dataset.protected !== "true")
        };
        const toggle = target.querySelector("#queue-tools");
        if (toggle) {
          const selecting = Boolean(view.tools);
          toggle.disabled = locked;
          toggle.setAttribute("aria-pressed", String(selecting));
          const count = target.querySelector("[data-queue-count]");
          count.hidden = !selecting;
          count.textContent = `${selected.length} selected`;
          for (const button of target.querySelectorAll("[data-queue-selection] [data-queue-operation]")) {
            button.hidden = button.dataset.queueOperation.endsWith("-selected") !== selecting;
          }
        }
        inputs.forEach(input => { input.disabled = locked; });
        for (const button of target.querySelectorAll("[data-queue-operation], [data-queue-edit-form] button[type=submit]")) {
          if (!("initiallyDisabled" in button.dataset)) button.dataset.initiallyDisabled = String(button.disabled);
          const action = button.dataset.queueOperation;
          button.disabled = locked ||
            (action in availability ? !availability[action] : button.dataset.initiallyDisabled === "true");
        }
        retry.hidden = discard.hidden = !attempt || sending;
        if (attempt && !sending && !errorText.textContent) errorText.textContent = "Queue action not confirmed.";
        if (target.contains(focused) && (focused.disabled || focused.hidden)) restoreFocus(focused.hidden ? null : focused);
      }

      function clearSelection(owner) {
        const current = owner === key;
        const savedView = current ? view : store("view", undefined, owner);
        if (!savedView) return;
        savedView.selected = [];
        store("view", savedView, owner);
        if (current) target.querySelectorAll("[data-queue-select]").forEach(input => { input.checked = false; });
      }

      function refreshComplete() {
        if (awaitingRefresh.delete(key)) controls();
      }

      function render(node) {
        const next = node?.outerHTML || "";
        if (markup === next) {
          controls();
          return;
        }
        const focus = target.contains(document.activeElement) && document.activeElement.id;
        saveDisclosures();
        const existing = fullQueue();
        const listTop = existing?.querySelector(".task-queue-list")?.scrollTop || 0;
        if (existing && node) existing.replaceWith(node);
        else if (existing) existing.remove();
        else if (node) target.prepend(node);
        markup = next;

        if (node) {
          node.open = view.open;
          const knownIds = rows().map(id);
          const selectable = rows().filter(entry => entry.querySelector("[data-queue-select]")).map(id);
          view.selected = view.selected.filter(value => selectable.includes(value));
          view.expanded = Object.fromEntries(knownIds.map((entryId, index) =>
            [entryId, view.expanded?.[entryId] ?? (index === 0 || Boolean(view.edits[entryId]))]));
          for (const entry of rows()) {
            const entryId = id(entry);
            entry.querySelector("[data-queue-row]").open = view.expanded[entryId];
            const select = entry.querySelector("[data-queue-select]");
            if (select) select.checked = view.selected.includes(entryId);
            const edit = view.edits[entryId];
            const editor = entry.querySelector("[data-queue-edit]");
            if (edit && editor) {
              editor.open = true;
              const input = editor.querySelector("textarea");
              input.value = edit.text;
              input.setSelectionRange(edit.start, edit.end);
            }
          }
          node.querySelector(".task-queue-list").scrollTop = listTop;
        }
        controls();
        if (focus) restoreFocus(document.getElementById(focus));
      }

      function saveEdit(editor) {
        const input = editor.querySelector("textarea");
        const entryId = id(row(editor));
        if (editor.open) {
          view.edits[entryId] = {
            text: input.value, start: input.selectionStart, end: input.selectionEnd,
            version: view.edits[entryId]?.version ?? row(editor).dataset.version
          };
        } else delete view.edits[entryId];
        store("view", view);
      }

      target.addEventListener("toggle", event => {
        const detail = event.target;
        if (!target.contains(detail)) return;
        if (detail.matches("[data-task-queue]")) {
          view.open = detail.open;
          store("view", view);
        } else if (detail.matches("[data-queue-row]")) {
          view.expanded[id(row(detail))] = detail.open;
          store("view", view);
        } else if (detail.matches("[data-queue-edit]")) {
          saveEdit(detail);
        }
      }, true);

      for (const eventName of ["input", "select"]) {
        target.addEventListener(eventName, event => {
          const editor = event.target.closest("[data-queue-edit]");
          if (editor) saveEdit(editor);
        });
      }

      target.addEventListener("keydown", event => {
        const upward = event.key === "Home" || event.key === "PageUp";
        const downward = event.key === "End" || event.key === "PageDown";
        if ((!upward && !downward) || event.altKey || event.ctrlKey || event.metaKey || event.shiftKey ||
            event.isComposing || event.defaultPrevented || !/Mac/.test(navigator.platform) ||
            !event.target.matches("[data-queue-edit-form] textarea")) return;
        // Keep native textarea scrolling. At its limits Chrome can scroll the surrounding queue.
        const { scrollTop, scrollHeight, clientHeight } = event.target;
        if (upward ? scrollTop <= 0 : scrollHeight - clientHeight - scrollTop <= 1) event.preventDefault();
      });

      target.addEventListener("change", event => {
        const input = event.target;
        if (actionsLocked() || !input.matches("[data-queue-select]")) return;
        const inputs = [...target.querySelectorAll("[data-queue-select]")];
        view.selected = inputs.filter(item => item.checked).map(item => id(row(item)));
        store("view", view);
        controls();
      });

      async function operation(action, element, fields = {}) {
        if (actionsLocked()) return;
        const panel = fullQueue();
        const entry = row(element);
        const base = {
          client_request_id: crypto.randomUUID(),
          expected_revision: Number(panel.dataset.revision)
        };
        let suffix = action;
        let method = "POST";
        if (["edit", "delete"].includes(action)) {
          suffix = id(entry);
          method = action === "edit" ? "PATCH" : "DELETE";
          if (action === "edit") delete base.expected_revision;
        } else {
          base.expected_entry_ids = rows().map(id);
          if (panel.dataset.batch) base.expected_batch_id = panel.dataset.batch;
        }

        if (action === "process-batch") {
          suffix = "process";
          base.entry_ids = JSON.parse(element.dataset.queueIds);
        } else if (/^(process|remove)-/.test(action)) {
          const [verb, scope] = action.split("-");
          suffix = verb;
          base.entry_ids = scope === "all" ? rows().map(id) : [...view.selected];
          if (action === "process-selected" && panel.dataset.batch) {
            base.continue_batch = panel.dataset.batch;
          }
        }
        if (["delete", "remove-selected", "remove-all", "discard"].includes(action)) {
          const discard = action === "discard";
          const count = action === "delete" ? 1 : base.entry_ids?.length;
          const scope = action === "delete" ? "this queued message" :
            action === "remove-all" ? "all queued messages" :
            discard ? "this queue batch" : "the selected queued messages";
          const confirmLabel = discard ? "Discard batch" : action === "delete" ? "Delete message" :
            action === "remove-all" ? "Delete all" : "Delete selected";
          const confirmDescription = discard ?
            "Tycho will discard the pending messages in this batch. Later messages stay in the queue." :
            `Tycho will remove ${count} ${count === 1 ? "message" : "messages"} from this queue. The agent will not receive them.`;
          const owner = key;
          const confirmed = await window.confirmTychoAction(element, {
            confirmTitle: `${discard ? "Discard" : "Delete"} ${scope}?`, confirmLabel, confirmDescription
          });
          if (!confirmed || key !== owner || actionsLocked()) return;
        }
        if (action === "discard") {
          base.reason = "Discarded from the Remote UI";
        }
        const unresolved = base.continue_batch ? JSON.parse(panel.dataset.unresolved) : [];
        void submit({ action, suffix, method, entryId: id(entry), unresolved, body: { ...base, ...fields } });
      }

      async function submit(value) {
        const targetKey = key;
        attempt = value;
        store("attempt", value);
        pending.add(key);
        errorText.textContent = "";
        controls();
        let saved = false;
        try {
          const result = await request(`/agents/${encodeURIComponent(key)}/prompt-queue/${value.suffix}`, {
            method: value.method, body: JSON.stringify(value.body)
          });
          if (result?.agent?.key !== targetKey || !confirmed(value, result)) {
            throw new Error("The queue reply could not be confirmed.");
          }
          saved = true;
        } catch (error) {
          saved = [400, 404, 409, 422].includes(error.status);
          // Older connected servers return the message without structured details.
          if (error.status === 409 && (error.details?.stale_queue === true ||
              error.message === "The queue changed. Review it and try again.")) {
            awaitingRefresh.add(targetKey);
            clearSelection(targetKey);
          }
          if (key === targetKey) errorText.textContent = error.message;
        } finally {
          pending.delete(targetKey);
          if (saved) {
            try { sessionStorage.removeItem(`tycho-next.queue.attempt:${targetKey}`); } catch {}
          }
          if (key === targetKey) {
            if (saved) attempt = null;
            if (saved && !errorText.textContent && value.action === "edit") {
              const editor = rows().find(entry => id(entry) === value.entryId)?.querySelector("[data-queue-edit]");
              if (editor) editor.open = false;
              delete view.edits[value.entryId];
              store("view", view);
            }
            controls();
            refresh();
          }
        }
      }

      function confirmed(value, result) {
        if (value.action === "resume") return result.resumed === true;
        if (value.action === "edit") return result.queue_entry?.id === value.entryId;
        if (value.action === "delete") return result.deleted?.id === value.entryId;
        const ids = result.processed_entry_ids || result.removed_entry_ids;
        if (value.body.entry_ids) {
          const expected = value.body.continue_batch ? value.body.expected_entry_ids.filter(id =>
            value.body.entry_ids.includes(id) || value.unresolved.includes(id)) : value.body.entry_ids;
          return Array.isArray(ids) && ids.length === expected.length && expected.every(id => ids.includes(id));
        }
        return result.batch?.batch_id === value.body.expected_batch_id;
      }

      target.addEventListener("submit", event => {
        if (!event.target.matches("[data-queue-edit-form]")) return;
        event.preventDefault();
        const entryId = id(row(event.target));
        const version = view.edits[entryId]?.version ?? row(event.target).dataset.version;
        operation("edit", event.target, { prompt: event.target.elements.prompt.value, expected_updated_at: version });
      });
      target.addEventListener("click", event => {
        const summary = event.target.closest("[data-queue-row] > summary");
        // Keep keyboard activation and the rightmost 44 px for the disclosure.
        if (summary && event.detail && view.tools && event.clientX < summary.getBoundingClientRect().right - 44) {
          const input = row(summary).querySelector("[data-queue-select]");
          if (input) {
            event.preventDefault();
            input.click();
            return;
          }
        }
        const editor = event.target.closest("[data-queue-edit] > summary")?.parentElement;
        if (editor && !editor.open && !event.defaultPrevented) {
          event.preventDefault();
          editor.open = true;
          editor.scrollIntoView({ block: "nearest", inline: "nearest" });
          return;
        }
        const button = event.target.closest("button");
        if (!button) return;
        if (button.id === "queue-tools") {
          view.tools = !view.tools;
          if (view.tools) {
            for (const entry of rows()) {
              if (!entry.querySelector("[data-queue-edit][open]")) entry.querySelector("[data-queue-row]").open = false;
            }
            saveDisclosures();
          } else clearSelection(key);
          store("view", view);
          controls();
        } else if (button.matches("[data-queue-cancel-edit]")) {
          const edit = button.closest("[data-queue-edit]");
          const input = edit.querySelector("textarea");
          input.value = input.defaultValue;
          edit.open = false;
          saveEdit(edit);
          edit.querySelector("summary").focus();
        } else if (button.dataset.queueOperation) {
          operation(button.dataset.queueOperation, button);
        }
      });
      retry.addEventListener("click", () => { if (attempt) void submit(attempt); });
      discard.addEventListener("click", () => {
        if (!window.confirm("Dismiss this local action? Review the current queue before repeating it.")) return;
        attempt = null;
        store("attempt", null);
        errorText.textContent = "";
        controls();
        refresh();
      });

      return { setKey, render, controls, refreshComplete };
    };
  JS
end
