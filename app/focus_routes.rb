# frozen_string_literal: true

require_relative "focus_store"
require_relative "focus_views"

module TnextFocusRoutes
  DOCUMENT = %r{\A/agents/([^/]+)/focus\z}
  OPERATION = %r{\A/agents/([^/]+)/focus/operation\z}
  FRAGMENT = %r{\A/ui/fragments/agents/([^/]+)/focus\z}

  def self.dispatch(client, request, catalog_path, runs)
    fragment = FRAGMENT.match(request.path)
    operation = OPERATION.match(request.path)
    route = fragment || operation || DOCUMENT.match(request.path)
    allowed = request.method == "GET" ? !operation : request.method == "PUT" && !fragment
    return false unless route && allowed

    projects = TnextProjectCatalog.read(catalog_path).fetch("projects")
    body = request.method == "PUT" ? TnextHost.read_json_body(client, request) : nil
    status, payload = runs.focus_document(route[1], projects, request.method, body,
                                          render: fragment || operation, intent: !operation.nil?)
    TnextHost.write_json(client, status, payload)
    true
  end
end
