# frozen_string_literal: true

require "fiddle/import"

module TestProcessSession
  class Unavailable < StandardError; end

  module Darwin
    extend Fiddle::Importer

    dlload Fiddle::Handle::DEFAULT
    extern "int proc_listallpids(void *, int)"
    extern "int proc_pidinfo(int, int, uint64_t, void *, int)"
    extern "int proc_signal_with_audittoken(void *, int)"

    UNIQUE_IDENTIFIER_INFO = 17
    IDENTIFIER_SIZE = 56
    PID_VERSION_OFFSET = 32

    module_function

    def pids
      capacity = proc_listallpids(nil, 0) + 64
      4.times do
        buffer = "\0" * (capacity * Fiddle::SIZEOF_INT)
        count = proc_listallpids(buffer, buffer.bytesize)
        raise "cannot list test session processes" if count <= 0

        return buffer.unpack("i#{count}") if count < capacity

        capacity *= 2
      end
      raise "process list grew while inspecting the test session"
    end

    def identity(pid)
      buffer = "\0" * IDENTIFIER_SIZE
      size = proc_pidinfo(pid, UNIQUE_IDENTIFIER_INFO, 0, buffer, buffer.bytesize)
      return buffer.unpack1("L", offset: PID_VERSION_OFFSET) if size == buffer.bytesize
      return if Fiddle.last_error == Errno::ESRCH::Errno

      raise "cannot verify process identity for PID #{pid}"
    end

    def signal(pid, version, name)
      token = [0, 0, 0, 0, 0, pid, 0, version].pack("L8")
      result = proc_signal_with_audittoken(token, Signal.list.fetch(name))
      raise SystemCallError.new("signal to owned test process #{pid}", result) unless result.zero? || result == Errno::ESRCH::Errno
    end
  end

  module_function

  def verify!
    pid = Process.pid
    version = Darwin.identity(pid)
    raise Unavailable, "cannot validate macOS test process identity" unless version && Darwin.pids.include?(pid)
  rescue RuntimeError, SystemCallError => error
    raise Unavailable, "macOS process identity checks are unavailable (#{error.message})"
  end

  def leader_running?(pid)
    !Darwin.identity(pid).nil?
  end

  def members(session)
    Darwin.pids.filter_map do |pid|
      next unless pid.positive? && pid != session && in_session?(pid, session)

      version = Darwin.identity(pid)
      [pid, version] if version && in_session?(pid, session) && Darwin.identity(pid) == version
    end
  end

  def in_session?(pid, session)
    Process.getsid(pid) == session
  rescue Errno::ESRCH
    false
  end

  def signal_members(session, name)
    members(session).each { |pid, version| Darwin.signal(pid, version, name) }
  end
end
