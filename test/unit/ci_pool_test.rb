# frozen_string_literal: true

require "rbconfig"
require "tmpdir"
require_relative "../support/assertions"
require_relative "../runners/ci_pool"

include Assertions

equal(1, CiPool.workers("1"))
equal(8, CiPool.workers("8"))
["", "0", "-1", "2.5", "4x", " 2"].each do |value|
  begin
    CiPool.workers(value)
    raise "Accepted invalid worker count #{value.inspect}"
  rescue ArgumentError
    # Expected.
  end
end

Dir.mktmpdir("ci-pool-") do |root|
  stamp = Time.utc(2026, 12, 29)
  first, second = 2.times.map { CiPool.evidence_directory(File.join(root, "ci"), "a" * 40, stamp) }
  File.write(File.join(first, "ci.txt"), "first")
  File.write(File.join(second, "ci.txt"), "second")
  equal("first", File.read(File.join(first, "ci.txt")))
  equal("elapsed: 299.999 s (target < 300 s met)", CiPool.elapsed_report(299_999))
  equal("elapsed: 300.000 s (target < 300 s missed)", CiPool.elapsed_report(300_000))

  # Both single-slot jobs must start before either can finish. A job that
  # needs both slots must wait even when one of the earlier jobs fails.
  command = <<~'SCRIPT'
    require "timeout"
    dir, name = ARGV
    File.write(File.join(dir, name), "")
    if name == "both"
      abort "Over capacity" unless Dir.glob(File.join(dir, "*.done")).length == 2
    else
      Timeout.timeout(10) do
        sleep 0.01 until %w[first second].all? { |n| File.exist?(File.join(dir, n)) }
      end
      File.write(File.join(dir, "#{name}.done"), "")
    end
    puts name
    exit 7 if name == "first"
  SCRIPT
  jobs = %w[first both second].map do |name|
    CiPool::Job.new(name: name, command: [RbConfig.ruby, "-e", command, root, name],
                    slots: name == "both" ? 2 : 1)
  end
  exits = {}
  results = CiPool.run(jobs, 2, root, chdir: root, unsetenv_others: true) do |name, status, log|
    equal(name, File.read(log).strip)
    exits[name] = status.exitstatus
  end
  equal(results, exits)
  equal([["first", 7], ["both", 0], ["second", 0]], results.to_a)
  jobs.each { |job| equal(job.name, File.read(File.join(root, "#{job.name}.log")).strip) }

  serial = [CiPool::Job.new(name: "signal", command: [RbConfig.ruby, "-e", 'Process.kill("TERM", Process.pid)']),
            CiPool::Job.new(name: "next", command: [RbConfig.ruby, "-e", "exit 0"])]
  equal({"signal" => 1, "next" => 0}, CiPool.run(serial, 1, root))
end
puts "PASS worker limit, independent logs, failure and signal handling"
