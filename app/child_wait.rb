# frozen_string_literal: true

if RUBY_ENGINE == "spinel"
  # Spinel's Process.waitpid2 does not accept WNOHANG.
  module TnextNativeChildWait
    ffi_source <<~C
      #include <errno.h>
      #include <sys/wait.h>

      int tnext_poll_child(int pid) {
        int status;
        pid_t collected;
        do {
          collected = waitpid((pid_t)pid, &status, WNOHANG);
        } while (collected < 0 && errno == EINTR);
        if (collected < 0) return errno == ECHILD ? -1 : -2;
        if (collected == 0) return 0;
        return WIFEXITED(status) && WEXITSTATUS(status) == 0 ? 1 : 2;
      }
    C
    ffi_func :tnext_poll_child, [:int], :int
  end
end

module TnextChildWait
  # Return nil while the child runs. A boolean means we collected its exit status.
  def self.poll(pid)
    if RUBY_ENGINE == "spinel"
      result = TnextNativeChildWait.tnext_poll_child(pid)
      raise Errno::ECHILD if result == -1
      raise IOError if result < 0
      return nil if result == 0

      result == 1
    else
      entry = Process.waitpid2(pid, Process::WNOHANG)
      entry && entry[1].success?
    end
  end
end
