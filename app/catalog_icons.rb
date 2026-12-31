# frozen_string_literal: true

module TnextCatalogIcons
  HARNESS_LOGOS = {
    "agy" => "antigravity-icon-one-color.svg", "claude" => "claude-spark-clay.svg",
    "codex" => "openai-blossom-dark.svg", "dsh" => "deepseek-icon.svg",
    "opencode" => "opencode-logo-dark.svg", "pi" => "pi-logo-auto.svg"
  }.freeze

  PATHS = {
    more: "M5 12h.01 M12 12h.01 M19 12h.01",
    folder: "M3 7V5a1 1 0 0 1 1-1h5l3 3h8a1 1 0 0 1 1 1v10a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2Z",
    project_create: "M12 3v18M3 12h18",
    plus: "M12 5v14 M5 12h14",
    unknown: "M12 3a9 9 0 1 0 0 18 9 9 0 1 0 0-18 M9 12h6",
    caret: "m6 9 6 6 6-6",
    check: "m5 12 4 4L19 6",
    unread: "M12.7 3H4a2 2 0 0 0-2 2v16.286a.71.71 0 0 0 1.212.502l2.202-2.202A2 2 0 0 1 6.828 19H20a2 2 0 0 0 2-2v-4.7 M22 6a3 3 0 1 1-6 0 3 3 0 1 1 6 0",
    waiting: "M7 5h10a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3H7a3 3 0 0 1-3-3V8a3 3 0 0 1 3-3Z M10 10a2 2 0 1 1 3 2l-1 1m0 3h.01",
    running: "m15 10.42 4.8-5.07 M19 18h3 M9.5 22 21.414 9.415A2 2 0 0 0 21.2 6.4l-5.61-4.208A1 1 0 0 0 14 3v2a2 2 0 0 1-1.394 1.906L8.677 8.053A1 1 0 0 0 8 9c-.155 6.393-2.082 9-4 9a2 2 0 0 0 0 4h14",
    blocked: "M12 3 2 21h20L12 3Z M12 9v5m0 3h.01",
    stopped: "M9 5H6v14h3z M18 5h-3v14h3z",
    failed: "m6 6 12 12M18 6 6 18",
    archived: "M3 4h18v4H3z M5 8v12h14V8m-9 4h4",
    revision: "M2 12h7m6 0h7m-7 0a3 3 0 1 1-6 0 3 3 0 1 1 6 0",
    changes: "m8 6-6 6 6 6m8-12 6 6-6 6"
  }.freeze

  def self.status(agent)
    return [:archived, "Archived"] if agent["archived"]
    return [:waiting, "Answer required"] if agent["awaiting_input"] || agent["status"] == "awaiting-input"
    return [:running, "Running"] if agent["running"] || agent["status"] == "running"
    return [:blocked, "Blocked"] if agent["blocked"] || agent["status"] == "blocked"
    return [:unread, "Unread"] if agent["unread"]
    return [:stopped, "Stopped"] if %w[stopped paused].include?(agent["status"])
    return [:failed, "Failed"] if %w[failed error cancelled canceled].include?(agent["status"])
    return [:check, "No action"] if agent["last_result"] == "no action"

    return [:check, "Never run"] if agent["status"] == "idle" || agent["last_result"] == "never run"
    return [:check, "Succeeded"] if agent["status"] == "succeeded" || agent["last_result"] == "success"
    return [:check, "Partial"] if agent["status"] == "partial"
    return [:stopped, "Inquiry dismissed"] if agent["status"] == "inquiry-dismissed"

    [:unknown, "Unknown status"]
  end

  def self.draw(name)
    %(<svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="#{PATHS.fetch(name)}"></path></svg>)
  end
end
