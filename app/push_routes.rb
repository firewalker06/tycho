# frozen_string_literal: true

require_relative "local_state"
require_relative "project_catalog"
require_relative "web_push"
require_relative "notification_records"

class TnextPush
  PATHS = %w[/push/status /push/subscriptions /push/test /push/agent-preview /push/agent-test].freeze
  NOTIFICATION_ROUTE = %r{\A/notifications/([^/]+)(/read)?\z}
  TEST = { "title" => "Test notification", "body" => "Push notifications are working.",
    "tag" => "hq:test", "url" => "/#setup" }.freeze

  class Error < StandardError
    attr_reader :status

    def initialize(message, status = 400)
      @status = status
      super(message)
    end
  end

  def initialize(state_dir, runs, catalog_path)
    @state = TnextLocalState.new(state_dir)
    @relay = ENV["TYCHO_PUSH_RELAY_ORIGIN"].to_s
    @subject = ENV.fetch("WEB_PUSH_VAPID_SUBJECT", "mailto:tycho@example.com")
    @keys = load_keys
    @records = TnextNotificationRecords.new(state_dir, runs, catalog_path)
  end

  def config
    { "configured" => @keys.key?("public_key"), "public_key" => @keys["public_key"],
      "subscription_count" => enabled_count(subscriptions), "secure_context_required" => true,
      "localhost_allowed" => true, "magic_dns_https_required" => true,
      "notification_types" => TnextNotificationRecords::TYPE_CHOICES }
  end

  def unread_count
    @records.unread_count
  end

  def poll
    messages = @records.automatic_messages
    return if messages.empty? || !@keys.key?("private_key")

    rows = subscriptions
    return if rows.empty?

    messages.each do |payload, urgency, ttl|
      rows.each_value { |row| deliver(row, payload, urgency, ttl) unless row["disabled_at"] }
    end
    write_subscriptions(rows)
  rescue JSON::ParserError, SystemCallError, IOError, TnextProjectCatalog::InvalidData
    # Records and subscriptions remain available on the next successful read.
    nil
  end

  def dispatch(client, request)
    matched = NOTIFICATION_ROUTE.match(request.path)
    if request.method == "GET" && request.path == "/notifications"
      TnextHost.write_json(client, 200, { "notifications" => @records.list })
    elsif matched && ((request.method == "GET" && !matched[2]) || (request.method == "POST" && matched[2]))
      TnextHost.read_json_body(client, request, 16 * 1024) if matched[2]
      TnextHost.write_json(client, 200, @records.find(matched[1], !matched[2].nil?))
    elsif request.method == "GET" && request.path == "/push/config"
      TnextHost.write_json(client, 200, config)
    elsif (request.method == "POST" && PATHS.include?(request.path)) ||
        (request.method == "DELETE" && request.path == "/push/subscriptions")
      data = TnextHost.read_json_body(client, request, 16 * 1024)
      raise Error.new("Provide a subscription object") unless data.is_a?(Hash)

      TnextHost.write_json(client, 200, push_action(request, data))
    else
      return false
    end
    true
  rescue Error => error
    TnextHost.write_json(client, error.status, { "error" => error.message })
    true
  rescue JSON::ParserError, SystemCallError, IOError
    TnextHost.write_json(client, 503, { "error" => "Could not read or save notification state. Try again." })
    true
  end

  def push_action(request, data)
    endpoint = data["endpoint"]
    case request.path
    when "/push/status" then status(endpoint, data["subscription_id"])
    when "/push/test" then send_one(endpoint, TEST, "normal", 120)
    when "/push/agent-preview" then @records.preview(data)
    when "/push/agent-test" then send_agent(data)
    else
      return disable(endpoint, data["subscription_id"]) if request.method == "DELETE"

      subscribe(data)
    end
  end

  def send_agent(data)
    preview = @records.preview(data)
    raise Error.new("Choose one matching agent", 409) if preview["choices"]

    endpoint = data["endpoint"]
    raise Error.new("This browser has no enabled subscription on this server", 409) unless status(endpoint)["subscribed"]
    raise Error.new("Push notifications are not configured", 503) unless @keys.key?("private_key")

    id, payload = @records.debug_message(preview)
    urgency, ttl = TnextNotificationRecords.delivery_options(preview.fetch("type"))
    delivery = send_one(endpoint, payload, urgency, ttl)
    preview.merge("record_id" => id, "payload" => payload, "delivery" => delivery, "subscription" => status(endpoint))
  end

  def status(endpoint, remembered_id = nil)
    rows = subscriptions
    id = lookup_id(endpoint, remembered_id)
    row = rows[id]
    info = { "subscribed" => !!(row && !row["disabled_at"]), "subscription_count" => enabled_count(rows) }
    if row
      info["subscription_id"] = id
      %w[last_response_code last_accepted_at last_attempted_at last_failed_at last_error_class failure_count disabled_at].each do |key|
        info[key] = row[key] if row.key?(key)
      end
    end
    info
  end

  def send_one(endpoint, payload, urgency, ttl)
    rows = subscriptions
    id = subscription_id(endpoint)
    row = rows[id]
    raise Error.new("This browser has no enabled subscription", 409) unless row && !row["disabled_at"]
    raise Error.new("Push notifications are not configured", 503) unless @keys.key?("private_key")

    result = deliver(row, payload, urgency, ttl)
    write_subscriptions(rows)
    result
  end

  private

  def load_keys
    public_key = ENV["WEB_PUSH_VAPID_PUBLIC_KEY"].to_s
    private_key = ENV["WEB_PUSH_VAPID_PRIVATE_KEY"].to_s
    if !public_key.empty? || !private_key.empty?
      keys = { "public_key" => public_key, "private_key" => private_key }
    else
      transaction = @state.begin_write
      begin
        keys = @state.read("settings", "web-push-vapid") || @state.write("settings", "web-push-vapid", TnextWebPush.generate)
        @state.commit_write(transaction)
      ensure
        @state.finish_write(transaction)
      end
    end
    return {} unless keys.is_a?(Hash)

    scalar = TnextWebPush.decode(keys.fetch("private_key").to_s)
    return {} unless scalar.bytesize == 32

    public_bytes = TnextWebPush.public_bytes(TnextWebPush.private_key(scalar))
    return {} unless TnextWebPush.encode(public_bytes) == keys["public_key"]

    keys
  rescue ArgumentError, KeyError, JSON::ParserError, OpenSSL::OpenSSLError, SystemCallError, IOError
    {}
  end

  def subscription_id(endpoint)
    return "" unless endpoint.is_a?(String) && endpoint.bytesize <= 4096

    Digest::SHA256.hexdigest(endpoint)
  end

  def lookup_id(endpoint, remembered_id)
    return remembered_id if endpoint.nil? && remembered_id.is_a?(String) && remembered_id.match?(/\A[a-f0-9]{64}\z/)

    subscription_id(endpoint)
  end

  def enabled_count(rows)
    rows.count { |_, row| !row["disabled_at"] }
  end

  def subscriptions
    @state.read("settings", "push-subscriptions") || {}
  end

  def write_subscriptions(rows)
    @state.write("settings", "push-subscriptions", rows)
  end

  def subscribe(data)
    raise Error.new("Push notifications are not configured", 503) unless @keys.key?("public_key")

    endpoint = data["endpoint"]
    keys = data["keys"]
    raise Error.new("Invalid push subscription") unless TnextWebPush.endpoint(endpoint, @relay) && keys.is_a?(Hash)

    public_key = checked_key(keys["p256dh"], 65)
    auth = checked_key(keys["auth"], 16)
    rows = subscriptions
    id = subscription_id(endpoint)
    rows[id] = (rows[id] || {}).merge("endpoint" => endpoint, "p256dh" => public_key, "auth" => auth, "failure_count" => 0, "disabled_at" => nil)
    write_subscriptions(rows)
    { "subscribed" => true, "subscription_id" => id, "subscription_count" => enabled_count(rows) }
  end

  def checked_key(value, size)
    if value.is_a?(String) && value.bytesize <= 90 && TnextWebPush.decode(value).bytesize == size
      return value
    end
    raise Error.new("Invalid push subscription keys")
  rescue ArgumentError
    raise Error.new("Invalid push subscription keys")
  end

  def disable(endpoint, remembered_id = nil)
    rows = subscriptions
    id = lookup_id(endpoint, remembered_id)
    removed = rows.delete(id)
    write_subscriptions(rows) if removed
    { "subscribed" => false, "subscription_id" => removed ? id : nil, "subscription_count" => enabled_count(rows) }
  end

  def deliver(row, payload, urgency, ttl)
    now = Time.now.utc.iso8601
    row["last_attempted_at"] = now
    uri = TnextWebPush.endpoint(row["endpoint"], @relay)
    code = TnextWebPush.deliver(uri, @keys, @subject, row, payload, urgency, ttl) if uri
    accepted = code && code.between?(200, 299)
    row["last_response_code"] = code
    row[accepted ? "last_accepted_at" : "last_failed_at"] = now
    row["disabled_at"] = now if [404, 410].include?(code)
    row["last_error_class"] = accepted ? nil : "ProviderRejected"
    row["failure_count"] = accepted ? 0 : row["failure_count"].to_i + 1
    { "sent" => accepted ? 1 : 0, "failed" => accepted ? 0 : 1, "attempted" => 1,
      "disabled" => [404, 410].include?(code) ? 1 : 0 }
  rescue StandardError
    row["last_failed_at"] = now
    row["last_response_code"] = nil
    row["last_error_class"] = "ProviderUnavailable"
    row["failure_count"] = row["failure_count"].to_i + 1
    { "sent" => 0, "failed" => 1, "attempted" => 1, "disabled" => 0 }
  end
end
