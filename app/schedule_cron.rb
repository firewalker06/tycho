# frozen_string_literal: true

require "time"

class TnextScheduleCron
  RANGES = [0..59, 0..23, 1..31, 1..12, 0..7].freeze
  WEEKDAYS = %w[Sunday Monday Tuesday Wednesday Thursday Friday Saturday].freeze
  MONTHS = %w[January February March April May June July August September October November December].freeze

  def self.hint(source)
    text = source.to_s.strip
    parts = text.split
    return text.empty? ? "custom schedule" : text unless parts.length == 5

    minute, hour, day, month, weekday = parts
    minute_number = fixed_number(minute, 59)
    hour_number = fixed_number(hour, 23)
    minute_step = step(minute)
    hour_step = step(hour)
    weekdays_only = day == "*" && month == "*"
    every_day = weekdays_only && weekday == "*"

    if weekdays_only
      suffix = every_day ? "" : " on #{weekday_label(weekday)}"
      if hour == "*"
        return "every minute#{suffix}" if minute == "*"
        return "#{every_unit(minute_step, 'minute')}#{suffix}" if minute_step.positive?
        return "hourly at :#{minute.rjust(2, '0')}" if every_day && minute_number >= 0
      end
      if every_day && hour_step.positive? && minute_number >= 0
        return "#{every_unit(hour_step, 'hour')} at :#{minute.rjust(2, '0')}"
      end
      window = hour_window(minute, hour, minute_number, minute_step, suffix)
      return window unless window.empty?
    end

    if minute_number >= 0 && hour_number >= 0
      time = "#{two_digits(hour_number)}:#{two_digits(minute_number)}"
      return "daily at #{time}" if every_day
      return "#{weekday_label(weekday)} at #{time}" if weekdays_only
      if day != "*" && weekday == "*"
        day_step = step(day)
        dates = day.gsub(",", ", ")
        if month == "*"
          label = day_step.positive? ? every_unit(day_step, "day") : "monthly on day #{dates}"
          return "#{label} at #{time}"
        end
        name = named_field(month, MONTHS)
        name = "month #{month}" if name.empty?
        return "#{name} #{dates} at #{time}"
      end
    end
    "cron #{text}"
  end

  def self.hour_window(minute, hour, minute_number, minute_step, suffix)
    hours = field_range(hour, 23)
    return "" if hours.empty?

    if minute == "*"
      first, last = [0, 59]
      cadence = "every minute"
    elsif minute_step.positive?
      first, last = [0, 59 - 59 % minute_step]
      cadence = every_unit(minute_step, "minute")
    elsif minute_number >= 0
      first, last = [minute_number, minute_number]
      cadence = "hourly at :#{two_digits(first)}"
    else
      minutes = field_range(minute, 59)
      return "" if minutes.empty?

      first, last = minutes
      cadence = first == last ? "hourly at :#{two_digits(first)}" : "minutes #{first}-#{last}"
    end
    "#{cadence}#{suffix}, #{two_digits(hours[0])}:#{two_digits(first)}-#{two_digits(hours[1])}:#{two_digits(last)}"
  end

  def self.fixed_number(value, maximum)
    value.match?(/\A[0-9]+\z/) && value.to_i <= maximum ? value.to_i : -1
  end

  def self.field_range(value, maximum)
    return [] unless value.match?(/\A[0-9]+-[0-9]+\z/)

    first, last = value.split("-").map(&:to_i)
    first <= last && last <= maximum ? [first, last] : []
  end

  def self.step(value)
    value.match?(%r{\A\*/[0-9]+\z}) ? value.delete_prefix("*/").to_i : 0
  end

  def self.two_digits(value)
    value.to_s.rjust(2, "0")
  end

  def self.every_unit(count, unit)
    count == 1 ? "every #{unit}" : "every #{count} #{unit}s"
  end

  def self.weekday_label(value)
    return "weekdays" if value == "1-5"
    return "weekends" if %w[0,6 6,0 6-7].include?(value)

    name = named_field(value, WEEKDAYS)
    name.empty? ? "days #{value}" : name
  end

  def self.named_field(value, names)
    weekdays = names.length == 7
    return "" unless value.match?(/\A[0-9]+(?:-[0-9]+|(?:,[0-9]+)+)?\z/)

    labels = value.split(/[-,]/).map do |number|
      index = weekdays ? (number.to_i == 7 ? 0 : number.to_i) : number.to_i - 1
      index >= 0 && index < names.length ? names[index] : ""
    end
    return "" if labels.include?("")
    return weekdays ? "#{labels[0]}s" : labels[0] if labels.length == 1

    labels.map { |label| label[0, 3] }.join(value.include?("-") ? "-" : ", ")
  end

  def initialize(source)
    parts = source.split
    raise ArgumentError, "expected 5 fields" unless parts.length == RANGES.length

    @fields = parts.each_with_index.map { |part, index| expand_field(part, RANGES.fetch(index)) }
    @fields[4] = @fields[4].map { |day| day % 7 }
    @day_wildcard = wildcard?(parts[2])
    @weekday_wildcard = wildcard?(parts[4])
  end

  def next_after(time, timezone)
    stamp = time.to_i
    stamp += 60 - stamp % 60
    minutes, hours, days, months, weekdays = @fields
    (366 * 24 * 60).times do
      candidate = Time.at(stamp)
      candidate.utc if timezone == "UTC"
      if months.include?(candidate.month) && hours.include?(candidate.hour) && minutes.include?(candidate.min)
        day_match = days.include?(candidate.day)
        weekday_match = weekdays.include?(candidate.wday)
        matches = @day_wildcard || @weekday_wildcard ? day_match && weekday_match : day_match || weekday_match
        return candidate if matches
      end
      stamp += 60
    end
    nil
  end

  private

  def wildcard?(part)
    part == "*" || part.start_with?("*/")
  end

  def expand_field(field, range)
    field.split(",", -1).flat_map do |part|
      base, step = part.split("/", 2)
      stride = step ? number(step, 1..range.end) : 1
      bounds = if base == "*"
        range
      elsif base.to_s.include?("-")
        left, right = base.split("-", 2)
        first = number(left, range)
        last = number(right, range)
        raise ArgumentError, "invalid range #{base.inspect}" if first > last

        first..last
      else
        value = number(base, range)
        value..value
      end
      bounds.step(stride).to_a
    end.uniq
  end

  def number(value, range)
    raise ArgumentError, "unsupported token #{value.to_s.inspect}" unless value.to_s.match?(/\A[0-9]+\z/)

    result = value.to_i
    raise ArgumentError, "#{result} outside #{range.begin}-#{range.end}" unless range.cover?(result)

    result
  end
end
