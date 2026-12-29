# frozen_string_literal: true

require "json"
require "time"
require_relative "result_markdown"

# Focus lives beside the session records and survives both runs and archive.
class TnextFocusStore
  class Invalid < StandardError; end
  class Conflict < StandardError; end

  MAX_BYTES = 128 * 1024
  TEXT_LIMITS = { "title" => 40, "subtitle" => 60 }.freeze
  ICONS = %w[todo_done todo_working todo_pending blocked note].freeze

  def initialize(state, key)
    @state = state
    @key = key
  end

  def read
    saved = @state.read("focus", @key)
    return { "revision" => 0, "updated_at" => nil, "sections" => [] } unless saved
    unless saved.is_a?(Hash) && revision?(saved["revision"])
      raise Invalid, "Invalid saved Focus document."
    end

    saved.merge("sections" => sections(saved["sections"]))
  rescue JSON::ParserError, EncodingError
    raise Invalid, "Could not read the saved Focus document."
  end

  # The caller holds the agent state lock, which also serializes archiving.
  def replace(body, attachments)
    unless body.is_a?(Hash) && revision?(body["revision"])
      raise Invalid, "Focus revision must be a non-negative integer."
    end

    revision = body["revision"]
    proposed = sections(body["sections"])
    current = read
    return current if current["sections"] == proposed && [current["revision"], current["revision"] - 1].include?(revision)
    raise Conflict, "Focus changed. Refresh Focus before updating." unless current["revision"] == revision

    validate_text(proposed, current["sections"])
    validate_files(proposed, current["sections"], attachments)
    saved = { "revision" => revision + 1, "updated_at" => Time.now.utc.iso8601(6), "sections" => proposed }
    @state.write("focus", @key, saved)
    saved
  end

  private

  def revision?(value)
    value.is_a?(Integer) && value >= 0
  end

  def sections(value)
    unless value.is_a?(Array) && value.length <= 20
      raise Invalid, "Focus must contain at most 20 sections."
    end
    check_size(value)
    count = 0
    normalized = value.map do |group|
      check_fields(group, %w[title subtitle icon completed items])
      items = group["items"]
      raise Invalid, "Focus section items must be an array." unless items.is_a?(Array)
      count += items.length
      raise Invalid, "Focus has more than 100 items." if count > 100

      icon = group["icon"] || "note"
      raise Invalid, "Unknown Focus icon." unless ICONS.include?(icon)

      entry(group).merge("icon" => icon, "items" => items.map { |item| item_entry(item) })
    end
    check_size(normalized)
    normalized
  end

  def check_size(groups)
    raise Invalid, "Focus exceeds #{MAX_BYTES} bytes." if JSON.generate(groups).bytesize > MAX_BYTES
  end

  def entry(value)
    result = { "title" => text(value["title"], true), "subtitle" => text(value["subtitle"], false) }
    if value.key?("completed")
      unless [true, false].include?(value["completed"])
        raise Invalid, "Focus completion must be a boolean."
      end
      result["completed"] = true if value["completed"]
    end
    result
  end

  def item_entry(item)
    check_fields(item, %w[title subtitle completed attachments])
    attachments = item["attachments"] || []
    unless attachments.is_a?(Array) && attachments.length <= 10
      raise Invalid, "A Focus item can contain at most 10 attachments."
    end

    entry(item).merge("attachments" => attachments.map { |attachment| reference(attachment) })
  end

  def reference(attachment)
    check_fields(attachment, %w[type title path url])
    type = attachment["type"]
    value = { "type" => type, "title" => text(attachment["title"], true) }
    case type
    when "link"
      url = attachment["url"]
      unless url.is_a?(String) && url.length <= 4096 && TnextResultHTML.external_url(url) == url
        raise Invalid, "Focus links require an HTTP or HTTPS URL without credentials."
      end
      value.merge("url" => url)
    when "file"
      path = attachment["path"]
      raise Invalid, "Focus files must reference an existing agent attachment path." unless path.is_a?(String) && !path.empty?

      value.merge("path" => path)
    else
      raise Invalid, "Focus attachment type must be link or file."
    end
  end

  def check_fields(value, names)
    unless value.is_a?(Hash) && (value.keys - names).empty?
      raise Invalid, "Focus entries must be objects with supported fields: #{names.join(", ")}."
    end
  end

  def text(value, required)
    return nil if value.nil? && !required
    unless value.is_a?(String) && value.valid_encoding? && value.length <= 2000 && (!required || !value.strip.empty?)
      raise Invalid, "Focus text must be a string of up to 2000 characters and titles must contain text."
    end

    value
  end

  def validate_files(proposed, previous, attachments)
    paths = attachments.select { |entry| entry["type"] == "file" }.map { |entry| entry["path"] }
    retained = file_references(previous)
    file_references(proposed).each do |entry|
      next if paths.include?(entry["path"])

      # A deleted attachment may stay on the board as an unavailable reference.
      index = retained.index(entry)
      raise Invalid, "Focus files must reference an existing agent attachment path." unless index

      retained.delete_at(index)
    end
  end

  def file_references(groups)
    items(groups).flat_map { |item| item["attachments"].select { |entry| entry["type"] == "file" } }
  end

  def validate_text(proposed, previous)
    [[proposed, previous], [items(proposed), items(previous)]].each do |entries, saved_entries|
      entries.each do |entry|
        TEXT_LIMITS.each do |field, limit|
          value = entry[field]
          next if value.nil? || value.length <= limit || saved_entries.any? { |saved| saved[field] == value }

          raise Invalid, "Focus #{field}s must be #{limit} characters or fewer."
        end
      end
    end
    return if legacy_match?(proposed, previous, true)

    raise Invalid, "Each unchanged legacy Focus entry requires a distinct saved source."
  end

  def items(groups)
    groups.flat_map { |group| group["items"] }
  end

  def legacy_text?(entry)
    TEXT_LIMITS.any? { |field, limit| entry[field].to_s.length > limit }
  end

  def legacy_match?(proposed, previous, groups)
    candidates = []
    proposed.each do |entry|
      next unless legacy_text?(entry) || (groups && entry["items"].any? { |item| legacy_text?(item) })

      sources = []
      previous.each_with_index do |saved, index|
        next unless TEXT_LIMITS.all? { |field, limit| entry[field].to_s.length <= limit || saved[field] == entry[field] }
        next if groups && !legacy_match?(entry["items"], saved["items"], false)

        sources << index
      end
      candidates << sources
    end
    owners = {}
    candidates.each_index.all? { |index| assign_source(index, candidates, owners, {}) }
  end

  def assign_source(index, candidates, owners, visited)
    candidates[index].each do |source|
      next if visited[source]

      visited[source] = true
      owner = owners[source]
      next unless owner.nil? || assign_source(owner, candidates, owners, visited)

      owners[source] = index
      return true
    end
    false
  end
end
