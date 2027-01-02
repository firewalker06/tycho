# frozen_string_literal: true

module TnextPromptQueueViews
  private

  def prompt_queue
    queue = @agent["prompt_queue"]
    return "" unless queue.is_a?(Hash) && queue["pending_count"].to_i > 0

    entries = queue["entries"]
    processing = queue["processing"]
    failure = queue["dispatch_error"]
    batch = queue["queue_work"]
    selectable = !@agent["running"] && entries.any? { |entry| entry["state"] == "queued" }
    restriction = queue["selection_restriction"]
    interrupted = processing["interrupted"] && !queue["blocked_by_inquiry"]
    paused = processing["state"] == "stopped"
    notice = paused ? "Queue paused." : processing["message"]
    reasons = [queue["pause_reason"], (processing["message"] if paused && !interrupted)].select { |reason| present?(reason) }.uniq
    reasons << restriction if selectable && present?(restriction)
    reasons << "Resume selected includes the unresolved batch." if selectable && batch && !restriction
    summary_reason = reasons.delete(processing["message"]) if paused && !interrupted
    recovery = queue_recovery_controls(queue, failure, batch, interrupted) if !@agent["running"] && batch
    <<~HTML
      <details data-task-queue data-revision="#{queue["revision"]}" data-batch="#{escape(batch && batch["batch_id"])}" data-blocked-by-inquiry="#{queue['blocked_by_inquiry']}"
          data-selection-restricted="#{!restriction.nil?}" data-unresolved="#{escape(JSON.generate(batch["unresolved_entry_ids"])) if batch}">
        <summary class="conversation-disclosure" id="queue-summary" aria-label="Queued messages" aria-describedby="queue-count queue-state">
          <strong id="queue-count">#{entries.length} queued</strong>
          <span id="queue-state" class="conversation-status" #{'role="alert"' if failure && notice == failure["message"]}>#{escape(notice)}</span>
          #{queue_time(processing["not_before"])}
          #{%(<span class="queue-summary-reason">#{escape(summary_reason)}</span>) if summary_reason}
        </summary>
        <div class="task-queue-body">
          #{reasons.map { |reason| %(<p class="queue-reason">#{escape(reason)}</p>) }.join}
          #{queue_selection(queue["can_resume"]) if selectable}
          #{recovery}
          <ol class="task-queue-list" id="queue-entries" tabindex="0" aria-label="Queue entries">#{entries.map { |entry| queue_entry(entry) }.join}</ol>
        </div>
      </details>
    HTML
  end

  def queue_recovery_controls(queue, failure, batch, interrupted)
    waiting = queue["blocked_by_inquiry"] ? "disabled" : ""
    error = failure && failure["message"] != queue["processing"]["message"] ? %(<p role="alert">#{escape(failure["message"])}</p>) : ""
    if interrupted
      ids = batch["unresolved_entry_ids"]
      label = ids.length == queue["entries"].length ? "Process all" : "Process batch"
      process = %(<button id="queue-retry" type="button" data-queue-operation="process-batch" data-queue-ids="#{escape(JSON.generate(ids))}">#{label}</button>)
    else
      label = failure ? "Retry" : "Resume"
      process = %(<button id="queue-retry" type="button" data-queue-operation="retry" #{waiting}>#{label}</button>)
    end
    unless interrupted && batch["protected"]
      disabled = batch["protected"] ? "disabled" : waiting
      discard = %(<button id="queue-discard" type="button" data-queue-operation="discard" #{disabled}>Discard</button>)
    end
    %(#{error}<div class="task-queue-actions">#{process}#{discard}</div>)
  end

  def queue_selection(can_resume)
    <<~HTML
      <div class="task-queue-actions" data-queue-selection>
        <small aria-live="polite" data-queue-count hidden></small>
        <button type="button" id="queue-resume" data-queue-operation="resume" #{"disabled" unless can_resume}>
          <svg data-icon="play" width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 4 20 12 6 20Z"/></svg> Resume
        </button>
        <button type="button" id="queue-tools" aria-pressed="false" title="Select queue entries" aria-label="Select queue entries">
          <svg data-icon="list-todo" width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 4h5v5H3zM12 6h9M3 15h5v5H3zM12 17h9"/></svg>
        </button>
        <button type="button" id="queue-remove-all" data-queue-operation="remove-all" title="Delete all" aria-label="Delete all">
          <svg data-icon="trash" width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 6h18M9 6V3h6v3M5 6l1 15h12l1-15M10 10v7M14 10v7"/></svg>
        </button>
        <button type="button" id="queue-process-selected" data-queue-operation="process-selected" title="Resume selected" aria-label="Resume selected" hidden disabled>
          <svg data-icon="list-check" width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 5h18M3 12h10M3 19h6M14 17l3 3 5-6"/></svg>
        </button>
        <button type="button" id="queue-remove-selected" data-queue-operation="remove-selected" title="Delete selected" aria-label="Delete selected" hidden disabled>
          <svg data-icon="list-x-corner" width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 5h18M3 12h8M3 19h6M15 14l6 6M21 14l-6 6"/></svg>
        </button>
      </div>
    HTML
  end

  def queue_display_prompt(entry)
    return "Automatic recovery" if entry["source"] == "sleep_circuit_breaker_recovery"

    entry["prompt"]
  end

  def queue_entry(entry)
    id = escape(entry["id"])
    state = entry["state"].tr("_", " ")
    editable = entry["state"] == "queued" && !entry["protected"] && entry["source"] != "sleep_circuit_breaker_recovery"
    selection = if entry["state"] == "queued" && !@agent["running"]
                  %(<label><input id="queue-select-#{id}" type="checkbox" data-queue-select aria-label="Select entry #{entry["position"]}"></label>)
                end
    controls = if editable
                 <<~HTML
                   <details data-queue-edit>
                     <summary class="conversation-disclosure" id="queue-edit-#{id}">Edit</summary>
                     <form data-queue-edit-form>
                       <label for="queue-prompt-#{id}">Edit queued prompt #{entry["position"]}</label>
                       <textarea id="queue-prompt-#{id}" name="prompt" rows="3" required>
      #{escape(entry["prompt"])}</textarea>
                       <div class="task-queue-actions">
                         <button id="queue-save-#{id}" type="submit">Save</button>
                         <button id="queue-cancel-#{id}" type="button" data-queue-cancel-edit>Cancel</button>
                       </div>
                     </form>
                   </details>
                   <button id="queue-delete-#{id}" type="button" data-queue-operation="delete">Delete</button>
                 HTML
               end
    <<~HTML
      <li data-queue-entry="#{id}" data-version="#{escape(entry["updated_at"])}"
          data-protected="#{entry["protected"] == true}" data-queued="#{entry["state"] == "queued"}">
        #{selection}
        <details data-queue-row>
          <summary class="conversation-disclosure" id="queue-row-#{id}">
            <span class="queue-position" aria-hidden="true">#{entry["position"]}.</span>
            <span class="task-queue-prompt">#{escape(queue_display_prompt(entry))}</span>
            #{%(<span class="queue-lock-icon"><svg class="queue-lock" role="img" aria-label="Protected report" width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M5 10h14v11H5zM8 10V7a4 4 0 0 1 8 0v3M12 15v2"/></svg></span>) if entry["protected"]}
            #{%(<small>#{escape(state)}</small>) unless entry["state"] == "queued"}
          </summary>
          #{%(<p>Protected delegated report</p>) if entry["protected"]}
          #{%(<p>Schedule #{escape(entry["source_key"])}</p>) if entry["source"] == "schedule"}
          #{%(<div class="task-queue-actions queue-row-actions">#{controls}</div>) if controls}
        </details>
        #{entry["not_before"] ? %(<p class="task-queue-time">Eligible #{queue_time(entry["not_before"])}</p>) : ""}
      </li>
    HTML
  end

  def queue_time(value)
    return "" unless value

    %(<time datetime="#{escape(value)}">#{Time.iso8601(value).utc.strftime("%Y-%m-%d %H:%M:%S UTC")}</time>)
  end

  def queue_notice(block)
    data = metadata(block)
    entries = list(data["prompt_queue_entries"])
    outcomes = data["queue_work_dispositions"] || {}
    rows = entries.map do |entry|
      label = case entry["source"]
              when "delegation_callback" then "Delegated reply"
              when "schedule" then "Scheduled prompt"
              when "sleep_circuit_breaker_recovery" then "Circuit-breaker recovery"
              else "Queued message"
              end
      outcome = outcomes[entry["id"]]
      status = (outcome ? outcome["outcome"] : entry["state"]).to_s.tr("_", " ")
      report = queue_report_content(entry["structured_payload"])
      available = @attachments.to_h { |item| [item["id"], item] }
      attachments = list(entry["attachments"]).map do |item|
        source = available[item["id"]]
        TnextAttachmentViews.row(source || item.merge("removed" => true), true)
      end.join
      reason = outcome && present?(outcome["reason"]) ? %(<p>#{escape(outcome["reason"])}</p>) : ""
      <<~HTML
        <li data-read-entry="#{escape(entry["id"])}">
          <small class="conversation-status">#{label} · #{escape(status)}</small>
          <div class="task-markdown">#{markdown(queue_display_prompt(entry))}#{attachments}#{report}#{reason}</div>
        </li>
      HTML
    end.join
    <<~HTML
      <li class="conversation-report" data-queue-read="#{escape(data["read_id"])}">
        <p class="delegation-heading"><span class="delegation-brand">Read queue</span>#{timestamp(block["created_at"])}</p>
        <ol role="list">#{rows}</ol>
      </li>
    HTML
  end

  def queue_report_content(payload)
    return "" unless payload.is_a?(Hash)

    list(payload["reports"]).map do |report|
      name = report["agent"].is_a?(Hash) ? report["agent"]["name"] : nil
      heading = present?(name) ? %(<p><strong>#{escape(name)}</strong></p>) : ""
      heading + markdown(report["summary"])
    end.join
  end
end
