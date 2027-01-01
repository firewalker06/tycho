# frozen_string_literal: true

module TnextInquiryBrowser
  STYLE = <<~'CSS'
    [data-inquiry-surface] { --inquiry-attention: #ffb86b; }
    :root[data-appearance="light"] [data-inquiry-surface] { --inquiry-attention: #925316; }
    #task-conversation:has([data-inquiry-editor]:not([hidden])) { display: flex; flex-direction: column; }
    #task-conversation:has([data-inquiry-editor]:not([hidden])):not([data-panel-workspace] *) { min-height: calc(100dvh - 145px); }
    #task-conversation:has([data-inquiry-editor]:not([hidden])) > [data-inquiry-surface] { margin-top: auto; }
    .inquiry-panel, .inquiry-recovery, .inquiry-dismissed { margin: 16px 0; }
    .inquiry-panel, .inquiry-recovery { border: 1px solid var(--border); border-radius: 9px; background: var(--panel); padding: 11px; }
    .inquiry-mobile-header, .inquiry-dialog-close { display: none; }
    #inquiry-form { display: flex; flex-direction: column; gap: 8px; min-height: 0; }
    .inquiry-banner, .inquiry-actions, .inquiry-dismissed { display: flex; align-items: center; gap: 10px; }
    .inquiry-banner, .inquiry-mobile-header { background: color-mix(in srgb, var(--inquiry-attention) 12%, var(--panel)); border: 1px solid color-mix(in srgb, var(--inquiry-attention) 55%, var(--border)); border-radius: 8px; }
    .inquiry-banner { padding: 7px 8px 7px 12px; min-height: 52px; }
    .inquiry-banner p { flex: 1; margin: 0; color: var(--ink); overflow-wrap: anywhere; }
    .inquiry-mark { display: grid; place-items: center; flex: 0 0 24px; height: 24px; border: 2px solid; border-radius: 42%; font-weight: 800; color: var(--inquiry-attention); }
    .inquiry-fields { display: grid; align-content: start; gap: 7px; max-height: min(40dvh, 332px); min-height: 0; overflow: auto; }
    .inquiry-panel[data-expanded="true"] .inquiry-fields { max-height: 68dvh; }
    @media (min-width: 900px) {
      #task-conversation:has([data-inquiry-editor]:not([hidden])):not([data-panel-workspace] *) { height: calc(100dvh - 145px); }
      [data-inquiry-surface] { flex: none; }
      [data-inquiry-editor] { margin-block: 8px; }
    }
    .inquiry-field { display: grid; align-content: start; gap: 6px; border: 1px solid var(--border); border-radius: 8px; padding: 8px 10px; min-width: 0; }
    .inquiry-field > label, .inquiry-field > div[id] { display: flex; align-items: baseline; justify-content: space-between; gap: 8px; font-weight: 700; }
    .inquiry-field small { color: var(--muted); font-size: .78em; font-weight: 600; }
    .inquiry-field[data-required="true"] small { color: var(--inquiry-attention); border: 1px solid currentColor; border-radius: 20px; padding: 1px 6px; }
    .inquiry-field :is(input:not([type="checkbox"]), textarea, select) { width: 100%; min-width: 0; min-height: 43px; padding: 8px 10px; color: var(--ink); background: var(--panel); border: 1px solid var(--border); border-radius: 8px; font: inherit; font-size: max(16px, 1em); }
    .inquiry-field textarea { resize: vertical; }
    .inquiry-field [aria-invalid="true"] { border-color: var(--error, #d64d62); }
    .inquiry-field-error, [data-inquiry-lifecycle-error] { color: var(--error, #d64d62); }
    .inquiry-field-error, .inquiry-help, #inquiry-validation { margin: 0; font-size: .83em; }
    .inquiry-help, #inquiry-validation { color: var(--muted); }
    #inquiry-validation:empty { display: none; }
    .inquiry-choices {
      display: flex; flex-wrap: wrap; gap: 0 8px; padding: 2px 4px;
      border: 1px solid var(--border); border-radius: 8px; background: var(--bg);
    }
    .inquiry-choices label {
      display: flex; align-items: center; gap: 8px; min-height: 44px;
      min-width: 0; max-width: 100%; padding-inline: 10px; overflow-wrap: anywhere; cursor: pointer;
    }
    .inquiry-choices input { flex: none; width: 20px; height: 20px; margin: 0; accent-color: var(--accent); }
    .inquiry-footer { border-top: 1px solid var(--border); padding-top: 7px; }
    .inquiry-actions { min-height: 42px; justify-content: space-between; flex-wrap: wrap; }
    .inquiry-icon { min-width: 44px; min-height: 44px; padding: 3px; background: transparent; border: 0; color: var(--ink); cursor: pointer; }
    .inquiry-menu { position: relative; }
    .inquiry-menu summary { list-style: none; display: grid; place-items: center; }
    .inquiry-menu summary::-webkit-details-marker { display: none; }
    .inquiry-menu [role="menu"] { position: absolute; bottom: calc(100% + 5px); left: 0; z-index: 2; padding: 5px; background: var(--panel); border: 1px solid var(--border); border-radius: 8px; white-space: nowrap; }
    .inquiry-tools { display: flex; gap: 5px; }
    .inquiry-file-picker { position: relative; display: grid; place-items: center; }
    .inquiry-file-picker input { position: absolute; inset: 0; width: 100%; height: 100%; opacity: 0; cursor: pointer; }
    .inquiry-file-picker:focus-within { outline: 2px solid var(--accent); border-radius: 6px; }
    .inquiry-file-names { margin: 5px 0; padding-inline-start: 20px; }
    .inquiry-file-names button { min-height: 28px; margin-inline-start: 6px; }
    [data-inquiry-file-error] { color: var(--error, #d64d62); }
    .inquiry-recovery p { margin: 0 0 6px; }
    .inquiry-recovery pre, .inquiry-answer-text { white-space: pre-wrap; overflow-wrap: anywhere; margin: 6px 0; }
    .task-settings-grid.inquiry-answer-grid { grid-template-columns: repeat(auto-fit, minmax(min(100%, 185px), 1fr)); }
    .inquiry-answer-grid .task-setting { padding: 8px 9px; min-width: 0; align-content: start; }
    .inquiry-answer-grid dd { white-space: pre-wrap; }
    .inquiry-answer-grid dd ul { margin: 0; padding-inline-start: 18px; }
    #inquiry-dialog { color: var(--ink); background: var(--panel); border: 0;
      padding: max(10px, env(safe-area-inset-top)) max(10px, env(safe-area-inset-right))
               max(10px, env(safe-area-inset-bottom)) max(10px, env(safe-area-inset-left)); }
    #inquiry-dialog[open] { display: flex; position: fixed; inset: 0; width: 100%; height: 100dvh; max-width: none; max-height: none; }
    #inquiry-dialog form { width: 100%; }
    #inquiry-dialog .inquiry-fields { flex: 1; max-height: none; }
    #inquiry-dialog .inquiry-banner, #inquiry-dialog .inquiry-footer { flex: none; }
    #inquiry-dialog .inquiry-dialog-close { display: inline-block; }
    #inquiry-dialog .inquiry-desktop-expand { display: none; }
    [data-panel-workspace] #task-conversation > [data-inquiry-surface]:has([data-inquiry-editor]:not([hidden])),
    [data-panel-workspace] #task-conversation [data-inquiry-editor]:not([hidden]) {
      display: flex; flex-direction: column; min-height: 0; flex-shrink: 1;
    }
    [data-panel-workspace] #task-conversation #inquiry-inline { min-height: 0; overflow-y: auto; }
    @media (min-width: 900px) {
      [data-panel-workspace] #inquiry-inline:not([hidden]) { display: flex; flex-direction: column; }
      [data-panel-workspace] #inquiry-inline :is(.inquiry-banner, .inquiry-footer) { flex: none; }
      [data-panel-workspace] #inquiry-inline .inquiry-fields { min-height: 64px; }
    }
    @media (max-width: 899px) {
      [data-panel-workspace] #task-conversation #inquiry-inline .inquiry-desktop-expand { align-self: flex-start; }
      [data-panel-workspace] #task-conversation .inquiry-mobile-header { flex: none; }
    }
    @media (max-width: 640px) {
      .inquiry-mobile-header { display: flex; align-items: center; }
      #inquiry-disclosure { display: flex; align-items: center; gap: 8px; flex: 1; min-width: 0; padding: 8px; text-align: left; border: 0; color: var(--ink); background: transparent; }
      .inquiry-mobile-copy { min-width: 0; display: grid; flex: 1; }
      .inquiry-mobile-copy strong { color: var(--inquiry-attention); }
      .inquiry-mobile-copy span { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      #inquiry-inline { margin-top: 8px; }
      #inquiry-inline .inquiry-banner, #inquiry-inline .inquiry-desktop-expand { display: none; }
    }
  CSS

  SCRIPT = <<~'JS'
    window.mountInquiry = function ({ fragment, request, refresh, controls, agentChanged }) {
      const mobile = matchMedia("(max-width: 640px)");
      const fullScreen = matchMedia("(max-width: 899px)");
      const prefix = "tycho-next.inquiry:";
      const drafts = new Map();
      const files = new Map();
      const readingFiles = new Set();
      const fileErrors = new Map();
      const fileLimit = 256 * 1024;
      const display = new Map();
      const sending = new Set();
      const confirmed = new Set();
      const actionErrors = new Map();
      const surface = () => fragment.querySelector("[data-inquiry-surface]");
      const elements = panel => Array.from(panel.querySelectorAll("[data-answer-field]"));
      const draftKey = panel => panel.dataset.key + "/" + panel.dataset.id;
      const entryKey = panel => prefix + panel.dataset.key;

      function read(panel) {
        try {
          const raw = localStorage.getItem(entryKey(panel));
          if (!raw) return null;
          const entry = JSON.parse(raw);
          if (entry?.version === 1 && entry.key === panel.dataset.key && typeof entry.id === "string" &&
              typeof entry.body?.answer === "string" && typeof entry.body.client_request_id === "string" &&
              typeof entry.body.expected_server_id === "string" && typeof entry.body.intent_created_at === "string" &&
              ["uncertain", "rejected"].includes(entry.state)) {
            const values = JSON.parse(entry.body.answer);
            if (values && typeof values === "object" && !Array.isArray(values)) return entry;
          }
        } catch {}
        return { state: "invalid" };
      }

      function write(panel, entry) {
        if (entry) localStorage.setItem(entryKey(panel), JSON.stringify(entry));
        else localStorage.removeItem(entryKey(panel));
      }

      function collect(form, showErrors, errors = {}) {
        const answer = Object.create(null);
        let firstError;
        for (const field of elements(form)) {
          const { answerField: key, type, required } = field.dataset;
          const control = field.querySelector("input, textarea, select, [role='group']");
          let value = type === "multi_select" ? [...field.querySelectorAll("input:checked")].map(item => item.value) :
            ["text", "multiline"].includes(type) ? control.value.trim() : control.value;
          let error = errors && Object.hasOwn(errors, key) ? errors[key] : "";
          if (control.validity?.badInput) {
            error = "Enter a number.";
          } else if (!value.length) {
            value = null;
            if (required === "true") error = "Required";
          } else if (type === "integer" || type === "number") {
            value = type === "integer" ? Number.parseInt(value, 10) : control.valueAsNumber;
            if (!Number.isFinite(value)) error = "Enter a number.";
            else if (type === "integer" && !Number.isSafeInteger(value)) error = "Enter a whole number in range.";
          } else if (type === "boolean") {
            value = value === "true";
          }
          answer[key] = value;
          const hint = field.querySelector(".inquiry-field-error");
          hint.hidden = !(showErrors && error);
          hint.textContent = error;
          if (showErrors && error) control.setAttribute("aria-invalid", "true");
          else control.removeAttribute("aria-invalid");
          if (error && !firstError) firstError = control.matches("[role='group']") ? control.querySelector("input") : control;
        }
        answer.user_feedback = form.elements.feedback.value.trim() || null;
        const submit = form.querySelector("[type='submit']");
        return { answer, firstError, submit };
      }

      function restore(form, values) {
        if (!values) return;
        for (const field of elements(form)) {
          const key = field.dataset.answerField;
          const value = Object.hasOwn(values, key) ? values[key] : null;
          if (field.dataset.type === "multi_select") {
            for (const item of field.querySelectorAll("input")) item.checked = Array.isArray(value) && value.includes(item.value);
          } else {
            field.querySelector("input, textarea, select").value = value ?? "";
          }
        }
        form.elements.feedback.value = values.user_feedback || "";
      }

      function attachments(panel, entry = read(panel)) {
        const key = draftKey(panel);
        if (!files.has(key)) {
          const same = entry?.id === panel.dataset.id && entry.body.expected_server_id === panel.dataset.server;
          files.set(key, same && Array.isArray(entry.body.attachments) ? entry.body.attachments : []);
        }
        return files.get(key);
      }

      function renderFiles(form, selected, error) {
        const list = form.querySelector("[data-inquiry-files]");
        if (!list) return;
        list.hidden = selected.length === 0;
        const names = JSON.stringify(selected.map(item => item.filename));
        if (list.dataset.names !== names) {
          list.dataset.names = names;
          list.replaceChildren(...selected.map((item, index) => {
            const file = document.createElement("li");
            const remove = document.createElement("button");
            remove.type = "button";
            remove.textContent = "Remove";
            remove.setAttribute("aria-label", "Remove " + item.filename);
            remove.dataset.inquiryFileRemove = String(index);
            file.append(item.filename, remove);
            return file;
          }));
        }
        const alert = form.querySelector("[data-inquiry-file-error]");
        alert.textContent = error || "";
        alert.hidden = !error;
      }

      function presentation(panel) {
        const key = draftKey(panel);
        if (!display.has(key)) display.set(key, {});
        return display.get(key);
      }

      function sizeEditor(panel) {
        const expanded = presentation(panel);
        const editor = panel.querySelector("[data-inquiry-editor]");
        if (!editor) return;
        const form = editor.querySelector("#inquiry-form");
        const dialog = editor.querySelector("#inquiry-dialog");
        const inline = editor.querySelector("#inquiry-inline");
        const disclosure = editor.querySelector("#inquiry-disclosure");
        inline.hidden = mobile.matches && !expanded.disclosed;
        disclosure.setAttribute("aria-expanded", String(!inline.hidden));
        editor.dataset.expanded = String(!fullScreen.matches && !!expanded.panel);
        const toggle = editor.querySelector("#inquiry-expand-panel");
        toggle.setAttribute("aria-pressed", editor.dataset.expanded);
        toggle.setAttribute("aria-label", fullScreen.matches ? "Open full-screen inquiry" :
          expanded.panel ? "Collapse answer editor" : "Expand answer editor to panel height");
        if (fullScreen.matches && expanded.modal && !editor.hidden) {
          if (!dialog.open) {
            dialog.append(form);
            dialog.showModal();
            form.querySelector("input, textarea, select")?.focus({ preventScroll: true });
          }
        } else if (dialog.open) {
          dialog.close();
          inline.append(form);
        }
      }

      function closeEditor(panel) {
        presentation(panel).modal = false;
        sizeEditor(panel);
        panel.querySelector(mobile.matches ? "#inquiry-open-dialog" : "#inquiry-expand-panel")?.focus();
      }

      function update(panel, restoreDraft = false) {
        if (!panel) return;
        let entry = read(panel);
        const { key, id, server } = panel.dataset;
        const body = entry?.body;
        const busy = sending.has(key);
        const canonical = body && [...fragment.querySelectorAll("[data-answer-id]")].some(node =>
          node.dataset.answerId === body.client_request_id && node.dataset.answerServer === body.expected_server_id &&
          node.dataset.answerInquiry === entry.id);
        if (canonical && !busy) {
          try {
            write(panel, null);
            drafts.delete(key + "/" + entry.id);
            files.delete(key + "/" + entry.id);
            entry = null;
          } catch {}
        }
        const same = entry?.id === id && entry?.body?.expected_server_id === server;
        const uncertain = entry?.state === "uncertain";
        const blocked = uncertain && server && entry.body.expected_server_id !== server;
        const editor = panel.querySelector("[data-inquiry-editor]");
        if (editor) {
          editor.hidden = confirmed.has(draftKey(panel)) || Boolean(busy && same);
          const form = editor.querySelector("form");
          const saved = same ? entry.draft || JSON.parse(entry.body.answer) : null;
          if (restoreDraft) restore(form, drafts.get(draftKey(panel)) || saved);
          const errors = same && entry.state === "rejected" ? entry.errors : {};
          const { firstError, submit } = collect(form, presentation(panel).tried || Boolean(saved), errors);
          const reading = readingFiles.has(draftKey(panel));
          submit.disabled = Boolean(firstError || busy || reading || entry && entry.state !== "rejected");
          renderFiles(form, attachments(panel, entry), fileErrors.get(draftKey(panel)));
          form.querySelector("#inquiry-validation").textContent = firstError ? "Complete the required fields to continue." : "";
          const dismiss = form.querySelector('[data-inquiry-action="dismiss"]');
          dismiss.disabled = busy || Boolean(uncertain && same);
          sizeEditor(panel);
        }
        const recovery = panel.querySelector(".inquiry-recovery");
        recovery.hidden = !entry;
        if (entry) {
          recovery.setAttribute("aria-busy", String(busy));
          recovery.querySelector("[data-inquiry-status]").textContent = busy ? "Sending answer…" :
            entry.state === "invalid" ? "The saved answer cannot be read. Remove it to continue." :
            blocked ? "The answer destination has changed. Remove this saved answer to continue." :
            uncertain ? "Failed to submit answer, retry or remove" : entry.error || "Review your answer.";
          const preview = recovery.querySelector("pre");
          preview.hidden = !entry.body || canonical || entry.state === "rejected" && same;
          preview.textContent = preview.hidden ? "" : entry.body.answer;
          recovery.querySelector("[data-inquiry-recovery-actions]").hidden = busy;
          recovery.querySelector('[data-inquiry-action="retry"]').hidden = !uncertain || Boolean(blocked);
        }
        const error = panel.querySelector("[data-inquiry-lifecycle-error]");
        error.textContent = actionErrors.get(key) || (!busy && uncertain && entry.error) || "";
        error.hidden = !error.textContent;
      }

      function bound(reply, entry) {
        return reply?.version === 1 && reply.agent_key === entry.key && reply.inquiry_id === entry.id &&
          reply.server_id === entry.body.expected_server_id && reply.client_request_id === entry.body.client_request_id;
      }

      function path(panel, id, action) {
        return "/agents/" + encodeURIComponent(panel.dataset.key) + "/inquiries/" + encodeURIComponent(id) + "/" + action;
      }

      async function deliver(panel, entry) {
        if (sending.has(entry.key)) return;
        try { write(panel, entry); }
        catch {
          actionErrors.set(entry.key, "Could not save the answer for retry. Send it again when storage is available.");
          update(panel);
          return;
        }
        actionErrors.delete(entry.key);
        presentation(panel).modal = false;
        sending.add(entry.key);
        update(panel);
        panel.querySelector("[data-inquiry-status]").focus({ preventScroll: true });
        try {
          const reply = await request(path(panel, entry.id, "answer"), { method: "POST", body: JSON.stringify(entry.body) });
          if (read(panel)?.body?.client_request_id !== entry.body.client_request_id) return;
          if (bound(reply.answer_receipt, entry) && reply.answer_receipt.accepted === true) {
            confirmed.add(entry.key + "/" + entry.id);
            drafts.delete(entry.key + "/" + entry.id);
            files.delete(entry.key + "/" + entry.id);
            fileErrors.delete(entry.key + "/" + entry.id);
            write(panel, null);
            agentChanged();
          } else if (bound(reply.answer_rejection, entry)) {
            const latestDraft = drafts.get(entry.key + "/" + entry.id) || entry.draft;
            write(panel, { ...entry, state: "rejected", draft: latestDraft, error: reply.error, errors: reply.field_errors });
          } else {
            throw Error("The server did not confirm the answer. Retry or remove it.");
          }
        } catch (error) {
          const saved = read(panel);
          if (saved?.body?.client_request_id === entry.body.client_request_id && saved.state === "uncertain") {
            try { write(panel, { ...saved, error: error.message }); } catch {}
          }
        } finally {
          sending.delete(entry.key);
          const visible = surface();
          if (visible?.dataset.key === entry.key) {
            update(visible);
            controls();
          }
          await refresh(entry.key);
        }
      }

      fragment.addEventListener("change", async event => {
        if (event.target.id !== "inquiry-files") return;
        const panel = surface();
        const key = draftKey(panel);
        const input = event.target;
        const chosen = Array.from(input.files);
        const selected = attachments(panel);
        input.value = "";
        if (!chosen.length || readingFiles.has(key)) return;
        const bytes = selected.reduce((sum, item) => sum + item.size_bytes, 0);
        fileErrors.delete(key);
        if (chosen.length + selected.length > 4 || bytes + chosen.reduce((sum, item) => sum + item.size, 0) > fileLimit) {
          fileErrors.set(key, "Attach up to four files with a combined size of 256 KiB.");
          update(panel);
          return;
        }
        readingFiles.add(key);
        update(panel);
        try {
          const added = await Promise.all(chosen.map(async file => {
            const bytes = new Uint8Array(await file.arrayBuffer());
            let contents = "";
            for (const byte of bytes) contents += String.fromCharCode(byte);
            return { filename: file.name, size_bytes: file.size, content_base64: btoa(contents) };
          }));
          files.set(key, selected.concat(added));
        } catch {
          fileErrors.set(key, "Could not read the selected file.");
        } finally {
          readingFiles.delete(key);
          if (surface()?.dataset.key === panel.dataset.key) update(surface());
        }
      });

      fragment.addEventListener("input", event => {
        if (event.target.type === "file") return;
        const form = event.target.closest("#inquiry-form");
        const panel = surface();
        if (!form || !panel) return;
        presentation(panel).tried = true;
        const { answer: draft } = collect(form, false);
        const visibleDraft = { ...draft };
        for (const field of elements(form)) {
          if (field.dataset.type === "integer") visibleDraft[field.dataset.answerField] = field.querySelector("input").value;
        }
        drafts.set(draftKey(panel), visibleDraft);
        const entry = read(panel);
        if (entry?.id === panel.dataset.id) {
          const fieldKey = event.target.closest("[data-answer-field]")?.dataset.answerField;
          if (entry.errors && fieldKey) delete entry.errors[fieldKey];
          try { write(panel, { ...entry, draft }); } catch {}
        }
        update(panel);
      });

      fragment.addEventListener("submit", event => {
        if (event.target.id !== "inquiry-form") return;
        event.preventDefault();
        const panel = surface();
        const { key, id, server } = panel.dataset;
        const previous = read(panel);
        if (!id || !server || sending.has(key) || confirmed.has(draftKey(panel)) || readingFiles.has(draftKey(panel)) ||
            previous && previous.state !== "rejected") return;
        const { answer, firstError } = collect(event.target, true);
        if (firstError) { firstError.focus(); return; }
        const body = { answer: JSON.stringify(answer, null, 2), feedback: answer.user_feedback || "",
          start: true, response_mode: "answer_receipt", expected_server_id: server,
          client_request_id: crypto.randomUUID(), intent_created_at: new Date().toISOString(),
          attachments: attachments(panel) };
        if (new Blob([JSON.stringify(body)]).size > 512 * 1024) {
          fileErrors.set(draftKey(panel), "The answer and attachments exceed the submission size limit.");
          update(panel);
          return;
        }
        void deliver(panel, { version: 1, key, id, state: "uncertain", body });
      });

      fragment.addEventListener("click", async event => {
        const panel = surface();
        if (!panel) return;
        const { key, id, server } = panel.dataset;
        const expanded = presentation(panel);
        if (event.target.closest("#inquiry-disclosure")) {
          expanded.disclosed = !expanded.disclosed;
          sizeEditor(panel);
          return;
        }
        const removeFile = event.target.closest("[data-inquiry-file-remove]");
        if (removeFile && !sending.has(key)) {
          const selected = attachments(panel).filter((_, index) => index !== Number(removeFile.dataset.inquiryFileRemove));
          files.set(draftKey(panel), selected);
          fileErrors.delete(draftKey(panel));
          update(panel);
          panel.querySelector("#inquiry-files")?.focus({ preventScroll: true });
          return;
        }
        const button = event.target.closest("[data-inquiry-action]");
        if (!button) return;
        const { inquiryAction: action } = button.dataset;
        if (action === "collapse") {
          closeEditor(panel);
          return;
        }
        if (action === "expand") {
          if (fullScreen.matches) {
            expanded.modal = true;
            expanded.disclosed = true;
          } else {
            expanded.panel = !expanded.panel;
          }
          sizeEditor(panel);
          panel.querySelector("#inquiry-form input[type=text], #inquiry-form textarea, #inquiry-form select")?.focus({ preventScroll: true });
          return;
        }
        if (sending.has(key)) return;

        const entry = read(panel);
        if (action === "retry") {
          if (entry?.state !== "uncertain" || (server && server !== entry.body.expected_server_id)) return;
          const old = JSON.parse(entry.body.answer);
          const changedAnswer = entry.draft && Object.keys(old).some(field =>
            JSON.stringify(entry.draft[field]) !== JSON.stringify(old[field]));
          const changedFiles = id === entry.id &&
            JSON.stringify(attachments(panel, entry)) !== JSON.stringify(entry.body.attachments || []);
          const changed = changedAnswer || changedFiles;
          if (changed && !window.confirm("Retry the original answer? If the server saved it, your edits will be discarded.")) return;
          void deliver(panel, entry);
        } else if (action === "remove") {
          try { write(panel, null); } catch { return; }
          drafts.delete(draftKey(panel));
          panel.querySelector("#inquiry-form")?.reset();
          update(panel);
          panel.querySelector(mobile.matches ? "#inquiry-disclosure" :
            "[data-answer-field] :is(input, textarea, select)")?.focus();
        } else {
          button.disabled = true;
          actionErrors.delete(key);
          try {
            await request(path(panel, id, action), { method: "POST", body: "{}" });
            await refresh(key);
          } catch (error) {
            actionErrors.set(key, error.message);
            update(surface());
          } finally { button.disabled = false; }
        }
      });

      fragment.addEventListener("cancel", event => {
        if (event.target.id !== "inquiry-dialog") return;
        event.preventDefault();
        closeEditor(event.target.closest("[data-inquiry-surface]"));
      }, true);
      fragment.addEventListener("keydown", event => {
        if (event.key !== "Escape") return;
        const menu = event.target.closest(".inquiry-menu[open]");
        if (menu) {
          event.stopPropagation();
          event.preventDefault();
          menu.open = false;
          menu.querySelector("summary").focus();
        }
      });
      const resize = () => { if (surface()) sizeEditor(surface()); };
      mobile.addEventListener("change", resize);
      fullScreen.addEventListener("change", resize);
      window.addEventListener("storage", event => {
        if (event.key?.startsWith(prefix)) { update(surface()); controls(); }
      });

      return {
        mount: restoreDraft => update(surface(), restoreDraft),
        blocksComposer() {
          const panel = surface();
          return Boolean(panel && (panel.querySelector("[data-inquiry-editor]") || read(panel)?.state === "uncertain"));
        },
        retireId() { const panel = surface(); return panel?.dataset.dismissed === "true" ? panel.dataset.id : ""; }
      };
    };
  JS
end
