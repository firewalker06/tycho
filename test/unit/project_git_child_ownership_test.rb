# frozen_string_literal: true

require_relative "../../app/project_git"

class GitChildDouble
  PID = 1234
  Status = Struct.new(:success?)

  attr_reader :calls

  def initialize(times, polls)
    @times, @polls = times, polls
    @calls = []
    @owned = false
  end

  def clock_gettime(*)
    @times.shift || raise("Unexpected clock read")
  end

  def spawn(*)
    @owned = true
    @calls << :spawn
    PID
  end

  def waitpid2(pid, flags)
    raise "Unexpected child poll" unless @owned && pid == PID && flags == Process::WNOHANG && !@polls.empty?

    @calls << :poll
    status = @polls.shift
    return nil if status.nil?

    @owned = false
    raise Errno::ECHILD if status == :missing

    [PID, Status.new(status)]
  end

  def kill(signal, pid)
    raise "Attempted to signal a PID after collection" unless @owned && signal == "KILL" && pid == PID

    @calls << :kill
  end

  def waitpid(pid)
    raise "Unexpected child collection" unless @owned && pid == PID && @calls.last == :kill

    @owned = false
    @calls << :wait
  end

  def detach(*)
    raise "Detached waiter took ownership of the test child"
  end
end

# Each process operation is simulated. The test never starts or signals a process.
doubles = Module.new do
  %i[clock_gettime spawn waitpid2 kill waitpid detach].each do |name|
    define_method(name) { |*args| $git_child_double.public_send(name, *args) }
  end
end
Process.singleton_class.prepend(doubles)

def exercise(times, polls, expected, calls)
  $git_child_double = GitChildDouble.new(times, polls)
  git = TnextProjectGit.allocate
  git.instance_variable_set(:@deadline, 4.0)
  git.instance_variable_set(:@environment, {})
  git.instance_variable_set(:@root, Dir.pwd)
  git.define_singleton_method(:sleep) { |_| }
  actual = begin
    git.send(:run, 16, "status")
  rescue TnextProjectGit::Error => error
    error.message
  end
  raise "Unexpected result #{actual.inspect}" unless actual == expected
  raise "Unexpected child operations #{$git_child_double.calls.inspect}" unless $git_child_double.calls == calls
end

exercise([3.95, 3.99, 4.0], [nil, true], "Git command timed out", %i[spawn poll poll])
exercise([3.95, 4.0], [nil], "Git command timed out", %i[spawn poll kill wait])
exercise([1.0, 2.0], [true], ["", false, true], %i[spawn poll])
exercise([1.0, 2.0], [false], ["", false, false], %i[spawn poll])
exercise([1.0], [:missing], "Git could not read this workspace", %i[spawn poll])
puts "Git child ownership passed at the deadline, after collection, and on normal exit"
