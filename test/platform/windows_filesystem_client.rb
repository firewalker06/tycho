# frozen_string_literal: true

require_relative "../../app/projects"
require_relative "../../app/workspace_files"
require_relative "../../app/harness_registry"

state, workspace_path, workspace, executable = ARGV
puts File::ALT_SEPARATOR ? File::ALT_SEPARATOR.ord : 0
puts File::PATH_SEPARATOR.ord

catalog = File.join(state, "catalog.json")
project = TnextProjects.create(catalog, { "key" => "fixture", "name" => "Fixture", "path" => workspace_path })
raise "Project workspace does not match" unless project["path"] == File.realpath(workspace)
saved = TnextProjects.find(catalog, "fixture")
raise "Project workspace was not saved" unless saved["path"] == project["path"]
puts "Project workspace created and saved"

relative = "note.txt"
note = File.join(workspace, relative)
File.binwrite(note, "before\n")
files = TnextWorkspaceFiles.new(workspace_path)
preview = files.preview(relative)
raise "Could not read workspace file" unless preview["content"] == "before\n"
updated = files.mutate(relative, preview["version"], "after\n", false)
raise "Could not update workspace file" unless updated["content"] == "after\n" && File.binread(note) == "after\n"
files.mutate(relative, updated["version"], "", true)
raise "Could not delete workspace file" if File.exist?(note)
puts "Workspace file read, updated and deleted"

registry = TnextHarnessRegistry.new(state, File.basename(executable))
command, _, source = registry.execution("codex")
raise "Executable was not found on PATH" unless command == [File.expand_path(executable)] && source == "env"
puts "Harness executable found in second PATH directory"
