# frozen_string_literal: true

require_relative "catalog_icons"
require_relative "server_views"

module TnextAgentRoles
  CALENDAR = '<path d="M8 2v4 M16 2v4 M21 14V6a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h8 M3 10h18"/><path d="m16 20 2 2 4-4"/>'
  ORCHESTRATOR = '<path d="M10 10V5a1 1 0 0 1 1-1h2a1 1 0 0 1 1 1v5 M14 6a6 6 0 0 1 6 6v3 M4 15v-3a6 6 0 0 1 6-6"/><rect x="2" y="15" width="20" height="4" rx="1"/>'
  SUBAGENT = '<path d="m15 12-9.373 9.373a1 1 0 0 1-3.001-3L12 9 M18 15l4-4 M21.5 11.5l-1.914-1.914A2 2 0 0 1 19 8.172v-.344a2 2 0 0 0-.586-1.414l-1.657-1.657A6 6 0 0 0 12.516 3H9l1.243 1.243A6 6 0 0 1 12 8.485V10l2 2h1.172a2 2 0 0 1 1.414.586L18.5 14.5"/>'
  TAKEOVER = '<path d="M20 13c0 5-3.5 7.5-7.66 8.95a1 1 0 0 1-.67-.01C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.24-2.72a1.17 1.17 0 0 1 1.52 0C14.51 3.8 17 5 19 5a1 1 0 0 1 1 1z M6.376 18.91a6 6 0 0 1 11.249.003"/><circle cx="12" cy="11" r="4"/>'

  private

  def metadata_fields(meta, agent, project_name)
    meta << project_name unless project_name.to_s.empty?
    meta << owner_mark(agent) if @server_count > 1
    harness = agent["agent"]
    if harness.is_a?(String) && !harness.empty?
      meta << harness_mark(harness)
    end
    meta.concat([agent["model"], agent["reasoning_effort"]].filter_map do |value|
      escape(value) if value.is_a?(String) && !value.empty?
    end)
    meta.join(" / ")
  end

  def owner_mark(item)
    return "" unless item["server_key"]

    if item["server_local"]
      %(<span class="catalog-owner catalog-host" aria-label="Host" title="Host">#{TnextServerIcons.draw("home")}</span>)
    else
      status = TnextServerViews.health(item["server_status"])
      title = "#{item['server_name']} · #{status}"
      %(<span class="catalog-owner" title="#{escape(title)}">#{TnextServerIcons.draw(item['server_icon'])}#{escape(item['server_name'])}#{item["server_status"] == "online" ? "" : " · #{status}"}</span>)
    end
  end

  def harness_mark(harness)
    logo = TnextCatalogIcons::HARNESS_LOGOS[harness]
    image = %(<img src="/harness-logos/#{logo}" alt="" width="13" height="13">) if logo
    %(<span class="catalog-harness">#{image}#{escape(harness)}</span>)
  end

  def index_schedules(schedules)
    @schedule_by_target = schedules.each_with_object({}) do |schedule, index|
      key = schedule["last_target_key"].to_s
      key = schedule["agent_key"].to_s if key.empty?
      index[key] ||= schedule unless key.empty?
    end
  end

  def roles(agent, orchestrator)
    tags = []
    schedule = @schedule_by_target[agent["key"]] if [nil, "local"].include?(agent["server_key"])
    if schedule || agent["scheduled"] || !agent["schedule_key"].to_s.empty?
      state = schedule ? schedule["status"].to_s : ""
      intent = { "stopped" => "danger", "paused" => "warning", "scheduled" => "success" }.fetch(state, "info")
      tags << role_icon("Scheduled agent", intent, CALENDAR)
    end
    tags << role_icon("Orchestrator", "active", ORCHESTRATOR) if orchestrator
    delegation = agent["delegation"]
    parent = delegation["parent"] if delegation.is_a?(Hash)
    if parent.is_a?(Hash) && (parent["agent_key"] || parent["key"])
      tags << if parent["owner"] == "user"
                role_icon("Taken-over subagent", "warning", TAKEOVER)
              else
                role_icon("Subagent", "active", SUBAGENT)
              end
    end
    tags.join
  end

  def role_icon(label, intent, artwork)
    %(<span class="agent-role" data-intent="#{intent}" role="img" aria-label="#{label}" title="#{label}"><svg class="icon" aria-hidden="true" viewBox="0 0 24 24">#{artwork}</svg></span>)
  end
end
