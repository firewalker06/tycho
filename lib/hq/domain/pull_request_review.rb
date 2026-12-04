# frozen_string_literal: true

module HQ
  # GitHub discussion is independent of Tycho's prompt/context transport.
  class PullRequestReview
    def initialize(client:, reference:, snapshot: nil)
      @client = client
      @reference = reference
      @snapshot = snapshot
      @root = "/repos/#{reference.repository}"
    end

    def comments
      inline, = @client.paginate("#{@root}/pulls/#{@reference.number}/comments")
      discussion, = @client.paginate("#{@root}/issues/#{@reference.number}/comments")
      { inline:, discussion:, possibly_truncated: inline.length >= 1000 || discussion.length >= 1000 }
    end

    def post(input)
      body = input["body"].to_s.strip
      raise PullRequestDiff::Error.new("Write a GitHub comment (at most 65,536 bytes).") if body.empty? || body.bytesize > 65_536

      case input["kind"]
      when "discussion"
        @client.post_json("#{@root}/issues/#{@reference.number}/comments", body: { body: }).body
      when "reply"
        id = Integer(input["reply_to"], exception: false)
        raise PullRequestDiff::Error.new("Invalid GitHub thread.") unless id && id.positive?

        # A reply must belong to this PR, never an arbitrary repository comment.
        known, = @client.paginate("#{@root}/pulls/#{@reference.number}/comments")
        unless known.any? { |comment| comment["id"] == id && !comment["in_reply_to_id"] }
          raise PullRequestDiff::Error.new("Thread is unavailable. Reload comments.")
        end
        @client.post_json("#{@root}/pulls/#{@reference.number}/comments/#{id}/replies", body: { body: }).body
      when "inline"
        post_inline(input, body)
      else
        raise PullRequestDiff::Error.new("Choose an explicit GitHub comment destination.")
      end
    end

    private

    def post_inline(input, body)
      unless @snapshot && input["snapshot_id"] == @snapshot["snapshot_id"]
        raise PullRequestDiff::Error.new("Diff changed. Reload before posting.", status: 409)
      end
      file = @snapshot.fetch("files").find { |item| item["path"] == input["path"] }
      hunk_index = Integer(input["hunk_index"], exception: false)
      hunk = file && hunk_index && hunk_index >= 0 && Array(file["hunks"])[hunk_index]
      index = Integer(input["line_index"], exception: false)
      line = hunk && index && index >= 0 && Array(hunk["lines"])[index]
      unless line && %w[added removed context].include?(line["kind"])
        raise PullRequestDiff::Error.new("Select an available diff line.")
      end
      live = @client.get_json("#{@root}/pulls/#{@reference.number}").body
      unless live.dig("head", "sha") == @snapshot["head_sha"] && live.dig("base", "sha") == @snapshot["base_sha"]
        raise PullRequestDiff::Error.new("Pull request changed. Refresh the diff before posting.", status: 409)
      end
      side = line["kind"] == "removed" ? "LEFT" : "RIGHT"
      number = side == "LEFT" ? line["old_number"] : line["new_number"]
      @client.post_json("#{@root}/pulls/#{@reference.number}/comments", body: {
        body:, commit_id: @snapshot["head_sha"], path: input["path"], side:, line: number
      }).body
    end
  end
end
