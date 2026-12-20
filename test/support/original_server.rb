# frozen_string_literal: true

require_relative "isolated_host"

module OriginalServer
  REVISION = "6375f0e62a3f5a901121e0cd232781de0b2c9854"

  def configure_original(ruby, source, codex)
    @ruby = ruby
    @source = File.realpath(source)
    gems, status = Open3.capture2(ruby, "-e", "print Gem.path.join(File::PATH_SEPARATOR)")
    raise "Cannot read gem paths" unless status.success?
    @env.update("PATH" => "#{File.dirname(ruby)}:/usr/bin:/bin", "GEM_PATH" => gems,
      "TYCHO_HOME" => @state.to_s, "TYCHO_LOGS_ROOT" => (@state / "logs").to_s,
      "TYCHO_CONFIG_PATH" => (@state / "catalog.json").to_s, "TYCHO_SCHEDULES_PATH" => (@state / "schedules.yml").to_s,
      "TYCHO_PROJECT_TEST_HOME" => @env.fetch("HOME"), "TYCHO_REMOTE_TOKEN" => @token,
      "TYCHO_CODEX_BIN" => codex, "TYCHO_GH_BIN" => "/usr/bin/false")
    (@state / "schedules.yml").write("schedules: []\n")
    @port = TCPServer.open("127.0.0.1", 0) { |server| server.addr[1] }
  end

  def start_original
    @origin = "http://127.0.0.1:#{@port}"
    start_process([@ruby, "test/browser/project_creation_server.rb", "serve", "--host", "127.0.0.1", "--port", @port.to_s], @source)
    wait_for("original host", timeout: 15, interval: 0.1) do
      raise @log.read unless @host.alive?
      begin
        response("/projects").first == 200
      rescue RuntimeError => error
        raise unless error.cause.is_a?(SystemCallError)
      end
    end
  end
end
