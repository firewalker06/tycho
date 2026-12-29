# frozen_string_literal: true

require_relative "../support/assertions"
require_relative "../support/isolated_host"
require_relative "../support/local_state"

include Assertions

Dir.mktmpdir("tnext-project-") do |root|
  IsolatedHost.open(root, [RbConfig.ruby, File.expand_path("../../app/server.rb", __dir__)]) do |host|
    TnextStateFixture.open(host.state).write("settings", "catalog", {"projects" => []})
    host.start
    home = host.root / "home"
    starter = home / "tycho-projects"
    equal([200, {"project_creation" => {"home" => home.to_s, "starter_directory" => starter.to_s}}],
          host.response("/setup/project-creation"))
    equal([200, {"projects" => []}], host.response("/projects"))

    outside = host.root / "outside"
    outside.mkdir
    (home / "escape").make_symlink(outside)
    shared = home / "shared"
    shared.mkdir
    shared.chmod(0o777)
    file = home / "keep.txt"
    file.write("preserve")
    ["~/../outside/bad", (outside / "bad").to_s, "~/escape/bad", "relative",
     "~/absent/bad", "~/shared/bad", file.to_s].each do |path|
      code, result = host.response("/projects", {name: "Rejected", key: "reject", path: path})
      equal(400, code)
      equal(true, result.dig("details", "creation_rejected"))
    end
    equal([200, {"projects" => []}], host.response("/projects"))
    equal([], outside.children)
    equal([], shared.children)
    equal("preserve", file.read)
    assert(!starter.exist? && !(home / "absent").exist?)

    existing = home / "existing"
    existing.mkdir
    (existing / "keep.txt").write("keep this content")
    (home / "alias").make_symlink(existing)
    payload = {"key" => "linked_folder", "name" => "Linked", "group" => "Research",
               "path" => "~/alias", "creation_request_id" => SecureRandom.uuid}
    2.times do
      code, result = host.response("/projects", payload)
      equal(201, code)
      equal(payload.merge("path" => existing.to_s), result.fetch("project").slice(*payload.keys))
    end
    code, result = host.response("/projects", payload.merge("path" => existing.to_s))
    equal(409, code)
    equal(true, result.dig("details", "creation_rejected"))
    equal(409, host.response("/projects", {key: "linked_folder", name: "Duplicate"}).first)
    equal([existing / "keep.txt"], existing.children)
    equal("keep this content", (existing / "keep.txt").read)
    assert(!(starter / "linked_folder").exist?)

    request = {"key" => "cafe-workbench", "name" => "Café Workbench", "creation_request_id" => SecureRandom.uuid}
    expected = request.merge("path" => (starter / request["key"]).to_s, "group" => nil)
    code, result = host.response("/projects", request)
    equal(201, code)
    equal(expected, result.fetch("project").slice(*expected.keys))
    host.stop
    host.start
    code, result = host.response("/projects/cafe-workbench")
    equal(200, code)
    identity = expected.except("creation_request_id")
    equal(identity, result.fetch("project").slice(*identity.keys))
    code, result = host.response("/projects", request)
    equal(201, code)
    equal(expected, result.fetch("project").slice(*expected.keys))
    equal(1, host.response("/projects").last.fetch("projects").count { |project| project["key"] == request["key"] })

    explicit = home / "explicit-new"
    equal(201, host.response("/projects", {key: "explicit", name: "Explicit", path: explicit.to_s}).first)
    assert(explicit.directory?)
    equal(1, host.response("/projects").last.fetch("projects").count { |project| project["key"] == "linked_folder" })
  end
end
puts "PASS project paths, folder registration, replay and conflicts"
