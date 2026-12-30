# frozen_string_literal: true

module TnextComposerSkillsBrowser
  STYLE = <<~CSS
    #task-skill-picker:popover-open { display: flex; flex-direction: column; gap: 6px; }
    #task-skill-status { margin: 0; font-size: 12px; color: var(--muted); }
    #task-skill-options { display: grid; min-height: 0; overflow: auto; gap: 6px; }
    #task-skill-options[data-token] [aria-selected="true"] { background: var(--selected); }
    #task-skill-options button { text-align: start; overflow-wrap: anywhere; min-height: 36px; padding: 4px 8px; border-radius: 8px; }
    #task-skill-status:empty { display: none; }
  CSS

  SCRIPT = <<~'JS'
    window.mountComposerSkills = ({ form, input, request, agentKey, changed }) => {
      const trigger = form.querySelector("#task-skill-button");
      const panel = form.querySelector("#task-skill-picker");
      const list = panel.querySelector("[role=listbox]");
      const status = panel.querySelector("[role=status]");
      let mode = "", token, index = 0, generation = 0, composing = false, catalog, pending;

      function close(restore = false, save = true) {
        if (!mode) return;
        if (restore) (mode === "picker" ? trigger : input).focus({ preventScroll: true });
        mode = "";
        generation++;
        panel.hidePopover();
        trigger.setAttribute("aria-expanded", "false");
        input.removeAttribute("aria-activedescendant");
        list.removeAttribute("aria-activedescendant");
        if (save) changed();
      }

      function requestSkills(key, refresh = false) {
        if (catalog?.key === key && !refresh) return Promise.resolve(catalog);
        if (pending?.key === key) return pending.promise;
        const promise = request("/agents/" + encodeURIComponent(key) + "/skills")
          .then(data => {
            if (agentKey() === key) catalog = { key, ...data };
            return { key, ...data };
          }).finally(() => { if (pending?.promise === promise) pending = null; });
        pending = { key, promise };
        return promise;
      }

      function render(data, query, message = "") {
        const search = query.toLowerCase();
        const matches = (data?.skills || []).filter(skill => skill.name.toLowerCase().includes(search));
        const options = matches.sort((a, b) => {
          const starts = name => Number(name.toLowerCase().startsWith(search));
          return starts(b.name) - starts(a.name) || a.name.localeCompare(b.name);
        });
        list.replaceChildren();
        index = Math.min(index, Math.max(0, options.length - 1));
        for (const [position, skill] of options.entries()) {
          const option = document.createElement("button");
          option.type = "button";
          option.role = "option";
          option.id = "task-skill-option-" + position;
          option.tabIndex = mode === "picker" ? 0 : -1;
          option.textContent = data.trigger + skill.name;
          option.addEventListener("pointerdown", event => event.preventDefault());
          option.addEventListener("click", () => insert(option.textContent));
          list.append(option);
        }
        status.textContent = message || (options.length ? "" : data?.skills?.length ?
          "No matching skills." : "No skills discovered for this workspace.");
        status.dataset.error = String(message.startsWith("Skills unavailable"));
        highlight();
      }

      function highlight(scroll = false) {
        const option = list.children[index];
        for (const item of list.children) item.setAttribute("aria-selected", String(item === option));
        const active = mode === "picker" ? list : input;
        if (option) active.setAttribute("aria-activedescendant", option.id);
        else active.removeAttribute("aria-activedescendant");
        if (scroll) option?.scrollIntoView({ block: "nearest" });
      }

      function insert(value) {
        const start = mode === "token" ? token.start : input.selectionStart;
        const end = mode === "token" ? token.end : input.selectionEnd;
        input.setRangeText(value + " ", start, end, "end");
        close(false);
        input.focus({ preventScroll: true });
        input.dispatchEvent(new Event("input", { bubbles: true }));
      }

      async function show(next, focus = false) {
        const key = agentKey();
        if (!key || trigger.disabled || form.hidden) return;
        const id = ++generation;
        mode = next;
        index = 0;
        panel.showPopover();
        trigger.setAttribute("aria-expanded", String(next === "picker"));
        list.toggleAttribute("data-token", next === "token");
        if (next === "picker") {
          if (focus) trigger.focus({ preventScroll: true });
          changed();
        }
        render(null, "", "Loading skills…");
        try {
          const data = await requestSkills(key, next === "picker");
          if (generation !== id || key !== agentKey()) return;
          if (next === "token" && !token.value.startsWith(data.trigger)) {
            close();
            return;
          }
          const query = next === "picker" ? "" : token.value.slice(data.trigger.length);
          render(data, query);
        } catch (error) {
          if (generation === id) render(null, "", "Skills unavailable. " + error.message);
        }
      }

      function typed() {
        if (composing || mode === "picker" || input !== document.activeElement) return;
        const caret = input.selectionStart;
        const value = input.value;
        const word = value.slice(0, caret).match(/(?:^|\s)(\S+)$/)?.[1];
        if (caret !== input.selectionEnd || !word || !/^[$/]/.test(word) || trigger.disabled) {
          close();
          return;
        }
        const knownTrigger = catalog?.key === agentKey() && catalog.trigger;
        if (knownTrigger && !word.startsWith(knownTrigger)) {
          close();
          return;
        }
        const rest = value.slice(caret).match(/^\S*/)[0];
        token = { start: caret - word.length, end: caret + rest.length, value: word };
        void show("token");
      }

      trigger.addEventListener("click", () => mode === "picker" ? close(true) : void show("picker", true));
      input.addEventListener("input", typed);
      input.addEventListener("compositionstart", () => { composing = true; close(); });
      input.addEventListener("compositionend", () => { composing = false; typed(); });
      form.addEventListener("keydown", event => {
        if (!mode || event.defaultPrevented || event.isComposing || event.keyCode === 229) return;
        if (event.key === "Escape") {
          event.preventDefault();
          close(true);
        } else if (([input, trigger].includes(event.target) || list.contains(event.target)) && list.children.length) {
          if (event.key === "ArrowDown" || event.key === "ArrowUp") {
            event.preventDefault();
            const step = event.key === "ArrowDown" ? 1 : -1;
            if (event.target === trigger) index = step > 0 ? -1 : 0;
            else if (list.contains(event.target)) index = Array.from(list.children).indexOf(event.target);
            index = (index + step + list.children.length) % list.children.length;
            highlight(true);
            if (mode === "picker") list.children[index].focus();
          } else if ((event.key === "Enter" && event.target !== trigger && !list.contains(event.target) || event.key === "Tab" && mode === "token" && !event.shiftKey) &&
              !event.metaKey && !event.ctrlKey && !event.altKey && !event.shiftKey) {
            event.preventDefault();
            list.children[index]?.click();
          }
        } else if (mode && event.target === input && event.key === "Enter" &&
            !event.metaKey && !event.ctrlKey && !event.altKey && !event.shiftKey) {
          event.preventDefault();
        }
      }, true);
      document.addEventListener("pointerdown", event => {
        if (mode && !panel.contains(event.target) && !trigger.contains(event.target) && (mode === "picker" || event.target !== input)) close();
      });
      document.addEventListener("keydown", event => {
        if (mode && event.key === "Escape" && !event.defaultPrevented && !form.contains(event.target)) {
          event.preventDefault();
          close(true);
        }
      });
      input.addEventListener("pointerup", () => { if (mode === "token") typed(); });
      return { close, controls(disabled) {
        trigger.disabled = disabled;
        if (disabled) close(false, false);
      }, snapshot() { return mode === "picker" ? "" : null; },
      restore(value, focus) { if (typeof value === "string") void show("picker", focus); } };
    };
  JS
end
