# frozen_string_literal: true

require_relative "attachment_views"

module TnextAttachmentRoutes
  PUBLIC_ROUTE = %r{\A/attachments/([^/]+)(/blob)?\z}
  FRAGMENT_ROUTE = %r{\A/ui/fragments/attachments/([^/]+)\z}
  NO_STORE = "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n"

  def self.dispatch(client, request, catalog_path, runs)
    fragment = FRAGMENT_ROUTE.match(request.path)
    public_route = PUBLIC_ROUTE.match(request.path)
    return false unless fragment || public_route

    method = request.method
    read = %w[GET HEAD].include?(method)
    deleting = method == "DELETE" && public_route && !public_route[2]
    return false unless read || deleting

    projects = TnextProjectCatalog.read(catalog_path).fetch("projects")
    if fragment
      query = TnextHost.query_params(request.query)
      write_fragment(client, method, fragment[1], projects, runs, query["agent"], query["embedded"] == "1")
    elsif deleting
      status, payload = runs.remove_attachment(public_route[1], projects)
      TnextHost.write_json(client, status, payload)
    else
      write_resource(client, method, public_route, projects, runs)
    end
    true
  rescue TnextWorkspaceFiles::Error => error
    status = error.status == 413 ? 413 : 404
    TnextHost.write_error(client, status, request.method == "HEAD")
    true
  rescue JSON::ParserError, SystemCallError, IOError
    TnextHost.write_error(client, 503, request.method == "HEAD")
    true
  end

  def self.write_fragment(client, method, id, projects, runs, scope, embedded)
    target = runs.attachment_data(id, projects, scope)
    if target
      item, record, project, items = target
      service = runs.attachments
      detail = service.detail(item, record["workspace"], record)
      service.add_file_sizes(items, record["workspace"]) unless embedded
      record = record.merge("status" => runs.agent_status(record)) if scope.nil? && !embedded
      html = TnextAttachmentViews.detail(detail, record, project, items, service, embedded, scope.nil?)
    else
      foreign = scope && runs.attachment_data(id, projects)
      message = foreign ? "Attachment belongs to another agent." : "Attachment not found."
      navigation = scope && !embedded && runs.attachment_navigation(scope, projects)
      unless navigation
        TnextHost.write_json(client, 404, { "error" => message }, method == "HEAD")
        return
      end

      record, items = navigation
      runs.attachments.add_file_sizes(items, record["workspace"])
      html = TnextAttachmentViews.missing(record, items, id, message)
    end
    TnextHost.write_response(client, 200, TnextHost::HTML, html, method == "HEAD", NO_STORE)
  rescue JSON::ParserError, SystemCallError, IOError
    TnextHost.write_error(client, 503, method == "HEAD")
  end

  def self.write_resource(client, method, public_route, projects, runs)
    target = runs.attachment_data(public_route[1], projects)
    head_only = method == "HEAD"
    unless target
      TnextHost.write_error(client, 404, head_only)
      return
    end

    item, record = target
    service = runs.attachments
    unless public_route[2]
      detail = service.detail(item, record["workspace"], record)
      if detail["source_missing"]
        TnextHost.write_response(client, 404, TnextHost::JSON_TYPE,
                                 JSON.generate("error" => detail["content_error"]), head_only, NO_STORE)
      else
        TnextHost.write_response(client, 200, TnextHost::JSON_TYPE, JSON.generate("attachment" => detail), head_only, NO_STORE)
      end
      return
    end

    blob = service.blob(item, record["workspace"], record)
    unless blob
      TnextHost.write_error(client, 404, head_only)
      return
    end

    name = item["filename"] || File.basename(item.fetch("path"))
    ascii = name.gsub(/[^a-zA-Z0-9_. -]/, "_")
    encoded = URI.encode_www_form_component(name).gsub("+", "%20")
    disposition = "Content-Disposition: attachment; filename=\"#{ascii}\"; filename*=UTF-8''#{encoded}\r\n"
    TnextHost.write_response(client, 200, blob[0], blob[1], head_only, NO_STORE + disposition)
  end
end
