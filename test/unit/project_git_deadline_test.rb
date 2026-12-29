# frozen_string_literal: true

require "tmpdir"
require "timeout"
require_relative "../../app/project_git"

Dir.mktmpdir("project-git-deadline-") do |workspace|
  mock = File.join(workspace, "git")
  File.write(mock, <<~'SH')
    #!/bin/sh
    shift 6
    case "$1" in
      rev-parse) printf 'true\n' ;;
      config) exit 1 ;;
      status) printf '# branch.oid aaaaaaaa\000# branch.head main\000' ;;
      diff)
        printf '%s\n' "$$" > child-pid
        exec 1>&-
        kill -STOP "$$"
        ;;
      *) exit 2 ;;
    esac
  SH
  File.chmod(0o700, mock)

  original_path = ENV.fetch("PATH")
  begin
    ENV["PATH"] = [workspace, original_path].join(File::PATH_SEPARATOR)
    began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    begin
      Timeout.timeout(TnextProjectGit::COMMAND_SECONDS + 3) do
        TnextProjectGit.new("path" => workspace).diff("staged")
      end
      raise "Git diff returned before the stopped child exited"
    rescue TnextProjectGit::Error => error
      raise unless error.message == "Git command timed out"
    end
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - began
    pid = Integer(File.read(File.join(workspace, "child-pid")))
    begin
      Process.kill(0, pid)
      raise "Stopped Git child #{pid} was not reaped"
    rescue Errno::ESRCH
      puts "Git child #{pid} closed stdout and was reaped after the deadline (#{elapsed.round(3)} s)"
    end
  ensure
    ENV["PATH"] = original_path
  end
end
