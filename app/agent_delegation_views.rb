# frozen_string_literal: true

require_relative "agent_roles"
require_relative "catalog_icons"

module TnextAgentDelegationViews
  private

  def linked_agents
    links = @agent["delegation"]
    return "" unless links

    parent = links["parent"]
    children = list(links["children"])
    return "" if !parent && children.empty?

    groups = ([parent].compact + children).partition { |item| item["connected"] && item["state"] != "archived" }
    current = groups.first
    older = groups.last
    total = current.length + older.length
    past = if !older.empty?
             %(<details class="agent-linked-history"><summary class="conversation-disclosure">Archived or disconnected (#{older.length})</summary>#{link_groups(older, parent)}</details>)
           else
             ""
           end
    <<~HTML
      <details id="agent-linked-agents" class="agent-linked-actions">
        <summary class="conversation-disclosure">Linked agents <span>#{current.length}</span></summary>
        <div data-linked-rows data-current="#{current.length}">
          <div class="linked-heading"><strong>Linked agents</strong><span>#{total} #{total == 1 ? "agent" : "agents"}</span></div>
          <div class="linked-list">#{link_groups(current, parent)}#{past}</div>
          <p data-delegation-error role="alert"></p>
        </div>
      </details>
    HTML
  end

  def link_groups(entries, parent)
    return "" if entries.empty?

    children = entries.reject { |entry| entry == parent }
    group = ""
    if entries.include?(parent)
      group += "<strong>Started by</strong><ul>#{relationship_row(parent, @agent['key'])}</ul>"
    end
    unless children.empty?
      rows = children.map { |child| relationship_row(child, child["key"]) }.join
      group += "<strong>Delegated agents</strong><ul>#{rows}</ul>"
    end
    group
  end

  def relationship_row(reference, child_key)
    connected = reference["connected"]
    control = ""
    badges = []
    badges << "Archived" if reference["state"] == "archived"
    badges << "Takeover" if reference["owner"] == "user"
    project = reference["project_name"] || reference["project_key"] || reference["state"]
    role = child_key == @agent["key"] ? TnextAgentRoles::ORCHESTRATOR : TnextAgentRoles::SUBAGENT
    role = TnextAgentRoles::TAKEOVER if reference["owner"] == "user" && child_key != @agent["key"]
    status = reference["status"].to_s
    symbol = { "running" => :running, "failed" => :failed, "blocked" => :blocked, "stopped" => :stopped,
               "awaiting-input" => :waiting }.fetch(status, :check)
    if !@agent["archived"] && reference["state"] == "active"
      action = connected ? "Disconnect delegation reports" : "Reconnect delegation reports"
      icon = connected ? '<svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="m18.84 12.25 1.72-1.71a5 5 0 0 0-7.07-7.07l-1.72 1.71 M5.17 11.75l-1.71 1.71a5 5 0 0 0 7.07 7.07l1.71-1.71 M8 2v3 M2 8h3 M16 19v3 M19 16h3"/></svg>' : TnextAttachmentViews.icon("link")
      control = %(<button type="button" aria-label="#{action}" title="#{action}" data-delegation-change="#{escape(child_key)}" data-connected="#{!connected}">#{icon}</button>)
    end
    <<~HTML
      <li data-connected="#{connected}">
        <span class="linked-avatar"><svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="#{TnextAgentPanelViews::BOT_MESSAGE_SQUARE}"/></svg></span>
        <div class="linked-copy"><span><svg class="icon" aria-hidden="true" viewBox="0 0 24 24">#{role}</svg> #{linked_reference(reference)}</span>
          <small title="#{escape(status)}">#{TnextCatalogIcons.draw(symbol)} · #{escape(project)}#{connected ? "" : " · Reports disconnected"}</small>
        </div>
        <div class="linked-tools">#{badges.map { |badge| "<small>#{badge}</small>" }.join}#{control}</div>
      </li>
    HTML
  end

  def linked_reference(reference)
    name = reference["name"] || (reference["state"] == "hidden" ? "Hidden agent" : "Unavailable agent")
    if %w[active archived].include?(reference["state"])
      %(<a href="#agent/#{segment(reference['key'])}">#{escape(name)}</a>)
    else
      %(<span aria-disabled="true">#{escape(name)}</span>)
    end
  end

  def local_delegation_message(block)
    fields = metadata(block)
    if block["kind"] == "archived_work"
      work = list(fields["entries"]).map { |entry| "<li>#{markdown(queue_display_prompt(entry))}</li>" }.join
      notice = block["content"].empty? ? "" : "<p>#{escape(block['content'])}</p><ul>#{work}</ul>"
      if fields["inquiry"]
        notice += "<p>Tycho cancelled the unanswered inquiry when it archived this agent.</p>"
      end
      return %(<li class="task-message"><strong>Archived work</strong>#{notice}</li>)
    end
    reference = fields["agent_reference"] || {}
    time = timestamp(block["created_at"]).sub("<time ", "<time data-delegation-time ")
    return delegation_result(fields, time) if block["kind"] == "delegation_callback" || fields["delegation_callback"]

    if %w[agent_created agent_message_sent].include?(fields["event"])
      label = if fields["event"] == "agent_created"
                "Created"
              elsif fields["delivery_status"] == "queued"
                "Queued"
              else
                "Sent"
              end
      project = reference["project_name"] || reference["project_key"]
      status = (reference["status"] || reference["state"]).to_s.tr("-_", "  ").capitalize
      subtitle = [status, project].compact.join(" · ")
      card = %(#{result_icon(:assistant)}<span><strong>#{escape(delegation_name(reference))}</strong><small>#{escape(subtitle)}</small></span>)
      message = if present?(fields["message"])
                  %(<div class="delegation-prompt"><span>Message</span><pre>#{escape(fields["message"])}</pre></div>)
                end
      return <<~HTML
        <li class="delegation-send" data-delegation-event="delegation_event">
          <div class="delegation-heading"><span class="delegation-brand">#{label}</span>#{time}</div>
          #{delegation_link(reference, "delegation-card", card)}
          #{message}
        </li>
      HTML
    end
    %(<li class="task-message" data-delegation-event="delegation_event"><p><strong>Delegated</strong> #{timestamp(block["created_at"])}</p>#{linked_reference(reference)}</li>)
  end

  def delegation_name(reference)
    reference["name"] || (reference["state"] == "hidden" ? "Hidden agent" : "Unavailable agent")
  end

  def delegation_link(reference, css, content)
    name = escape(delegation_name(reference))
    status = %( data-status="#{escape(reference["status"])}") if css == "delegation-card"
    if %w[active archived].include?(reference["state"]) && present?(reference["key"])
      %(<a class="#{css}"#{status} href="#agent/#{segment(reference["key"])}" aria-label="Open subagent #{name}">#{content}</a>)
    else
      %(<span class="#{css}"#{status} role="link" aria-disabled="true" aria-label="#{name} is unavailable" title="#{name} is unavailable">#{content}</span>)
    end
  end

  def delegation_result(fields, time)
    reports = list(fields["delegation_reports"])
    reports = [fields["delegation_report"] || {}] if reports.empty?
    grouped = reports.length > 1
    reference = fields["agent_reference"] || reports.first["agent_reference"] || reports.first["child"] || {}
    name = grouped ? "#{reports.length} delegated agents" : delegation_name(reference)
    open = delegation_link(reference, "delegation-open", result_icon(:external)) unless grouped
    body = reports.map do |report|
      child = report["agent_reference"] || report["child"] || report["agent"] || {}
      heading = "<h3>#{escape(delegation_name(child))}</h3>" if grouped
      "#{heading}#{delegation_report_body(report)}"
    end.join
    <<~HTML
      <li class="conversation-report delegation-result" data-delegation-event="delegation_callback">
        <div class="delegation-heading"><span class="delegation-brand">Delegated</span>#{time}<strong>#{escape(name)}</strong>#{open}</div>
        #{body}
      </li>
    HTML
  end

  def delegation_report_body(report)
    summary = report["summary"].to_s
    body = %(<div class="task-markdown">#{markdown(summary)}</div>)
    attachments = summary_attachments(report)
    rendered_targets = []
    list(report["summary_sections"]).each do |section|
      next if section["type"] == "text" && section["text"] == summary

      html, target = summary_section(section, attachments)
      body += html
      rendered_targets << target if target
    end
    attachments.each do |attachment|
      html, target = attachment_row(attachment)
      body += html if target && !rendered_targets.include?(target)
    end
    inquiry = report["inquiry"]
    if inquiry.is_a?(Hash)
      body += "<aside><strong>Input requested</strong><p>#{escape(inquiry['message'])}</p>"
      list(inquiry["fields"]).each do |field|
        details = [field["label"] || field["key"], field["input_type"], field["description"], *Array(field["options"])].compact
        body += "<p>#{escape(details.join(' · '))}</p>"
      end
      body += "</aside>"
    end
    recovery = report["recovery"]
    if recovery.is_a?(Hash) && recovery["type"] == "sleep_circuit_breaker"
      rows = { "State" => recovery["state"], "Parent action" => recovery["parent_action"], "Not before" => recovery["not_before"],
               "Delay (seconds)" => recovery["delay_seconds"], "Reason" => recovery["reason"], "Incident" => recovery["incident_id"] }
      details = rows.compact.map { |label, value| "<dt>#{label}</dt><dd>#{escape(value)}</dd>" }.join
      body += "<aside><strong>Expected safety recovery</strong><dl>#{details}</dl><p>A manual prompt or ownership change cancels automatic recovery.</p></aside>"
    end
    body += "<p>Parent archived. Tycho kept this report in history.</p>" if report["delivery_state"] == "parent_archived"
    body += "<p>Tycho cancelled this callback after delegation changed.</p>" if report["delivery_state"] == "superseded_with_reason"
    body
  end
end
