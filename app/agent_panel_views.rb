# frozen_string_literal: true

require_relative "result_markdown"

module TnextAgentPanelViews
  BOT_MESSAGE_SQUARE = "M12 6V2H8 M15 11v2 M2 12h2 M20 12h2 M20 16a2 2 0 0 1-2 2H8.828a2 2 0 0 0-1.414.586l-2.202 2.202A.71.71 0 0 1 4 20.286V8a2 2 0 0 1 2-2h12a2 2 0 0 1 2 2z M9 11v2".freeze
  MODES = {
    "balanced" => ["Balanced", "M3 4h18v16H3z M12 4v16"],
    "wide" => ["Widen detail", "M3 4h18v16H3z M8 4v16 M10 12h7 M14 9l3 3-3 3"],
    "full" => ["Full view", "M9 4H4v5 M15 4h5v5 M20 15v5h-5 M4 15v5h5"]
  }.freeze

  def self.subtitle(agent, project_name)
    status = agent["awaiting_input"] || agent["status"] == "awaiting-input" ? "Answer required" : agent["status"]
    status = status.to_s.tr("_-", " ").split.map(&:capitalize).join(" ")
    parts = [status, agent["server_name"] || "Host", project_name, agent["agent"]]
    parts.select { |part| part.is_a?(String) && !part.strip.empty? }.join(" / ")
  end

  def self.layout_menu(kind)
    items = MODES.map do |mode, (label, path)|
      %(<button type="button" role="menuitemradio" data-panel-mode="#{mode}" aria-checked="#{mode == "balanced"}">
        #{icon(path)}<span>#{label}</span></button>)
    end
    label, path = MODES.fetch("balanced")
    <<~HTML
      <details class="agent-panel-menu" data-panel-menu data-panel-layout="#{kind}">
        <summary aria-label="View layout: #{label}" title="View layout: #{label}" aria-haspopup="menu">
          #{icon(path)}<span class="sr-only">#{label}</span>
        </summary>
        <div class="agent-panel-popover" role="menu">#{items.join}</div>
      </details>
    HTML
  end

  def self.collection_menu(label, name, items)
    return "" if items.empty?

    title = TnextResultHTML.escape(label)
    region = TnextResultHTML.escape(name)
    <<~HTML
      <details class="agent-panel-menu" data-panel-menu data-panel-collection="#{region}">
        <summary aria-label="#{title}" title="#{title}" aria-haspopup="true">#{icon("M4 5h16v14H4z M8 9h8 M8 13h6")}
          <span>#{items.length}</span></summary>
        <div class="agent-panel-popover" role="region" aria-label="#{region}">#{items.join}</div>
      </details>
    HTML
  end

  def self.side_controls(agent_href, summary_href, project_link, actions)
    <<~HTML
      <nav aria-label="Agent views">
        <div class="task-side-controls" data-agent-panel-controls data-action-strip role="group" aria-label="Side Conversations">
          <a id="task-conversation-link" href="#{agent_href}" data-panel-toggle="conversation"
            aria-controls="agent-pane-conversation" aria-current="page">#{icon(BOT_MESSAGE_SQUARE)} Conversation</a>
          <a id="task-summary-link" href="#{summary_href}" data-panel-toggle="summary"
            aria-controls="agent-pane-summary">#{icon("M4 8V4h4m8 0h4v4m0 8v4h-4m-8 0H4v-4m4-8h8m-8 4h8m-8 4h8")} Summary</a>
          <button id="task-focus-toggle" type="button" data-panel-toggle="focus"
            aria-controls="agent-pane-focus" aria-pressed="false">#{icon("M4 5h4q1 0 1 1v4q0 1-1 1H4q-1 0-1-1V6q0-1 1-1Z M3 17l2 2 4-4M13 6h8M13 10h8M13 16h8M13 20h8")} Focus</button>
          <button type="button" data-panel-toggle="review" aria-controls="agent-pane-review" aria-pressed="false" hidden>#{icon("m8 6-6 6 6 6m8-12 6 6-6 6")} Review</button>
          <button type="button" data-panel-toggle="attachment" aria-controls="agent-pane-attachment"
            aria-pressed="false" hidden>Attachment</button>
        </div>
        <div class="task-agent-nav" data-agent-extra-controls>#{project_link}#{actions}</div>
      </nav>
    HTML
  end

  def self.workspace(conversation, summary)
    <<~HTML
      <div class="agent-panel-grid" data-agent-workspace>
        #{pane("conversation", conversation, true)}
        #{pane("focus", "", false)}
        #{pane("summary", summary, false)}
        #{pane("attachment", "", false)}
        #{pane("review", "", false)}
        <div data-agent-dock-slot></div>
      </div>
    HTML
  end

  def self.pane(kind, content, visible)
    <<~HTML
      <div class="agent-pane" id="agent-pane-#{kind}" data-agent-pane="#{kind}"#{visible ? "" : " hidden"}>
        <div data-panel-scroll#{kind == "focus" ? " data-focus-slot" : ""}>#{content}</div>
      </div>
    HTML
  end
  private_class_method :pane

  def self.icon(path)
    %(<svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="#{path}"></path></svg>)
  end
  private_class_method :icon
end
