# frozen_string_literal: true

require "digest"
require "json"

class TnextFocusOperation
  class Invalid < StandardError; end
  class Conflict < StandardError; end

  KINDS = %w[edit add check group-toggle delete-item delete-group clear].freeze

  attr_reader :target, :chainable_check

  def self.group_completed?(group)
    group["completed"] == true || all_items_completed?(group)
  end

  def self.all_items_completed?(group)
    group["items"].any? && group["items"].all? { |item| item["completed"] == true }
  end

  def self.groups(focus)
    groups = focus.fetch("sections")
    contents = groups.map do |group|
      items = group.fetch("items").map do |item|
        links = Array(item["attachments"]).map { |attachment| attachment.values_at("type", "title", "url", "path") }
        [item["title"], item["subtitle"].to_s, links]
      end
      [group["title"], group["icon"], items]
    end
    full = groups.each_with_index.map { |group, index| contents[index] + [group["subtitle"].to_s] }
    groups.each_with_index.map do |group, index|
      items = contents[index][2]
      fingerprint = full[index]
      checked = group["items"].each_index.select { |position| group["items"][position]["completed"] == true }
      guard = {
        "content" => unique_fingerprint(full, fingerprint),
        "item_edit" => unique_fingerprint(contents, contents[index]),
        "complete" => group["completed"] == true,
        "checked" => checked,
        "ambiguous_items" => items.each_index.select { |position| items.count(items[position]) > 1 }
      }
      { "completed" => group_completed?(group), "guard" => guard }
    end
  end

  def self.unique_fingerprint(entries, entry)
    Digest::SHA256.hexdigest(JSON.generate(entry)) if entries.count(entry) == 1
  end
  private_class_method :unique_fingerprint

  def initialize(body)
    unless body.is_a?(Hash) && index?(body["revision"]) && body["operation"].is_a?(Hash)
      raise Invalid, "Focus requires a revision and an operation."
    end

    @revision = body["revision"]
    operation = body["operation"]
    @kind = operation["kind"]
    @group = operation["group"]
    @item = operation["item"]
    @value = operation["value"]
    @guard = operation["guard"]
    @exact_revision = operation["exact_revision"] == true
    raise Invalid, "Unknown Focus operation." unless KINDS.include?(@kind)
    return if @kind == "clear"

    unless index?(@group) && (@item.nil? || index?(@item)) &&
           (!%w[check delete-item].include?(@kind) || index?(@item))
      raise Invalid, "Invalid Focus operation target."
    end
    validate_value
  end

  # Build a revision-checked replacement from the owner's current document.
  # A stale action can use its original position only when the guard identifies
  # the same group and item. Clearing the board needs the confirmed revision.
  def replacement(focus)
    revision = focus.fetch("revision")
    conflict if @revision > revision || (@revision != revision && (@kind == "clear" || @exact_revision))
    @target = nil
    return { "revision" => revision, "sections" => [] } if @kind == "clear"

    sections = focus.fetch("sections").dup
    group = sections[@group]
    item = group && @item && group.fetch("items")[@item]
    conflict unless group && (@item.nil? || item)
    conflict unless @revision == revision || safe_to_reconcile?(focus, group)

    @chainable_check = @kind == "check" && @revision == revision
    group = group.merge("items" => group.fetch("items").map(&:dup))
    sections[@group] = group
    apply(sections, group, @item && group["items"][@item], revision)
    @target = { "group" => @group, "item" => @item } unless @kind.start_with?("delete")
    { "revision" => revision, "sections" => sections }
  end

  private

  def index?(value)
    value.is_a?(Integer) && value >= 0
  end

  def validate_value
    valid = case @kind
            when "edit"
              @value.is_a?(Hash) && @value["title"].is_a?(String) &&
                (@value["subtitle"].nil? || @value["subtitle"].is_a?(String))
            when "add"
              @value.is_a?(String)
            when "check", "group-toggle"
              @value == true || @value == false
            else
              true
            end
    raise Invalid, "Invalid Focus operation value." unless valid
  end

  def safe_to_reconcile?(focus, group)
    return false unless @guard.is_a?(Hash)

    current = self.class.groups(focus)[@group]["guard"]
    if @item
      before = @guard["ambiguous_items"]
      return false unless before.is_a?(Array) && !before.include?(@item) && !current["ambiguous_items"].include?(@item)
    end

    field = @kind == "edit" && @item ? "item_edit" : "content"
    return false unless current[field] && current[field] == @guard[field]
    case @kind
    when "check", "delete-item"
      previously_checked = @guard["checked"]
      return false unless previously_checked.is_a?(Array)

      checked = current["checked"].include?(@item)
      previously_checked.include?(@item) == checked || (@kind == "check" && checked == @value)
    when "delete-group"
      same_completion?(current)
    when "group-toggle"
      same_completion?(current) || (self.class.group_completed?(group) == @value &&
        group["items"].all? { |item| (item["completed"] == true) == @value })
    else
      true
    end
  end

  def same_completion?(current)
    current.values_at("complete", "checked") == @guard.values_at("complete", "checked")
  end

  def apply(sections, group, item, revision)
    case @kind
    when "edit"
      (item || group).merge!("title" => @value["title"], "subtitle" => @value["subtitle"])
    when "add"
      items = group["items"]
      return if @revision != revision && items.any? { |entry| entry["title"] == @value && entry["subtitle"].to_s.empty? }

      items << { "title" => @value, "subtitle" => nil, "attachments" => [] }
      set_completed(group, false)
    when "group-toggle"
      set_completed(group, @value)
      group["items"].each { |entry| set_completed(entry, @value) }
    when "check", "delete-item"
      if @kind == "check"
        set_completed(item, @value)
      else
        group["items"].delete_at(@item)
      end
      set_completed(group, self.class.all_items_completed?(group))
    when "delete-group"
      sections.delete_at(@group)
    end
  end

  def set_completed(entry, completed)
    if completed
      entry["completed"] = true
    else
      entry.delete("completed")
    end
  end

  def conflict
    raise Conflict, "Focus changed. Refresh Focus before updating."
  end
end
