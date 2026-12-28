# frozen_string_literal: true

module TnextRuntimeConfig
  DEFAULT_PORT = "7583"
  DEFAULT_VERSION = "Tycho Next Alpha"
  TOKEN_FORMAT = /\A[A-Za-z0-9._~+\/-]+=*\z/
  TOKEN_READ_ERROR = "Cannot read the configured token file"

  class Error < StandardError; end

  def self.state_dir
    path = ENV["TYCHO_STATE_DIR"].to_s
    raise Error, "Set TYCHO_STATE_DIR to an existing private state directory" unless File.directory?(path)

    path
  end

  def self.valid_port?(value)
    value.match?(/\A[0-9]{1,5}\z/) && value.to_i <= 65_535
  end

  def self.valid_host?(value)
    if value.include?(":")
      value = value[1...-1] if value.start_with?("[") && value.end_with?("]")
      return valid_ipv6?(value)
    end

    name = value.delete_suffix(".")
    return valid_ipv4?(name) if name.match?(/\A[0-9.]+\z/) && name.include?(".")

    !name.empty? && name.bytesize <= 253 && name.split(".", -1).all? do |label|
      label.match?(/\A[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\z/)
    end
  end

  def self.valid_ipv4?(value)
    octets = value.split(".", -1)
    octets.length == 4 && octets.all? do |octet|
      octet.match?(/\A(?:0|[1-9][0-9]{0,2})\z/) && octet.to_i <= 255
    end
  end

  def self.valid_ipv6?(value)
    if value.include?(".")
      prefix, colon, ipv4 = value.rpartition(":")
      return false unless valid_ipv4?(ipv4)

      # An IPv4 suffix occupies two of the eight groups.
      value = prefix + colon + "0:0"
    end
    left, compression, right = value.partition("::")
    groups = [left, right].reject(&:empty?).flat_map { |part| part.split(":", -1) }
    return false unless groups.all? { |group| group.match?(/\A[0-9A-Fa-f]{1,4}\z/) }

    compression.empty? ? groups.length == 8 : groups.length < 8
  end

  def self.version(value = ENV["TYCHO_VERSION"].to_s)
    return value unless value.empty?

    root = File.expand_path("..", __dir__)
    if RUBY_ENGINE == "spinel"
      root = File.dirname(TnextHost.native_entry)
      root = File.dirname(root) if File.basename(root) == "bin"
    end

    # Pin Git to Tycho's checkout, even when invoked from a different repository.
    git_dir = File.join(root, ".git")
    if File.exist?(git_dir)
      command = ["git", "--git-dir", git_dir, "rev-parse", "--verify", "--short=8", "HEAD"]
      head = IO.popen(command, err: File::NULL, &:read).strip
      return head if $?.success? && head.match?(/\A[0-9a-f]{8,64}\z/)
    else
      marker = File.join(root, ".source-commit")
      revision = File.read(marker).strip if File.file?(marker)
      return revision[0, 8] if revision && revision.match?(/\A[0-9a-f]{40}\z/)
    end
    DEFAULT_VERSION
  rescue SystemCallError, IOError, ArgumentError
    DEFAULT_VERSION
  end

  def self.token(state_dir, path)
    required = !path.empty?
    path = File.join(state_dir, "remote-token") unless required
    # Check missing configured files before entering Spinel's file error handler.
    raise Error, TOKEN_READ_ERROR if (required || File.symlink?(path)) && !File.exist?(path)

    value = read_token_file(path, required)
    return "" unless value
    value = value.chomp
    raise Error, "The private token file must contain one token" unless value.match?(TOKEN_FORMAT)

    value
  end

  def self.read_token_file(path, required)
    File.read(path)
  rescue Errno::ENOENT
    raise Error, TOKEN_READ_ERROR if required || File.symlink?(path)

    nil
  rescue SystemCallError, IOError, RuntimeError
    raise Error, TOKEN_READ_ERROR
  end
end
