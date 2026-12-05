# frozen_string_literal: true

bootstrap_pending = RUBY_PLATFORM.include?("darwin") && ENV["TYCHO_PROCESS_NAME_BOOTSTRAPPED"] != "1"
if !bootstrap_pending && File.basename($PROGRAM_NAME) == "tycho" && ARGV.first == "serve"
  require "bundler/setup"
  require_relative "../../lib/hq/serve_command"
  require_relative "remote_fixture"

  HQ::RemoteServer.prepend(RemoteFixture::EphemeralListener)
end
