# frozen_string_literal: true

require_relative "../../support/assertions"
require_relative "../../support/isolated_host"
require_relative "../../support/local_state"

include Assertions

command = case ARGV
when []
  [RbConfig.ruby, File.expand_path("../../../app/server.rb", __dir__)]
else
  abort "Usage: ruby test/http/cli/settings_test.rb [--binary PATH]" unless ARGV.length == 2 && ARGV.first == "--binary"
  [File.realpath(ARGV.last)]
end

Dir.mktmpdir("tycho-settings-cli-") do |root|
  host = IsolatedHost.new(root, command)
  state = TnextStateFixture.open(host.state)
  names = %w[OFFICE-TOKEN 9th.token Mixed_Case]
  tokens = names.to_h { |name| [name, SecureRandom.hex(24)] }
  peers = names.map.with_index do |name, index|
    { "key" => "peer-#{index}", "url" => "https://peer#{index}.example:443", "token_env" => name }
  end
  state.write("settings", "connected-servers", { "peers" => peers })
  secret = SecureRandom.hex(24)
  profile = { "key" => "custom", "adapter" => "codex",
              "execution_command" => ["env", "API_KEY=#{secret}", "API_KEY=#{secret}", "codex"] }
  state.write("settings", "harnesses", { "custom_harnesses" => [profile] })

  out, err, status = Open3.capture3(host.env.merge(tokens), *command, "settings", "export", "--json", unsetenv_others: true)
  assert((tokens.values + [secret]).none? { |value| out.include?(value) || err.include?(value) }, "Export leaked a value")
  assert(status.success?, "Settings export failed with status #{status.exitstatus}")
  equal("", err)
  result = JSON.parse(out)
  equal((names + ["API_KEY"]).sort, result.fetch("required_credentials"))
  equal(peers.map { |peer| peer.slice("key", "url") }, result.dig("settings", "peers"))
  equal([profile.slice("key", "adapter")], result.dig("settings", "custom_harnesses"))
end

puts "PASS settings export: exact peer variable names, unique harness names and private values"
