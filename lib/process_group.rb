# frozen_string_literal: true

# Ends a command that was started with `pgroup: true`, and everything it started.
module ProcessGroup
  GRACE_S = 2.0

  module_function

  def stop(pid)
    signal("TERM", pid)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + GRACE_S
    until Process.waitpid(pid, Process::WNOHANG)
      break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep(0.05)
    end
    # A child that ignores TERM outlives the command itself.
    signal("KILL", pid)
    Process.waitpid(pid)
  rescue Errno::ECHILD
    nil
  end

  def signal(name, pid)
    Process.kill(name, -pid)
  rescue Errno::ESRCH, Errno::EPERM
    nil
  end
end
