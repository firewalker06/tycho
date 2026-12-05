# frozen_string_literal: true

require "json"

module TestTiming
  module_function

  def record(record, destination: ENV["TYCHO_TEST_TIMING_FILE"], stderr: $stderr, file_opener: File.method(:open))
    write_stderr(record, stderr)
    write_file(record, destination, file_opener) if destination && !destination.empty?
    nil
  end

  def git_metadata(root, environment: ENV)
    cleared_git_environment = (ENV.keys + environment.keys).grep(/\AGIT_/).uniq.sort
    git_environment = cleared_git_environment.to_h { |name| [name, nil] }
    root_path = File.realpath(root)
    reported_root = git_output(git_environment, root_path, "rev-parse", "--show-toplevel")&.strip
    return empty_git_metadata(cleared_git_environment) unless reported_root && File.realpath(reported_root) == root_path

    revision = git_output(git_environment, root_path, "rev-parse", "--verify", "HEAD")&.strip
    status = git_output(git_environment, root_path, "status", "--porcelain=v1", "--untracked-files=normal")
    return empty_git_metadata(cleared_git_environment) unless revision && !revision.empty? && status

    {
      revision: revision,
      working_tree_dirty: !status.empty?,
      working_tree_root: root_path,
      cleared_git_environment: cleared_git_environment
    }
  rescue StandardError
    empty_git_metadata(cleared_git_environment || [])
  end

  def json_safe_value(value)
    case value
    when String
      value.encode("UTF-8", invalid: :replace, undef: :replace)
    when Array
      value.map { |item| json_safe_value(item) }
    when Hash
      value.to_h { |key, item| [json_safe_value(key), json_safe_value(item)] }
    else
      value
    end
  end

  def write_stderr(record, stderr)
    label = record[:file] || record[:type]
    stderr.puts(
      "[timing] #{label}: wall=#{format("%.3f", record[:wall_time_seconds])}s " \
      "monotonic=#{format("%.3f", record[:monotonic_elapsed_seconds])}s exit=#{record[:exit_status]}"
    )
  rescue StandardError
    nil
  end
  private_class_method :write_stderr

  def write_file(record, destination, file_opener)
    json = JSON.generate(json_safe_value(record))
    file_opener.call(destination, "a") do |file|
      file.write(json)
      file.write("\n")
    end
  rescue StandardError
    nil
  end
  private_class_method :write_file

  def git_output(git_environment, root, *arguments)
    output = IO.popen([git_environment, "git", "-C", root, *arguments], &:read)
    return unless $?.success?

    output
  rescue StandardError
    nil
  end
  private_class_method :git_output

  def empty_git_metadata(cleared_git_environment)
    {
      revision: nil,
      working_tree_dirty: nil,
      working_tree_root: nil,
      cleared_git_environment: cleared_git_environment
    }
  end
  private_class_method :empty_git_metadata
end
