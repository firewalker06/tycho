# frozen_string_literal: true

require "json"
require "uri"

# GitHub uses the host's active gh account. The bearer value travels on stdin.
class TnextReviewProvider
  DEFAULT_API = "https://api.github.com"
  PATCH_LIMIT = 8 * 1024 * 1024
  JSON_LIMIT = 8 * 1024 * 1024

  class Error < StandardError
    attr_reader :status

    def initialize(message, status = 400)
      super(message)
      @status = status
    end
  end

  def initialize
    @token_lock = Mutex.new
    @gh = ENV["TYCHO_GH_BIN"].to_s
    @gh = "gh" if @gh.empty?
    @api = ENV["TYCHO_GITHUB_API_URL"].to_s.strip
    @api = DEFAULT_API if @api.empty?
    @api = @api.sub(%r{/+\z}, "")
    uri = URI.parse(@api)
    loopback = ["127.0.0.1", "[::1]", "localhost"].include?(uri.host)
    unless uri.host && !uri.userinfo && !uri.query && !uri.fragment &&
           (uri.scheme == "https" || (uri.scheme == "http" && loopback))
      raise ArgumentError, "Invalid GitHub API address."
    end
  end

  def capability
    enabled = !token.nil?
    { "enabled" => enabled, "available" => @gh_available, "source" => enabled ? "gh" : "none",
      "api_url" => @api, "gh" => { "available" => @gh_available, "authenticated" => enabled } }
  end

  def require_auth
    access = token
    raise Error.new("Run gh auth login on the host to enable pull request review.", 424) unless access

    access
  end

  def metadata(reference)
    raw = get(pull_path(reference))
    unless raw.is_a?(Hash) && raw["base"].is_a?(Hash) && raw["head"].is_a?(Hash) &&
           commit?(raw["base"]["sha"]) && commit?(raw["head"]["sha"])
      raise Error.new("GitHub returned invalid pull request metadata.", 502)
    end

    raw.slice("title", "body", "state", "draft", "merged", "mergeable", "mergeable_state",
              "additions", "deletions").merge(
      "number" => reference["number"], "url" => reference["url"],
      "author" => raw.dig("user", "login"), "remote_updated_at" => raw["updated_at"],
      "file_count" => raw["changed_files"], "base_sha" => raw["base"]["sha"], "head_sha" => raw["head"]["sha"],
      "base_ref" => raw["base"]["ref"], "head_ref" => raw["head"]["ref"]
    )
  end

  def patch(reference)
    request(pull_path(reference), "application/vnd.github.diff", PATCH_LIMIT)
  end

  def pull_path(reference)
    "/repos/#{reference.fetch("repository")}/pulls/#{reference.fetch("number")}"
  end

  def get(path)
    parse(request(path, "application/vnd.github+json", JSON_LIMIT))
  end

  def paginate(path)
    result = []
    10.times do |offset|
      values = get(path + "?per_page=100&page=#{offset + 1}")
      unless values.is_a?(Array) && values.all? { |item| item.is_a?(Hash) }
        raise Error.new("GitHub returned an invalid comments list.", 502)
      end

      result.concat(values)
      break if values.length < 100
    end
    result
  end

  def post(path, payload)
    parse(request(path, "application/vnd.github+json", JSON_LIMIT, payload))
  end

  private

  def commit?(value)
    value.is_a?(String) && value.match?(/\A[0-9a-f]{40}\z/i)
  end

  def parse(body)
    JSON.parse(body)
  rescue JSON::ParserError
    raise Error.new("GitHub returned invalid JSON.", 502)
  end

  def token
    @token_lock.synchronize { cached_token }
  end

  def cached_token
    now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    return @token if @token_until && now < @token_until

    @token_until = now + 30
    @token = nil
    output, ok = capture([@gh, "auth", "token", "--hostname", "github.com"], "", 4096, 2)
    @gh_available = true
    secret = output.strip
    @token = secret if ok && secret.match?(/\A[A-Za-z0-9._~+\/-]+=*\z/)
    @token
  rescue Errno::ENOENT
    @gh_available = false
    nil
  rescue SystemCallError, IOError, Error
    @gh_available = true
    nil
  end

  def request(path, accept, limit, payload = nil)
    access = require_auth
    config = %(header = "Authorization: Bearer #{access}"\n)
    if payload
      # Curl config uses quoted strings. Escape JSON as a single config value.
      encoded = JSON.generate(payload).gsub(/["\\]/) { |char| "\\" + char }
      config += %(header = "Content-Type: application/json"\ndata-raw = "#{encoded}"\n)
    end
    command = ["curl", "--disable", "--silent", "--globoff", "--noproxy", "*", "--proto", "=https,http",
               "--connect-timeout", "3", "--max-time", "8", "--max-filesize", limit.to_s,
               "--config", "-", "-H", "Accept: #{accept}", "-H", "X-GitHub-Api-Version: 2026-03-10",
               "-H", "User-Agent: Tycho-Next", "--write-out", "\n%{http_code}", @api + path]
    raw, ok = capture(command, config, limit + 4, 9)
    raise Error.new("GitHub request failed. Check the connection and try again.", 502) unless ok

    separator = raw.rindex("\n")
    status = separator ? raw.byteslice(separator + 1, 3).to_i : 0
    return raw.byteslice(0, separator).force_encoding(Encoding::UTF_8).scrub if status.between?(200, 299)

    case status
    when 401
      @token_lock.synchronize { @token_until = nil if @token == access }
      raise Error.new("GitHub rejected the host account. Check gh auth login.", 424)
    when 403 then raise Error.new("GitHub denied access to this resource.", 403)
    when 404 then raise Error.new("GitHub could not find this resource.", 404)
    when 422 then raise Error.new("GitHub rejected this request. Check the comment or diff selection.", 422)
    when 429 then raise Error.new("GitHub's rate limit was reached. Try again later.", 429)
    else raise Error.new("GitHub returned an unsuccessful response. Try again.", 502)
    end
  rescue SystemCallError, IOError
    raise Error.new("Could not connect to GitHub from the host.", 502)
  end

  def capture(command, input, limit, seconds)
    reader, writer = IO.pipe
    stdin, feed = IO.pipe
    pid = Process.spawn(*command, in: stdin, out: writer, err: File::NULL)
    stdin.close
    writer.close
    feed.write(input)
    feed.close
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    output = +"".b
    while output.bytesize <= limit
      left = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      if left <= 0 || !IO.select([reader], nil, nil, left)
        raise Error.new("The GitHub request timed out.", 502)
      end

      output << reader.readpartial([16_384, limit + 1 - output.bytesize].min)
    end
    raise Error.new("The GitHub response exceeded its size limit.", 502)
  rescue EOFError
    result = Process.waitpid2(pid)[1]
    pid = nil
    [output, result.success?]
  ensure
    [reader, writer, stdin, feed].each { |io| io.close if io && !io.closed? }
    if pid
      begin
        Process.kill("KILL", pid)
      rescue Errno::ESRCH
      end
      Process.waitpid(pid)
    end
  end
end
