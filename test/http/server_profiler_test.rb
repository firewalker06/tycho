# frozen_string_literal: true

require_relative "../support/profile_host"
require_relative "../support/assertions"

class ServerProfilerTest
  include Assertions

  def run
    [nil, "0", "10"].each do |seconds|
      Dir.mktmpdir do |root|
        ProfileHost.open(root, RbConfig.ruby) do |host|
          host.env["TYCHO_PROFILE_SECONDS"] = seconds if seconds
          host.env["RUBYOPT"] = "-r#{File.expand_path('../fixtures/profile_delay.rb', __dir__)}"
          host.start
          live = host.connect_live
          first = host.live_update(live)
          10.times do
            host.api("/", html: true)
            host.api("/agents")
          end
          if seconds == "10"
            check_capture(host, live, first)
          else
            host.stop("INT")
            equal("no", (host.root / "profiler-loaded").read)
            equal([], profiles(host))
          end
          live.close
        end
      end
    end
    check_early_stop
  end

  def check_early_stop
    Dir.mktmpdir do |root|
      ProfileHost.open(root, RbConfig.ruby) do |host|
        host.env["TYCHO_PROFILE_SECONDS"] = "300"
        host.start
        host.api("/agents")
        host.stop("INT")
        stop = JSON.parse(profiles(host).fetch(0).read.lines.last)
        equal("stop", stop["event"])
        equal("exit", stop["reason"])
      end
    end
  end

  def profiles(host)
    host.state.glob("server-profile-*.jsonl")
  end

  def check_capture(host, live, first)
    file = profiles(host).fetch(0)
    equal(0o600, file.stat.mode & 0o777)
    (host.root / "delay").write("")
    host.wait_for("delayed queue check") { (host.root / "waiting").exist? }
    host.api("/agents?private=#{host.token}")
    parent = host.create("Private prompt", start: true)
    key = parent.fetch("key")
    host.terminal(key)
    child = host.create("Private child", parent_agent_key: key, start: true)
    host.terminal(child.fetch("key"))
    host.terminal(key, 2)
    assert(host.live_update(live) != first)
    host.wait_for("capture timeout", timeout: 15) { file.read.include?('"event":"stop"') }
    output = file.read
    host.api("/agents")
    host.api("/agents/#{key}")
    equal(output, file.read)
    [host.token, "Private prompt", "Private child", key, host.root.to_s, "Fixture result"].each do |secret|
      assert(!output.include?(secret))
    end
    events = output.lines.map { |line| JSON.parse(line) }
    equal("timeout", events.last.fetch("reason"))
    phases = events.select { |event| event["event"] == "phase" }
    %w[queue push peers wait refresh http].each { |phase| assert(phases.any? { |event| event["phase"] == phase }) }
    slow = phases.find { |event| event["phase"] == "queue" && event["end_ms"] - event["start_ms"] >= 190 }
    assert(slow, "Expected the injected delay")
    same_loop = events.select { |event| event["loop"] == slow["loop"] }
    assert(same_loop.any? { |event| event["route"] == "agents" && event["start_ms"] >= slow["end_ms"] })
    assert(same_loop.any? { |event| event["event"] == "sample" && event["phase"] == "queue" &&
      event.fetch("sites").any? { |site| site.start_with?("server.rb:") } })
  end
end

ServerProfilerTest.new.run
