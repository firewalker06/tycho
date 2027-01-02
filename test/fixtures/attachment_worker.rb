#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"

exit 0 if ARGV == %w[auth status] || ARGV == ["--version"]
abort "Unexpected harness command" unless ARGV.first == "exec" && ARGV.include?("--output-schema")
$stdout.sync = true
prompt = STDIN.read
if prompt.start_with?('{"type":"structured_output_validation_error"')
  abort "Correction did not resume" unless ARGV.include?("resume") && ARGV.include?("attachment-fixture-session")

  feedback = JSON.parse(prompt)
  prompt = File.read(File.join(File.dirname(ARGV.fetch(ARGV.index("-o") + 1)), "prompt"))
end
initial = prompt.include?("Collect the attachment examples.")
later = prompt.include?("Collect the later attachment.")
archive = prompt.include?("Archive attachment fixture.")
reattach = prompt.include?("Reattach the report.")
composer = prompt.include?("Inspect composer upload.")
editor = prompt.include?("Read these composer files.")
inquiry = prompt.include?("Ask before continuing.")
blocked = prompt.include?("Report a blocked fixture.")
abort "Unexpected task" unless initial || later || archive || reattach || composer || editor || inquiry || blocked
if editor
  files = prompt.lines.filter_map do |line|
    next unless line.start_with?("- file ")

    name, path = line.delete_prefix("- file ").strip.split(": ", 2)
    [name, { "bytes" => File.binread(path).bytes, "path" => path }]
  end
  File.write("fixture-composer-files.json", JSON.generate(files.to_h))
end
if composer
  upload = prompt.lines.find { |line| line.start_with?("- file composer-note.txt: ") }
  abort "Upload path was not provided to the worker" unless upload
  path = upload.delete_prefix("- file composer-note.txt: ").strip
  abort "Wrong upload bytes" unless File.binread(path) == "Composer fixture bytes.\n".b
end

def option(name)
  ARGV.fetch(ARGV.index(name) + 1)
end

def file(title, path, mime)
  { "type" => "file", "title" => title, "path" => File.expand_path(path), "mime_type" => mime,
    "url" => nil, "description" => nil }
end

items = [
  file("Field notes", "reports/notes.md", "text/markdown"),
  file("Sample data", "data.json", "application/json"),
  file("HTML card", "card.html", "text/html"),
  file("Sample image", "pixel.png", "image/png"),
  file("Binary sample", "packet.bin", "application/octet-stream"),
  file("Removed source", "transient.txt", "text/plain"),
  { "type" => "link", "title" => "Example reference", "url" => "https://example.invalid/reference",
    "path" => nil, "description" => nil, "mime_type" => nil }
]
summary = "Collected the attachment examples."
if initial && prompt.include?("file correction")
  if feedback
    File.open("corrections.jsonl", "a") { |log| log.puts JSON.generate(feedback) }
    exit 7 if prompt.include?("failed retry")
  end
  fixed = feedback && (prompt.include?("fix files") || prompt.include?("preserve downloads"))
  items = [items.first, file("Report", fixed ? "later.md" : "absent.md", "text/markdown")]
  readable = fixed || prompt.include?("preserve downloads")
  embedded = file("Data", readable ? "data.json" : "unreadable.json", "application/json")
  summary = "Collected the requested files."
elsif initial && prompt.include?("workspace eligibility")
  items = [
    file("Excluded image", "tmp/example.png", "image/png"),
    file("Missing image", "missing.png", "image/png"),
    file("Allowed image", "previews/tycho/example.png", "image/png"),
    file("Restricted text", "restricted.txt", "text/plain"),
    file("Copy of .env", ".env", "text/plain"),
    file(".ssh/private.png", ".ssh/private.png", "image/png")
  ]
  items.last["description"] = items.last["path"]
  summary = "Completed the image check."
elsif initial && prompt.include?("outside workspace")
  items = [
    file("Wide preview", "../outside/wide.png", "image/png"),
    file("Phone preview", "../outside/phone.png", "image/png")
  ]
  if prompt.include?("drive paths")
    items.first["path"] = "C:/outside/wide.png"
    items.last["path"] = 'D:\outside\phone.png'
  end
  if prompt.include?("network paths")
    items.first["path"] = "//outside/share/wide.png"
    items.last["path"] = '\\\\outside\share\phone.png'
  end
  if prompt.include?("remote file URIs")
    items.first["path"] = "file://outside/share/wide.png"
    items.last["path"] = "FILE://outside/share/phone.png"
  end
  if prompt.include?("path in title")
    items.last["title"] = items.last["path"]
    items.last["description"] = items.last["path"]
  end
  items.unshift(file("Checklist.png", "pixel.png", "image/png")) unless prompt.include?("rejected only")
  summary = "Completed the image check."
elsif later
  items = [file("Later notes", "later.md", "text/markdown")]
  summary = "Collected the later attachment."
elsif archive
  items = [file("Archive notes", "later.md", "text/markdown")]
  summary = "Completed the attachment archive fixture."
elsif reattach
  items = [items.find { |item| item["title"] == "HTML card" }]
  summary = "Published the report again."
elsif editor
  items = []
  summary = "Child recorded the composer filenames and bytes."
elsif composer
  items = []
  summary = "Worker read the exact composer upload."
end
text = { "type" => "text", "text" => summary, "url" => nil, "attachment" => nil }
sections = [text]
sections << { "type" => "attachment", "text" => nil, "url" => nil, "attachment" => embedded || items.first } unless items.empty?
schema = JSON.parse(File.read(option("--output-schema")))
result = schema.fetch("required").to_h { |key| [key, nil] }
result.merge!("status" => blocked ? "blocked" : "success", "summary" => text.fetch("text"),
              "attachments" => items, "summary_sections" => sections)
if feedback && prompt.include?("preserve downloads")
  case prompt
  when /report failure/
    result.merge!("status" => "failed", "summary" => "Correction failed.")
    result.merge!("attachments" => [], "summary_sections" => nil) if prompt.include?("empty result")
  when /drop notes/
    items.shift
  when /drop inline/
    sections.pop
  when /replace notes/
    items.first["path"] = "workspace-guide.txt"
  when /omit missing/
    items.pop
  end
end
if inquiry
  result.merge!("status" => "input_required", "summary" => "Waiting for the fixture answer.",
                "inquiry" => { "message" => "Which fixture item should I check?", "fields" => [] })
end
File.write("fixture-launch", Process.pid.to_s)
File.write("fixture-input", prompt, mode: "a")
puts JSON.generate(type: "thread.started", thread_id: "attachment-fixture-session") unless prompt.include?("without session")
puts JSON.generate(type: "turn.started")
if File.exist?("split-context")
  49.times do |index|
    puts JSON.generate(type: "item.completed", item: { type: "agent_message", id: "page-#{index}", text: "Page message #{index}" })
  end
end
gate = feedback ? "correction" : initial ? "initial" : later ? "later" : nil
if gate && File.exist?("hold-#{gate}")
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 50
  until File.exist?("release-#{gate}")
    abort "Fixture release timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

    sleep 0.025
  end
end
File.write(option("-o"), JSON.generate(result))
puts JSON.generate(type: "item.completed", item: { type: "agent_message", text: JSON.generate(result) })
puts JSON.generate(type: "turn.completed", usage: {})
