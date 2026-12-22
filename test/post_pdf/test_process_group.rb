# frozen_string_literal: true

require_relative "test_helper"
require "process_group"

class TestProcessGroup < Minitest::Test
  def test_a_child_that_ignores_term_ends_with_its_command
    Dir.mktmpdir("process-group") do |dir|
      ready = File.join(dir, "child")
      child = %q(trap "" TERM; echo $$ > "$1.part"; mv "$1.part" "$1"; while :; do sleep 0.1; done)
      pid = Process.spawn("sh", "-c", %q(sh -c "$2" sh "$1" & wait), "sh", ready, child, pgroup: true)
      wait_until { File.file?(ready) }
      child_pid = Integer(File.read(ready))
      assert running?(child_pid)
      ProcessGroup.stop(pid)
      wait_until { !running?(child_pid) }
      refute running?(pid)
    end
  end

  private

  def wait_until
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    until yield
      flunk "nothing happened in 5 seconds" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      sleep 0.01
    end
  end

  # A process that ended but that nobody waited for is still listed, as a zombie.
  def running?(pid)
    File.read("/proc/#{pid}/stat")[/\) (\S)/, 1] != "Z"
  rescue Errno::ENOENT, Errno::ESRCH
    false
  end
end
