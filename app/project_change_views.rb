# frozen_string_literal: true

require_relative "project_defaults"
require_relative "agent_ledger"

module TnextProjectChangeViews
  def self.escape(value)
    # Use the same escaping rules as other rebuilt fragments.
    value.to_s.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;").gsub('"', "&quot;").gsub("'", "&#39;")
  end

  def self.edit(project, projects, profiles)
    groups = projects.map { |entry| entry["group"] }.compact.uniq.sort_by { |group| group.downcase }
    suggestions = groups.map { |group| %(<option value="#{escape(group)}"></option>) }.join
    harness = project.fetch("agent", TnextProjectDefaults::HARNESS)
    profile = profiles.find { |item| item["name"] == harness } || {}
    harness_options = profiles.map { |item| [item["name"], item["label"]] }
    models = profile.fetch("model_suggestions", []).map { |item| [item["value"], item["label"]] }
    efforts = profile.fetch("reasoning_effort_suggestions", []).map { |value| [value, TnextProjectDefaults::EFFORTS.fetch(value, value)] }
    <<~HTML
      <form id="project-edit-form" class="project-change-card" aria-label="Edit project">
        <dl class="project-fixed-fields">
          <div><dt>Key</dt><dd>#{escape(project["key"])}</dd></div>
          <div><dt>Workspace</dt><dd>#{escape(project["path"])}</dd></div>
          <div><dt>PR URL</dt><dd>#{escape(project["pr_url"] || "n/a")}</dd></div>
        </dl>
        <fieldset>
          <legend>Editable defaults</legend>
          <label>Name<input name="name" autocomplete="off" maxlength="512" required value="#{escape(project["name"])}"></label>
          <label>Group<input name="group" autocomplete="off" maxlength="512" list="project-edit-groups" value="#{escape(project["group"])}"></label>
          <datalist id="project-edit-groups">#{suggestions}</datalist>
          <div class="project-edit-choice"><label for="project-edit-harness">Default harness</label><select id="project-edit-harness" name="agent">#{options(harness_options, harness)}</select></div>
          <label>Default model<input name="model" autocomplete="off" maxlength="128" placeholder="Default" value="#{escape(project["model"])}"></label>
          <label data-project-model-choices#{models.empty? ? " hidden" : ""}>Suggested model
            <select aria-label="Suggested model">#{options([["", "Choose a model"]] + models, "")}</select>
          </label>
          <div class="project-edit-choice"><label for="project-edit-effort">Default effort</label><select id="project-edit-effort" name="reasoning_effort">#{options([["", "Default"]] + efforts, project["reasoning_effort"])}</select></div>
        </fieldset>
        <p role="alert" data-project-edit-error></p>
        <div class="project-change-actions">
          <a data-project-edit-cancel>Cancel</a>
          <button type="submit">Save project</button>
        </div>
      </form>
      <form id="project-delete-form" class="project-change-card" aria-labelledby="project-danger-zone-title">
        <h2 id="project-danger-zone-title">Danger zone</h2>
        <p data-project-deletion-effects>Agents stop and are archived with their logs. The project directory stays on disk.</p>
        <label><input type="checkbox" name="remove_data"> Permanently remove agents and identified logs</label>
        <label for="project-delete-confirmation-input">Confirm project key: #{escape(project["resource_key"] || project["key"])}</label>
        <input id="project-delete-confirmation-input" name="confirmation" autocomplete="off" required>
        <p role="status" data-project-deletion-status></p>
        <div class="project-change-actions"><button type="submit">Delete project</button></div>
      </form>
    HTML
  end

  def self.options(choices, selected)
    value = selected.to_s
    choices += [[value, value]] unless choices.any? { |item| item[0] == value }
    choices.map do |key, label|
      %(<option value="#{escape(key)}"#{key == value ? " selected" : ""}>#{escape(label)}</option>)
    end.join
  end

  def self.metadata(status)
    known = status["git_metadata_known"] == true || (status["git_metadata_known"].nil? && status.key?("dirty"))
    metadata = case status["git_metadata_state"]
               when "failed" then "Unavailable"
               when "stale" then "Stale"
               else status["git_metadata_refreshing"] ? "Loading" : "Unknown"
               end
    count = status["dirty_files"].to_s.to_i
    suffix = status["truncated"] ? " or more" : ""
    changes = if !known
                "Git status #{metadata.downcase} for this workspace"
              elsif status["dirty"]
                "#{count}#{suffix} dirty #{count == 1 && suffix.empty? ? "file" : "files"} in this workspace"
              else
                "No tracked or untracked changes reported"
              end
    revision = [status["commit_hash"], status["branch"]].compact.join(" on ")
    revision = "not available" if revision.empty?
    branch = status["branch"] || "branch n/a"
    unless known
      revision += " (#{metadata.downcase})"
      branch += " (#{metadata.downcase})"
    end
    hash = status["commit_hash"]
    change_chip = known ? (status["dirty"] ? "#{count} dirty" : "Clean") : metadata
    <<~HTML
      <div class="project-git-tags" aria-label="Git metadata">
        <span class="catalog-project-chip">#{escape(branch)}</span>
        <span class="catalog-project-chip"><strong>#{change_chip}</strong></span>
      </div>
      <div class="project-summary-row project-revision-row">
        <span class="project-mark">#{TnextCatalogIcons.draw(:revision)}</span>
        <div><strong>Revision</strong><p>#{escape(revision)}</p></div>
        <button type="button" data-project-copy="#{escape(hash)}"#{hash ? "" : " disabled"}>Copy</button>
      </div>
      <div class="project-summary-row project-changes-row">
        <span class="project-mark">#{TnextCatalogIcons.draw(:changes)}</span>
        <div><strong>Changes</strong><p>#{changes}</p></div>
      </div>
    HTML
  end

  def self.diff(project, data)
    scope = data.fetch("scope").capitalize
    files = data.fetch("files")
    count = files.length
    content = files.empty? ? '<p class="project-change-card">No changes. This diff scope has no file changes.</p>' : files.map { |file| diff_file(file) }.join
    <<~HTML
      <section class="project-change-card" aria-label="Diff overview" data-diff-subtitle="#{escape(scope)} / #{escape(data["branch"] || "branch n/a")}">
        <h2>#{escape(project["name"])} changes</h2>
        <p>#{count} #{count == 1 ? "file" : "files"} / +#{data["additions"]} −#{data["deletions"]}</p>
        <p>#{escape([data["head"], data["branch"]].compact.join(" on "))}</p>
        <div class="project-git-tags">
          <span>#{data["dirty"] ? "#{data["dirty_files"]} dirty" : "Clean"}</span><span>#{scope}</span>
          #{"<span>Truncated</span>" if data["truncated"]}
        </div>
        #{"<p>The output limit was reached. The diff shows part of the changes.</p>" if data["truncated"]}
      </section>
      <section aria-label="Git diff" class="project-diff-files">#{content}</section>
    HTML
  end

  def self.diff_file(file)
    path = escape(file["path"])
    previous = file["old_path"]
    detail = previous ? "#{escape(previous)} → #{path}" : "+#{file["additions"]} −#{file["deletions"]}"
    body = if file["binary"]
             '<p class="project-diff-note">Binary file is not expanded.</p>'
           elsif file["hunks"].empty?
             %(<p class="project-diff-note">#{escape(file["message"] || "No textual hunks for this file.")}</p>)
           else
             file["hunks"].each_with_index.map { |hunk, index| diff_hunk(hunk, index) }.join
           end
    <<~HTML
      <details class="project-diff-file project-change-card" data-diff-file="#{path}" open>
        <summary><strong>#{path}</strong><small>#{detail}</small><span>#{file.fetch("status").capitalize}</span></summary>
        <div class="project-diff-scroll" tabindex="0" role="region" aria-label="#{path} diff">#{body}</div>
      </details>
    HTML
  end

  def self.diff_hunk(hunk, index)
    lines = hunk["lines"].map do |line|
      kind = line["kind"]
      sign = { "added" => "+", "removed" => "−", "context" => " " }.fetch(kind, "")
      %(<div class="project-diff-line #{kind}"><span>#{line["old_number"]}</span><span>#{line["new_number"]}</span><code>#{sign}#{escape(line["content"])}</code></div>)
    end.join
    %(<section aria-label="Hunk #{index + 1}"><div class="project-diff-hunk"><code>#{escape(hunk["header"])}</code></div>#{lines}</section>)
  end
end
