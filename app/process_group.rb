# frozen_string_literal: true

module TnextProcessGroup
  class TerminationError < IOError; end

  def self.windows?
    File::ALT_SEPARATOR == "\\"
  end

  def self.windows_ruby?
    RUBY_ENGINE == "ruby" && windows?
  end

  def self.spawn(command, output, errors, directory = nil, input = File::NULL)
    if windows_ruby?
      options = { in: input, out: output, err: errors, new_pgroup: true }
      options[:chdir] = directory if directory
      Process.spawn(*command, options)
    elsif directory
      Process.spawn(*command, chdir: directory, in: input, out: output, err: errors, pgroup: true)
    else
      Process.spawn(*command, in: input, out: output, err: errors, pgroup: true)
    end
  rescue ArgumentError => error
    raise IOError, error.message
  end

  def self.wait_on_windows(pid)
    waiter = Process.detach(pid)
    until waiter.join(0.05)
      next unless yield

      terminate_on_windows(pid)
      break
    end
    waiter.value
  end

  def self.terminate_on_windows(pid)
    taskkill = File.join(ENV["SystemRoot"] || "C:/Windows", "System32", "taskkill.exe")
    killer = Process.spawn(taskkill, "/PID", pid.to_s, "/T", "/F", out: File::NULL)
    return if Process.waitpid2(killer)[1].success?

    # The child can exit between the last check and taskkill.
    Process.kill(0, pid)
    raise TerminationError, "Could not stop the Windows process tree. Check the worker log."
  rescue Errno::ESRCH
    nil
  rescue SystemCallError
    raise TerminationError, "Could not stop the Windows process tree. Check the worker log."
  end
end
