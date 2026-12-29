# frozen_string_literal: true

require_relative "project_catalog"

module TnextMemoryHandoffRoutes
  PATH = "/memory-handoffs"

  def self.dispatch(client, request, catalog_path, runs)
    return false unless request.path == PATH
    return false unless request.method == "GET"

    projects = TnextProjectCatalog.read(catalog_path).fetch("projects")
    TnextHost.write_json(client, 200, runs.memory_handoffs(projects))
    true
  rescue JSON::ParserError, SystemCallError, IOError
    TnextHost.write_json(client, 503, { "error" => "Could not read agent activity. Try again." })
    true
  end
end
