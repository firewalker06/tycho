# frozen_string_literal: true

require_relative "result_views"
require_relative "project_change_views"
require_relative "workspace_views"
require_relative "focus_views"
require_relative "agent_lifecycle_views"

# Render public JSON from an original Tycho peer with the rebuilt views.
# The peer remains responsible for all access to its workspace and records.
class TnextOriginalPeerViews
  AGENT = %r{\A/ui/fragments/agents/([^/]+)\z}
  PROJECT = %r{\A/ui/fragments/projects/([^/]+)/(metadata|edit|diff)\z}
  WORKSPACE = %r{\A/projects/([^/]+)/workspace/view\z}
  ATTACHMENT = %r{\A/ui/fragments/attachments/([^/]+)\z}
  ATTACHMENT_ID = /\A[A-Za-z0-9_-]{1,100}\z/

  def initialize(peers, owner, token, harnesses)
    @peers = peers
    @owner = owner
    @token = token
    @harnesses = harnesses
  end

  def render(path, params)
    if (match = AGENT.match(path))
      agent(match[1], params)
    elsif (match = PROJECT.match(path))
      project(match[1], match[2], params)
    elsif (match = WORKSPACE.match(path))
      key = TnextProjectRoutes.decode(match[1])
      TnextWorkspaceViews.new({ "key" => scoped(key) }, params,
                              Workspace.new(self, "/projects/#{match[1]}/workspace")).render
    elsif (match = ATTACHMENT.match(path))
      attachment(TnextProjectRoutes.decode(match[1]), nil, params)
    end
  end

  def archive_fragment(segment)
    key = TnextProjectRoutes.decode(segment)
    agent = agent_data(key)
    preview = yield(key) unless agent["archived"]
    TnextAgentLifecycleViews.render(agent.merge("original_peer" => true), "archive", preview, @harnesses, [])
  end

  def read(path, query, field)
    response = @peers.forward(@owner, "GET", path, URI.encode_www_form(query), "application/json", "", @token)
    data = response.json
    if response.status != 200
      message = data["error"] || "The peer could not return this resource."
      raise TnextConnectedServers::Error.new(response.status.between?(400, 599) ? response.status : 502, message)
    end

    value = data[field]
    return value if value.is_a?(Hash) || value.is_a?(Array)

    raise TnextConnectedServers::Error.new(502, "The peer returned an incomplete resource.")
  end

  def focus_document(segment)
    record = agent_data(TnextProjectRoutes.decode(segment))
    focus = focus_data(read("/agents/#{segment}/focus", {}, "focus"))
    TnextFocusViews.new(focus, record_view(record, record["key"])).payload
  end

  def apply_focus_operation(segment, body)
    operation = TnextFocusOperation.new(body)
    record = agent_data(TnextProjectRoutes.decode(segment))
    path = "/agents/#{segment}/focus"

    # Classic peers keep the write lock and decide whether the revision is current.
    # Read again after one rejected CAS and let the same operation check safety.
    2.times do |attempt|
      current = focus_data(read(path, {}, "focus"))
      replacement = operation.replacement(current)
      response = @peers.forward(@owner, "PUT", path, "", "application/json", JSON.generate(replacement), @token)
      next if response.status == 409 && attempt == 0

      payload = response.json
      unless response.status == 200
        message = payload["error"] || "The peer could not save Focus."
        raise TnextConnectedServers::Error.new(response.status.between?(400, 599) ? response.status : 502, message)
      end

      focus = focus_data(payload["focus"])
      return TnextFocusViews.new(focus, record_view(record, record["key"])).payload.merge("target" => operation.target)
    end
  end

  def relative_path(path, workspace)
    prefix = workspace.end_with?("/") ? workspace : workspace + "/"
    path.start_with?(prefix) ? path.delete_prefix(prefix) : nil
  end

  def local_path(value, directory, workspace)
    return nil if !value || workspace.to_s.empty? || value.start_with?("file:")

    path = File.expand_path(value, directory)
    relative_path(path, workspace) ? path : nil
  end

  private

  def focus_data(focus)
    unless focus.is_a?(Hash) && focus["revision"].is_a?(Integer) && focus["sections"].is_a?(Array)
      raise TnextConnectedServers::Error.new(502, "The peer returned an incomplete Focus document.")
    end

    focus
  end

  def agent(segment, params)
    key = TnextProjectRoutes.decode(segment)
    return attachment(params["attachment"], key, params) if params["attachment"]

    raw = agent_data(key)
    record = record_view(raw, key)
    project = @peers.cached_project(@owner, raw["project_key"])
    blocks = list(read("/agents/#{segment}/conversation", { "limit" => 200 }, "conversation"))
    blocks = blocks.reject { |block| block["kind"] == "delegation_event" && block.dig("metadata", "event") == "agent_started" }
    blocks = blocks.map { |block| decorate_block(block, record) }
    if params["before"] && params["version"]
      index = params["before"].to_i
      anchor = blocks[index] if index >= 0
      unless anchor && params["version"] == TnextResultViews.block_version(anchor)
        raise TnextConnectedServers::Error.new(409, "Conversation history changed. Refresh and try again.")
      end
    end
    TnextResultViews.new(record, blocks, project ? project["name"] : raw["project_key"], params["summary"], nil, params["before"])
      .render(known_history_version: params["history_version"])
  end

  def agent_data(key)
    record = object(read("/agents/#{segment(key)}", {}, "agent"))
    unless record["key"] == key && record["project_key"].is_a?(String) && !record["project_key"].empty?
      raise TnextConnectedServers::Error.new(502, "The peer returned an incomplete agent.")
    end

    record
  end

  def record_view(raw, key)
    data = raw.merge("key" => scoped(key), "project_key" => scoped(raw["project_key"]),
                     "original_peer" => true, "stoppable" => raw["running"] == true)
    data["attachments"] = list(raw["attachments"]).filter_map { |item| attachment_item(item, key) }
    data["inquiry_server_id"] ||= object(raw["delegation"])["server_id"]
    data
  end

  def decorate_block(block, record)
    details = object(block["metadata"])
    files = record["attachments"]
    if (block["kind"] == "delegation_event" || details["delegation_callback"]) && details["agent_reference"].is_a?(Hash)
      reference = details["agent_reference"]
      key = reference["agent_key"]
      if key && reference["server_id"] == record["inquiry_server_id"]
        project = @peers.cached_project(@owner, reference["project_key"])
        reference = reference.merge("key" => scoped(key), "project_name" => project && project["name"])
      else
        reference = reference.merge("state" => "offline")
      end
      details = details.merge("agent_reference" => reference)
    end
    if block["kind"] == "run_summary"
      details = details.merge("attachments" => list(details["attachments"]).map { |item| summary_item(item, files) })
      details["summary_sections"] = list(details["summary_sections"]).map do |item|
        item["type"] == "attachment" ? item.merge("attachment" => summary_item(object(item["attachment"]), files)) : item
      end
      details["delegated_actions"] = list(details["delegated_actions"]).filter_map do |action|
        reference = object(action["agent_reference"])
        key = reference["agent_key"]
        next if !key.is_a?(String) || key.empty? || reference["server_id"] != record["inquiry_server_id"]

        action.merge("agent_reference" => reference.merge("key" => scoped(key)))
      end
    end
    block.merge("metadata" => details)
  end

  def summary_item(item, files)
    files.find do |file|
      (item["id"] && item["id"] == file["id"]) || (item["path"] && item["path"] == file["path"]) ||
        (item["url"] && item["url"] == file["url"])
    end || item.reject { |key, _| key == "id" }
  end

  def attachment(id, expected, params)
    unless id.to_s.match?(ATTACHMENT_ID)
      raise TnextConnectedServers::Error.new(404, "Attachment not found.")
    end
    data = object(read("/attachments/#{id}", {}, "attachment"))
    key = data["agent_key"]
    if data["id"] != id || !key.is_a?(String) || key.empty? || (expected && key != expected)
      raise TnextConnectedServers::Error.new(404, "Attachment not found for this agent.")
    end

    item = attachment_item(data, key)
    raw = agent_data(key)
    record = record_view(raw, key)
    project = { "key" => record["project_key"] }
    TnextAttachmentViews.detail(item, record, project, record["attachments"], self, params["embedded"] == "1", expected.nil?)
  end

  def attachment_item(item, key)
    id = item["id"].to_s
    return nil unless id.match?(ATTACHMENT_ID)

    source = item["path"].to_s
    title = item["title"].to_s
    filename = source.empty? ? id : File.basename(source)
    item.merge("id" => id, "agent_key" => scoped(key), "read_only" => true, "path" => source,
               "blob_path" => "/servers/#{@owner}/attachments/#{id}/blob",
               "title" => title.empty? ? filename : title, "filename" => filename)
  end

  def project(key, action, params)
    path = "/projects/#{key}"
    record = object(read(path, {}, "project"))
    unless record["key"] == TnextProjectRoutes.decode(key)
      raise TnextConnectedServers::Error.new(502, "The peer returned an incomplete project.")
    end

    case action
    when "metadata"
      TnextProjectChangeViews.metadata(record)
    when "edit"
      TnextProjectChangeViews.edit(record, @peers.cached_projects(@owner), @harnesses.profiles)
    else
      scope = TnextProjectRoutes.scope(params["scope"])
      TnextProjectChangeViews.diff(record, object(read(path + "/git/diff", { "scope" => scope }, "diff")))
    end
  end

  def scoped(key)
    "#{@owner}/#{key}"
  end

  def segment(value)
    URI.encode_www_form_component(value).gsub("+", "%20")
  end

  def list(value)
    value.is_a?(Array) ? value.select { |item| item.is_a?(Hash) } : []
  end

  def object(value)
    value.is_a?(Hash) ? value : {}
  end

  class Workspace
    def initialize(peer, path)
      @peer = peer
      @path = path
    end

    def list(path, offset, limit)
      @peer.read(@path, { "path" => path, "offset" => offset, "limit" => limit }.compact, "workspace")
    end

    def search(term, offset, limit)
      @peer.read(@path + "/search", { "query" => term, "offset" => offset, "limit" => limit }.compact, "workspace")
    end

    def preview(path)
      @peer.read(@path + "/preview", { "path" => path }, "preview")
    end
  end
end
