# frozen_string_literal: true

require_relative "../lib/hq/domain/pull_request_diff"
require_relative "../lib/hq/domain/pull_request_review"

module PullRequestReviewTest
  module_function

  class Client
    attr_reader :writes
    attr_accessor :head

    def initialize
      @writes = []
      @head = "head"
    end

    def paginate(path)
      [path.include?("/pulls/") ? [{ "id" => 91, "body" => "<script>fixture</script>" }] : [{ "id" => 217 }], nil]
    end

    def get_json(_path)
      HQ::GitHubAPIClient::Response.new(body: { "head" => { "sha" => @head }, "base" => { "sha" => "base" } })
    end

    def post_json(path, body:)
      @writes << [path, body]
      HQ::GitHubAPIClient::Response.new(body: { "id" => 999, "body" => body[:body] })
    end
  end

  def run!
    client = Client.new
    reference = HQ::PullRequestDiff.reference_from_url("https://github.com/example/fixture/pull/12")
    snapshot = { "snapshot_id" => "snapshot", "head_sha" => "head", "base_sha" => "base", "files" => [
      { "path" => "fixture.rb", "hunks" => [{ "lines" => [
        { "kind" => "removed", "old_number" => 4 }, { "kind" => "added", "new_number" => 5 }
      ] }] }
    ] }
    review = HQ::PullRequestReview.new(client:, reference:, snapshot:)
    raise "sources mixed" unless review.comments[:inline][0]["id"] == 91 && review.comments[:discussion][0]["id"] == 217
    input = { "kind" => "inline", "body" => "fixture", "snapshot_id" => "snapshot", "path" => "fixture.rb", "hunk_index" => 0, "line_index" => 0 }
    review.post(input)
    raise "wrong left anchor" unless client.writes.last[1].values_at(:side, :line, :commit_id) == ["LEFT", 4, "head"]
    review.post(input.merge("line_index" => 1))
    raise "wrong right anchor" unless client.writes.last[1].values_at(:side, :line) == ["RIGHT", 5]
    review.post("kind" => "discussion", "body" => "Top level")
    raise "wrong discussion endpoint" unless client.writes.last[0].end_with?("/issues/12/comments")
    review.post("kind" => "reply", "reply_to" => 91, "body" => "Reply")
    raise "wrong reply endpoint" unless client.writes.last[0].end_with?("/pulls/12/comments/91/replies")
    before = client.writes.length
    [input.merge("snapshot_id" => "old"), input.merge("hunk_index" => -1), input.merge("line_index" => -1),
     input.merge("path" => "other"), input.merge("body" => " "), input.merge("kind" => "unknown"),
     { "kind" => "reply", "reply_to" => 999, "body" => "No" }].each do |invalid|
      assert_rejected { review.post(invalid) }
    end
    client.head = "changed"
    assert_rejected { review.post(input) }
    raise "invalid inputs wrote to GitHub" unless before == client.writes.length
    puts "pull_request_review_test: ok"
  end

  def assert_rejected
    yield
    raise "expected rejection"
  rescue HQ::PullRequestDiff::Error
    nil
  end
end

PullRequestReviewTest.run! if $PROGRAM_NAME == __FILE__
