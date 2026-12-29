# frozen_string_literal: true

require "json"
require "webrick"

# Provide deterministic streaming responses to the installed Codex CLI.
class ResponsesServer
  attr_reader :requests

  def self.open(home)
    new.serve(home) { |service| yield service }
  end

  def serve(home)
    @requests = []
    server = WEBrick::HTTPServer.new(BindAddress: "127.0.0.1", Port: 0, AccessLog: [],
      Logger: WEBrick::Log.new($stderr, WEBrick::Log::ERROR))
    server.mount_proc("/") do |request, response|
      raise "Expected POST" unless request.request_method == "POST"
      content = JSON.parse(request.body)
      @requests << [request.path, content]
      response["Content-Type"] = "text/event-stream"
      response.body = stream(result(content), @requests.size)
    end
    File.write(File.join(home, "config.toml"), <<~TOML)
      model = "gpt-5.4"
      model_provider = "fixture"
      approval_policy = "never"
      sandbox_mode = "read-only"
      analytics.enabled = false

      [model_providers.fixture]
      name = "Private loopback fixture"
      base_url = "http://127.0.0.1:#{server.config[:Port]}/v1"
      wire_api = "responses"
      request_max_retries = 0
      stream_max_retries = 0
      supports_websockets = false
    TOML
    thread = Thread.new { server.start }
    yield self
  ensure
    server&.shutdown
    thread&.join
  end

  def result(content)
    body = content.to_json
    summary = if body.include?("DELEGATED REPORT") || body.downcase.include?("delegated agent reports")
      "Native parent accepted the child callback"
    elsif body.include?("Native child task")
      "Native child saved a structured result"
    else
      "Native parent began its first turn"
    end
    fields = content.dig("text", "format", "schema", "required").to_h { |key| [key, nil] }
    fields.update("status" => "success", "summary" => summary, "attachments" => [
      {type: "link", title: "Native evidence link", url: "https://example.test/native", path: nil, description: nil, mime_type: nil},
      {type: "file", title: "Native saved attachment", url: nil, path: "native-proof.txt", description: nil, mime_type: "text/plain"}
    ], "summary_sections" => [{type: "text", text: "Native route check", url: nil, attachment: nil}])
  end

  def stream(result, number)
    response = {id: "resp_fixture_#{number}", object: "response"}
    part = {type: "output_text", text: result.to_json, annotations: []}
    item = {id: "msg_fixture_#{number}", type: "message", role: "assistant", status: "completed", content: [part]}
    usage = {input_tokens: 50, output_tokens: 50, total_tokens: 100, input_tokens_details: {cached_tokens: 0},
      output_tokens_details: {reasoning_tokens: 0}}
    position = {output_index: 0, content_index: 0, item_id: item[:id]}
    events = {
      "response.created" => {response: response.merge(status: "in_progress", output: [])},
      "response.output_item.added" => {output_index: 0, item: item.merge(content: [], status: "in_progress")},
      "response.content_part.added" => position.merge(part: part.merge(text: "")),
      "response.output_text.delta" => position.merge(delta: part[:text]),
      "response.output_text.done" => position.merge(text: part[:text]),
      "response.content_part.done" => position.merge(part: part),
      "response.output_item.done" => {output_index: 0, item: item},
      "response.completed" => {response: response.merge(status: "completed", output: [item], usage: usage)}
    }
    events.each_with_index.map do |(event, info), seq|
      "event: #{event}\ndata: #{info.merge(type: event, sequence_number: seq).to_json}\n\n"
    end.join
  end
end
