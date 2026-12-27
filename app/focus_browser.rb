# frozen_string_literal: true

module TnextFocusBrowser
  STYLE = <<~CSS
    #task-focus {
      --focus-ring: color-mix(in srgb, var(--accent) 68%, var(--border));
      --focus-soft: #44475a;
      --focus-info: var(--theme-info, #8be9fd);
      --focus-danger: var(--theme-danger, #ff5555);
      border: 1px solid var(--border); border-radius: 12px; min-width: 0; height: 100%;
      background: var(--panel); container-type: inline-size; display: flex; flex-direction: column;
    }
    [data-appearance="light"] #task-focus {
      --focus-soft: #d8dee9; --focus-info: var(--theme-info, #4c566a); --focus-danger: var(--theme-danger, #8c3045);
    }
    [data-focus-board] { flex: 1; min-height: 0; display: flex; flex-direction: column; }
    #task-focus [data-focus-status]:not(.sr-only) { padding: 8px 16px; color: var(--focus-danger); }
    #task-focus [data-focus-status]:empty { display: none; }
    .focus-empty { position: relative; overflow: auto; flex: 1; display: flex; flex-direction: column; justify-content: center;
      align-items: center; text-align: center; gap: 16px; padding: 24px; color: var(--muted); }
    .focus-empty button { max-width: 100%; border: 0; padding: 0; background: transparent; }
    .focus-empty img { display: block; max-width: 100%; height: auto; }
    .focus-heading, .focus-actions, .focus-form-actions { display: flex; align-items: center; gap: 12px; }
    .focus-heading { position: relative; z-index: 5; justify-content: space-between; padding: 12px 16px; }
    .focus-heading > div:first-child { display: flex; align-items: baseline; flex-wrap: wrap; gap: 4px 12px; }
    #task-focus .focus-heading h2 { margin: 0; font-size: 16px; }
    .focus-heading > div:first-child span { color: var(--muted); font-size: 12px; }
    .focus-actions { flex: none; justify-content: end; }
    .focus-groups { padding: 0 12px 16px; overflow: auto; overscroll-behavior: contain; overflow-anchor: none; }
    .focus-group { position: relative; padding: 16px; border-radius: 14px; background: color-mix(in srgb, var(--accent) 8%, var(--panel)); }
    .focus-group:has(.focus-disclosure[aria-expanded="true"])::before {
      content: ""; position: absolute; inset: 42px auto 38px 37px; width: 2px; pointer-events: none;
      background: color-mix(in srgb, var(--accent) 42%, transparent); }
    .focus-group + .focus-group { margin-top: 12px; }
    .focus-group-heading, .focus-item-row { display: flex; align-items: start; }
    .focus-group-heading { gap: 2px; }
    .focus-group-heading details { align-self: center; margin-left: 6px; }
    .focus-items, .focus-attachments { list-style: none; margin: 16px 0 0; padding: 0; }
    .focus-items > li { font-size: 14px; }
    .focus-items > li + li { margin-top: 8px; }
    .focus-item-row { gap: 4px; }
    .focus-check { position: relative; display: grid; place-items: center; flex: 0 0 44px; height: 44px; cursor: pointer; }
    .focus-check input { position: relative; z-index: 1; appearance: none; width: 16px; height: 16px; margin: 0;
      border: 2px solid var(--focus-ring); border-radius: 4px; background: var(--panel); cursor: pointer; }
    .focus-check input:checked { border-color: var(--accent);
      background: var(--accent) url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16'%3E%3Cpath d='m3.5 8 2.7 2.7 6.3-6.1' fill='none' stroke='white' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'/%3E%3C/svg%3E") center / 12px no-repeat; }
    .focus-check:has(:disabled), .focus-check input:disabled { cursor: default; }
    .focus-check input:focus-visible { outline: 2px solid var(--ink); outline-offset: 4px; }
    .focus-entry-copy { flex: 1; min-width: 0; display: grid; align-content: center; justify-items: start; min-height: 44px;
      padding: 10px; text-align: start; overflow-wrap: anywhere; border: 0; border-radius: 4px; background: transparent; }
    .focus-entry-copy > * { display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2;
      overflow: hidden; max-width: 100%; }
    .focus-entry-copy span { color: var(--muted); font-size: 13px; white-space: pre-wrap; }
    .focus-group-heading .focus-entry-copy strong { font-weight: 400; }
    .focus-group-heading .focus-entry-copy span { margin-top: 4px; }
    .focus-item-row:has(input:checked) strong { color: var(--muted); text-decoration: line-through; }
    .focus-disclosure { display: grid; place-items: center; flex: 0 0 44px; padding: 0; height: 44px; position: relative;
      border: 2px solid var(--focus-ring); border-radius: 50%; color: var(--muted); background: var(--panel); }
    .focus-disclosure[data-icon="todo_done"] { color: var(--accent); }
    .focus-disclosure[data-icon="blocked"] { color: var(--focus-danger); }
    /* Keep the entire 44px target clickable around the circular status mark. */
    .focus-disclosure::before { content: ""; position: absolute; inset: -2px; }
    .focus-disclosure:hover { color: var(--ink); }
    .focus-disclosure:focus-visible { outline: none; border-color: var(--ink); color: var(--panel); background: var(--ink); }
    .focus-disclosure > .icon { width: 18px; height: 18px; }
    .focus-caret { position: absolute; inset: auto -3px -3px auto; display: grid; place-items: center;
      width: 18px; height: 18px; border: 1px solid var(--ink); border-radius: 50%; background: var(--panel); color: var(--ink); }
    .focus-caret .icon { stroke-width: 2.5; }
    .focus-disclosure[aria-expanded="true"] .focus-caret .icon { transform: rotate(90deg); }
    .focus-actions button, .focus-file button, .focus-group :is([data-focus-action="delete-item"], [data-focus-action="add"]) {
      display: grid; place-items: center; flex: none; width: 44px; min-height: 44px; padding: 0; border: 0; background: transparent; }
    [data-focus-board] button[data-focus-action]:is(:hover, :active) { color: var(--accent); }
    [data-focus-action="bulk"]:not([data-expand]) .icon + .icon, [data-focus-action="bulk"][data-expand] .icon:first-child { display: none; }
    .focus-group [data-focus-action="add"] .icon { position: relative; box-sizing: content-box; padding: 2px; background: var(--panel);
      border: 2px solid var(--focus-ring); border-radius: 50%; }
    .focus-edit { flex: 1; min-width: 0; display: grid; gap: 6px; }
    .focus-edit textarea { width: 100%; min-width: 0; min-height: 44px; padding: 8px 10px; font: inherit; line-height: 1.5;
      color: var(--ink); background: var(--canvas); border: 1px solid var(--border); border-radius: 8px; }
    .focus-edit textarea::placeholder { color: var(--muted); opacity: .8; }
    .focus-form-actions { justify-content: end; }
    /* Align with the item title after the 44px checkbox, 4px gap and 10px text inset. */
    .focus-no-items { min-height: 44px; display: flex; align-items: center; padding-inline-start: 58px; color: var(--muted); }
    .focus-attachments { display: grid; grid-template-columns: minmax(0, 1fr); gap: 12px; margin: 12px 0 0 58px; }
    .focus-attachments li { display: flex; min-width: 0; margin: 0; padding: 0; font-size: 13px; overflow-wrap: anywhere; }
    #task-focus .focus-attachments :is(.focus-file, .focus-link, .focus-unavailable) {
      border: 1px solid var(--border); border-radius: 8px; background: color-mix(in srgb, var(--focus-soft) 72%, transparent); }
    #task-focus .focus-attachments a { display: grid; grid-template-columns: 32px minmax(0, 1fr); align-items: center;
      flex: 1; min-width: 0; padding: 10px; gap: 2px 10px; color: var(--ink); text-decoration: none; }
    #task-focus .focus-attachments a .icon { grid-row: span 2; justify-self: center; color: var(--focus-info); }
    .focus-attachments small { color: var(--muted); font-size: 12px; }
    #task-focus .focus-attachments :is(.focus-file, .focus-link):is(:hover, :focus-within) {
      border-color: color-mix(in srgb, var(--focus-info) 60%, var(--border));
      background: color-mix(in srgb, var(--focus-info) 10%, var(--focus-soft)); }
    .focus-file button { border-left: 1px solid var(--border); border-radius: 0; }
    .focus-unavailable { width: 100%; display: flex; gap: 10px; align-items: center; text-align: start; padding: 10px; }
    .focus-unavailable .icon { flex: none; }
    .focus-completed { padding: 4px 12px 16px; }
    .focus-group + .focus-completed { margin-top: 12px; }
    #task-focus .focus-completed h3 { margin: 0 0 8px; font-size: 13px; letter-spacing: .05em; color: var(--muted); text-transform: uppercase; }
    .focus-completed .focus-items { margin-top: 8px; }
    [data-focus-menu] { position: relative; flex: none; }
    [data-focus-menu] summary { display: grid; place-items: center; width: 44px; height: 44px; cursor: pointer; border-radius: 8px; }
    [data-focus-menu] summary::-webkit-details-marker { display: none; }
    [data-focus-menu]:is([open], :hover) summary { background: color-mix(in srgb, var(--focus-soft) 72%, transparent); }
    .focus-menu { overflow-y: auto; position: absolute; right: 0; top: calc(100% + 4px); z-index: 4; display: grid; width: max-content;
      max-width: min(220px, 70vw); background: var(--panel); border: 1px solid var(--border); border-radius: 8px; box-shadow: var(--shadow); }
    :root[data-theme="dracula"] .focus-menu { background: rgb(31 32 41 / 96%); }
    .focus-menu button { display: grid; grid-template-columns: 24px minmax(0, 1fr); align-items: center; gap: 10px;
      min-height: 44px; text-align: start; padding: 10px; border-radius: 6px;
      border: 0; background: transparent; }
    .focus-menu button span { font-size: 15px; font-weight: 700; line-height: 1.15; }
    .focus-menu :is([data-focus-action="delete-group"], [data-focus-action="clear"]) .icon { color: inherit; }
    .focus-menu button + button { margin-top: 2px; }
    .focus-menu .icon { color: var(--muted); width: 18px; height: 18px; flex: none; }
    .focus-mobile-menu { display: none; }
    .focus-mobile-menu > summary { border: 1px solid var(--border); }
    @container (max-width: 320px) {
      .focus-attachments .focus-file { flex-wrap: wrap; }
      #task-focus .focus-file a { flex-basis: 100%; }
      .focus-file button { flex: 1; border: 0; border-top: 1px solid var(--border); }
      .focus-file button + button { border-left: 1px solid var(--border); }
    }
    @container (min-width: 640px) {
      .focus-attachments { grid-template-columns: repeat(2, minmax(0, 1fr)); }
    }
    @container (min-width: 960px) {
      .focus-attachments { grid-template-columns: repeat(3, minmax(0, 1fr)); }
    }
    @media (forced-colors: active) {
      .focus-check input { appearance: auto; }
    }
    @media (min-width: 900px) {
      #task-focus:has(.focus-groups) { background: transparent; }
      .focus-disclosure { align-self: center; }
    }
    [data-focus-dialog] { width: min(430px, calc(100% - 36px)); }
    [data-focus-dialog] form, [data-focus-new-field] { display: grid; gap: 8px; }
    [data-focus-dialog] h3, [data-focus-dialog] p { margin: 0; }
    [data-focus-dialog] p:empty { display: none; }
    [data-focus-new-field] input { min-width: 0; }
    @media (max-width: 899px) {
      .focus-heading { align-items: start; }
      .focus-actions { display: none; }
      .focus-mobile-menu { display: block; }
      .focus-edit textarea, [data-focus-new-field] input { font-size: 16px; }
    }
  CSS

  SCRIPT = <<~'JS'
    window.TnextFocusBrowser = {
      mount({ view, request }) {
        const panel = document.getElementById("task-focus");
        const board = panel.querySelector("[data-focus-board]");
        const status = panel.querySelector("[data-focus-status]");
        const dialog = panel.querySelector("dialog");
        const states = new Map();
        const equal = (a, b) => JSON.stringify(a) === JSON.stringify(b);
        const docPath = key => "/agents/" + encodeURIComponent(key) + "/focus";
        const uiPath = key => "/ui/fragments" + docPath(key);
        const checkboxContexts = new WeakMap();
        let state, editor, confirmation, onInitialRead, boardPanel, heldCheck;

        function select(key) {
          if (state?.key === key || (!key && !state)) return;
          if (dialog.open) dialog.close();
          editor = null;
          heldCheck = null;
          confirmation = null;
          state = null;
          if (key) {
            if (!states.has(key)) states.set(key, { key, groups: new Map() });
            state = states.get(key);
          }
          status.classList.remove("sr-only");
          status.textContent = "";
          boardPanel = state?.panel;
          board.innerHTML = boardPanel?.html || "";
          syncGroups();
        }

        function park() {
          view.append(panel);
          panel.hidden = true;
        }

        function attach(result, ready) {
          const slot = result.querySelector("[data-focus-slot]");
          if (!slot || !state) return;
          slot.append(panel);
          panel.hidden = false;
          onInitialRead = ready;
          if (state.panel) ready(state.panel.focus.sections.length > 0);
          else if (!state.loading) void load(state);
        }

        function groupNodes() {
          return [...board.querySelectorAll("[data-focus-group]")];
        }

        function setGroup(group, open) {
          const trigger = group.querySelector("[data-focus-disclosure]");
          group.querySelector(".focus-items").hidden = !open;
          trigger.setAttribute("aria-expanded", String(open));
          trigger.setAttribute("aria-label", (open ? "Collapse" : "Expand") + " group: " + trigger.dataset.title);
        }

        function syncGroups() {
          if (!state) return;
          const groups = groupNodes();
          for (const group of groups) {
            const saved = state.groups.get(group.dataset.focusIdentity);
            if (saved !== undefined) setGroup(group, saved);
          }
          const anyOpen = groups.some(group => !group.querySelector(".focus-items").hidden);
          for (const control of board.querySelectorAll('[data-focus-action="bulk"]')) {
            const label = anyOpen ? "Collapse all" : "Expand all";
            control.toggleAttribute("data-expand", !anyOpen);
            if (control.matches('[role="menuitem"]')) control.querySelector("span").textContent = label;
            else {
              control.setAttribute("aria-label", label);
              control.setAttribute("title", label);
            }
          }
        }

        async function load(target, force = false, info = "") {
          if (target.loading) return target.loading;
          if (force && state === target) {
            status.classList.remove("sr-only");
            status.textContent = "Refreshing Focus…";
            panel.setAttribute("aria-busy", "true");
          }
          target.loading = (async () => {
            try {
              const incoming = readPanel(await request(uiPath(target.key)));
              const firstRead = !target.panel;
              restoreDisclosures(target, incoming);
              target.panel = incoming;
              if (state !== target) return;
              paint(target);
              status.textContent = info;
              if (firstRead) onInitialRead?.(incoming.focus.sections.length > 0);
            } catch (error) {
              if (state === target) status.textContent = "Could not refresh Focus. " + error.message;
            } finally {
              target.loading = null;
              if (force && state === target) panel.removeAttribute("aria-busy");
            }
          })();
          return target.loading;
        }

        function readPanel(incoming) {
          if (!Array.isArray(incoming?.focus?.sections) || !Array.isArray(incoming.groups) ||
              incoming.groups.length !== incoming.focus.sections.length || typeof incoming.html !== "string") {
            throw new Error("The server returned an incomplete Focus panel.");
          }
          return incoming;
        }

        function restoreDisclosures(target, incoming, kind, actionGroup) {
          const previous = target.panel;
          if (!previous || previous.focus.revision === incoming.focus.revision) return;
          const groups = new Map();
          previous.focus.sections.forEach((group, index) => {
            const saved = target.groups.get(groupIdentity(previous.focus, index));
            if (saved === undefined) return;
            let next = disclosureIndex(previous.focus, incoming.focus, index);
            if (index === actionGroup && kind !== "delete-group") next = incoming.target?.group ?? next;
            if (index === actionGroup && kind === "delete-group") next = -1;
            if (next >= 0 && !(incoming.groups[next]?.completed && !previous.groups[index].completed)) {
              groups.set(groupIdentity(incoming.focus, next), saved);
            }
          });
          target.groups = groups;
        }

        function paint(target, savedControl) {
          if (target !== state || editor || heldCheck || dialog.open) return;
          const incoming = target.panel;
          if (boardPanel?.focus.revision === incoming?.focus.revision && boardPanel?.html === incoming?.html) return;
          const active = board.contains(document.activeElement) ? document.activeElement : null;
          const previous = active && changeContext(active);
          let location = savedControl || target.nextControl;
          if (!location && previous && Number.isInteger(previous.group)) {
            location = boardPanel.focus.revision === incoming.focus.revision ? previous :
              { group: disclosureIndex(boardPanel.focus, incoming.focus, previous.group) };
          }
          target.nextControl = null;
          const control = active?.matches("[data-focus-check]") ? "[data-focus-check]" :
            active?.matches("[data-focus-disclosure]") ? "[data-focus-disclosure]" :
            active?.matches('[data-focus-action="edit"]') ? '[data-focus-action="edit"]' :
            active?.matches('[data-focus-action="refresh"]') ? '[data-focus-action="refresh"]' :
            active?.matches("[data-focus-menu] > summary") ? "[data-focus-menu] > summary" : null;
          const top = board.querySelector(".focus-groups")?.scrollTop;
          board.innerHTML = incoming?.html || "";
          boardPanel = incoming;
          syncGroups();
          if (top) board.querySelector(".focus-groups")?.scrollTo(0, top);
          if (!control) return;
          if (active.dataset.focusAction === "refresh") {
            [...board.querySelectorAll(control)].find(node => node.getClientRects().length)?.focus({ preventScroll: true });
          } else if (active.closest(".focus-mobile-menu")) {
            board.querySelector(".focus-mobile-menu > summary")?.focus({ preventScroll: true });
          } else if (location) {
            const group = board.querySelector('[data-focus-group="' + location.group + '"]');
            const item = group?.querySelector('[data-focus-item="' + location.item + '"]');
            const next = (item || group)?.querySelector(control);
            if (next?.getClientRects().length) next.focus({ preventScroll: true });
            else group?.querySelector("[data-focus-disclosure]")?.focus({ preventScroll: true });
          }
        }

        function changeContext(control) {
          return {
            group: Number(control.closest("[data-focus-group]")?.dataset.focusGroup),
            item: Number(control.closest("[data-focus-item]")?.dataset.focusItem),
            original: boardPanel,
          };
        }

        function uniqueIndex(before, after, position, match) {
          const entry = before[position];
          if (!entry || before.filter(candidate => match(candidate, entry)).length !== 1) return -1;
          const candidates = after.flatMap((candidate, index) => match(candidate, entry) ? [index] : []);
          return candidates.length === 1 ? candidates[0] : -1;
        }

        function disclosureIndex(before, after, index) {
          const exact = uniqueIndex(before.sections, after.sections, index, equal);
          return exact >= 0 ? exact : uniqueIndex(before.sections, after.sections, index,
            (a, b) => a.title === b.title && a.subtitle === b.subtitle);
        }

        function groupIdentity(document, index) {
          const title = document.sections[index].title;
          const occurrence = document.sections.slice(0, index).filter(group => group.title === title).length;
          return JSON.stringify([title, occurrence]);
        }

        async function save(kind, change, value) {
          const target = state;
          if (!target || target.saving) return false;
          target.saving = true;
          panel.setAttribute("aria-busy", "true");
          const { group, item, original } = change;
          const operation = { kind, group, item, value, guard: original.groups[group]?.guard };
          if (change.exactRevision) operation.exact_revision = true;
          try {
            if (target.loading) await target.loading;
            const incoming = readPanel(await request(docPath(target.key) + "/operation", {
              method: "PUT", body: JSON.stringify({ revision: original.focus.revision, operation }),
            }));
            restoreDisclosures(target, incoming, kind, group);
            target.panel = incoming;
            const location = incoming.target && { ...incoming.target, original: incoming };
            if (kind === "check" || kind === "group-toggle") target.nextControl = location;
            if (state === target) {
              paint(target);
              status.classList.add("sr-only");
              status.textContent = "Focus saved.";
            }
            return location || true;
          } catch (error) {
            if (state === target) {
              status.classList.remove("sr-only");
              if (error.status === 409) {
                await load(target, false, "Focus changed in another session. Try the action again on the latest Focus.");
              } else {
                status.textContent = "Could not save Focus. " + error.message;
                if (!editor && (!error.status || error.status >= 500)) {
                  const retry = document.createElement("button");
                  retry.type = "button";
                  retry.textContent = "Retry Focus save";
                  retry.addEventListener("click", () => { if (state === target) void save(kind, change, value); });
                  status.append(" ", retry);
                }
              }
            }
            return false;
          } finally {
            target.saving = false;
            if (target === state) panel.removeAttribute("aria-busy");
          }
        }

        function endEdit(restore = true, savedControl = null) {
          if (!editor) return;
          const { control, form } = editor;
          editor = null;
          form.reset();
          for (const field of form.querySelectorAll("textarea")) {
            field.setCustomValidity("");
            field.removeAttribute("aria-invalid");
          }
          form.hidden = true;
          control.hidden = false;
          if (restore || savedControl) control.focus({ preventScroll: true });
          if (state) paint(state, savedControl);
        }

        function validLength(field, limit) {
          const label = field.name === "title" ? "titles" : "subtitles";
          const tooLong = field.value !== field.defaultValue && Array.from(field.value).length > limit;
          const empty = field.name === "title" && !field.value.trim();
          const message = empty ? "Enter a title." : tooLong ? "Focus " + label + " must be " + limit + " characters or fewer." : "";
          field.setCustomValidity(message);
          field.setAttribute("aria-invalid", String(Boolean(message)));
          return !message;
        }

        async function submitEdit(form, restore = true) {
          if (!editor || editor.form !== form) return false;
          const title = form.elements.title;
          const subtitle = form.elements.subtitle;
          const titleValid = validLength(title, 40);
          const subtitleValid = validLength(subtitle, 60);
          if (!titleValid || !subtitleValid) {
            if (restore) form.reportValidity();
            return false;
          }
          const active = editor;
          const draft = [title.value, subtitle.value];
          active.lastAttempt = draft;
          active.pending = { draft, restore };
          if (active.saving) return active.saving;

          active.saving = (async () => {
            let accepted = active.change;
            while (active.pending) {
              const next = active.pending;
              active.pending = null;
              const group = accepted.original.focus.sections[accepted.group];
              const entry = Number.isInteger(accepted.item) ? group.items[accepted.item] : group;
              const value = {
                title: next.draft[0] === title.defaultValue ? entry.title : next.draft[0],
                subtitle: next.draft[1] === subtitle.defaultValue ? entry.subtitle : next.draft[1] || null,
              };
              if (entry.title !== value.title || entry.subtitle !== value.subtitle) {
                accepted = await save("edit", accepted, value);
                if (!accepted || editor !== active) return false;
                active.change = accepted;
                title.defaultValue = next.draft[0];
                subtitle.defaultValue = next.draft[1];
              }
              if (!active.pending && equal([title.value, subtitle.value], next.draft)) {
                endEdit(false, next.restore ? accepted : null);
              }
            }
            return true;
          })();
          try {
            return await active.saving;
          } finally {
            active.saving = null;
          }
        }

        function beginEdit(control) {
          const form = control.nextElementSibling;
          editor = { control, form, change: changeContext(control) };
          control.hidden = true;
          form.hidden = false;
          form.elements.title.focus();
        }

        function openDialog(kind, control, change) {
          confirmation = { kind, change, control };
          const texts = {
            add: ["Add item", "", "Add item"],
            clear: ["Clear all Focus work?", "This deletes every group and item, including completed work.", "Clear all"],
            "delete-group": ["Delete this Focus group?", "This also deletes all items in the group.", "Delete group"],
            "delete-item": ["Delete this Focus item?", "The item will be removed from this group.", "Delete item"],
          };
          const [title, detail, label] = texts[kind];
          dialog.querySelector("h3").textContent = title;
          dialog.querySelector("[data-focus-confirm-description]").textContent = detail;
          const add = kind === "add";
          dialog.querySelector("[data-focus-new-field]").hidden = !add;
          const input = dialog.querySelector("input");
          input.value = "";
          input.setCustomValidity("");
          input.required = add;
          dialog.querySelector('[type="submit"]').textContent = label;
          dialog.showModal();
          (add ? input : dialog.querySelector("[data-focus-dialog-cancel]")).focus();
        }

        dialog.querySelector("[data-focus-dialog-cancel]").addEventListener("click", () => dialog.close());
        dialog.addEventListener("close", () => {
          const trigger = confirmation?.control;
          if (trigger?.isConnected && trigger.getClientRects().length) trigger.focus();
        });
        dialog.addEventListener("submit", event => {
          event.preventDefault();
          const { kind, change } = confirmation;
          const input = dialog.querySelector("input");
          if (kind === "add" && !validLength(input, 40)) return input.reportValidity();
          dialog.close();
          void save(kind, change, input.value);
        });

        function placeGroupMenu(menu) {
          const actions = menu.querySelector(".focus-menu");
          const bounds = menu.closest(".focus-groups").getBoundingClientRect();
          const trigger = menu.getBoundingClientRect();
          actions.style.maxHeight = Math.max(44, bounds.height - 12) + "px";
          const height = actions.offsetHeight;
          const top = trigger.bottom + height + 4 <= bounds.bottom ? trigger.bottom + 4 :
            Math.max(bounds.top + 4, trigger.top - height - 4);
          actions.style.top = (top - trigger.top) + "px";
        }

        board.addEventListener("toggle", event => {
          if (event.target.matches(".focus-group [data-focus-menu][open]")) placeGroupMenu(event.target);
        }, true);

        function repositionGroupMenu() {
          const menu = board.querySelector(".focus-group [data-focus-menu][open]");
          if (!menu) return;
          const bounds = menu.closest(".focus-groups").getBoundingClientRect();
          const trigger = menu.getBoundingClientRect();
          if (trigger.top < bounds.top || trigger.bottom > bounds.bottom) menu.open = false;
          else placeGroupMenu(menu);
        }

        board.addEventListener("scroll", repositionGroupMenu, true);
        window.addEventListener("resize", repositionGroupMenu);

        board.addEventListener("click", async event => {
          if (!state?.panel) return;
          const control = event.target.closest("button");
          if (!control) return;
          const menu = control.closest("[data-focus-menu]");
          if (menu) {
            menu.open = false;
            menu.querySelector("summary").focus();
          }
          if (control.hasAttribute("data-focus-disclosure")) {
            const group = control.closest("[data-focus-group]");
            state.groups.set(group.dataset.focusIdentity, group.querySelector(".focus-items").hidden);
            syncGroups();
          }
          const action = control.dataset.focusAction;
          if (!action) return;
          if (action === "refresh" && !editor && !state.saving) return void load(state, true);
          if (action === "bulk") {
            const groups = groupNodes();
            const open = groups.every(group => group.querySelector(".focus-items").hidden);
            for (const group of groups) state.groups.set(group.dataset.focusIdentity, open);
            return syncGroups();
          }
          if (state.saving) return;
          if (action === "edit") {
            if (!editor) return beginEdit(control);
            const id = control.nextElementSibling.elements.title.id;
            const target = state;
            if (await submitEdit(editor.form, false) && target === state) {
              const replacement = document.getElementById(id)?.form.previousElementSibling;
              if (replacement) beginEdit(replacement);
            }
            return;
          }
          if (editor) return;
          const change = changeContext(control);
          if (action === "group-toggle") {
            void save(action, change, control.dataset.focusValue === "true");
          } else if (["add", "clear", "delete-group", "delete-item"].includes(action)) {
            openDialog(action, control, change);
          }
        });

        board.addEventListener("change", async event => {
          const control = event.target.closest("[data-focus-check]");
          if (!control || !state?.panel) return;
          const checked = control.checked;
          const change = changeContext(control);
          const target = state;
          if (editor) { control.checked = !checked; return; }
          const runCheck = async () => {
            if (target !== state) return;
            const previous = checkboxContexts.get(control) || change;
            const accepted = await save("check", previous, checked);
            // A stale success can include a peer's changes. Advance only when
            // the host applied the check to the revision this control used.
            const next = accepted?.original?.chainable_check === true ? accepted : previous;
            checkboxContexts.set(control, { ...next, exactRevision: true });
            if (!accepted && control.checked === checked) control.checked = !checked;
          };
          target.checks = (target.checks || Promise.resolve()).then(runCheck);
          await target.checks;
        });

        panel.addEventListener("input", event => {
          const field = event.target;
          if (field.name === "title" || field.name === "subtitle") validLength(field, field.name === "title" ? 40 : 60);
        });
        board.addEventListener("submit", event => {
          event.preventDefault();
          void submitEdit(event.target);
        });
        board.addEventListener("focusout", event => {
          const active = editor;
          if (!active?.form.contains(event.target) || active.form.contains(event.relatedTarget)) return;
          setTimeout(() => {
            if (editor !== active || state?.saving || active.form.contains(document.activeElement)) return;
            const { title, subtitle } = active.form.elements;
            if (!equal(active.lastAttempt, [title.value, subtitle.value])) void submitEdit(active.form, false);
          }, 90);
        });
        board.addEventListener("keydown", event => {
          if (event.code === "Space" && event.target.matches("[data-focus-check]")) heldCheck = event.target;
          if (!event.isComposing && event.target.matches("textarea") && editor) {
            if (event.key === "Escape") {
              event.preventDefault();
              if (!editor.saving) endEdit();
            }
            if (event.key === "Enter") {
              event.preventDefault();
              void submitEdit(editor.form);
            }
            return;
          }
          const menu = event.target.closest("[data-focus-menu]");
          if (!menu) return;
          if (event.key === "Enter" && event.target.matches("summary") && !menu.open) {
            event.preventDefault();
            menu.open = true;
            menu.querySelector('[role="menuitem"]')?.focus();
            return;
          }
          if (event.key === "Escape" && menu.open) {
            event.preventDefault();
            menu.open = false;
            menu.querySelector("summary").focus();
          }
          if (!["ArrowDown", "ArrowUp", "Home", "End"].includes(event.key)) return;
          event.preventDefault();
          menu.open = true;
          const items = [...menu.querySelectorAll('[role="menuitem"]')];
          const current = items.indexOf(event.target);
          const last = items.length - 1;
          const index = event.key === "Home" ? 0 : event.key === "End" ? last :
            event.key === "ArrowDown" ? (current + 1) % items.length : (current <= 0 ? last : current - 1);
          items[index]?.focus();
        });

        function releaseCheck(event) {
          if (!heldCheck || event.target !== heldCheck) return;
          heldCheck = null;
          const target = state;
          setTimeout(async () => {
            if (target?.checks) await target.checks;
            if (target) paint(target);
          }, 0);
        }

        board.addEventListener("keyup", event => { if (event.code === "Space") releaseCheck(event); });
        board.addEventListener("focusout", releaseCheck);

        document.addEventListener("click", event => {
          for (const menu of board.querySelectorAll("[data-focus-menu][open]")) {
            if (!menu.contains(event.target)) menu.open = false;
          }
        });
        function opened() {
          if (state && !state.panel && !state.loading) void load(state);
        }

        return { select, park, attach, opened };
      }
    };
  JS
end
