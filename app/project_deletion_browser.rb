# frozen_string_literal: true

module TnextProjectDeletionBrowser
  SHELL = <<~HTML
    <dialog id="project-deletion-confirmation" aria-labelledby="project-deletion-title" aria-describedby="project-deletion-description">
      <form method="dialog">
        <h2 id="project-deletion-title">Delete project?</h2>
        <p id="project-deletion-description"></p>
        <div class="project-change-actions">
          <button type="submit" value="cancel" data-confirmation-cancel autofocus>Cancel</button>
          <button type="submit" value="delete" data-confirmation-accept>Delete project</button>
        </div>
      </form>
    </dialog>
  HTML

  STYLE = <<~'CSS'
    #project-delete-form { margin-top: 64px; }
    #project-delete-form label { display: block; margin: 12px 0 4px; }
    #project-delete-form input[name="confirmation"] {
      min-height: 44px; width: min(100%, 400px); padding: 0 8px; font: inherit;
      border: 1px solid var(--border); border-radius: 6px; color: var(--ink); background: var(--canvas);
    }
    #project-delete-form button { margin-top: 12px; }
    #project-delete-form button, #project-deletion-confirmation [data-confirmation-accept] { color: var(--danger, #ff8f9e); }
    #project-deletion-confirmation {
      width: min(460px, calc(100vw - 32px)); padding: 18px; border-radius: 12px;
      color: var(--ink); background: var(--panel); border: 1px solid var(--border);
    }
    #project-deletion-confirmation::backdrop { background: rgb(0 0 0 / .58); }
  CSS

  SCRIPT = <<~'JS'
    function mountProjectDeletion({ edit, request, active, heading, subtitle, refreshProjects }) {
      const dialog = document.getElementById("project-deletion-confirmation");
      const endpoint = view => `/projects/${encodeURIComponent(view.key)}/deletion`;
      const storageKey = view => `tycho-project-deletion:${view.key}`;
      const status = () => edit.querySelector("[data-project-deletion-status]");
      const effects = remove => remove
        ? "Agents and identified logs are permanently removed. The project directory stays on disk."
        : "Agents stop and are archived with their logs. The project directory stays on disk.";
      const inProgress = job => ["queued", "running"].includes(job.status);
      let poll;

      function restoreTitle(view) {
        if (!view?.deletion) return false;
        heading.textContent = "Delete project";
        subtitle.textContent = "";
        return true;
      }

      function display(view, job) {
        const changed = job.status !== view.deletion?.status || job.error !== view.deletion?.error;
        view.deletion = job;
        restoreTitle(view);
        if (!changed) return;
        const complete = job.status === "completed";
        const busy = inProgress(job);
        edit.innerHTML = `<section class="project-change-card">
          <h2>${complete ? "Project deleted" : busy ? "Deleting project" : "Project deletion needs attention"}</h2>
          <p role="status" data-project-deletion-status></p>
          <div class="project-change-actions">
            ${busy || complete ? "" : '<button type="button" data-retry-project-deletion>Retry deletion</button>'}
            <button type="button" data-project-deletion-back>Back to agents</button>
          </div></section>`;
        status().textContent = complete
          ? job.remove_data ? "Project agents and identified logs were permanently removed. The project directory stays on disk."
            : "Agents and logs are archived. The project directory stays on disk."
          : busy ? "Deletion continues in the background. You can leave this page."
            : `${(job.error || "Deletion failed").split(/[.!?](?:\s|$)/, 1)[0]}. Some work may be complete; retry uses the same options.`;
        if (complete) {
          try { sessionStorage.removeItem(storageKey(view)); } catch {}
          if (view.project) void refreshProjects(view.project).catch(() => {});
        }
      }

      function watch(view) {
        clearTimeout(poll);
        poll = setTimeout(async () => {
          if (active() !== view) return;
          try { await read(view); }
          catch {
            if (active() === view && status()) status().textContent = "Reload to check deletion progress.";
          }
        }, 700);
      }

      async function read(view) {
        const { deletion: job } = await request(endpoint(view));
        if (!job || active() !== view) return false;
        display(view, job);
        if (inProgress(job)) watch(view);
        return true;
      }

      function requestId(view, job) {
        if (job) return job.request_id;
        const fresh = [...crypto.getRandomValues(new Uint8Array(16))].map(byte => byte.toString(16).padStart(2, "0")).join("");
        try {
          const saved = sessionStorage.getItem(storageKey(view));
          if (saved) return saved;
          sessionStorage.setItem(storageKey(view), fresh);
        } catch {}
        return fresh;
      }

      async function submit(view, button, form) {
        if (!view || view.saving || dialog.open) return;
        const rawKey = view.project?.resource_key || view.deletion?.project_key || view.key;
        const removeData = form ? form.elements.remove_data.checked : view.deletion.remove_data;
        if (form && form.elements.confirmation.value !== rawKey) {
          status().textContent = "Type the project key to confirm deletion.";
          form.elements.confirmation.focus();
          return;
        }
        dialog.querySelector("#project-deletion-description").textContent = effects(removeData);
        dialog.returnValue = "cancel";
        dialog.showModal();
        const confirmed = await new Promise(resolve => dialog.addEventListener("close", () => resolve(dialog.returnValue === "delete"), { once: true }));
        if (!confirmed || active() !== view) return;
        view.saving = button.disabled = true;
        status().textContent = "Submitting deletion.";
        try {
          const { deletion: job } = await request(endpoint(view), { method: "POST", body: JSON.stringify({
            remove_data: removeData, confirmation: rawKey, request_id: requestId(view, view.deletion),
          }) });
          if (active() !== view) return;
          display(view, job);
          if (inProgress(job)) watch(view);
        } catch (error) {
          if (active() === view) {
            status().textContent = error.message + ". Check progress before retrying.";
            watch(view);
          }
        } finally {
          view.saving = button.disabled = false;
        }
      }

      edit.addEventListener("change", event => {
        if (!event.target.matches('#project-delete-form [name="remove_data"]')) return;
        edit.querySelector("[data-project-deletion-effects]").textContent = effects(event.target.checked);
      });
      edit.addEventListener("submit", event => {
        if (event.target.id !== "project-delete-form") return;
        event.preventDefault();
        void submit(active(), event.submitter || event.target.querySelector('button[type="submit"]'), event.target);
      });
      edit.addEventListener("click", event => {
        const retry = event.target.closest("[data-retry-project-deletion]");
        if (retry) void submit(active(), retry);
        if (event.target.closest("[data-project-deletion-back]")) location.hash = "#agents";
      });

      return { read, restoreTitle, leave: () => { clearTimeout(poll); if (dialog.open) dialog.close("cancel"); } };
    }
  JS
end
