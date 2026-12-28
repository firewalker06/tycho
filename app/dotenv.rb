# frozen_string_literal: true

module TnextDotenv
  # Only read the installation's file. A caller may be in an unrelated workspace.
  def self.load(path)
    return unless File.file?(path)

    values = {}
    File.read(path).each_line do |line|
      line = line.strip
      next if line.empty? || line.start_with?("#")

      key, separator, raw = line.sub(/\Aexport\s+/, "").partition("=")
      key = key.strip
      next if separator.empty? || !key.match?(/\A[A-Za-z_][A-Za-z0-9_]*\z/) || ENV.key?(key)

      value = raw.strip
      if value.start_with?('"', "'")
        quoted = value.match(/\A(["'])(.*?)\1\s*(?:#.*)?\z/)
        next unless quoted

        value = quoted[2]
      else
        value = raw.sub(/\s+#.*\z/, "").strip
      end
      values[key] = value
    end
    values.each { |key, value| ENV[key] = value }
  rescue SystemCallError, IOError, ArgumentError
    abort "Cannot load the local .env file. Check its permissions and contents."
  end
end
