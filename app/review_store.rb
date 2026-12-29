# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "securerandom"
require "time"
require_relative "local_state"
require_relative "review_provider"
require_relative "review_patch"

class TnextReviewStore
  MANUAL_URL = %r{\Ahttps://github\.com/([A-Za-z0-9][A-Za-z0-9-]{0,38})/([A-Za-z0-9._-]+)/pull/([1-9][0-9]*)(?:/files)?/?\z}i
  ATTACHMENT_URL = %r{\Ahttps?://github\.com/([A-Za-z0-9][A-Za-z0-9-]{0,38})/([A-Za-z0-9._-]+)/pull/([1-9][0-9]*)(?:[/?#].*)?\z}i

  attr_reader :provider

  def initialize(state_dir)
    @root = File.join(state_dir, "pull-request-review")
    @state = TnextLocalState.new(state_dir)
    @provider = TnextReviewProvider.new
  end

  def listing(agent)
    data = catalog(agent)
    { "pull_requests" => references(agent, data).values.map { |reference| item(reference, data) },
      "catalog_revision" => data.fetch("revision") }
  end

  def workspace_error(agent)
    path = agent["workspace"].to_s
    return "The agent has no saved workspace path." if path.empty?
    return "The workspace path is invalid." if path.include?("\0")
    unless File.directory?(path) && File.readable?(path) && File.executable?(path)
      return "The workspace directory is missing or inaccessible. #{path}"
    end

    project_path = File.expand_path(agent.fetch("review_project_path"))
    return "The agent workspace #{path} differs from the project path #{project_path}." if path != project_path

    nil
  end

  def add(agent, input)
    reference = TnextReviewStore.manual_reference(input["url"])
    raise TnextReviewProvider::Error.new("Use an exact GitHub pull request URL such as https://github.com/owner/repo/pull/123.") unless reference

    change_catalog(agent, expected_revision(input)) do |data|
      id = reference.fetch("id")
      data.fetch("hidden").delete(id)
      data.fetch("manual")[id] = reference
    end
    listing(agent).merge("pull_request_id" => reference["id"])
  end

  def self.manual_reference(url)
    reference_from_url(url, MANUAL_URL)
  end

  def remove(agent, id, input)
    change_catalog(agent, expected_revision(input)) do |data|
      known_reference(agent, id, data)
      data.fetch("manual").delete(id)
      data.fetch("hidden")[id] = true
    end
    listing(agent).merge("removed" => true, "pull_request_id" => id)
  end

  def refresh_metadata(agent)
    refs = references(agent, catalog(agent)).values
    refreshed = {}
    failed = []
    refs.each do |reference|
      refreshed[reference["id"]] = provider.metadata(reference)
    rescue TnextReviewProvider::Error => error
      failed << failure(reference, error)
    end
    unless refreshed.empty?
      change_catalog(agent) { |data| data.fetch("metadata").merge!(refreshed) }
    end
    listing(agent).merge("refreshed" => refreshed.keys, "failed" => failed)
  end

  def refresh_diffs(agent)
    refreshed = []
    failed = []
    references(agent, catalog(agent)).each_value do |reference|
      refreshed << refresh_diff(agent, reference["id"]).reject { |key, _| %w[patch files].include?(key) }
    rescue TnextReviewProvider::Error => error
      failed << failure(reference, error)
    end
    { "refreshed" => refreshed, "failed" => failed }
  end

  def refresh_diff(agent, id)
    reference = known_reference(agent, id)
    first = provider.metadata(reference)
    patch = provider.patch(reference)
    metadata = provider.metadata(reference)
    unless revision_pair(first) == revision_pair(metadata)
      raise TnextReviewProvider::Error.new("The pull request changed during fetch. Refresh the diff again.", 409)
    end

    unless patch.empty? || patch.start_with?("diff --git ")
      raise TnextReviewProvider::Error.new("GitHub returned an invalid pull request diff.", 502)
    end

    snapshot_id = Digest::SHA256.hexdigest(([id] + revision_pair(metadata)).join("\0"))[0, 24]
    snapshot = reference.merge(metadata).merge("snapshot_id" => snapshot_id, "fetched_at" => Time.now.utc.iso8601,
                                             "patch" => patch)
    change_catalog(agent) do |data|
      known_reference(agent, id, data)
      path = snapshot_path(agent, id, snapshot_id)
      stored = read(path, nil)
      if stored && stored["patch"] != patch
        raise TnextReviewProvider::Error.new("GitHub returned different diff contents for the same revision. Refresh the diff again.", 409)
      end

      save(path, snapshot) unless stored
      data.fetch("current")[id] = snapshot_id
      data.fetch("metadata")[id] = metadata
    end
    diff_payload(snapshot)
  end

  def diff(agent, id, snapshot_id = nil)
    diff_payload(snapshot(agent, id, snapshot_id))
  end

  def snapshot(agent, id, snapshot_id = nil)
    data = catalog(agent)
    known_reference(agent, id, data)
    snapshot_id ||= data.fetch("current")[id]
    if snapshot_id && snapshot_id.match?(/\A[0-9a-f]{24}\z/)
      snapshot = read(snapshot_path(agent, id, snapshot_id), nil)
      return snapshot if snapshot
    end
    raise TnextReviewProvider::Error.new("Pull request diff has not been fetched or this snapshot is unavailable.", 404)
  end

  def known_reference(agent, id, data = catalog(agent))
    references(agent, data)[id] || raise(TnextReviewProvider::Error.new("Pull request unavailable.", 404))
  end

  def save_comments(agent, id, data)
    FileUtils.mkdir_p(@root, mode: 0o700)
    save(comments_path(agent, id), data)
  end

  def cached_comments(agent, id)
    read(comments_path(agent, id), {})
  end

  def with_comment_lock(agent, id, key)
    FileUtils.mkdir_p(@root, mode: 0o700)
    path = File.join(@root, "#{agent_key(agent)}-#{id}-post-#{key}.json")
    lock = File.open(path + ".lock", File::RDWR | File::CREAT, 0o600)
    raise IOError unless lock.flock(File::LOCK_EX)

    yield path
  ensure
    lock.close if lock
  end

  def read_receipt(path)
    read(path, nil)
  end

  def save_receipt(path, receipt)
    receipt ? save(path, receipt) : @state.delete("review", File.basename(path, ".json"))
  end

  private

  def diff_payload(snapshot)
    snapshot.merge("files" => TnextReviewPatch.files(snapshot.fetch("patch")))
  end

  def references(agent, data)
    hidden = data.fetch("hidden")
    output = {}
    Array(agent["attachments"]).each do |attachment|
      ref = TnextReviewStore.reference_from_url(attachment["url"], ATTACHMENT_URL, attachment["title"])
      next unless ref && !hidden[ref["id"]]

      output[ref["id"]] ||= ref
    end
    data.fetch("manual").each { |id, ref| output[id] ||= ref }
    output
  end

  def self.reference_from_url(url, pattern, title = nil)
    match = pattern.match(url.to_s.strip)
    return nil unless match && ![".", ".."].include?(match[2])

    repo = "#{match[1]}/#{match[2]}"
    number = match[3].to_i
    id = Digest::SHA256.hexdigest(["github", repo.downcase, number].join("\0"))[0, 20]
    { "id" => id, "provider" => "github", "repository" => repo, "number" => number,
      "url" => "https://github.com/#{repo}/pull/#{number}", "title" => title.to_s.empty? ? "#{repo}##{number}" : title }
  end

  def item(reference, data)
    id = reference.fetch("id")
    metadata = data.fetch("metadata").fetch(id, {})
    snapshot_id = data.fetch("current")[id]
    item = reference.merge(metadata)
    snapshot = snapshot_id && read(snapshot_path_for(data, id, snapshot_id), nil)
    item["snapshot"] = if snapshot
                         snapshot.slice("snapshot_id", "fetched_at", "base_sha", "head_sha", "file_count", "additions", "deletions").merge(
                           "fresh" => revision_pair(snapshot) == revision_pair(metadata)
                         )
                       end
    item
  end

  def failure(reference, error)
    reference.slice("id", "repository", "number").merge("error" => error.message)
  end

  def revision_pair(metadata)
    [metadata["base_sha"], metadata["head_sha"]]
  end

  def expected_revision(input)
    value = input["catalog_revision"].to_s
    unless value.match?(/\A[0-9]+\z/)
      raise TnextReviewProvider::Error.new("The pull request list changed. Reload it and try again.", 409)
    end

    value.to_i
  end

  def catalog(agent)
    key = agent_key(agent)
    data = read(File.join(@root, "#{key}.json"), { "revision" => 0, "manual" => {}, "hidden" => {}, "metadata" => {}, "current" => {} })
    data["agent_key"] = key
    data
  end

  def change_catalog(agent, expected = nil)
    FileUtils.mkdir_p(@root, mode: 0o700)
    path = File.join(@root, "#{agent_key(agent)}.json")
    lock = File.open(path + ".lock", File::RDWR | File::CREAT, 0o600)
    raise IOError unless lock.flock(File::LOCK_EX)

    data = catalog(agent)
    if !expected.nil? && expected != data.fetch("revision")
      raise TnextReviewProvider::Error.new("The pull request list changed. Reload it and try again.", 409)
    end

    yield data
    data["revision"] += 1
    save(path, data)
  ensure
    lock.close if lock
  end

  def agent_key(agent)
    Digest::SHA256.hexdigest(agent.fetch("key"))
  end

  def comments_path(agent, id)
    File.join(@root, "#{agent_key(agent)}-#{id}-comments.json")
  end

  def snapshot_path(agent, id, snapshot_id)
    File.join(@root, "#{agent_key(agent)}-#{id}-#{snapshot_id}.json")
  end

  def snapshot_path_for(data, id, snapshot_id)
    File.join(@root, "#{data.fetch("agent_key")}-#{id}-#{snapshot_id}.json")
  end

  def read(path, fallback)
    @state.read("review", File.basename(path, ".json")) || fallback
  end

  def save(path, value)
    @state.write("review", File.basename(path, ".json"), value)
  end
end
