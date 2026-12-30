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
    interrupted = processing["interrupted"] && !queue["blocked_by_inquiry"]
    paused = processing["state"] == "stopped"
    notice = paused ? "Queue paused." : processing["message"]
    reasons = [queue["pause_reason"], (processing["message"] if paused && !interrupted)].select { |reason| present?(reason) }.uniq
    summary_reason = reasons.delete(processing["message"]) if paused && !interrupted
    recovery = queue_recovery_controls(queue, failure, batch, interrupted) if !@agent["running"] && batch
    <<~HTML
      <details data-task-queue data-revision="#{queue["revision"]}" data-batch="#{escape(batch && batch["batch_id"])}" data-blocked-by-inquiry="#{queue['blocked_by_inquiry']}">
        <summary class="conversation-disclosure" id="queue-summary" aria-label="Queued messages" aria-describedby="queue-count queue-state">
          <strong id="queue-count">#{entries.length} queued</strong>
          <span id="queue-state" class="conversation-status" #{'role="alert"' if failure && notice == failure["message"]}>#{escape(notice)}</span>
          #{queue_time(processing["not_before"])}
          #{%(<span class="queue-summary-reason">#{escape(summary_reason)}</span>) if summary_reason}
        </summary>
        <div class="task-queue-body">
          #{reasons.map { |reason| %(<p class="queue-reason">#{escape(reason)}</p>) }.join}
          #{%(<div class="queue-resume"><button id="queue-resume" type="button" data-queue-operation="resume">Resume queue</button></div>) if queue["can_resume"] && !@agent["running"]}
          #{recovery}
          <ol class="task-queue-list" id="queue-entries" tabindex="0" aria-label="Queue entries">#{entries.map { |entry| queue_entry(entry) }.join}</ol>
          #{queue_selection unless batch || @agent["running"]}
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

  def queue_selection
    <<~HTML
      <details data-queue-tools>
        <summary class="conversation-disclosure" id="queue-tools">Select and process entries</summary>
        <div class="task-queue-actions" data-queue-selection>
          <label><input id="queue-select-all" type="checkbox" aria-label="Select all"> Select all <small aria-live="polite" data-queue-count>0 selected</small></label>
          <button id="queue-process-selected" type="button" data-queue-operation="process-selected" disabled>Process selected</button>
          <button id="queue-remove-selected" type="button" data-queue-operation="remove-selected" disabled>Remove selected</button>
          <button id="queue-process-all" type="button" data-queue-operation="process-all" disabled>Process all</button>
          <button id="queue-remove-all" type="button" data-queue-operation="remove-all" disabled>Remove all</button>
        </div>
      </details>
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
    selection = if entry["state"] == "queued" && !@agent["running"] && !@agent["prompt_queue"]["queue_work"]
                  %(<label><input id="queue-select-#{id}" type="checkbox" data-queue-select> Select entry #{entry["position"]}</label>)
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
          data-protected="#{entry["protected"] == true}">
        #{selection}
        <details data-queue-row>
          <summary class="conversation-disclosure" id="queue-row-#{id}">
            <span class="queue-position" aria-hidden="true">#{entry["position"]}.</span>
            <span class="task-queue-prompt">#{escape(queue_display_prompt(entry))}</span>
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
      <li class="task-message" data-queue-read="#{escape(data["read_id"])}">
        <p><strong>Read queue</strong> #{timestamp(block["created_at"])}</p>
        <ol>#{rows}</ol>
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
