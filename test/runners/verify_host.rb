# frozen_string_literal: true

require "fileutils"
require "digest"
require "json"
require "open-uri"
require "optparse"
require "open3"
require "rbconfig"
require "tmpdir"

ROOT = File.expand_path("../..", __dir__)
REFERENCE_COMMIT = "6375f0e62a3f5a901121e0cd232781de0b2c9854"
FAILED_CHECKS = []
REFERENCE_BROWSER_LIBRARIES = {
  "mermaid@12.2.0/dist/mermaid.min.js" => "a8a6a6f805b074a8261a2825c86f99c8054acb3b35f50bb7e24a4f9f2c3c3b9f",
  "marked@18.0.3/lib/marked.umd.js" => "8fe6e9d26d01533807fdb8d7d081a4de43bb3909f7ba15ac69606f5e11891599",
  "dompurify@3.4.17/dist/purify.min.js" => "cd37898f9782adf54820c413191b5691803f0f137c799d6edcfd38523b4c2c31"
}.freeze
FIXTURE_PROGRAMS = { ".cjs" => "node", ".rb" => RbConfig.ruby }.freeze

MAIN_PAGE_CHECKS = [
  ["Main headers, navigation and keyboard actions", "browser/main_page_shell.cjs"],
  ["Now attention rows, requests and recovery", "browser/now_parity_browser.cjs"],
  ["Agent catalog, projects and conversation panes", "browser/agents_visual_browser.cjs"],
  ["Conversation activity and saved Summary links", "browser/agents_content_browser.cjs"],
  ["Open a saved attachment from the composer and pane tab", "browser/agent_attachment_entry_browser.cjs"],
  ["Schedule cards, forms and session actions", "browser/schedule_surface_browser.cjs"]
].freeze

def offline_http(label, fixture, interface, flags = [])
  [label, fixture, interface, flags, nil, true]
end

# Each row keeps the fixture's own command-line interface. Some Ruby fixtures
# take the interpreter, others the server file, and others a launch command.
HOST_CHECKS = {
  "main-pages" => MAIN_PAGE_CHECKS.map { |label, entry| [label, entry, :executable] },
  "entry" => [
    ["Full server Agents and phone onboarding layout", "browser/entry_layout_browser.cjs", :executable]
  ],
  "runtime" => [
    offline_http("HTTP access and process behavior", "http/host_runtime_test.rb", :runtime),
    offline_http("Runtime CLI commands and compatibility", "http/runtime_cli_test.rb", :runtime),
    offline_http("Queue CLI lifecycle and replay", "http/queue_cli_test.rb", :runtime),
    offline_http("Project CLI lifecycle and retention", "http/project_cli_test.rb", :runtime),
    offline_http("Memory handoff CLI export and visibility filtering", "http/memory_handoff_cli_test.rb", :runtime),
    offline_http("Server CLI and connected credentials", "http/server_cli_test.rb", :runtime),
    offline_http("Metrics CLI query and retired backfill", "http/metrics_cli_test.rb", :runtime),
    offline_http("Agent CLI lifecycle and saved state", "http/agent_cli_test.rb", :runtime)
  ],
  "shell" => [
    ["Shell startup and retry", "browser/shell_startup.cjs", :executable],
    ["Desktop and mobile navigation", "browser/shell_navigation.cjs", :executable],
    ["Shell surfaces, flyouts and focus return", "browser/shell_surfaces_browser.cjs", :entry],
    ["Now mascot visibility and timer", "browser/now_mascot_browser.cjs", :executable],
    ["Cold scripts, route loading and retry", "browser/browser_delivery.cjs", :executable]
  ],
  "access" => [
    ["Protected access", "browser/original_access.cjs", :executable],
    ["Remote listener and addresses", "browser/connection_browser.cjs", :connection],
    ["Remote browser and live origin", "browser/connection_browser.cjs", :connection, ["--combined"]]
  ],
  "projects" => [
    ["Project creation", "browser/project_onboarding.cjs", :executable],
    ["Project starter prompt and clipboard controls", "browser/project_actions_browser.cjs", :entry],
    ["Project editing and Git changes", "browser/project_changes_browser.cjs", :entry],
    ["Conversation actions and idle context", "browser/project_changes_browser.cjs", :entry, ["--conversation-menu"]],
    ["Git conflict paths and timeout recovery", "browser/project_changes_browser.cjs", :entry, ["--edge-cases"]],
    ["Project visibility and default selection", "browser/project_visibility_browser.cjs", :executable],
    ["Hidden bookmarks, saved runs and restored project visibility", "browser/hidden_agent_bookmarks.cjs", :executable, ["--extended"]],
    ["Guarded project deletion and archive", "browser/project_deletion_browser.cjs", :executable],
    ["Deletion worker recovery and schedule guard", "browser/project_deletion_browser.cjs", :executable, ["--http-only"]],
    ["Project files and concurrent edits", "browser/workspace_browser.cjs", :entry]
  ],
  "task-entry" => [
    ["Task and saved result upgrade", "browser/task_browser.cjs", :command, ["--"]],
    ["Automatic names and creation request recovery", "browser/agent_titles_browser.cjs", :entry],
    ["Full project and Quick Agent forms", "browser/full_agent_form_browser.cjs", :entry],
    ["Completed run link", "browser/daily_browser.cjs", :entry]
  ],
  "agents" => [
    offline_http("Worker, result and restart", "http/agent_runs_http_test.rb", :command, ["--"]),
    offline_http("Prompt file cleanup after a stop", "http/prompt_file_stop_test.rb", :command, ["--"]),
    ["Responsive project grid", "browser/project_grid_browser.cjs", :executable],
    ["Agent catalog and read state", "browser/catalog_browser.cjs", :entry],
    ["Parent Conversation delegation", "browser/conversation_delegation_browser.cjs", :entry],
    ["Agent lifecycle and delegation", "browser/agent_lifecycle_browser.cjs", :entry],
    ["Saved templates and guarded Edit or Clone", "browser/lifecycle_template_browser.cjs", :entry],
    ["Stop the current run and save on the guarded Edit screen", "browser/lifecycle_template_browser.cjs", :entry, [],
      { "LIFECYCLE_STOP_ONLY" => "1" }],
    ["Agent switcher", "browser/switcher_browser.cjs", :entry],
    ["Delegated Codex session and retained result", "providers/lifecycle_native.rb", :codex_command],
    ["Follow-up, stop and run history", "browser/continue_runs_browser.cjs", :command, ["--"]],
    ["Shared queue, retries and protected batches", "browser/prompt_queue_browser.cjs", :command, ["--"]],
    ["Queue interruption, recovery controls and discard", "browser/queue_recovery_browser.cjs", :entry]
  ],
  "automation" => [
    ["Workflow and loop defaults", "browser/configuration_browser.cjs", :executable],
    ["First project and harness settings", "browser/onboarding_harnesses.cjs", :executable],
    ["Schema failure, repair and harness diagnostics", "browser/automation_readiness.cjs", :executable]
  ],
  "focus" => [
    offline_http("Focus revisions and restart", "http/focus_http_test.cjs", :command),
    ["Saved Focus in the browser", "browser/focus_browser.cjs", :executable],
    ["Side conversations across screen widths", "browser/agent_panels_browser.cjs", :executable]
  ],
  "live" => [
    ["Live events and foreground recovery", "browser/live_updates_browser.cjs", :command]
  ],
  "peers" => [
    offline_http("Configured peer routing", "http/connected_server_broker_http.cjs", :executable),
    ["Connected servers in the browser", "browser/connected_servers_browser.cjs", :executable],
    ["Peer Conversation outage recovery", "browser/peer_conversation_outage.cjs", :executable],
    ["Peer details and owner-specific Quick Agent choices", "browser/original_peer_details.cjs", :executable],
    ["Peer Focus and same-ID files", "browser/peer_focus_browser.cjs", :prefixed_executable],
    ["Peer-owner audit", "browser/peer_focus_browser.cjs", :prefixed_executable, ["--owner-audit"]],
    ["Peer archive controls", "browser/peer_focus_browser.cjs", :prefixed_executable, ["--archive-ui"]],
    ["Historical delegation links across peers", "browser/peer_focus_browser.cjs", :prefixed_executable, ["--delegation-links"]],
    ["Peer TLS credentials and update recovery", "browser/peer_focus_browser.cjs", :prefixed_executable, ["--peer-recovery"]],
    ["Workspace edits during owner outage", "browser/peer_focus_browser.cjs", :prefixed_executable, ["--edit-outage"]]
  ],
  "review" => [
    offline_http("Pull request routes with a local provider", "http/review_http.cjs", :entry),
    ["Pull request actions", "browser/review_browser.cjs", :entry],
    ["Patch syntax contrast and source byte limit", "browser/review_syntax_browser.cjs", :entry],
    ["Return to a pull request during a refresh", "browser/review_refresh_browser.cjs", :entry],
    ["Recover an unsent Review draft after refresh", "browser/review_draft_refresh_browser.cjs", :entry],
    ["Confirm an unacknowledged Review comment", "browser/review_confirmation_browser.cjs", :entry],
    ["Keep Review focus through reply refresh", "browser/review_reply_focus_browser.cjs", :entry],
    ["Confirm the original Review comment target", "browser/review_receipt_identity.cjs", :entry],
    ["Set aside an unconfirmed Review submission", "browser/review_set_aside_browser.cjs", :entry],
    ["Shared review panes and return to source", "browser/review_panel_browser.cjs", :entry],
    ["Keep Review keyboard focus when returning from a saved Summary", "browser/conversation_review_keyboard.cjs", :entry],
    ["Review reply focus and private draft controls", "browser/review_phone_browser.cjs", :entry]
  ],
  "composer" => [
    ["Composer, drafts and attachments", "browser/composer_browser.cjs", :entry],
    ["Draft reload, send, retry, isolation and queue", "browser/draft_attachments_browser.cjs", :entry],
    ["Composer skills, speech and phone first frame", "browser/composer_controls.cjs", :entry],
    ["Review draft through the composer", "browser/composer_review_browser.cjs", :entry]
  ],
  "firefox" => [
    ["Draft attachment isolation after an origin change", "browser/draft_attachments_firefox.cjs", :entry]
  ],
  "inquiries" => [
    ["Inquiry answers, file previews and live resume", "browser/inquiry_browser.cjs", :entry, ["--live-refresh"]]
  ],
  "attachments" => [
    ["Saved attachments and queued history", "browser/attachment_browser.cjs", :entry, ["--queued-history"]],
    ["Saved files and links across live refresh", "browser/attachment_browser.cjs", :entry, ["--live-refresh"]],
    offline_http("Upload, download and preview limits", "http/attachment_completion_http.cjs", :entry),
    ["File previews and diagrams", "browser/attachment_completion_browser.cjs", :entry]
  ],
  "history" => [
    ["Conversation settings fields", "browser/conversation_settings_browser.cjs", :entry],
    ["Active Conversation parity", "browser/conversation_active_parity.cjs", :entry],
    ["Initial context across pages", "browser/conversation_active_parity.cjs", :entry, [],
      { "TYCHO_SPLIT_CONTEXT" => "1" }],
    ["Selected Summary updates and delegated actions", "browser/summary_parity_browser.cjs", :entry],
    ["Delegated inquiry sends and starts in the selected Summary", "browser/delegated_inquiry_summary_browser.cjs", :entry],
    ["Conversation history, paging and saved context", "browser/conversation_history_browser.cjs", :command, ["--"]],
    ["Stop a run after reconnecting in older history", "browser/conversation_history_browser.cjs", :command, ["--"],
      { "TYCHO_HISTORY_CASE" => "stop" }],
    ["Catch up before loading older messages", "browser/conversation_history_browser.cjs", :command, ["--"],
      { "TYCHO_HISTORY_CASE" => "history", "TYCHO_HISTORY_NO_OLDER" => "1" }],
    ["Catch up when grouped events continue", "browser/conversation_history_browser.cjs", :command, ["--"],
      { "TYCHO_HISTORY_CASE" => "history", "TYCHO_HISTORY_NO_OLDER" => "1", "TYCHO_HISTORY_GROUPED" => "1" }],
    ["Grouped full-page catch-up", "browser/conversation_history_browser.cjs", :command, ["--"],
      { "TYCHO_HISTORY_CASE" => "history", "TYCHO_HISTORY_NO_OLDER" => "1", "TYCHO_HISTORY_GROUPED" => "1", "TYCHO_HISTORY_NEW_COUNT" => "50" }],
    ["Grouped catch-up across two pages", "browser/conversation_history_browser.cjs", :command, ["--"],
      { "TYCHO_HISTORY_CASE" => "history", "TYCHO_HISTORY_NO_OLDER" => "1", "TYCHO_HISTORY_GROUPED" => "1", "TYCHO_HISTORY_NEW_COUNT" => "51" }],
    ["Grouped catch-up across three pages", "browser/conversation_history_browser.cjs", :command, ["--"],
      { "TYCHO_HISTORY_CASE" => "history", "TYCHO_HISTORY_NO_OLDER" => "1", "TYCHO_HISTORY_GROUPED" => "1", "TYCHO_HISTORY_NEW_COUNT" => "101" }],
    ["Preserve a message between tool groups during catch-up", "browser/conversation_history_browser.cjs", :command, ["--"],
      { "TYCHO_HISTORY_CASE" => "history", "TYCHO_HISTORY_NO_OLDER" => "1", "TYCHO_HISTORY_GROUPED" => "1", "TYCHO_HISTORY_NEW_COUNT" => "101",
        "TYCHO_HISTORY_GROUP_BREAK" => "1" }],
    ["Reconnect with a full page of new messages", "browser/conversation_history_browser.cjs", :command, ["--"],
      { "TYCHO_HISTORY_CASE" => "history", "TYCHO_HISTORY_NEW_COUNT" => "50" }],
    ["Reconnect with more than a page of new messages", "browser/conversation_history_browser.cjs", :command, ["--"],
      { "TYCHO_HISTORY_CASE" => "history", "TYCHO_HISTORY_NEW_COUNT" => "51" }],
    ["Reconnect with more than two pages of new messages", "browser/conversation_history_browser.cjs", :command, ["--"],
      { "TYCHO_HISTORY_CASE" => "history", "TYCHO_HISTORY_NEW_COUNT" => "101" }],
    ["Conversation reading position on browser Forward", "browser/conversation_forward_browser.cjs", :entry]
  ],
  "providers" => [
    ["Provider start, resume and saved output", "http/provider_protocols.cjs", :executable, ["--browser"]],
    ["Delegated wait recovery in parent queue reports", "providers/delegated_wait_recovery.rb", :command],
    ["Measured provider events and rendered results", "providers/provider_run_events.rb", :command, ["--rendered", "--"]],
    ["Provider cost in the selected run", "providers/provider_parity.rb", :command, ["--"]]
  ],
  "schedules" => [
    ["Schedule forms and message files", "browser/schedule_browser.cjs", :command],
    ["Saved schedule model during catalog discovery", "browser/schedule_model_browser.cjs", :executable],
    ["Scheduling, overlap and session loops", "browser/schedule_execution_browser.cjs", :command],
    ["Schedule controls, missing files and daemon recovery", "browser/schedule_parity_browser.cjs", :executable],
    ["Schedule-owned context cutover and recovery", "browser/scheduled_context_browser.cjs", :command, [],
      { "TYCHO_SCHEDULED_CONTEXT_LIVE" => "1", "TYCHO_SCHEDULED_CONTEXT_CASE" => nil }],
    offline_http("Manual queue processing on held schedules", "http/schedule_queue_test.rb", :command, ["--"])
  ],
  "appearance" => [
    ["Appearance, palettes and gallery", "browser/appearance_browser.cjs", :executable],
    offline_http("Asset backup CLI", "http/backup_cli.cjs", :executable),
    offline_http("Backdrop API and protected image files", "http/backdrop_http.cjs", :executable),
    ["Backdrop, boot and attachment appearance", "browser/backdrop_browser.cjs", :executable]
  ],
  "notifications" => [
    ["Local notifications and settings refresh", "browser/notifications_browser.cjs", :executable, ["--local-smoke"]],
    ["Saved notification destinations, offline retry and click trace", "browser/notifications_browser.cjs", :executable, ["--route-check", "--click"]],
    ["Phone notification destinations and offline retry", "browser/notifications_browser.cjs", :executable, ["--route-check", "--route-phone"]]
  ]
}.freeze

REFERENCE_CHECKS = {
  "main-pages" => MAIN_PAGE_CHECKS.map { |label, entry| [label, entry, "--original"] },
  "entry" => [
    ["Phone onboarding scroll and actions", "browser/entry_layout_browser.cjs", "--original"]
  ],
  "shell" => [
    ["Shell startup", "browser/shell_startup.cjs", "--original"],
    ["Desktop and mobile navigation", "browser/shell_navigation.cjs", "--original"],
    ["Shell surfaces and focus return", "browser/shell_surfaces_browser.cjs", "--original"],
    ["Now mascot visibility and timer", "browser/now_mascot_browser.cjs", "--original"]
  ],
  "access" => [
    ["Protected access", "browser/original_access.cjs", "--original"],
    ["Connection settings", "browser/connection_browser.cjs", "--original"]
  ],
  "projects" => [
    ["Project creation", "browser/project_onboarding.cjs", "--reference"],
    ["Project starter prompt and clipboard controls", "browser/project_actions_browser.cjs", "--reference"],
    ["Project editing and Git changes", "browser/project_changes_browser.cjs", "--reference"],
    ["Project visibility", "browser/project_visibility_browser.cjs", "--reference"],
    ["Hidden agent bookmarks and project visibility gates", "browser/hidden_agent_bookmarks.cjs", "--reference"],
    ["Guarded project deletion", "browser/project_deletion_browser.cjs", "--reference"],
    ["Project files", "browser/workspace_browser.cjs", "--reference"]
  ],
  "task-entry" => [
    ["Daily task", "browser/daily_browser.cjs", "--original"],
    ["Automatic and supplied agent names", "browser/agent_titles_browser.cjs", "--original"]
  ],
  "agents" => [
    ["Agent catalog", "browser/catalog_browser.cjs", "--original"],
    ["Queue interruption and recovery controls", "browser/queue_recovery_browser.cjs", "--original"],
    ["Agent switcher", "browser/switcher_browser.cjs", "--original"]
  ],
  "automation" => [
    ["Workflow and loop defaults", "browser/configuration_browser.cjs", "--original"],
    ["First project and harness settings", "browser/onboarding_harnesses.cjs", "--reference"],
    ["Schema failure, repair and harness diagnostics", "browser/automation_readiness.cjs", "--reference"]
  ],
  "focus" => [
    ["Focus", "browser/focus_browser.cjs", "--original"],
    ["Side conversations", "browser/agent_panels_browser.cjs", "--original"]
  ],
  "peers" => [
    ["Connected servers", "browser/connected_servers_original.cjs", "--original"],
    ["Peer Focus and same-ID files", "browser/peer_focus_browser.cjs", "--original"],
    ["Peer-owner audit", "browser/peer_focus_browser.cjs", "--original", ["--owner-audit"]]
  ],
  "review" => [
    ["Pull request actions", "browser/review_browser.cjs", "--reference"]
  ],
  "composer" => [
    ["Composer, drafts and attachments", "browser/composer_browser.cjs", "--reference"],
    ["Composer skills and speech controls", "browser/composer_controls.cjs", "--reference"]
  ],
  "inquiries" => [
    ["Inquiry from Now and Conversation", "browser/inquiry_browser.cjs", "--original"]
  ],
  "attachments" => [
    ["Saved file and link attachments", "browser/attachment_browser.cjs", "--reference"],
    ["Upload, download and preview limits", "http/attachment_completion_http.cjs", "--reference"],
    ["File previews and diagrams", "browser/attachment_completion_browser.cjs", "--reference"]
  ],
  "schedules" => [
    ["Schedule model at creation and after edits", "browser/schedule_model_browser.cjs", "--original"],
    ["Manual and due schedule overlap", "reference/original_schedule_overlap.rb", nil],
    ["Schedule-owned context cutover", "browser/scheduled_context_browser.cjs", "--original"]
  ],
  "appearance" => [
    ["Appearance, palettes and gallery", "browser/appearance_browser.cjs", "--original"],
    ["Backdrop, boot and image behavior", "browser/backdrop_browser.cjs", "--original"]
  ]
}.freeze

GROUPS = HOST_CHECKS.keys.freeze

def check(source, label, *command, env: {}, required: false)
  puts "\n#{label}"
  $stdout.flush
  return if system(env, *command, chdir: source)

  abort "Cannot run the checks: #{label}" if required

  warn "Failed check: #{label}"
  FAILED_CHECKS << label
end

def export_source(repository, commit, destination, *paths)
  FileUtils.mkdir_p(destination)
  archive = File.join(destination, "source.tar")
  check(repository, "Export #{commit[0, 7]}", "git", "-C", repository, "archive", "-o", archive, commit, *paths, required: true)
  check(repository, "Extract the fixture", "tar", "-xf", archive, "-C", destination, required: true)
  File.unlink(archive)
end

def prepare_reference_browser_libraries(temporary)
  offline = ENV["ATTACHMENT_REFERENCE_ASSETS"]
  directory = offline || File.join(temporary, "reference-browser-libraries")
  FileUtils.mkdir_p(directory) unless offline
  REFERENCE_BROWSER_LIBRARIES.each do |package_path, checksum|
    file = File.join(directory, File.basename(package_path))
    unless offline
      URI.open("https://cdn.jsdelivr.net/npm/#{package_path}", open_timeout: 10, read_timeout: 45) do |input|
        File.open(file, "wb") { |output| IO.copy_stream(input, output) }
      end
    end
    abort "Missing or wrong original browser library: #{file}" unless File.file?(file) && Digest::SHA256.file(file).hexdigest == checksum
  end
  ENV["ATTACHMENT_REFERENCE_ASSETS"] = File.realpath(directory)
end


def fixture_path(fixture)
  "test/#{fixture}"
end

def fixture_command(source, fixture, args)
  [FIXTURE_PROGRAMS.fetch(File.extname(fixture)), File.join(source, fixture_path(fixture)), *args]
end

# CLI fixtures join the runtime group from the selected source tree.
def host_checks(source)
  fixtures = Dir.glob("http/cli/*_test.rb", base: File.join(source, "test")).map do |fixture|
    offline_http("CLI: #{File.basename(fixture, '_test.rb')}", fixture, :runtime)
  end
  HOST_CHECKS.merge("runtime" => HOST_CHECKS.fetch("runtime") + fixtures)
end

def host_catalog(checks)
  checks.flat_map do |group, rows|
    rows.map do |label, fixture, interface, args, _variables, offline|
      FIXTURE_PROGRAMS.fetch(File.extname(fixture))
      { group: group, fixture: fixture_path(fixture), label: label, interface: interface,
        args: Array(args), offline: offline == true }
    end
  end
end

def host_arguments(interface, extra, mode, ruby, entry, binary, codex)
  native = mode == "native"
  option = native ? "--binary" : "--ruby"
  executable = native ? binary : ruby
  command = native ? [binary] : [ruby, entry]
  case interface
  when :runtime then native ? [option, binary] : []
  when :executable, :prefixed_executable then interface == :prefixed_executable ? [*extra, option, executable] : [option, executable, *extra]
  when :entry then [option, command.last, *extra]
  when :command then [*extra, *command]
  when :connection then native ? ["--native", binary, *extra] : ["--ruby", *extra]
  when :codex_command then [codex, *command]
  else raise ArgumentError, "Unknown fixture interface #{interface}"
  end
end

def run_parallel_offline(rows, source, ruby, entry, codex, temporary, workers)
  priority = %w[http/agent_cli_test.rb http/runtime_cli_test.rb http/project_cli_test.rb
                http/queue_cli_test.rb http/metrics_cli_test.rb http/server_cli_test.rb
                http/backup_cli.cjs http/host_runtime_test.rb]
  ordered = rows.sort_by { |row| priority.index(row[2]) || priority.size }
  jobs = ordered.each_with_index.flat_map do |row, index|
    group, _, fixture, interface, extra, variables = row
    args = host_arguments(interface, Array(extra), "ruby", ruby, entry, nil, codex)
    command = fixture_command(source, fixture, args)
    parts = [nil]
    if fixture == "http/runtime_cli_test.rb" && !Gem.win_platform?
      output, status = Open3.capture2(*command, "--list-parts")
      abort "Cannot list runtime CLI checks" unless status.success?
      parts = JSON.parse(output)
      abort "Missing runtime CLI checks" if parts.empty?
    end
    parts.map do |part|
      name = [index, group, File.basename(fixture), part].compact.join("-")
      env = {"HOME" => Dir.mktmpdir("h", temporary), "TMPDIR" => Dir.mktmpdir("t", temporary)}
      CiPool::Job.new(name: name, command: part ? command + ["--part", part] : command, env: env.merge(variables || {}))
    end
  end
  CiPool.run(jobs, workers, temporary).each do |name, status|
    puts File.read(File.join(temporary, "#{name}.log")) if status.zero?
    FAILED_CHECKS << name unless status.zero?
  end
end

def source_label(source)
  top, status = Open3.capture2("git", "-C", source, "rev-parse", "--show-toplevel", err: File::NULL)
  if status.success? && File.realpath(top.strip) == source
    revision, status = Open3.capture2("git", "-C", source, "rev-parse", "HEAD", err: File::NULL)
    return revision.strip if status.success?
  end
  marker = File.join(source, ".source-commit")
  value = File.file?(marker) ? File.read(marker).strip : ""
  value.match?(/\A[0-9a-f]{40}\z/) ? "#{value} (export marker)" : "revision unavailable"
end

compiler = binary = reference = codex = target = nil
source = ROOT
groups = []
selected_fixtures = []
workers = 1
list_groups = list_checks = offline = false
options = OptionParser.new do |parser|
  parser.banner = "Usage: ruby test/runners/verify_host.rb [--source DIRECTORY] [--spinel FILE | --binary FILE]\n"                   "       [--target ruby|native|both|reference] [--group NAME ...] [--reference REPOSITORY] [--codex FILE]"
  parser.on("--source DIRECTORY", "Product and fixture tree. Default: this checkout.") { |value| source = File.realpath(value) }
  parser.on("--spinel FILE", "Build the selected source once with this compiler.") { |value| compiler = File.realpath(value) }
  parser.on("--binary FILE", "--prebuilt FILE", "Use a prebuilt executable for the selected source.") { |value| binary = File.realpath(value) }
  parser.on("--target TARGET", %w[ruby native both reference], "Select host targets. Default: both.") { |value| target = value }
  parser.on("--group NAME", "Run this group. Repeat to select more groups.") { |value| groups << value }
  parser.on("--list-groups", "Print available groups and exit.") { list_groups = true }
  parser.on("--list-checks", "Print rebuilt-host check bindings as JSON and exit.") { list_checks = true }
  parser.on("--fixture PATH", "Run only this rebuilt-host fixture. Repeat to select more fixtures.") { |value| selected_fixtures << value }
  parser.on("--workers N", "Parallel Ruby offline checks") do |value|
    require_relative "ci_pool"
    workers = CiPool.workers(value)
  end
  parser.on("--offline", "Select public HTTP fixtures that need only loopback access.") { offline = true }
  parser.on("--codex FILE", "Check delegation with the installed Codex CLI and a local provider.") { |value| codex = File.realpath(value) }
  parser.on("--reference REPOSITORY", "Also run selected comparisons from the pinned original revision.") { |value| reference = File.realpath(value) }
end

begin
  options.parse!
rescue OptionParser::ParseError, SystemCallError, ArgumentError => error
  abort "#{error.message}\n#{options}"
end
abort options.to_s unless ARGV.empty?
if list_groups
  puts GROUPS
  exit
end
checks = host_checks(source)
if list_checks
  puts JSON.generate(reference_revision: REFERENCE_COMMIT, checks: host_catalog(checks))
  exit
end

unknown = groups - GROUPS
abort "Unknown check group: #{unknown.join(', ')}. Use --list-groups." unless unknown.empty?
if offline
  unavailable = groups - host_catalog(checks).select { |row| row.fetch(:offline) }.map { |row| row.fetch(:group) }
  abort "No offline HTTP checks in group: #{unavailable.join(', ')}" unless unavailable.empty?
end
groups = groups.empty? ? GROUPS - ["firefox"] : groups.uniq
target ||= (offline ? "ruby" : "both")
if (offline || !selected_fixtures.empty?) && (reference || target == "reference")
  abort "--offline and --fixture select rebuilt-host checks only"
end
modes = target == "both" ? %w[ruby native] : (target == "reference" ? [] : [target])
abort "--workers requires --target ruby --offline" if workers > 1 && !(offline && modes == ["ruby"])
needs_native = modes.include?("native")
abort "Choose one of --spinel and --binary." if compiler && binary
abort "Select --spinel or --binary for a native target.\n#{options}" if needs_native && !compiler && !binary
abort "--spinel and --binary require a native target." if !needs_native && (compiler || binary)
abort "--target reference requires --reference REPOSITORY." if target == "reference" && !reference
[compiler, binary, codex].compact.each do |executable|
  abort "File is not executable: #{executable}" unless File.file?(executable) && File.executable?(executable)
end

host_rows = modes.empty? ? [] : groups.flat_map do |group|
  checks.fetch(group).filter_map do |label, fixture, interface, args, variables, available_offline|
    next if (offline && !available_offline) || (interface == :codex_command && !codex)
    next unless selected_fixtures.empty? || selected_fixtures.include?(fixture_path(fixture))

    [group, label, fixture, interface, args, variables]
  end
end
unavailable = selected_fixtures - host_rows.map { |row| fixture_path(row[2]) }
abort "Fixture has no runnable check in the selected groups: #{unavailable.join(', ')}" unless unavailable.empty?
reference_rows = reference ? groups.flat_map { |group| REFERENCE_CHECKS.fetch(group, []).map { |row| [group, *row] } } : []
entry_fixture = !offline && selected_fixtures.empty? && groups.include?("entry") && !modes.empty?
abort "The selected groups have no checks for #{target}." if host_rows.empty? && reference_rows.empty? && !entry_fixture

ruby = RbConfig.ruby
ENV["PATH"] = [File.dirname(ruby), ENV.fetch("PATH")].join(File::PATH_SEPARATOR)
ENV["GEM_PATH"] ||= Gem.path.join(File::PATH_SEPARATOR)
ENV["TASK_PLAYWRIGHT"] ||= ENV["ENTRY_PLAYWRIGHT"] if ENV["ENTRY_PLAYWRIGHT"]
entry = File.join(source, "app/server.rb")
fixtures = (host_rows + reference_rows).map { |row| File.join(source, fixture_path(row[2])) }
fixtures.concat([File.join(source, "test/browser/entry_browser.cjs"), File.join(source, "test/fixtures/entry_fixture.rb")]) if entry_fixture
fixtures << entry unless modes.empty?
missing = fixtures.uniq.reject { |path| File.file?(path) }
abort "Selected source is missing required files:\n- #{missing.join("\n- ")}" unless missing.empty?

puts "Source and fixtures: #{source} (#{source_label(source)})"
active_groups = (host_rows + reference_rows).map(&:first)
active_groups << "entry" if entry_fixture
puts "Targets: #{target}. Groups: #{active_groups.uniq.join(', ')}."
puts "Reference: #{reference ? "#{reference} at #{REFERENCE_COMMIT}" : "disabled"}"
puts "Ruby: #{ruby}" if modes.include?("ruby")
puts "Prebuilt executable: #{binary} (SHA-256 #{Digest::SHA256.file(binary).hexdigest})" if binary
$stdout.flush

Dir.mktmpdir("tnext-host-check-") do |temporary|
  if compiler
    binary = File.join(temporary, "tycho-next")
    check(source, "Compile the host", compiler, entry, "--require-gate", "--no-inline-hot", "-O", "0", "-o", binary, required: true)
    puts "Built executable: #{binary} (SHA-256 #{Digest::SHA256.file(binary).hexdigest})"
  end

  if reference && (!reference_rows.empty? || entry_fixture)
    original = File.join(temporary, "original")
    check(source, "Prepare a disposable original checkout", "git", "clone", "--quiet", "--shared", "--no-checkout", "--",
          reference, original, required: true)
    check(source, "Check out #{REFERENCE_COMMIT}", "git", "-C", original, "checkout", "--quiet", "--detach",
          REFERENCE_COMMIT, required: true)
    if reference_rows.any? { |row| %w[attachments composer].include?(row[0]) }
      prepare_reference_browser_libraries(temporary)
    end
    reference_rows.each do |group, label, fixture, flag, extra|
      args = [*Array(extra), flag, original].compact
      check(source, "[reference #{group}] #{label}", *fixture_command(source, fixture, args))
    end
  end

  if entry_fixture
    check(source, "[fixture entry] Entry screen and layout", "node", "test/browser/entry_browser.cjs",
          env: { "ENTRY_REFERENCE_DIR" => original })
  end

  if workers > 1
    Dir.chdir(source) { run_parallel_offline(host_rows, source, ruby, entry, codex, temporary, workers) }
  else
    modes.each do |mode|
      host_rows.each do |group, label, fixture, interface, extra, variables|
        args = host_arguments(interface, Array(extra), mode, ruby, entry, binary, codex)
        env = variables || {}
        check(source, "[#{mode} #{group}] #{label}", *fixture_command(source, fixture, args), env: env)
      end
    end
  end
end

abort "Failed host checks:\n- #{FAILED_CHECKS.join("\n- ")}" unless FAILED_CHECKS.empty?
puts "All selected host checks passed."
