# frozen_string_literal: true

require_relative "review_store"
require_relative "review_views"
require_relative "review_comments"

class TnextReviewRoutes
  API = %r{\A/agents/([a-zA-Z0-9_-]+)/pull-requests(?:/([^/]+)(?:/([^/]+))?)?\z}
  HTML_ROUTE = %r{\A/ui/fragments/agents/([a-zA-Z0-9_-]+)/review(?:/(comments))?\z}
  MAX_PROVIDER_READS = 8

  def initialize(catalog_path, runs, review)
    @catalog_path = catalog_path
    @runs = runs
    @review = review
    @provider_reads = []
  end

  def dispatch(client, request)
    match = HTML_ROUTE.match(request.path)
    match = nil if request.method != "GET"
    fragment = !match.nil?
    match ||= API.match(request.path)
    return false unless match

    projects = TnextProjectCatalog.read(@catalog_path).fetch("projects")
    status, details = @runs.result_view_data(match[1], projects)
    if status != 200
      TnextHost.write_json(client, status, details)
      return true
    end

    agent = details[0]
    project = projects.find { |item| item["key"] == agent["project_key"] }
    agent["review_project_path"] = project.fetch("path")
    params = TnextHost.query_params(request.query)
    lane = provider_read_lane(request.method, match, fragment, params)
    if lane
      TnextHost.discard_request_body(client, request)
      return background(client, lane) { respond(client, request, match, fragment, agent, details[2], params) }
    end

    respond(client, request, match, fragment, agent, details[2], params)
  end

  private

  def provider_read_lane(method, match, fragment, params)
    if fragment && match[2] == "comments"
      [match[1], "comments", params["pr"]]
    elsif !fragment && method == "GET" && match[3] == "comments"
      [match[1], "comments", match[2]]
    elsif !fragment && method == "POST" && (match[3] == "refresh" || !match[3] && match[2] == "refresh")
      [match[1], "refresh", nil]
    end
  end

  def background(client, lane)
    @provider_reads.reject! { |job| !job.last.alive? }
    if @provider_reads.size >= MAX_PROVIDER_READS
      TnextHost.write_json(client, 503, { "error" => "Review is busy. Try again." })
      return true
    end

    # Keep refreshes for one agent in order so a slower read cannot replace newer metadata.
    # A comment read for another pull request and the host loop can still make progress.
    previous = @provider_reads.reverse.find { |job| job.first == lane }&.last
    worker = Thread.new do
      previous&.join
      yield
    rescue StandardError => error
      warn "Review provider read failed: #{error.class}"
      TnextHost.write_json(client, 503, { "error" => "Could not complete the review request. Try again." })
    ensure
      client.close
    end
    @provider_reads << [lane, worker]
    :background
  end

  def respond(client, request, match, fragment, agent, project_name, params)
    if fragment
      views = TnextReviewViews.new(@review, agent, project_name)
      if match[2] == "comments"
        data = TnextReviewComments.new(@review, agent, params["pr"]).comments
        html = views.render_comments(data, params)
      else
        html = views.render(params)
      end
      TnextHost.write_response(client, 200, TnextHost::HTML, html, false, "Cache-Control: no-store\r\n")
    else
      @review.provider.require_auth
      status, body = api(client, request, match[2], match[3], agent, params)
      TnextHost.write_json(client, status, body)
    end
    true
  rescue TnextReviewProvider::Error => error
    TnextHost.write_json(client, error.status, { "error" => error.message })
    true
  rescue JSON::ParserError, SystemCallError, IOError
    TnextHost.write_json(client, 503, { "error" => "Could not access private pull request data. Try again." })
    true
  end

  def api(client, request, id, action, agent, params)
    review = @review
    if request.method == "GET"
      return [200, review.listing(agent)] unless id
      return [200, { "diff" => review.diff(agent, id, params["snapshot"]) }] if action == "diff"
      return [200, TnextReviewComments.new(review, agent, id).comments] if action == "comments"
    elsif request.method == "POST"
      return [200, review.refresh_metadata(agent)] if id == "metadata" && action == "refresh"
      return [200, review.refresh_diffs(agent)] if id == "refresh" && !action
      return [200, { "diff" => review.refresh_diff(agent, id) }] if action == "refresh"
      if action == "comments"
        comment = TnextReviewComments.new(review, agent, id).post(object(client, request))
        return [201, { "comment" => comment }]
      end
      if action == "comments-confirmation"
        comment = TnextReviewComments.new(review, agent, id).confirm(object(client, request))
        return [200, { "comment" => comment }]
      end
      if action == "comments-restore"
        return [200, TnextReviewComments.new(review, agent, id).restore(object(client, request))]
      end
      if action == "draft-context"
        raise TnextReviewProvider::Error.new("This agent is archived.", 409) if agent["archived"]

        context = TnextReviewComments.new(review, agent, id).private_context(object(client, request))
        return [200, { "context" => context }]
      end
      return [201, review.add(agent, object(client, request))] unless id
    elsif request.method == "DELETE" && id && !action
      return [200, review.remove(agent, id, object(client, request))]
    end

    [404, { "error" => "Review route unavailable." }]
  end

  def object(client, request)
    body = TnextHost.read_json_body(client, request)
    raise TnextHost::RequestError.new(400) unless body.is_a?(Hash)

    body
  end
end
