# frozen_string_literal: true

require "tmpdir"
require_relative "../../app/push_routes"
require_relative "../support/local_state"
require_relative "../support/assertions"

module FakePushProvider
  attr_accessor :code
  def deliver(*)
    raise IOError unless code

    code
  end
end

TnextWebPush.singleton_class.prepend(FakePushProvider)
include Assertions
Dir.mktmpdir do |root|
  TnextStateFixture.open(root)
  push = TnextPush.new(root, nil, File.join(root, "catalog.json"))
  endpoint = "https://fcm.googleapis.com/push/example"
  data = { "endpoint" => endpoint, "keys" => { "p256dh" => TnextWebPush.generate.fetch("public_key"),
                                               "auth" => TnextWebPush.encode(SecureRandom.random_bytes(16)) } }
  [410, 404].each do |retired|
    push.send(:subscribe, data)
    [201, 429, 503, nil, retired].each do |code|
      TnextWebPush.code = code
      delivery = push.send_one(endpoint, {}, "normal", 900)
      status = push.status(endpoint)
      equal(code == 201 ? 1 : 0, delivery["sent"])
      equal(code != retired, status["subscribed"])
      assert(status["last_attempted_at"] && status["last_accepted_at"])
      assert(status["last_failed_at"]) unless code == 201
      equal(code, status["last_response_code"])
      assert(!JSON.generate(status).include?(endpoint))
      assert((status.keys & %w[auth p256dh endpoint]).empty?)
    end
    assert(push.status(endpoint)["disabled_at"])
    equal(0, push.config["subscription_count"])
    begin
      push.send_one(endpoint, {}, "normal", 900)
      raise "Retired endpoint was retried"
    rescue TnextPush::Error => error
      equal(409, error.status)
    end
  end
end
puts "PASS push provider diagnostics and disabled subscriptions"
