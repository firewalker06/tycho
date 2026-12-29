# frozen_string_literal: true

require "json"

# Pi keeps its RPC process alive after a turn. Keep its stdin open through the
# exchange, then close it to request shutdown. Run inside the supervisor group.
module TnextPiRpcWorker
  def self.run(session, command)
    prompt = String.new($stdin.read).force_encoding(Encoding::UTF_8)
    output, native_out = IO.pipe
    native_in, requests = IO.pipe
    if RUBY_ENGINE == "spinel"
      pid = Process.spawn(*command, in: native_in, out: native_out)
    else
      pid = Process.spawn(*command, in: native_in, out: native_out, close_others: false)
    end
    native_in.close
    native_out.close
    request(requests, "tycho-state", "get_state")
    completed = exchange(output, requests, session, prompt)
    requests.close
    shutdown = Thread.new do
      sleep 5
      child = pid
      Process.kill("KILL", child) if child
    rescue Errno::ESRCH
      nil
    end
    output.each_line { |line| forward(line) }
    result = Process.waitpid2(pid)[1]
    pid = nil
    completed && result.success? ? 0 : 1
  rescue SystemCallError, IOError, ArgumentError
    1
  ensure
    if shutdown
      shutdown.kill
      shutdown.join
    end
    [output, native_out, native_in, requests].each { |io| io.close if io && !io.closed? }
    if pid
      begin
        Process.kill("KILL", pid)
        Process.waitpid(pid)
      rescue Errno::ESRCH, Errno::ECHILD
        nil
      end
    end
  end

  def self.exchange(output, requests, session, prompt)
    phase = "state"
    started = false
    output.each_line do |line|
      forward(line)
      event = parse(line)
      type = event["type"]
      if type == "response"
        id = event["id"]
        if id == "tycho-state" && phase == "state"
          native_id = TnextHarnessAdapters.field(event["data"], "sessionId")
          return false unless event["success"] && native_id.is_a?(String) && native_id.match?(TnextHarnessAdapters::SESSION_ID)

          forward(JSON.generate("type" => "session", "id" => native_id) + "\n")
          return false if !session.empty? && session != native_id

          request(requests, "tycho-prompt", "prompt", prompt)
          phase = "prompt"
        elsif id == "tycho-prompt" && phase == "prompt"
          return false unless event["success"]

          request(requests, "tycho-completion", "get_state")
          phase = "completion"
        elsif id == "tycho-completion" && phase == "completion"
          state = event["data"]
          return false unless event["success"] && state.is_a?(Hash)

          return true if !started && state["isStreaming"] == false && state["isCompacting"] == false &&
            state["pendingMessageCount"] == 0
        end
      elsif type == "agent_start"
        started = true
      elsif type == "agent_settled" && phase == "completion"
        return true
      end
    end
    false
  end

  def self.parse(line)
    value = JSON.parse(line.dup.force_encoding(Encoding::UTF_8))
    value.is_a?(Hash) ? value : {}
  rescue JSON::ParserError
    {}
  end

  def self.request(stream, id, type, prompt = nil)
    event = { "id" => id, "type" => type }
    event["message"] = prompt if prompt
    stream.write(JSON.generate(event) + "\n")
    stream.flush
  end

  def self.forward(line)
    $stdout.write(line)
    $stdout.flush
  end
end
