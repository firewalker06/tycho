# frozen_string_literal: true

require "digest"
require "json"
require "net/http"
require "open3"
require "rbconfig"
require "securerandom"
require "timeout"
require "tmpdir"
require "uri"

WORKSPACE_API = "/projects/fixture/workspace"

def workspace_request(port, token, method, path, status, data = nil)
  http = Net::HTTP.new("127.0.0.1", port, nil)
  http.open_timeout = 3
  http.read_timeout = 3
  http.max_retries = 0
  request = method.new(WORKSPACE_API + path)
  request["Authorization"] = "Bearer " + token
  if data
    request["Content-Type"] = "application/json"
    request.body = JSON.generate(data)
  end
  response = http.request(request)
  raise "#{request.method} #{path}: expected #{status}, got #{response.code} #{response.body}" unless response.code == status.to_s

  JSON.parse(response.body)
end

def preview_route(relative)
  "/preview?" + URI.encode_www_form("path" => relative)
end

def verify_workspace(port, token, workspace)
  relative = "note with spaces.txt"
  note = File.join(workspace, relative)
  before = "\uFEFFPortable text \u00B7 first draft\r\nSecond line\r\n"
  after = "\uFEFFPortable text \u00B7 saved draft\r\nSecond line\r\n"
  File.binwrite(note, before)

  File.open(note, "rb") do |input|
    opened = input.stat
    named = File.lstat(note)
    puts format("Fixture Ruby metadata (handle/path): device %d/%d, mode %o/%o, matching nonzero file ID %s",
                opened.dev, named.dev, opened.mode, named.mode, opened.ino != 0 && opened.ino == named.ino)
  end

  preview = workspace_request(port, token, Net::HTTP::Get, preview_route(relative), 200).fetch("preview")
  raise "Wrong preview bytes or version" unless preview["editable"] && preview["content"] == before &&
    preview["size_bytes"] == before.bytesize && preview["version"] == Digest::SHA256.hexdigest(before)

  edit = { "path" => relative, "version" => preview.fetch("version"), "content" => after }
  updated = workspace_request(port, token, Net::HTTP::Put, "/file", 200, edit).fetch("preview")
  raise "Wrong bytes after replacement" unless updated["content"] == after && File.binread(note) == after.b
  raise "Wrong version after replacement" unless updated["version"] == Digest::SHA256.hexdigest(after)

  stale = workspace_request(port, token, Net::HTTP::Put, "/file", 409, edit.merge("content" => "stale text"))
  raise "Stale write was not rejected" unless stale.dig("details", "code") == "stale" && File.binread(note) == after.b

  outside = File.join(File.dirname(workspace), "outside.txt")
  File.binwrite(outside, "Keep outside bytes\r\n")
  denied = workspace_request(port, token, Net::HTTP::Get, preview_route("../outside.txt"), 400)
  raise "Traversal was not rejected" unless denied.dig("details", "code") == "invalid_path"

  deletion = { "path" => relative, "version" => updated.fetch("version") }
  workspace_request(port, token, Net::HTTP::Delete, "/file", 200, deletion)
  workspace_request(port, token, Net::HTTP::Get, preview_route(relative), 404)
  raise "Wrong bytes after deletion" unless Dir.children(workspace).empty? && File.binread(outside) == "Keep outside bytes\r\n"

  puts "PASS Workspace preview bytes, edit by replacement, stale write, containment and delete"
end

if ARGV.empty?
  command = [RbConfig.ruby, File.expand_path("../../app/server.rb", __dir__)]
elsif ARGV.size == 2 && ARGV.first == "--binary" && !ARGV.last.empty?
  executable = File.realpath(ARGV.last)
  command = [[executable, executable]]
else
  abort "Usage: ruby test/platform/windows_workspace_http.rb [--binary PATH]"
end

Dir.mktmpdir("tnext-workspace-", ENV["RUNNER_TEMP"]) do |root|
  workspace = File.join(File.realpath(root), "drive workspace")
  state = File.join(root, "state")
  Dir.mkdir(workspace)
  Dir.mkdir(state)
  token = SecureRandom.hex(24)
  File.write(File.join(state, "remote-token"), token)
  catalog = { "projects" => [{ "key" => "fixture", "name" => "Fixture", "path" => workspace }] }
  File.write(File.join(state, "catalog.json"), JSON.generate(catalog))
  env = { "TYCHO_STATE_DIR" => state, "TYCHO_PORT" => "0", "TYCHO_TOKEN_FILE" => nil }
  Open3.popen2e(env, *command, chdir: state) do |input, output, child|
    input.close
    begin
      first_line = Timeout.timeout(10) { output.gets }.to_s
      match = %r{\ATycho Next listening on http://127\.0\.0\.1:([0-9]+)\s*\z}.match(first_line)
      raise "Could not start fixture host: #{first_line.inspect}" unless match

      verify_workspace(Integer(match[1]), token, workspace)
    ensure
      begin
        Process.kill("KILL", child.pid) if child.alive?
      rescue Errno::ESRCH
        # The fixture host already exited.
      end
      raise "Fixture host did not stop" unless child.join(3)
    end
  end
end
