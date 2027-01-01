# frozen_string_literal: true

# Load with RUBYOPT only in the disposable host. Delay one queue pass after
# startup so the client can send a request while that phase is in progress.
TracePoint.new(:end) do |event|
  next unless event.self.name == "TnextHost"

  event.disable
  TnextHost.singleton_class.prepend(Module.new do
    def check_queues(*args)
      if File.exist?("delay")
        File.rename("delay", "waiting")
        sleep 0.2
      end
      super
    end
  end)
end.enable

at_exit { File.write("profiler-loaded", defined?(TnextServerProfiler) ? "yes" : "no") }
