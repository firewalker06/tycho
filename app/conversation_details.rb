# frozen_string_literal: true

require_relative "catalog_icons"

module TnextConversationDetails
  USAGE_LABELS = {
    "input_tokens" => "Input tokens", "cached_input_tokens" => "Cached input tokens",
    "cache_creation_input_tokens" => "Cache creation input tokens", "cache_read_input_tokens" => "Cache read input tokens",
    "output_tokens" => "Output tokens", "reasoning_output_tokens" => "Reasoning tokens",
    "total_tokens" => "Total tokens", "cost_usd" => "Cost"
  }.freeze

  private

  def result_icon(name)
    path = TnextResultViews::ICONS.fetch(name)
    %(<svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="#{path}"></path></svg>)
  end

  def summary_run_number(block)
    number = Integer(metadata(block)["run_number"], exception: false)
    return number if number&.positive?

    index = @summaries.index(block)
    index && index + 1
  end

  def summary_tone(outcome)
    case outcome
    when "success", "succeeded" then :success
    when "failed", "error", "blocked" then :failure
    else :neutral
    end
  end

  def summary_status_badge(outcome)
    label = outcome.tr("_", " ").capitalize
    %(<span class="task-summary-status" data-tone="#{summary_tone(outcome)}">#{escape(label)}</span>)
  end

  def summary_excerpt(content, outcome)
    text = content.strip.gsub(/\s+/, " ")
    text = text.sub(/\A#{Regexp.escape(outcome)}:\s*/i, "") if present?(outcome)
    return "No summary text was saved." if text.empty?

    text.length > 360 ? "#{text[0, 359]}…" : text
  end

  def summary_card_actions(details)
    id = details["summary_id"]
    attachments = summary_attachments(details)
    open = if present?(id)
             %(<a class="task-summary-open" href="#{escape(summary_hash(id))}" aria-label="Open full summary" title="Open full summary">#{result_icon(:summary)}</a>)
           end
    menu = unless attachments.empty?
             rows = attachments.map { |item| attachment_row(item, true).first }.join
             <<~HTML
               <details class="attachment-summary-menu task-card-attachments" data-attachment-disclosure="summary" data-panel-menu>
                 <summary aria-label="Choose summary attachment" title="Attachments">#{result_icon(:clip)}<span>#{attachments.length}</span></summary>
                 <div class="attachment-collection-panel" popover="manual" data-edge-flyout="360" role="region" aria-label="Summary attachments">#{rows}</div>
               </details>
             HTML
           end
    delegated = summary_delegated_rows(details)
    delegated_menu = unless delegated.empty?
                       <<~HTML
                         <details class="attachment-summary-menu task-card-attachments" data-panel-menu>
                           <summary aria-label="Show delegated actions (#{delegated.length})" title="Delegated actions">#{result_icon(:assistant)}<span>#{delegated.length}</span></summary>
                           <div class="attachment-collection-panel" popover="manual" data-edge-flyout="360" role="region" aria-label="Summary delegated actions">
                             <ul>#{delegated.map { |row| "<li>#{row}</li>" }.join}</ul>
                           </div>
                         </details>
                       HTML
                     end
    return "" unless open || menu || delegated_menu

    %(<div class="task-summary-card-actions">#{open}#{menu}#{delegated_menu}</div>)
  end

  def summary_delegated_rows(details)
    actions = list(details["delegated_actions"])
    started = actions.filter_map do |action|
      action.dig("agent_reference", "key") if action["action"] == "agent_started"
    end
    actions.filter_map do |action|
      reference = action["agent_reference"]
      next unless reference.is_a?(Hash) && present?(reference["key"])

      label = case action["action"]
              when "agent_created" then "Created" unless started.include?(reference["key"])
              when "agent_started" then "Started"
              when "agent_message_sent" then action["delivery_status"] == "queued" ? "Queued" : "Sent"
              end
      next unless label

      %(<div class="task-summary-delegated-row">#{linked_reference(reference)}<span class="task-summary-status">#{label}</span></div>)
    end
  end

  def conversation_end
    <<~HTML
      <div class="task-conversation-end">
        <svg viewBox="0 0 48 36" width="48" height="36" aria-hidden="true" shape-rendering="crispEdges">
          <path fill="#101e3b" d="M6 5h36v3h4v21h-4v3H6v-3H2V8h4z"/>
          <path stroke="#45618a" fill="none" d="M7 11V8h13m15 18h4v-5"/>
          <path fill="#fff1d3" d="M11 16h5v5h-5zm21 0h5v5h-5zM19 23h3v2h4v-2h3v2h-2v2h-6v-2h-2z"/>
        </svg>
        <span>You have reached the end.</span>
      </div>
    HTML
  end

  def conversation_settings
    response_style = { "global" => "Global", "custom" => "Custom", "disabled" => "Disabled" }
    values = {
      "Agent key" => @agent["key"], "Finished" => @agent["finished_at"], "Harness" => @agent["agent"],
      "Model / reasoning" => "#{@agent['model'] || 'default'} / #{@agent['reasoning_effort'] || 'default'}",
      "Project" => @project_name, "Response style" => response_style.fetch(@agent["response_style_source"], "Disabled"),
      "Run ID" => @agent["current_run_id"], "Runs" => @agent["run_count"], "Sandbox" => @agent["sandbox_mode"],
      "Session ID" => @agent["session_id"], "Started" => @agent["started_at"], "Status" => @agent["status"],
      "Prompt template" => @agent["template_key"], "Workspace" => @agent["workspace"]
    }
    rows = values.sort_by { |label, _| label }.map do |label, value|
      setting_field(label, value)
    end
    %(<section id="task-conversation-settings" aria-labelledby="task-settings-title" hidden>
        <h2 id="task-settings-title" tabindex="-1">Conversation settings</h2>
        <dl class="task-settings-grid">#{rows.join}</dl>
      </section>)
  end

  def setting_field(label, value)
    text = escape(value)
    if ["Started", "Finished"].include?(label)
      text = timestamp(value)
    elsif label == "Harness" && (mark = TnextCatalogIcons::HARNESS_LOGOS[value])
      text = %(<span class="settings-harness"><span class="settings-harness-mark" aria-hidden="true" style="--harness-mark:url('/harness-logos/#{mark}')"></span>#{text}</span>)
    elsif label == "Status" && !text.empty?
      icon, description = TnextCatalogIcons.status(@agent)
      value = description
      text = %(<span role="img" aria-label="#{escape(description)}" title="#{escape(description)}">#{TnextCatalogIcons.draw(icon)}</span>)
    end
    unavailable = text.empty? || value.to_s.strip.empty? || value == "n/a"
    control = unavailable ? "disabled" : %(data-copy-text="#{escape(value)}")
    %(<div class="task-setting"><dt>#{escape(label)}</dt><dd>#{unavailable ? 'n/a' : text}<button type="button" aria-label="Copy #{escape(label)}" #{control}>#{result_icon(:copy)}</button></dd></div>)
  end

  def usage_message(block, attrs)
    details = metadata(block)
    usage = details["usage"]
    provider = details["provider_status"]
    run = details["run_number"]
    <<~HTML
      <li class="task-message" #{attrs} data-usage-run="#{escape(details['run_id'])}">
        <p><strong>Run usage</strong> · Run ##{escape(run)} #{timestamp(block['created_at'])}</p>
        #{render_usage(usage)}
        #{render_provider_status(provider)}
      </li>
    HTML
  end

  def render_usage(usage)
    return "" unless usage.is_a?(Hash)

    native = usage["native_subagents"]
    cost = usage["cost_usd"]
    amount = cost.nil? ? "Unpriced" : currency(cost)
    approximate = usage["native_subagents_detected"] || (native.is_a?(Hash) && !native.empty?)
    amount = approximate_cost(amount) if cost && approximate
    fields = metric_rows(usage["tokens"]) + %(<div><dt>Cost</dt><dd>#{amount}</dd></div>)
    <<~HTML
      <dl class="task-usage-grid" aria-label="Agent usage metrics">#{fields}</dl>
      #{usage_breakdown("Model usage", usage['models'])}
      #{usage_breakdown("Native subagent usage", native)}
    HTML
  end

  def metric_rows(values)
    return "" unless values.is_a?(Hash)

    values.map do |name, value|
      label = USAGE_LABELS[name]
      next "" unless label && value.is_a?(Numeric)

      visible = name == "cost_usd" ? currency(value) : value.to_i.to_s.reverse.scan(/.{1,3}/).join(",").reverse
      "<div><dt>#{label}</dt><dd>#{visible}</dd></div>"
    end.join
  end

  def usage_breakdown(label, entries)
    return "" unless entries.is_a?(Hash) && !entries.empty?

    groups = entries.map do |name, values|
      "<h3>#{escape(name)}</h3><dl class=\"task-usage-grid\">#{metric_rows(values)}</dl>"
    end.join
    "<details><summary>#{label}</summary>#{groups}</details>"
  end

  def render_provider_status(provider)
    return "" unless provider.is_a?(Hash)

    reset = provider["reset_at"]
    reset = Time.at(reset).utc.iso8601 if reset.is_a?(Integer) && reset.between?(0, 253402300799)
    reset_html = timestamp(reset)
    reset_html = escape(reset) if reset_html.empty?
    <<~HTML
      <details class="task-provider-status">
        <summary>Provider status#{present?(provider['code']) ? " · #{escape(provider['code'])}" : ''}</summary>
        #{present?(provider['message']) ? "<p>#{escape(provider['message'])}</p>" : ''}
        #{reset_html.empty? ? '' : "<p>Resets #{reset_html}</p>"}
      </details>
    HTML
  end

  def summary_cost(details)
    snapshot = details["cost_snapshot"]
    return "Unavailable" unless snapshot.is_a?(Hash)

    total = snapshot["amount_usd"]
    return "Unavailable" unless total.is_a?(Numeric)

    value = currency(total) + (snapshot["coverage"] == "partial" ? "+" : "")
    details["native_subagents_detected"] == true ? approximate_cost(value) : value
  end

  def approximate_cost(value)
    %(<abbr title="This run used built-in subagents. The harness may include or omit their usage.">~#{value}</abbr>)
  end

  def currency(value)
    decimal = format(value.abs < 1 ? "%.4f" : "%.2f", value)
    units, fraction = decimal.split(".", 2)
    sign = units.start_with?("-") ? "-" : ""
    grouped = units.delete_prefix("-").reverse.scan(/\d{1,3}/).join(",").reverse
    "$#{sign}#{grouped}.#{fraction}"
  end
end
