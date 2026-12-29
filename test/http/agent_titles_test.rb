# frozen_string_literal: true

require_relative "../support/assertions"
require_relative "../support/lifecycle_host"

include Assertions

# The browser checks the visible rename. Exercise the provider contract once,
# including invalid replies on the same session across a host restart.
cases = {
  "invalid-first" => {suggestion: "one two three four"},
  "missing" => {}, "null" => {suggestion: nil}, "blank" => {suggestion: "   "},
  "number" => {suggestion: 42}, "unicode-spaces" => {suggestion: "one\u00a0two\u00a0three\u00a0four"},
  "forty" => {suggestion: "x" * 40}, "control" => {suggestion: "Line\nBreak"},
  "no-letter" => {suggestion: "123 ---"}, "later-valid" => {suggestion: "名" * 39, event_only: true}
}

Dir.mktmpdir("tnext-title-") do |root|
  LifecycleHost.open(root, RbConfig.ruby) do |host|
    host.env["TYCHO_CODEX"] = host.wrapper("title-worker", File.expand_path("../fixtures/agent_titles_codex.rb", __dir__))
    host.env["LANG"] = "en_US.UTF-8"
    (host.workspace / "cases.json").write(JSON.generate(cases))
    host.start
    idle = host.create("[title-case invalid-first]")
    key = idle.fetch("key")
    session = nil
    cases.each_key.with_index do |name, index|
      if index.zero?
        host.api("/agents/#{key}/start", {client_request_id: SecureRandom.uuid})
      else
        if index == 1
          host.stop
          host.start
          equal(idle.fetch("name"), host.agent(key).fetch("name"))
        end
        host.api("/agents/#{key}/messages", {prompt: "Change this agent's title. [title-case #{name}]",
          start: true, client_request_id: SecureRandom.uuid})
      end
      launch = host.wait_for("provider launch for #{name}") do
        JSON.parse((host.workspace / "#{name}.launch").read)
      rescue Errno::ENOENT, JSON::ParserError
        nil
      end
      session ||= launch.fetch("session")
      equal([index.zero?, index.positive?, ["string", "null"], true, index.positive?, session],
            launch.values_at("first_guidance", "later_guidance", "title_type", "strict_schema", "resume", "session"))
      equal(idle.fetch("name"), host.agent(key).fetch("name"))
      (host.workspace / "#{name}.release").write("")
      result = host.terminal(key, index + 1)
      equal(name == "later-valid" ? "名" * 39 : idle.fetch("name"), result.fetch("name"))
      equal("Finished title case #{name}.", result.fetch("summary"))
    end
    host.stop
    host.start
    equal(["名" * 39, cases.size], host.agent(key).values_at("name", "run_count"))
    equal(cases.keys, (host.workspace / "provider-launches").read.lines(chomp: true))
  end
end
puts "PASS agent title validation, session reuse and restart"
