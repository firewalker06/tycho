# frozen_string_literal: true

require_relative "../../app/web_push"

uri = URI.parse(ARGV.fetch(0))
body = [0, 1, 128, 255, 13].pack("C*")
request = "POST /probe HTTP/1.1\r\nHost: #{uri.host}\r\nContent-Length: #{body.bytesize}\r\n\r\n".b + body
puts TnextWebPush.post(uri, request)
