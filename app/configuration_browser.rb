# frozen_string_literal: true

module TnextConfigurationBrowser
  STYLE = <<~CSS
    .configuration-card { min-width: 0; border: 1px solid var(--border); border-radius: 8px; padding: 12px; margin: 10px 0; }
    .configuration-card h3 { margin: 0 0 8px; font-size: 1rem; }
    .configuration-card [role="status"]:empty { display: none; }
    .configuration-card [role="alert"] { color: var(--ink); }
    .configuration-card label { display: grid; gap: 4px; margin-bottom: 8px; }
    .configuration-card textarea, .configuration-card input { max-width: 100%; min-height: 44px; padding: 8px; border: 1px solid var(--border); border-radius: 6px; color: var(--ink); background: var(--canvas); font: inherit; }
    .configuration-card textarea { width: 100%; resize: vertical; }
    .configuration-actions { display: flex; flex-wrap: wrap; gap: 8px; }
    #managed-prompt-settings summary small { display: block; color: var(--muted); }
    .managed-prompt-group { margin-block: 16px; }
    .managed-prompt-group h4 { margin: 0; font-size: .8rem; text-transform: uppercase; }
    .managed-prompt-group p { margin: 4px 0 8px; color: var(--muted); }
    .managed-prompt {
      padding: var(--ds-space-2);
      border: 1px solid var(--ds-border-default);
      border-radius: 8px;
      overflow-wrap: anywhere;
    }
    .managed-prompt + .managed-prompt { margin-top: var(--ds-space-2); }
    .managed-prompt-values { display: flex; flex-wrap: wrap; gap: var(--ds-space-3); }
    .managed-prompt-values > div { flex: 1 1 18rem; min-width: 0; }
    .managed-prompt-values pre {
      margin: 0;
      padding: var(--ds-space-2);
      max-height: 14rem;
      overflow: auto;
      white-space: pre-wrap;
      font: inherit;
      background: var(--ds-background-surface-raised);
      border-radius: 6px;
    }
    .managed-prompt button { margin-top: var(--ds-space-2); }
    #managed-prompt-settings .configuration-actions { justify-content: flex-end; }
    [data-style-preview] { white-space: pre-wrap; overflow-wrap: anywhere; }
    [data-style-preview]:empty { display: none; }
    [data-loop-row] summary { overflow-wrap: anywhere; }
    [data-loop-defaults] input { width: max-content; }
  CSS

  SCRIPT = <<~'JS'
    function mountConfigurationSettings(request, root) {
      const savedTemplates = new WeakMap();
      function feedback(card, key, text) {
        const node = card.querySelector("[data-configuration-" + key + "]");
        node.hidden = !text;
        node.textContent = text;
      }

      async function change(card, url, method, data, controls, applied) {
        if (card.dataset.saving) return;
        card.dataset.saving = "true";
        controls.forEach(control => { control.disabled = true; });
        feedback(card, "error", "");
        feedback(card, "status", "Saving…");
        try {
          const result = await request(url, { method, body: data === undefined ? undefined : JSON.stringify(data) });
          controls.forEach(control => { control.disabled = false; });
          if (card.isConnected) {
            const message = applied(result);
            feedback(card, "status", method === "GET" ? message : "");
            if (method !== "GET") announceAction(message);
          }
        } catch (error) {
          feedback(card, "status", "");
          feedback(card, "error", error.message);
          if (error.status === 409) {
            const alert = card.querySelector("[data-configuration-error]");
            const reload = document.createElement("button");
            reload.type = "button";
            reload.textContent = "Reload saved settings";
            alert.append(" ", reload);
            reload.onclick = () => {
              const endpoint = card.matches("[data-loop-defaults], [data-loop-templates]") ? "/settings/session-loops" : url;
              void change(card, endpoint, "GET", undefined, controls, result => {
                if (result.response_style) {
                  const form = card.querySelector("[data-style-form]");
                  const draft = form.elements.content.value;
                  const editing = !form.hidden;
                  updateStyle(card, result.response_style);
                  if (editing) {
                    form.elements.content.value = draft;
                    styleEditor(card, true);
                    return "Saved response style loaded. Your draft is still in the editor. Cancel to see the saved text.";
                  }
                } else if (result.managed_prompts) {
                  updatePrompts(card, result.managed_prompts, true);
                } else {
                  const settings = result.session_loops;
                  if (card.matches("[data-loop-templates]")) {
                    savedTemplates.set(card, settings.prompt_templates);
                    card.dataset.version = settings.templates_version;
                  } else {
                    card.dataset.version = settings.defaults_version;
                    card.elements.interval_minutes.defaultValue = settings.interval_minutes;
                    card.elements.end_time.defaultValue = settings.end_time;
                  }
                }
                return "Saved settings loaded. Review your draft before saving.";
              });
            };
          }
        } finally {
          controls.forEach(control => { control.disabled = false; });
          delete card.dataset.saving;
        }
      }

      function styleEditor(card, open) {
        const form = card.querySelector("[data-style-form]");
        card.querySelector("[data-style-summary]").hidden = open;
        form.hidden = !open;
        if (open) form.elements.content.focus();
        else card.querySelector("[data-style-edit]").focus();
      }

      function updateStyle(card, data) {
        const form = card.querySelector("[data-style-form]");
        card.dataset.revision = data.revision;
        form.elements.content.defaultValue = data.content;
        form.reset();
        card.querySelector("[data-style-edit]").textContent = data.exists ? "Edit response style" : "Add response style";
        form.querySelector('[type="submit"]').textContent = data.exists ? "Save response style" : "Create response style";
        card.querySelector("[data-style-remove]").hidden = !data.exists;
        card.querySelector("[data-style-confirm]").hidden = true;
        card.querySelector("[data-style-preview]").textContent = Array.from(data.content.trim()).slice(0, 180).join("");
        styleEditor(card, false);
      }

      function updatePrompts(form, settings, keepDraft, resetKey) {
        form.dataset.revision = settings.revision;
        for (const field of form.querySelectorAll("textarea")) {
          const saved = settings.prompts[field.name];
          const preserve = keepDraft && field.name !== resetKey && field.value !== field.defaultValue;
          const value = preserve ? field.value : saved;
          field.defaultValue = saved;
          field.value = value;
          const row = field.closest(".managed-prompt");
          const baseline = settings.defaults[field.name];
          row.querySelector("[data-prompt-default]").textContent = baseline;
          row.querySelectorAll("[data-prompt-override], [data-prompt-comparison], [data-prompt-reset]")
            .forEach(node => { node.hidden = saved === baseline; });
        }
      }

      function savePrompts(form, resetKey) {
        const prompts = resetKey
          ? { [resetKey]: form.elements[resetKey].closest(".managed-prompt").querySelector("[data-prompt-default]").textContent }
          : Object.fromEntries(new FormData(form));
        const data = { prompts, revision: form.dataset.revision };
        void change(form, "/settings/managed-prompts", "PATCH", data, [...form.elements], result => {
          updatePrompts(form, result.managed_prompts, Boolean(resetKey), resetKey);
          if (![...form.querySelectorAll("textarea")].some(field => field.value !== field.defaultValue)) {
            delete form.dataset.draft;
          }
          if (!resetKey) return "Tycho prompts saved.";
          form.elements[resetKey].focus();
          return "Reset " + resetKey.replaceAll("_", " ") + " to default.";
        });
      }

      function templateRows(form, fromDefaults = false) {
        return [...form.querySelectorAll("[data-loop-row]")].map(row => Object.fromEntries(
          ["key", "name", "prompt"].map(field => [field, row.querySelector('[name="template_' + field + '"]')
            [fromDefaults ? "defaultValue" : "value"]])
        ));
      }

      function appendTemplate(form, entry) {
        const row = form.querySelector("template").content.firstElementChild.cloneNode(true);
        if (entry) {
          row.querySelector("summary").textContent = entry.name;
          for (const field of ["key", "name", "prompt"]) {
            row.querySelector('[name="template_' + field + '"]').defaultValue = entry[field];
          }
        }
        form.querySelector("[data-loop-rows]").append(row);
        return row;
      }

      function renderTemplates(form, rows) {
        form.querySelector("[data-loop-rows]").replaceChildren();
        rows.forEach(row => appendTemplate(form, row));
        form.closest("details").querySelector("[data-loop-template-count]").textContent = "(" + rows.length + ")";
      }

      root.addEventListener("input", event => {
        const form = event.target.closest("#managed-prompt-settings-form, [data-loop-defaults], [data-loop-templates]");
        if (form) form.dataset.draft = "true";
      });

      function loopTemplateAction(form, button) {
        if (form.dataset.saving) return;
        if (!savedTemplates.has(form)) savedTemplates.set(form, templateRows(form, true));
        form.dataset.draft = "true";
        if (button.hasAttribute("data-loop-add")) {
          const row = appendTemplate(form);
          row.open = true;
          row.querySelector('[name="template_name"]').focus();
        }
        if (button.hasAttribute("data-loop-remove")) {
          button.closest("[data-loop-row]").remove();
          form.querySelector("[data-loop-add]").focus();
        }
        if (button.hasAttribute("data-loop-cancel")) {
          delete form.dataset.draft;
          renderTemplates(form, savedTemplates.get(form));
          feedback(form, "error", "");
          feedback(form, "status", "");
        }
      }

      root.addEventListener("click", event => {
        const card = event.target.closest("[data-response-style]");
        const button = event.target.closest("button");
        if (button?.hasAttribute("data-prompt-reset")) {
          savePrompts(button.form, button.dataset.promptReset);
          return;
        }
        const loopTemplates = button?.closest("[data-loop-templates]");
        if (loopTemplates) loopTemplateAction(loopTemplates, button);
        if (!card || !button || card.dataset.saving) return;
        const confirmation = card.querySelector("[data-style-confirm]");
        feedback(card, "error", "");
        feedback(card, "status", "");
        if (button.hasAttribute("data-style-edit")) styleEditor(card, true);
        if (button.hasAttribute("data-style-cancel")) {
          card.querySelector("form").reset();
          styleEditor(card, false);
        }
        if (button.hasAttribute("data-style-remove")) {
          confirmation.hidden = false;
          confirmation.querySelector("[data-style-cancel-remove]").focus();
        }
        if (button.hasAttribute("data-style-cancel-remove")) {
          confirmation.hidden = true;
          card.querySelector("[data-style-remove]").focus();
        }
        if (button.hasAttribute("data-style-delete")) {
          void change(card, "/settings/response-style", "DELETE", { revision: card.dataset.revision }, [...card.querySelectorAll("button")], result => {
            updateStyle(card, result.response_style);
            return "Response style removed.";
          });
        }
      });

      function saveLoopSettings(form) {
        const templates = form.matches("[data-loop-templates]");
        const endpoint = "/settings/session-loops/" + (templates ? "prompt-templates" : "defaults");
        const data = templates ? { prompt_templates: templateRows(form) } : Object.fromEntries(new FormData(form));
        data.version = form.dataset.version;
        void change(form, endpoint, "PATCH", data, [...form.elements], ({ session_loops: settings }) => {
          delete form.dataset.draft;
          if (templates) {
            savedTemplates.set(form, settings.prompt_templates);
            form.dataset.version = settings.templates_version;
            renderTemplates(form, settings.prompt_templates);
            form.querySelector('[type="submit"]').focus();
            return "Prompt templates saved.";
          }
          form.dataset.version = settings.defaults_version;
          form.elements.interval_minutes.defaultValue = settings.interval_minutes;
          form.elements.end_time.defaultValue = settings.end_time;
          form.reset();
          return "Loop defaults saved.";
        });
      }

      root.addEventListener("reset", event => {
        const form = event.target;
        if (!form.matches("[data-loop-defaults]")) return;
        delete form.dataset.draft;
        feedback(form, "error", "");
        feedback(form, "status", "");
      });

      root.addEventListener("submit", event => {
        const form = event.target;
        if (form.matches("[data-loop-defaults], [data-loop-templates]")) {
          event.preventDefault();
          saveLoopSettings(form);
          return;
        }
        if (form.id === "managed-prompt-settings-form") {
          event.preventDefault();
          savePrompts(form);
          return;
        }
        if (!form.matches("[data-style-form]")) return;
        event.preventDefault();
        const card = form.closest("[data-response-style]");
        const data = { content: form.elements.content.value, revision: card.dataset.revision };
        void change(card, "/settings/response-style", "PATCH", data, [...form.elements], result => {
          updateStyle(card, result.response_style);
          return "Response style saved.";
        });
      });
    }
  JS
end
