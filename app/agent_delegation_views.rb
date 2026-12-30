# frozen_string_literal: true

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
          <header><strong>Linked agents</strong><span>#{total} #{total == 1 ? "agent" : "agents"}</span></header>
          #{link_groups(current, parent)}
          #{past}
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
    labels = []
    labels << "Archived" if reference["state"] == "archived"
    labels << (connected ? "Connected" : "Disconnected")
    labels << "Takeover" if reference["owner"] == "user"
    if !@agent["archived"] && reference["state"] == "active"
      action = connected ? "Disconnect delegation reports" : "Reconnect delegation reports"
      control = %(<button type="button" data-delegation-change="#{escape(child_key)}" data-connected="#{!connected}">#{action}</button>)
    end
    <<~HTML
      <li>
        <div>#{linked_reference(reference)}
          <small class="conversation-status" data-connected="#{connected}">#{escape(labels.join(" / "))}</small>
        </div>
        #{control}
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
    label = case fields["event"]
            when "agent_created" then "Created"
            when "agent_delegated" then "Delegated"
            when "agent_started" then "Started"
            end
    body = ""
    if block["kind"] == "delegation_callback"
      label = "Delegated agent"
      report = fields["delegation_report"]
      state = report["delivery_state"]
      attachments = summary_attachments(report)
      rendered_targets = []
      body = %(<p>#{escape(report['status'])} · Run ##{report['run_number'].to_i}</p><div class="task-markdown">#{markdown(report['summary'])}</div>)
      list(report["summary_sections"]).each do |section|
        html, target = summary_section(section, attachments)
        body += html
        rendered_targets << target if target
      end
      attachments.each do |attachment|
        html, target = attachment_row(attachment)
        body += html if target && !rendered_targets.include?(target)
      end
      body += "<p>Parent archived. Tycho kept this report in history.</p>" if state == "parent_archived"
      body += "<p>Tycho cancelled this callback after delegation changed.</p>" if state == "superseded_with_reason"
    end
    <<~HTML
      <li class="task-message" data-delegation-event="#{escape(block['kind'])}">
        <p><strong>#{label}</strong> #{timestamp(block['created_at'])}</p>
        #{linked_reference(reference)}
        #{body}
      </li>
    HTML
  end
end
