# frozen_string_literal: true

module TnextContextViews
  private

  def context_actions
    %(<div data-context-actions>#{context_warning}#{replacement_recovery}</div>)
  end

  def context_warning
    pressure = @agent["context_pressure"]
    return "" unless pressure && pressure["warning"] && !@agent["archived"]

    ratio = pressure["utilization"]
    if ratio.is_a?(Numeric)
      percent = (ratio * 100).round(1).to_s.delete_suffix(".0")
      detail = "The harness reported #{percent}% active-context usage."
    else
      detail = pressure["detail"]
    end
    archive = pressure.dig("actions", "archive") == true
    <<~HTML
      <section class="task-context-warning" data-context-pressure data-flyout-bounds data-archive-source="#{archive}" role="alert" aria-label="Context pressure">
        <button type="button" data-context-action="dismiss" aria-label="Dismiss compaction warning">×</button>
        <div class="task-context-copy">
          #{TnextUI.icon("m12 2 8 3v6c0 5-3 8-8 11-5-3-8-6-8-11V5z M12 7v6 M12 16v1")}
          <div>
            <strong>#{escape(pressure['summary'])}</strong>
            <p>#{escape(detail)}</p>
            #{ratio ? '' : '<p>No context percentage is available for this event.</p>'}
          </div>
        </div>
        <div class="task-context-buttons">
          <button type="button" data-context-action="new">#{TnextUI.icon("M12 5v14 M5 12h14")}Start New</button>
          <button type="button" data-context-action="acknowledge" data-signal-id="#{escape(pressure['signal_id'])}">#{TnextUI.icon("M7 10v10H3V10z M7 10l5-8c3 0 2 4 1 7h6c2 0 2 2 2 3l-2 8H7")}Keep Going</button>
          <details class="task-context-menu">
            <summary aria-label="More context pressure actions">⋯</summary>
            <div popover="manual" data-edge-flyout="185">
              <button type="button" data-context-action="handoff">Start with Handoff</button>
              <button type="button" data-context-action="archive" #{archive ? '' : 'disabled'}>Archive</button>
            </div>
          </details>
        </div>
        <p class="task-context-hint">#{archive ? 'Tycho checks the source again before it archives it.' : 'The source agent keeps its work and schedule.'}</p>
      </section>
    HTML
  end

  def replacement_recovery
    if @agent["context_replacement_pending"]
      return %(<p class="task-context-warning" role="status">Starting replacement…</p>)
    end

    recovery = @agent["context_replacement_recovery"]
    return "" unless recovery && !@agent["archived"]

    <<~HTML
      <section class="task-context-warning" role="alert" aria-label="Context replacement recovery">
        <strong>Context replacement interrupted</strong>
        <p>#{recovery_status(recovery)}</p>
        #{context_source_link(recovery)}
        <div class="task-context-buttons">
          <button type="button" data-context-action="retry">Retry recovery</button>
          <button type="button" data-context-action="clear">Clear recovery</button>
        </div>
      </section>
    HTML
  end

  def context_source_link(details)
    key = details["source_agent_key"]
    present?(key) ? %(<a href="#agent/#{segment(key)}">Open source conversation</a>) : ""
  end

  def recovery_status(recovery)
    case recovery["archive_rejected"]
    when true then "The source agent kept its work."
    when false then "The replacement did not start."
    else "Check the source agent."
    end
  end

  def special_notice(block, attrs)
    details = metadata(block)
    text = escape(block["content"])
    case block["kind"]
    when "validation_retry"
      attempt = details["next_correction_attempt"]
      limit = details["correction_limit"]
      retrying = details["will_retry"] == true && attempt.is_a?(Integer) && limit.is_a?(Integer)
      issues = list(details["errors"])
      if issues.first && issues.first["code"] == "attachment_unavailable"
        title = retrying ? "File correction requested · #{attempt} of #{limit}" : "Result saved with unavailable files"
      else
        status = retrying ? "Retrying #{attempt} of #{limit}" : "Retry limit exhausted"
        title = "Structured output failed · #{status}"
      end
      errors = issues.map do |error|
        %(<li><code>#{escape(error['path'] || '$')}</code> #{escape(validation_error_label(error))}</li>)
      end.join
      %(<li class="task-message" #{attrs}><details><summary>#{title}</summary><p>#{text}</p><ul>#{errors}</ul></details></li>)
    when "circuit_breaker_recovery"
      seconds = details["delay_seconds"]
      label = seconds.is_a?(Numeric) && seconds >= 0 ? "#{seconds} second recovery" : "Automatic recovery"
      instruction = details["instruction"] || "Continue without blocking waits."
      phases = { "Stopped" => "stopped_at", "Recovery queued" => "accepted_at", "Eligible" => "not_before", "Resumed" => "resumed_at" }
      times = phases.map do |name, field|
        time = timestamp(details[field])
        time.empty? ? "" : "<div><dt>#{name}</dt><dd>#{time}</dd></div>"
      end.join
      %(<li class="task-message" #{attrs}><details><summary>Recovered from circuit breaker · #{label}</summary><dl>#{times}</dl><p>#{escape(instruction)}</p></details></li>)
    when "context_replacement_notice"
      %(<li class="task-message" #{attrs}><p><strong>Context replacement interrupted</strong></p><details><summary>Recovery details</summary><p>#{text}</p></details>#{context_source_link(details)}</li>)
    end
  end
  def validation_error_label(error)
    case error["code"]
    when "attachment_unavailable" then error["message"]
    when "missing_field" then "Required field is missing"
    when "unexpected_field" then "Field is not allowed"
    when "parse_error" then "Malformed JSON"
    when "session_unavailable" then "Native session was unavailable"
    when "wrong_type"
      expected = Array(error["expected"]).join(", ")
      "Expected #{expected.empty? ? 'another type' : expected}"
    when "invalid_enum"
      allowed = Array(error["allowed"]).join(", ")
      "Allowed: #{allowed.empty? ? 'configured enum values' : allowed}"
    else "Schema validation failed"
    end
  end

end
