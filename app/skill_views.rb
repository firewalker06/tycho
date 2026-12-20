# frozen_string_literal: true

require_relative "result_markdown"
require_relative "settings_design"
require_relative "server_views"

module TnextSkillViews
  LABELS = { "missing" => "Missing", "installed" => "Installed", "outdated" => "Outdated",
             "conflict" => "Blocked", "unsupported" => "Not supported", "error" => "Error" }.freeze
  INTENTS = { "missing" => "warning", "outdated" => "warning", "installed" => "success", "unsupported" => "neutral" }.freeze

  def self.render(installation)
    rows = installation.fetch("harnesses")
    source = rows.find { |row| row["source"] }
    <<~HTML
      <div class="settings-list-heading"><h3>Tycho agent skills</h3><p>#{rows.length} harnesses</p></div>
      <p data-skill-result role="status"></p>
      <div class="skill-install-rows">#{rows.map { |row| render_row(row) }.join}</div>
      <details>
        <summary>Installation details</summary>
        <p>Updates require an unchanged skill with a Tycho ownership marker.</p>
        #{source ? "<p>Source #{escape(source['source'])}, version #{escape(source['version'])}</p>" : ""}
      </details>
    HTML
  end

  def self.render_row(row)
    harness = escape(row["harness"])
    label = escape(row["label"])
    label += " · #{escape(row['adapter'])} profile" if row["adapter"] != row["harness"]
    action = %w[install update].find { |verb| row.dig("actions", verb) }
    target = escape(row["target_path"])
    names = escape(row["skills"].map { |skill| skill["name"] }.join(", "))
    intent = INTENTS.fetch(row["status"], "danger")
    <<~HTML
      <article class="skill-install-row" data-skill-installation-harness="#{harness}" tabindex="-1">
        #{TnextSettingsDesign.status_mark(intent)}
        <div><strong>#{label}</strong><p>#{names.empty? ? "" : "#{names} · "}#{target}</p>
          #{row["detail"] ? "<p>#{escape(row['detail'])}</p>" : ""}</div>
        <div class="skill-install-actions">
          #{TnextSettingsDesign.status_badge(LABELS.fetch(row["status"], "Error"), intent)}
          #{action ? %(<button class="settings-icon-action" data-variant="brand" type="button" data-skill-action="#{action}" data-skill-target="#{target}" data-skill-names="#{names}">#{TnextServerIcons.draw(action == "install" ? "add" : "refresh")}<span>#{action.capitalize}</span></button>) : ""}
        </div>
      </article>
    HTML
  end

  def self.escape(value)
    TnextResultHTML.escape(value)
  end

  DIALOG = <<~HTML
    <dialog id="skill-change-dialog" class="settings-dialog" aria-labelledby="skill-change-title" aria-describedby="skill-change-description">
      <form method="dialog">
        <h2 id="skill-change-title"></h2>
        <p id="skill-change-description"></p>
        <div><button value="cancel" autofocus>Cancel</button><button value="confirm" data-skill-confirm></button></div>
      </form>
    </dialog>
  HTML

  STYLE = <<~CSS
    .skill-install-rows { display: grid; gap: 8px; margin-block: 12px; }
    .skill-install-row { display: grid; grid-template-columns: auto minmax(0, 1fr) auto; gap: 10px; align-items: start;
      padding: 8px; border: 1px solid var(--border); border-radius: 8px; overflow-wrap: anywhere; }
    #skill-change-dialog { max-width: min(440px, calc(100vw - 24px)); color: var(--ink); background: var(--panel);
      border: 1px solid var(--border); border-radius: 10px; overflow-wrap: anywhere; }
    #skill-change-dialog::backdrop { background: rgb(0 0 0 / 65%); }
    #skill-change-dialog form > div { display: flex; gap: 8px; justify-content: end; margin-top: 12px; }
    #settings-skills [data-skill-result]:empty { display: none; }
  CSS

  SCRIPT = <<~'JS'
    function mountSkillSettings(request, settings) {
      const dialog = document.getElementById("skill-change-dialog");
      let pending;
      function showResult(section, message, error = false) {
        const result = section.querySelector("[data-skill-result]");
        result.setAttribute("role", error ? "alert" : "status");
        result.textContent = message;
      }

      settings.addEventListener("click", event => {
        const trigger = event.target.closest("[data-skill-action]");
        if (!trigger || pending || dialog.open) return;
        const harness = trigger.closest("[data-skill-installation-harness]").dataset.skillInstallationHarness;
        const action = trigger.dataset.skillAction;
        const verb = trigger.textContent;
        pending = { trigger, harness, action, verb };
        dialog.returnValue = "cancel";
        dialog.querySelector("h2").textContent = verb + " Tycho skills for " + harness + "?";
        dialog.querySelector("p").textContent = verb + " " + trigger.dataset.skillNames + " in " + trigger.dataset.skillTarget + ".";
        dialog.querySelector("[data-skill-confirm]").textContent = verb + " skills";
        dialog.showModal();
      });

      dialog.addEventListener("close", async () => {
        const item = pending;
        if (!item) return;
        const { trigger, harness, action, verb } = item;
        const section = trigger.closest("[data-skill-settings]");
        if (dialog.returnValue !== "confirm" || !section) {
          pending = null;
          trigger.focus({ preventScroll: true });
          return;
        }

        trigger.disabled = true;
        try {
          const reply = await request("/skills/" + encodeURIComponent(harness) + "/" + action,
            { method: "POST", body: JSON.stringify({ confirmed: true }) });
          const names = reply.result.changed_skills;
          const html = await request("/ui/fragments/skills", { accept: "text/html" });
          if (!section.isConnected) return;
          section.innerHTML = html;
          showResult(section, names.length ? (action === "install" ? "Installed " : "Updated ") + names.join(", ") + " for " + harness + "." :
            harness + " skills are already current.");
          section.querySelector('[data-skill-installation-harness="' + CSS.escape(harness) + '"]')?.focus({ preventScroll: true });
        } catch (error) {
          if (section.isConnected) {
            showResult(section, error.message, true);
            trigger.disabled = false;
            trigger.focus({ preventScroll: true });
          }
        } finally {
          pending = null;
        }
      });
    }
  JS
end
