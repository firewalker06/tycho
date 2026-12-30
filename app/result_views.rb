# frozen_string_literal: true

require "time"
require "digest"
require "json"
require_relative "result_markdown"
require_relative "conversation_details"
require_relative "context_views"
require_relative "inquiry_views"
require_relative "schedule_views"
require_relative "prompt_queue_views"
require_relative "agent_delegation_views"
require_relative "attachment_views"
require_relative "agent_panel_views"

class TnextResultViews
  include TnextPromptQueueViews
  include TnextConversationDetails
  include TnextContextViews
  PAGE_SIZE = 50
  BLOCK_PREVIEW_BYTES = 4096
  GROUP_LABELS = ["Tool activity", "System context", "Agent activity"].freeze
  ICONS = {
    assistant: TnextAgentPanelViews::BOT_MESSAGE_SQUARE,
    external: "M14 3h7v7m0-7L10 14 M10 3H5a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-5",
    user: "M16 7a4 4 0 1 1-8 0 4 4 0 1 1 8 0ZM4 21v-2a5 5 0 0 1 5-5h6a5 5 0 0 1 5 5v2",
    summary: "M4 8V4h4m8 0h4v4m0 8v4h-4m-8 0H4v-4m4-8h8m-8 4h8m-8 4h8",
    clip: "m20 11-8 8a5 5 0 0 1-7-7l9-9a3 3 0 0 1 5 5l-9 9a1.5 1.5 0 0 1-2-2l8-8",
    copy: "M8 10a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2h-9a2 2 0 0 1-2-2z M16 8V5a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h3",
    more: "M5 12h.01 M12 12h.01 M19 12h.01",
    previous: "m6 15 6-6 6 6", next: "m6 9 6 6 6-6",
    success: "M4 12l5 5L20 6", failure: "m6 6 12 12M18 6 6 18", neutral: "M12 7v5m0 5h.01"
  }.freeze
  include TnextAgentDelegationViews
  ROUTE = %r{\A/ui/fragments/agents/([^/]+)\z}

  def self.block_version(block)
    Digest::SHA256.hexdigest(JSON.generate(block.values_at("kind", "role", "content", "created_at", "tool_name")))
  end

  def self.block_content(block)
    if %w[tool_call tool_result].include?(block["kind"])
      "<pre>#{TnextResultHTML.escape(block['content'])}</pre>"
    else
      TnextResultMarkdown.new(block["content"]).render
    end
  end

  def initialize(agent, blocks, project_name, summary_id, schedule, before = nil)
    @agent = agent
    @blocks = blocks
    @initial_context_end = blocks.index { |block| block["kind"] != "message" || block["role"] != "system" }
    @project_name = project_name
    @summary_route = !summary_id.nil?
    @summary_id = summary_id.to_s
    @schedule = schedule
    @before = before
    @attachments = list(agent["attachments"])
    @attachment_sizes = @attachments.to_h { |item| [item["id"], item["size_bytes"]] }
    @summaries = blocks.select { |block| block["kind"] == "run_summary" && present?(metadata(block)["summary_id"]) }
  end

  def render(known_history_version: nil)
    title = present?(@agent["name"]) ? @agent["name"] : @agent["key"]
    subtitle = TnextAgentPanelViews.subtitle(@agent, @project_name)
    latest = @summaries.last
    summary_href = escape(summary_hash(metadata(latest)["summary_id"]))
    unread_run = !@agent["archived"] && @agent["unread"] ? @agent["current_run_id"].to_s : ""
    project_href = "#project/#{segment(@agent['project_key'])}?back_to=#{segment("agent/#{@agent['key']}")}"
    project_link = %(<a id="task-agent-project-link" href="#{escape(project_href)}" aria-label="Project: #{escape(@project_name)}">#{escape(@project_name)}</a>)
    collection = TnextAttachmentViews.collection(@attachments, @agent["key"], trigger_label: "Browse agent attachments")
    actions = agent_more(@summary_route) + collection
    controls = TnextAgentPanelViews.side_controls(escape(agent_hash), summary_href, project_link, actions)
    panels = TnextAgentPanelViews.workspace(conversation_settings + conversation(known_history_version), summary(latest))
    <<~HTML
      <div data-agent-result data-running="#{@agent["running"] == true}" data-title="#{escape(title)}" data-subtitle="#{escape(subtitle)}"
           data-archived="#{@agent["archived"] == true}" data-original-peer="#{@agent["original_peer"] == true}" data-recovery="#{@agent["context_replacement_pending"] || !@agent["context_replacement_recovery"].nil?}"
           data-project-name="#{escape(@project_name)}" data-template-name="#{escape(@agent["template_name"] || @agent["template_key"])}"
           data-queued="#{@agent.dig("prompt_queue", "pending_count").to_i}"
           data-project-key="#{escape(@agent["project_key"])}" data-schedule-key="#{escape(@schedule && @schedule["key"])}" data-status="#{escape(@agent["status"])}"
           data-revision="#{escape(@agent["state_revision"])}" data-run-id="#{escape(@agent["current_run_id"])}" data-unread-run="#{escape(unread_run)}"
           data-history-version="#{@history_version}"
           data-stoppable="#{@agent["stoppable"] == true}" data-stopping="#{@agent["stopping"] == true}">
        #{controls}
        <div data-agent-schedule>#{agent_schedule_control(@summary_route)}</div>
        #{panels}
      </div>
    HTML
  end

  private

  def agent_schedule_control(_in_summary)
    return "" if @agent["archived"] || @agent["original_peer"] || !@schedule

    TnextScheduleViews.agent_menu(@schedule)
  end

  def agent_more(in_summary)
    return "" if in_summary || @agent["archived"] || @agent["original_peer"]

    base = escape(agent_hash)
    loop_link = @schedule || @agent["running"] ? "" : %(<a href="#{base}/loop">Loop session</a>)
    edit = if @agent["running"]
             %(<button type="button" disabled>Edit agent</button>)
           else
             %(<a href="#{base}/edit">Edit agent</a>)
           end
    <<~HTML
      <details class="schedule-agent-actions">
        <summary aria-label="Agent More">More</summary>
        <div class="schedule-menu" popover="manual" data-edge-flyout="196">
          <a href="#{base}/pr-diffs" data-review-menu>Review</a>
          #{loop_link}
          #{edit}
          <a href="#{base}/archive">Archive agent</a>
          #{@agent["running"] ? "" : %(<a href="#{base}/clone">Clone agent</a>)}
        </div>
      </details>
    HTML
  end

  def conversation(known_history_version)
    ending = @before ? @before.to_i.clamp(0, @blocks.length) : @blocks.length
    first = [ending - PAGE_SIZE, 0].max
    messages = @blocks[first...ending]
    version = messages.empty? ? "" : TnextResultViews.block_version(messages.first)
    history = conversation_messages(messages, first)
    # Rendered messages can change when another record changes, even at the same agent revision.
    @history_version = Digest::SHA256.hexdigest("#{first}:#{ending}:#{version}:#{history}")
    unchanged = !@before && known_history_version == @history_version
    state = if @agent["running"]
              run_progress
            elsif @agent["archived"]
              notice("Archived session.")
            elsif messages.empty?
              notice("No messages yet.")
            elsif !@before
              conversation_end
            else
              ""
            end
    <<~HTML
      <section id="task-conversation" aria-label="Conversation">
        <div data-conversation-links>#{linked_agents}</div>
        <div class="task-conversation-scroll" tabindex="0" aria-label="Conversation messages">
          <button type="button" data-older-messages #{first.zero? ? 'hidden' : ''}>Load older messages</button>
          <ol id="task-messages" data-first="#{first}" data-end="#{ending}" data-first-version="#{version}"#{unchanged ? ' data-history-unchanged' : ''}>#{history unless unchanged}</ol>
          <div data-conversation-state>#{state}</div>
          #{context_actions}
        </div>
        <div class="task-catch-up-slot"><button type="button" data-catch-up hidden>Go to recent</button></div>
        <p data-conversation-feedback role="status"></p>
        #{TnextInquiryViews.new(@agent).render}
      </section>
      #{@agent["archived"] ? "" : prompt_queue}
    HTML
  end

  def conversation_messages(messages, first)
    html = +""
    index = 0
    while index < messages.length
      block = messages[index]
      if conversation_grouped?(block, first + index)
        ending = index + 1
        ending += 1 while ending < messages.length && conversation_grouped?(messages[ending], first + ending)
        group = messages[index...ending]
        priority = group.all? { |item| %w[tool_call tool_result].include?(item["kind"]) } ? 0 : 1
        priority = 2 if group.any? { |item| item["kind"] == "turn_completed" || item["role"] == "assistant" }
        label = GROUP_LABELS[priority]
        # The browser rebuilds groups from saved markup; normalize row whitespace for comparison.
        body = group.each_with_index.map { |item, offset| message(item, first + index + offset).strip }.join
        # The initial prompt shares the context panel but is not a system event.
        events = group.count { |item| item["role"] != "user" }
        count = events.zero? ? "1 prompt" : "#{events} #{events == 1 ? 'event' : 'events'}"
        last = group.last
        last_label = last["tool_name"] || last["role"] || last["kind"].tr("_", " ")
        last_label = "system" if last["role"] == "user" && conversation_grouped?(last, first + ending - 1)
        suffix = last["kind"] == "turn_completed" ? "" : " / #{escape(last_label)}"
        html << %(<li data-block="#{first + index}" data-block-end="#{first + ending}"><details class="task-event-group"><summary><span data-priority="#{priority}">#{label}</span><span><span data-event-count>#{count}</span>#{suffix}</span></summary><ol class="task-message-group">#{body}</ol></details></li>)
        index = ending
      else
        html << message(block, first + index)
        index += 1
      end
    end
    html
  end

  def conversation_grouped?(block, index)
    return false if metadata(block)["delegation_callback"]

    grouped?(block) || (index.positive? && index == @initial_context_end && block["kind"] == "message" && block["role"] == "user")
  end

  def grouped?(block)
    %w[tool_call tool_result system_notice turn_completed].include?(block["kind"]) ||
      (block["kind"] == "message" && block["role"] == "system")
  end

  def message(block, index)
    run_id = metadata(block)["run_id"] || metadata(block)["summary_id"]
    attrs = %(data-block="#{index}" data-block-end="#{index + 1}"#{run_id ? %( data-run-id="#{escape(run_id)}") : ""})
    return queue_notice(block).sub("<li", "<li #{attrs}") if block["kind"] == "queue_read"

    return usage_message(block, attrs) if block["kind"] == "agent_usage"

    if block["kind"] == "turn_completed"
      return <<~HTML
        <li class="task-message-header" #{attrs}>
          <span class="task-summary-status ui-badge ui-status" data-intent="success">Turn completed</span>
          <span class="task-message-role">#{timestamp(block["created_at"])}</span>
          #{copy_control(block["content"], nil, nil)}
        </li>
      HTML
    end

    special = special_notice(block, attrs)
    return special if special
    return local_delegation_message(block).sub("<li", "<li #{attrs}") if metadata(block)["delegation_callback"] || %w[delegation_event delegation_callback archived_work].include?(block["kind"])

    result = block["kind"] == "run_summary"
    tool = %w[tool_call tool_result].include?(block["kind"])
    answer_id = metadata(block)["client_request_id"] if metadata(block)["inquiry_id"]
    answer_attrs = if answer_id
                     %( data-answer-id="#{escape(answer_id)}" data-answer-server="#{escape(metadata(block)['server_id'])}" data-answer-inquiry="#{escape(metadata(block)['inquiry_id'])}")
                   end
    details = metadata(block)
    display_role = block["role"]
    label = if result
              number = summary_run_number(block)
              number ? "Summary ##{number}" : "Summary"
            elsif tool
              block["tool_name"] || "Tool"
            else
              { "user" => answer_id ? "Your answer" : "You", "assistant" => "Assistant", "system" => "System" }[display_role] || "Tycho"
            end
    rows = result || answer_id ? "" : summary_attachments(details).map { |item| attachment_row(item, true)[0] }.join
    text = block["content"].to_s
    truncated = !answer_id && text.bytesize > BLOCK_PREVIEW_BYTES
    preview = truncated ? text.byteslice(0, BLOCK_PREVIEW_BYTES).scrub : text
    version = truncated ? TnextResultViews.block_version(block) : nil
    content = if answer_id
                TnextInquiryViews.answer_content(text, metadata(block)["attachments"])
              elsif result
                %(<p>#{escape(summary_excerpt(text, details['status']))}</p>)
              else
                TnextResultViews.block_content(block.merge("content" => preview))
              end
    copy = copy_control(preview, truncated ? index : nil, version)
    full = truncated && !result ? %(<button type="button" data-show-full="#{index}" data-block-version="#{version}">Show full (#{(text.bytesize + 1023) / 1024} KB)</button>) : ""
    role = result ? "summary" : display_role
    icon = { "summary" => :summary, "assistant" => :assistant, "user" => :user }[role]
    status = result && present?(details["status"]) ? summary_status_badge(details["status"]) : ""
    actions = result ? summary_card_actions(details) : ""
    <<~HTML
      <li class="task-message task-message-card" data-message-role="#{escape(role)}" #{attrs}#{answer_attrs}>
        <div class="task-message-header">
          <div class="task-message-role">#{icon && result_icon(icon)}<strong>#{escape(label)}</strong>#{status}#{timestamp(block['created_at'])}</div>
          #{copy}
        </div>
        <div class="task-message-main"><div class="task-message-content task-markdown">#{content}</div>#{actions}</div>
        #{full}
        #{rows}
      </li>
    HTML
  end

  def copy_control(text, index, version)
    return "" unless present?(text)

    attr = index ? %(data-copy-block="#{index}" data-block-version="#{version}") : %(data-copy-text="#{escape(text.gsub("\r\n", "\n").gsub("\r", "\n")).gsub("\n", "&#10;")}")
    %(<details class="task-message-actions"><summary aria-label="Message actions">#{result_icon(:more)}</summary><button type="button" #{attr}>Copy text</button></details>)
  end

  def summary(latest)
    selected = @summary_id.empty? ? latest : @summaries.find { |block| metadata(block)["summary_id"] == @summary_id }
    details = metadata(selected)
    index = @summaries.index(selected)
    outcome = details["status"] || @agent["status"]
    number = summary_run_number(selected)
    run_label = number ? "Run ##{number}" : nil
    meta = [run_label, outcome].compact.map { |value| escape(value) }
    date = selected && timestamp(selected["created_at"])
    meta << date unless date.to_s.empty?
    body = selected ? summary_detail(selected) : summary_empty
    <<~HTML
      <section id="task-summary" aria-labelledby="task-summary-title" data-summary-id="#{escape(details['summary_id'])}">
        <div class="agent-summary-heading">
          <div class="task-summary-label"><h2 id="task-summary-title">Summary</h2>
            <div class="task-summary-info" data-selected-run="#{escape(details['run_id'] || details['summary_id'])}">#{meta.join(' / ')}</div>
          </div>
          #{summary_navigation(index)}
        </div>
        #{summary_freshness(selected, latest)}
        #{body}
        <div class="agent-summary-actions">
          #{summary_menus(selected)}
          #{TnextAgentPanelViews.layout_menu("summary")}
        </div>
      </section>
    HTML
  end

  def summary_freshness(selected, latest)
    return "" unless selected

    run_id = metadata(selected)["run_id"] || metadata(selected)["summary_id"]
    if selected != latest
      title = "Newer summary available"
      detail = "The conversation continued after this summary."
      action = %(<a data-summary-latest class="ui-button" href="#{escape(summary_hash(metadata(latest)['summary_id']))}">View latest summary</a>)
    elsif @agent["running"] && @agent["current_run_id"] != run_id
      title = "Summary may be outdated"
      detail = "A newer run is in progress."
      action = %(<button type="button" class="ui-button" data-summary-refresh>Update summary</button>)
    else
      return ""
    end
    <<~HTML
      <div class="task-summary-freshness ui-alert" data-intent="#{selected == latest ? "warning" : "info"}">
        <div role="status"><strong class="ui-alert__title">#{title}</strong><span>#{detail}</span></div>
        #{action}
      </div>
    HTML
  end

  def summary_menus(block)
    return "" unless block

    details = metadata(block)
    attachments = summary_attachments(details)
    refs = list(details["summary_sections"]).select { |entry| entry["type"] == "link" }.map { |entry| summary_section(entry, attachments).first }.reject(&:empty?)
    TnextAgentPanelViews.collection_menu("Choose summary reference", "Summary references", refs)
  end

  def summary_empty
    if @agent["running"] && (@summary_id.empty? || @agent["current_run_id"] == @summary_id)
      run_progress
    elsif !@summary_id.empty?
      notice("Summary not found.")
    else
      notice("No summary yet.")
    end
  end

  def run_progress
    label = @agent["stopping"] ? "Stopping run…" : "Agent is working"
    <<~HTML
      <div class="conversation-marker" data-conversation-marker="running" role="status">
        <svg viewBox="0 0 64 48" width="64" height="48" aria-hidden="true" focusable="false" shape-rendering="crispEdges">
          <path fill="#080e21" d="M14 7h36v2h5v4h2v23h-2v4h-5v2H14v-2H9v-4H7V15h2v-4h5z"/>
          <path fill="#18386b" d="M15 9h34v2h4v4h2v19h-2V17h-2v-4H15v2h-4v8H9v-8h2v-4h4z"/>
          <path fill="#101e3b" d="M15 14h34v2h3v20h-3v3H15v-2h-4V18h4z"/>
          <path fill="#45618a" d="M16 11h9v2h-9v2h-3v5h-2v-5h2v-2h3z"/>
          <path fill="#fff1d3" d="M20 22h4v1h1v4h-1v1h-4v-1h-1v-4h1zM42 22h4v1h1v4h-1v1h-4v-1h-1v-4h1z"/>
          <path fill="#fff1d3" d="M25 30h2v2h3v1h6v-1h3v-2h2v3h-2v1h-3v1h-6v-1h-3v-1h-2z"/>
          <path fill="#45618a" d="M26 45h2v2h-2zM31 45h2v2h-2zM36 45h2v2h-2z"/>
        </svg>
        <span>#{label}</span>
      </div>
    HTML
  end

  def summary_detail(block)
    details = metadata(block)
    outcome = details["status"] || @agent["status"]
    attachments = summary_attachments(details)
    sections = list(details["summary_sections"])
    rendered = []
    included = []
    sections.each do |section|
      html, target = summary_section(section, attachments, included.length + 1)
      rendered << html unless html.empty?
      included << target if target
    end
    body = if !rendered.empty?
             %(<div class="task-summary-sections" aria-label="Structured summary details">#{rendered.join}</div>)
           elsif present?(block["content"])
             %(<div class="task-summary-text">#{markdown(block['content'])}</div>)
           else
             notice("No summary text was saved.")
           end
    remaining = attachments.reject { |item| included.include?(attachment_target(item)) }.each_with_index.map do |item, index|
      attachment_row(item, true, included.length + index + 1).first
    end.join
    actions = summary_delegated_rows(details)
    delegated = if actions.empty?
                  ""
                else
                  %(<section class="task-summary-delegation" aria-labelledby="task-summary-delegation-title">
                      <h3 id="task-summary-delegation-title">Delegated actions</h3><ul>#{actions.map { |row| "<li>#{row}</li>" }.join}</ul>
                    </section>)
                end
    <<~HTML
      <dl class="task-metrics" id="task-metrics">
        <div><dt>Outcome</dt><dd id="task-outcome" data-summary-outcome="#{escape(outcome)}" data-tone="#{summary_tone(outcome)}">#{result_icon(summary_tone(outcome))}#{escape(outcome)}</dd></div>
        <div><dt>Total Runs</dt><dd id="task-run-count">#{escape(@agent["run_count"] || @summaries.length)}</dd></div>
        <div><dt>Est. total cost</dt><dd>#{summary_cost(details)}</dd></div>
        <div><dt>Attachments</dt><dd id="task-attachment-count">#{attachments.length}</dd></div>
      </dl>
      <div id="task-result" class="task-markdown">#{body}#{remaining}</div>
      #{delegated}
    HTML
  end

  def summary_navigation(index)
    links = { previous: index && index.positive? ? @summaries[index - 1] : nil,
              next: index && @summaries[index + 1] }.map do |direction, block|
      label = "#{direction.capitalize} summary"
      id = metadata(block)["summary_id"]
      if id
        %(<a href="#{escape(summary_hash(id))}" aria-label="#{label}" title="#{label}">#{result_icon(direction)}</a>)
      else
        %(<button type="button" disabled aria-label="#{label}" title="#{label}">#{result_icon(direction)}</button>)
      end
    end
    %(<nav class="task-summary-nav" aria-label="Navigate run summaries">#{links.join}</nav>)
  end

  def summary_section(section, attachments, number = nil)
    case section["type"]
    when "text"
      return ["", nil] unless present?(section["text"])

      [%(<div class="task-summary-text">#{markdown(section["text"])}</div>), nil]
    when "link"
      link = summary_link(section)
      target = attachment_target(link)
      index = attachments.index { |item| attachment_target(item) == target }
      return attachment_row(link, true, number) unless index

      saved = attachments[index]
      title = present?(link["title"]) ? link["title"] : saved["title"]
      attachment_row(saved.merge("title" => title), true, number)
    when "attachment"
      item = section["attachment"]
      return ["", nil] unless item.is_a?(Hash)

      target = attachment_target(item)
      saved = attachments.find { |entry| attachment_target(entry) == target }
      if saved && !item["id"] && !item["removed"]
        item = saved.merge("title" => present?(item["title"]) ? item["title"] : saved["title"])
      end
      attachment_row(item, true, number)
    else
      ["", nil]
    end
  end

  def summary_attachments(details)
    sections = list(details["summary_sections"])
    embedded = sections.filter_map do |section|
      case section["type"]
      when "attachment" then section["attachment"]
      when "link" then summary_link(section)
      end
    end
    candidates = list(details["attachments"]) + list(embedded)
    candidates.select { |item| attachment_target(item) }.uniq { |item| attachment_target(item) }
  end

  def summary_link(section)
    { "type" => "link", "title" => section["text"], "url" => section["url"] }
  end

  def attachment_target(item)
    return ["unavailable", item["id"]] if item["outside_workspace"] || item["unavailable"]

    case item["type"]
    when "link"
      url = TnextResultHTML.external_url(item["url"])
      ["link", url] if url
    when "file"
      ["file", item["path"]] if present?(item["path"])
    end
  end

  def attachment_row(item, preview = false, number = nil)
    return ["", nil] unless item.is_a?(Hash)

    target = attachment_target(item)
    return ["", nil] unless target
    if item["id"] || item["removed"]
      item = item.merge("size_bytes" => @attachment_sizes[item["id"]]) if number && !item["size_bytes"]
      return [TnextAttachmentViews.row(item, preview, number: number), target]
    end

    title = item["title"]
    case item["type"]
    when "link"
      url = target.last
      label = present?(title) ? title : url
      link = item.merge("title" => label, "url" => url)
      return [TnextAttachmentViews.row(link, preview, number: number), target]
    when "file"
      return ["", nil] unless present?(item["path"])

      label = present?(title) ? title : item["path"].split(/[\/\\]/).last
      content = "<strong>#{escape(label)}</strong><small>Attachment unavailable.</small>"
    else
      return ["", nil]
    end
    description = present?(item["description"]) ? "<small>#{escape(item["description"])}</small>" : ""
    meta = TnextAttachmentViews.metadata_line(item, number) if number
    [%(<div class="task-attachment">#{content}#{meta}#{description}</div>), target]
  end

  def metadata(block)
    value = block && block["metadata"]
    value.is_a?(Hash) ? value : {}
  end

  def list(value)
    value.is_a?(Array) ? value.select { |item| item.is_a?(Hash) } : []
  end

  def present?(value)
    value.is_a?(String) && !value.strip.empty?
  end

  def timestamp(value)
    return "" unless present?(value)

    time = Time.iso8601(value).utc
    %(<time datetime="#{time.iso8601}">#{time.strftime("%Y-%m-%d %H:%M UTC")}</time>)
  rescue ArgumentError
    ""
  end

  def markdown(value)
    TnextResultMarkdown.new(value).render
  end

  def escape(value)
    TnextResultHTML.escape(value)
  end

  def notice(text)
    %(<p class="task-result-notice" role="status">#{escape(text)}</p>)
  end

  def agent_hash
    "#agent/#{segment(@agent["key"])}"
  end

  def summary_hash(id)
    base = "#{agent_hash}/summary"
    present?(id) ? "#{base}/#{segment(id)}" : base
  end

  def segment(value)
    URI.encode_www_form_component(value).gsub("+", "%20")
  end
end
