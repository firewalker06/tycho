# frozen_string_literal: true

module RemoteFixture
  module_function

  def start(server)
    ready = Queue.new
    thread = Thread.new { server.start { |port| ready << port } }
    port = ready.pop(timeout: 10)
    return [thread, port] if port

    thread.value unless thread.alive?
    raise "fixture server did not publish a listening port"
  rescue StandardError
    server.shutdown
    thread&.join(10)
    raise
  end

  def listening_port(path)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
    loop do
      log = File.read(path)
      match = log.match(/Remote server listening on http:\/\/127\.0\.0\.1:(\d+)/)
      return Integer(match[1], 10) if match
      raise "fixture server did not publish a listening port:\n#{log}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep 0.05
    end
  end
end
