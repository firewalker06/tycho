# frozen_string_literal: true

module TnextDotenv
  # Only read the installation's file. A caller may be in an unrelated workspace.
  def self.load(path)
    return unless File.file?(path)

    values = {}
    # In Spinel, next inside each_line can break a later file error handler.
    File.read(path).each_line { |line| parse(line.strip, values) }
    values.each { |key, value| ENV[key] = value unless ENV.key?(key) }
  rescue SystemCallError, IOError, ArgumentError
    abort "Cannot load the local .env file. Check its permissions and contents."
  end

  def self.parse(line, values)
    return if line.empty? || line.start_with?("#")

    key, separator, raw = line.sub(/\Aexport\s+/, "").partition("=")
    key = key.strip
    return if separator.empty? || !key.match?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)

    value = raw.strip
    if value.start_with?('"', "'")
      quoted = value.match(/\A(["'])(.*?)\1\s*(?:#.*)?\z/)
      return unless quoted

      value = quoted[2]
    else
      value = raw.sub(/\s+#.*\z/, "").strip
    end
    values[key] = value
  end
end
