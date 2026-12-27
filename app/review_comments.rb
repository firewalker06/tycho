# frozen_string_literal: true

require_relative "review_store"

class TnextReviewComments
  class ReceiptError < TnextReviewProvider::Error; end

  REQUEST_ID = /\A[a-zA-Z0-9_-]{16,100}\z/
  COMMENT_BYTES = 65_536
  BODY_ERROR = "Write a GitHub comment within 65,536 bytes."

  def initialize(store, agent, id)
    @store = store
    @agent = agent
    @id = id
    @reference = store.known_reference(agent, id)
    @provider = store.provider
    @pull = @provider.pull_path(@reference)
    @discussion = "/repos/#{@reference.fetch("repository")}/issues/#{@reference.fetch("number")}/comments"
  end

  def comments
    inline = @provider.paginate(@pull + "/comments")
    discussion = @provider.paginate(@discussion)
    result = { "inline" => inline, "discussion" => discussion,
               "possibly_truncated" => inline.length >= 1000 || discussion.length >= 1000 }
    @store.save_comments(@agent, @id, result)
    result
  end

  def post(input)
    with_submission(input, input["client_request_id"] || SecureRandom.uuid) do |path, body, fingerprint|
      receipt = @store.read_receipt(path)
      if receipt.nil?
        deliver(path, input, body, fingerprint)
      else
        confirm_receipt(path, receipt, input, fingerprint)
      end
    end
  end

  def confirm(input)
    with_submission(input, input["client_request_id"]) do |path, _body, fingerprint|
      confirm_receipt(path, @store.read_receipt(path), input, fingerprint)
    end
  end

  def restore(input)
    with_submission(input, input["client_request_id"], restoring: true) do |path, body, fingerprint|
      receipt = @store.read_receipt(path)
      if receipt.nil? && !input["ambiguous"]
        result = { "draft" => true }
        result["error"] = BODY_ERROR if body.bytesize > COMMENT_BYTES
        next result
      end

      begin
        { "comment" => confirm_receipt(path, receipt, input, fingerprint) }
      rescue TnextReviewProvider::Error => error
        raise ReceiptError.new(error.message, error.status)
      end
    end
  end

  def private_context(input)
    # This action reads saved data only. It neither sends a prompt nor calls GitHub.
    kind = input["kind"]
    if kind == "code"
      snapshot, file, line = selected_line(input, false)
      side = line["kind"] == "removed" ? "left" : line["kind"] == "added" ? "right" : "both"
      position = line["new_number"] || line["old_number"]
      context = { "identity" => @reference.slice("url", "repository", "number").merge(
        snapshot.slice("snapshot_id", "base_sha", "head_sha")
      ), "lines" => [line.slice("kind", "new_number", "old_number").merge(
        "path" => file["path"], "old_path" => file["old_path"], "side" => side,
        "content" => line["content"].to_s[0, 1800].gsub("[TYCHO_PR_DIFF_CONTEXT]", "［TYCHO_PR_DIFF_CONTEXT］").gsub("[/TYCHO_PR_DIFF_CONTEXT]", "［/TYCHO_PR_DIFF_CONTEXT］")
      )] }
      text = "[TYCHO_PR_DIFF_CONTEXT]\n#{JSON.generate(context)}\n[/TYCHO_PR_DIFF_CONTEXT]"
      return context_entry("#{file["path"]}:#{position}", text)
    end

    raise TnextReviewProvider::Error.new("Choose a code or GitHub comment reference.") unless %w[inline discussion].include?(kind)

    id = input["comment_id"].to_i
    cache = @store.cached_comments(@agent, @id)
    comment = Array(cache[kind]).find { |item| item["id"] == id }
    raise TnextReviewProvider::Error.new("The comment reference is unavailable. Reload comments.", 409) unless comment

    anchor = kind == "inline" ? "discussion_r" : "issuecomment-"
    title = "#{@reference["repository"]}##{@reference["number"]} · comment #{id}"
    text = "GitHub #{kind == "inline" ? "thread" : "discussion"} reference: [#{title}](#{@reference["url"]}##{anchor}#{id})\n#{comment["body"].to_s[0, 3000].delete("\0")}"
    context_entry(title, text)
  end

  private

  def with_submission(input, key, restoring: false)
    body = input["body"].to_s.strip
    if body.empty? || (!restoring && body.bytesize > COMMENT_BYTES)
      raise TnextReviewProvider::Error.new(BODY_ERROR)
    end
    unless %w[inline reply discussion].include?(input["kind"])
      raise TnextReviewProvider::Error.new("Choose a GitHub comment destination.")
    end

    raise TnextReviewProvider::Error.new("Invalid comment request ID.") unless key.is_a?(String) && key.match?(REQUEST_ID)

    fingerprint = Digest::SHA256.hexdigest(JSON.generate([
      input["kind"], body, input["reply_to"], input["snapshot_id"], input["path"], input["hunk_index"], input["line_index"]
    ]))
    @store.with_comment_lock(@agent, @id, key) do |path|
      yield(path, body, fingerprint)
    end
  end

  def confirm_receipt(path, receipt, input, fingerprint)
    unless receipt.is_a?(Hash)
      raise TnextReviewProvider::Error.new("The original submission record is unavailable. Check GitHub before starting a new post.", 409)
    end
    if receipt["fingerprint"] != fingerprint
      raise TnextReviewProvider::Error.new("The comment request already belongs to a different submission.", 409)
    end

    return receipt["comment"] if receipt["comment"].is_a?(Hash) && receipt["comment"]["id"].is_a?(Integer)

    receipt = inline_receipt_for_confirmation(receipt, input) if input["kind"] == "inline"
    reconcile(path, receipt)
  end

  def inline_receipt_for_confirmation(receipt, input)
    target = receipt["target"]
    raise unconfirmed_comment unless target.is_a?(Hash)
    if target["original_commit_id"].is_a?(String) && target["original_line"].is_a?(Integer)
      return receipt
    end

    snapshot, file, line = selected_line(input, false)
    payload = inline_payload(snapshot, file, line, input["body"].to_s.strip)
    raise unconfirmed_comment unless payload.reject { |name, _| name == "commit_id" } == target

    receipt.merge("target" => inline_receipt_target(payload))
  rescue TnextReviewProvider::Error
    raise unconfirmed_comment
  end

  def deliver(path, input, body, fingerprint)
    error = @store.workspace_error(@agent)
    raise TnextReviewProvider::Error.new("Workspace unavailable. #{error}", 409) if error

    source, destination, payload, target = prepare(input, body)
    account = @provider.get("/user")
    login = account.is_a?(Hash) && account["login"]
    unless login.is_a?(String) && !login.empty?
      raise TnextReviewProvider::Error.new("GitHub did not confirm the posting account.", 502)
    end

    receipt = { "fingerprint" => fingerprint, "source" => source, "login" => login,
                "target" => target, "prior_ids" => [] }
    receipt["prior_ids"] = matching_ids(@provider.paginate(source), receipt)
    @store.save_receipt(path, receipt)
    begin
      comment = @provider.post(destination, payload)
      unless comment.is_a?(Hash) && comment["id"].is_a?(Integer)
        raise TnextReviewProvider::Error.new("GitHub did not confirm the post.", 502)
      end
    rescue TnextReviewProvider::Error => error
      if [400, 403, 404, 422, 424, 429].include?(error.status)
        @store.save_receipt(path, nil)
        raise
      end
      return reconcile(path, receipt)
    end
    @store.save_receipt(path, receipt.merge("comment" => comment))
    comment
  end

  def prepare(input, body)
    source = @pull + "/comments"
    case input["kind"]
    when "discussion"
      target = { "body" => body }
      [@discussion, @discussion, target, target]
    when "reply"
      id = Integer(input["reply_to"], exception: false)
      known = id && id > 0 && @provider.paginate(source).any? { |item| item["id"] == id && !item["in_reply_to_id"] }
      raise TnextReviewProvider::Error.new("Thread is unavailable. Reload comments.", 409) unless known

      [source, "#{source}/#{id}/replies", { "body" => body }, { "body" => body, "in_reply_to_id" => id }]
    when "inline"
      snapshot, file, line = selected_line(input, true)
      live = @provider.metadata(@reference)
      unless snapshot.values_at("base_sha", "head_sha") == live.values_at("base_sha", "head_sha")
        raise TnextReviewProvider::Error.new("Pull request changed. Refresh the diff before posting.", 409)
      end

      payload = inline_payload(snapshot, file, line, body)
      [source, source, payload, inline_receipt_target(payload)]
    end
  end

  def inline_payload(snapshot, file, line, body)
    left = line["kind"] == "removed"
    { "body" => body, "path" => file["path"], "side" => left ? "LEFT" : "RIGHT",
      "line" => left ? line["old_number"] : line["new_number"], "commit_id" => snapshot["head_sha"] }
  end

  def inline_receipt_target(payload)
    payload.slice("body", "path", "side").merge(
      "original_commit_id" => payload["commit_id"], "original_line" => payload["line"]
    )
  end

  def selected_line(input, current)
    id = input["snapshot_id"].to_s
    raise TnextReviewProvider::Error.new("A saved diff selection is required.") if id.empty?

    snapshot = @store.diff(@agent, @id, current ? nil : id)
    raise TnextReviewProvider::Error.new("Diff changed. Reload before posting.", 409) unless snapshot["snapshot_id"] == id

    file = snapshot.fetch("files").find { |item| item["path"] == input["path"] }
    hi = Integer(input["hunk_index"], exception: false)
    li = Integer(input["line_index"], exception: false)
    hunk = file && hi && hi >= 0 && file["hunks"][hi]
    line = hunk && li && li >= 0 && hunk["lines"][li]
    unless line && %w[removed added context].include?(line["kind"])
      raise TnextReviewProvider::Error.new("Select an available diff line.")
    end

    [snapshot, file, line]
  end

  def context_entry(label, text)
    { "id" => Digest::SHA256.hexdigest(text)[0, 24], "label" => label, "text" => text }
  end

  def matching_ids(comments, receipt)
    matching_comments(comments, receipt).map { |item| item["id"] }
  end

  def matching_comments(comments, receipt)
    target = receipt.fetch("target")
    comments.select do |item|
      item["id"].is_a?(Integer) && item.dig("user", "login") == receipt["login"] &&
        !(target.key?("original_commit_id") && item["in_reply_to_id"]) &&
        target.all? { |name, value| item[name] == value }
    end
  end

  def reconcile(path, receipt)
    begin
      comments = @provider.paginate(receipt.fetch("source"))
    rescue TnextReviewProvider::Error
      # The write may have succeeded even when GitHub rejects the follow-up read.
      raise unconfirmed_comment
    end
    matches = matching_comments(comments, receipt).reject { |item| receipt.fetch("prior_ids").include?(item["id"]) }
    if matches.length == 1
      comment = matches.first
      @store.save_receipt(path, receipt.merge("comment" => comment))
      return comment
    end

    raise unconfirmed_comment
  end

  def unconfirmed_comment
    TnextReviewProvider::Error.new("GitHub did not confirm the comment. Check GitHub before starting a new post.", 502)
  end
end
