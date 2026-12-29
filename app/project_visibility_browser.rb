# frozen_string_literal: true

module TnextProjectVisibilityBrowser
  SHELL = <<~HTML
    <div id="project-visibility" hidden>
      <p data-visibility-status role="status" hidden></p>
      <button type="button" data-visibility-retry hidden>Retry</button>
      <div data-visibility-content></div>
    </div>
  HTML

  STYLE = <<~'CSS'
    #project-visibility { display: grid; gap: 12px; min-width: 0; }
    #project-visibility [data-visibility-retry] { justify-self: start; }
    #project-visibility .settings-section { scroll-margin-top: 0; }
    .visibility-counts, .visibility-controls { display: flex; gap: 8px; flex-wrap: wrap; }
    .visibility-counts { color: var(--muted); }
    .visibility-row { display: grid; grid-template-columns: 1fr auto; gap: 8px 16px; align-items: start; }
    .visibility-row + .visibility-row { border-top: 1px solid var(--border); padding-top: 8px; margin-top: 8px; }
    .visibility-row p { margin: 0; }
    .visibility-row details summary { padding: 0; min-height: 0; }
    .visibility-controls button { min-width: 44px; min-height: 44px; }
    .visibility-controls [aria-pressed="true"] { color: var(--accent); background: var(--selected); }
    @media (max-width: 520px) { .visibility-row { grid-template-columns: minmax(0, 1fr); } }
  CSS

  SCRIPT = <<~'JS'
    function mountProjectVisibility(request, refreshProjects) {
      const panel = document.getElementById("project-visibility");
      const content = panel.querySelector("[data-visibility-content]");
      const status = panel.querySelector("[data-visibility-status]");
      const retry = panel.querySelector("[data-visibility-retry]");
      const path = "/settings/hidden";
      const escape = value => String(value ?? "").replace(/[&<>"']/g, c => ({
        "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
      })[c]);
      let generation = 0;
      let saving = false;

      function message(text) {
        status.textContent = text;
        status.hidden = !text;
      }

      function controls(scope, key, name, selected) {
        return `<div class="visibility-controls" role="group" aria-label="${scope === "group" ? "Group" : "Project"} visibility for ${escape(name)}">
          ${[[true, "Hidden"], [null, "Inherit"], [false, "Visible"]].map(([value, label]) =>
            `<button type="button" data-hidden-scope="${scope}" data-hidden-key="${escape(key)}" data-hidden-value="${value}" aria-pressed="${selected === value}">${label}</button>`).join("")}
        </div>`;
      }

      function present(hidden) {
        const expanded = new Set([...content.querySelectorAll("details[open]")].map(node => node.dataset.visibilityGroup));
        const focused = document.activeElement?.dataset;
        const { groups, projects, counts } = hidden;
        content.innerHTML = `<section class="settings-section">
          <h2>Project visibility</h2>
          <p>${counts.hidden_projects} hidden projects / ${counts.hidden_agents} hidden agents</p>
          <div class="visibility-counts"><span>${counts.projects} projects</span><span>${counts.groups} groups</span><span>${counts.hidden_groups} hidden groups</span></div>
        </section><section class="settings-section">
          <h2>Groups</h2><p>${groups.length} configured or active</p>
          ${groups.map(group => `<div class="visibility-row"><div>
            <details data-visibility-group="${escape(group.name)}" ${expanded.has(group.name) ? "open" : ""}>
              <summary><strong>${escape(group.name)}</strong></summary>
              <p>${projects.filter(project => project.group === group.name).map(project => escape(project.name)).join(", ") || "No projects"}</p>
            </details>
            <p>${group.project_count} projects / ${group.hidden_project_count} hidden / ${group.agent_count} agents</p></div>
            ${controls("group", group.name, group.name, group.hidden_config)}
          </div>`).join("") || "<p>No groups</p>"}
        </section><section class="settings-section">
          <h2>Projects</h2><p>${projects.length} total</p>
          ${projects.map(project => `<div class="visibility-row"><div><strong>${escape(project.name)}</strong>
            <p>${project.hidden ? "Hidden" : "Visible"} by ${escape(project.visibility_source)} / ${escape(project.group || "ungrouped")} / ${project.agent_count} agents</p></div>
            ${controls("project", project.key, project.name, project.hidden_config)}
          </div>`).join("") || "<p>No projects</p>"}
        </section>`;
        if (focused?.hiddenScope) {
          [...content.querySelectorAll("[data-hidden-scope]")].find(({ dataset }) =>
            dataset.hiddenScope === focused.hiddenScope && dataset.hiddenKey === focused.hiddenKey &&
            dataset.hiddenValue === focused.hiddenValue)?.focus({ preventScroll: true });
        }
      }

      async function load() {
        const current = ++generation;
        retry.hidden = true;
        message("Loading hidden settings…");
        try {
          const data = await request(path);
          if (current !== generation) return;
          present(data.hidden);
          message("");
        } catch (error) {
          if (current !== generation) return;
          message(error.message);
          retry.hidden = false;
        }
      }

      retry.addEventListener("click", load);
      content.addEventListener("click", async event => {
        const button = event.target.closest("[data-hidden-scope]");
        if (!button || saving || button.getAttribute("aria-pressed") === "true") return;
        const { hiddenScope: scope, hiddenKey: key, hiddenValue: value } = button.dataset;
        const current = generation;
        saving = true;
        content.setAttribute("aria-busy", "true");
        message("Saving project visibility…");
        try {
          const data = await request(path, { method: "PATCH", body: JSON.stringify({ scope, key, hidden: JSON.parse(value) }) });
          if (current === generation) {
            present(data.hidden);
            message("");
          }
          await refreshProjects().catch(() => {});
        } catch (error) {
          if (current === generation) message(error.message);
        } finally {
          saving = false;
          content.removeAttribute("aria-busy");
        }
      });

      return active => {
        if (active === !panel.hidden) return;
        panel.hidden = !active;
        if (active) void load();
        else {
          ++generation;
          content.replaceChildren();
        }
      };
    }
  JS
end
