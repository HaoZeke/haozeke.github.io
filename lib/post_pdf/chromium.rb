# frozen_string_literal: true

require "fileutils"
require "open3"
require "rbconfig"
require "securerandom"
require "tmpdir"

module PostPdf
  # Thin wrapper around headless Chromium for HTML → PDF.
  class Chromium
    class Error < StandardError; end

    DEFAULT_VIRTUAL_TIME_MS = 20_000
    MAX_VIRTUAL_TIME_MS = 300_000
    DEFAULT_TIMEOUT_S = 120
    MAX_STDERR_CHARS = 1000
    KILL_GRACE_S = 2.0

    CANDIDATES = %w[
      chromium
      chromium-browser
      google-chrome
      google-chrome-stable
      chrome
    ].freeze

    def initialize(binary: nil, timeout: nil)
      @binary = binary || self.class.find_binary
      @timeout = timeout
    end

    def available?
      !@binary.nil? && File.file?(@binary) && File.executable?(@binary)
    end

    def self.find_binary
      CANDIDATES.each do |name|
        path = capture_which(name)
        return path if path && !path.empty? && File.file?(path) && File.executable?(path)
      end
      nil
    end

    def self.capture_which(name)
      out, status = Open3.capture2("which", name)
      return nil unless status.success?

      out.strip
    rescue Errno::ENOENT
      nil
    end

    def self.parse_positive_int(raw, default:, max: nil)
      s = raw.to_s.strip
      return default unless s.match?(/\A\d+\z/)

      val = s.to_i
      return default unless val.positive?
      return [val, max].min if max

      val
    end

    # Percent-encode a local path as a valid file:// URI preserving "/".
    def self.file_uri(path)
      abs = File.expand_path(path)
      encoded = abs.split("/", -1).map do |seg|
        seg.b.gsub(/[^A-Za-z0-9._~-]/) { |ch| format("%%%02X", ch.ord) }
           .force_encoding(Encoding::UTF_8)
      end.join("/")
      "file://#{encoded}"
    end

    def print(html_path, pdf_path)
      raise Error, "chromium not available" unless available?

      abs_html = File.expand_path(html_path)
      abs_pdf = File.expand_path(pdf_path)
      pdf_dir = File.dirname(abs_pdf)
      FileUtils.mkdir_p(pdf_dir)

      uri = self.class.file_uri(abs_html)
      # virtual-time-budget: allow async MathJax + remote images to settle
      budget = self.class.parse_positive_int(
        ENV["POST_PDF_VIRTUAL_TIME_MS"],
        default: DEFAULT_VIRTUAL_TIME_MS,
        max: MAX_VIRTUAL_TIME_MS
      )
      timeout_s = resolve_timeout
      tmp_pdf = File.join(pdf_dir, ".#{File.basename(abs_pdf)}.tmp.#{Process.pid}.#{SecureRandom.hex(6)}")

      Dir.mktmpdir("post-pdf-chrome-") do |profile_dir|
        cmd = [
          @binary,
          "--headless=new",
          "--disable-gpu",
          "--disable-dev-shm-usage",
          "--user-data-dir=#{profile_dir}",
          "--no-pdf-header-footer",
          "--disable-extensions",
          "--no-first-run",
          "--hide-scrollbars",
          "--run-all-compositor-stages-before-draw",
          "--virtual-time-budget=#{budget}",
          "--allow-file-access-from-files",
          "--print-to-pdf=#{tmp_pdf}",
          uri
        ]
        cmd.insert(1, "--no-sandbox") if needs_no_sandbox?

        stderr, status = run_with_timeout(cmd, timeout_s)
        unless status.success?
          raise Error, "chromium failed (#{format_status(status)}): #{truncate_stderr(stderr)}"
        end
        unless valid_pdf?(tmp_pdf)
          raise Error, "PDF not written or invalid header: #{abs_pdf}"
        end

        File.rename(tmp_pdf, abs_pdf)
      end

      abs_pdf
    ensure
      FileUtils.rm_f(tmp_pdf) if tmp_pdf && File.exist?(tmp_pdf)
    end

    private

    def needs_no_sandbox?
      Process.uid.zero? || !ENV["CI"].to_s.strip.empty?
    end

    def resolve_timeout
      if @timeout
        val = @timeout.to_f
        return val if val.positive?
      end
      self.class.parse_positive_int(ENV["POST_PDF_TIMEOUT_S"], default: DEFAULT_TIMEOUT_S)
    end

    def valid_pdf?(path)
      File.file?(path) && File.size(path) >= 5 && File.binread(path, 5) == "%PDF-"
    end

    def format_status(status)
      if status.exitstatus
        "exit #{status.exitstatus}"
      elsif status.termsig
        "signal #{status.termsig}"
      else
        "status #{status.to_i}"
      end
    end

    def truncate_stderr(stderr)
      text = stderr.to_s.strip
      return text if text.length <= MAX_STDERR_CHARS

      "#{text[0, MAX_STDERR_CHARS]}... (truncated)"
    end

    def run_with_timeout(cmd, timeout_s)
      r_err, w_err = IO.pipe
      pid = Process.spawn(
        *cmd,
        in: File::NULL,
        out: File::NULL,
        err: w_err,
        pgroup: true
      )
      w_err.close

      stderr = +""
      reader = Thread.new do
        loop do
          stderr << r_err.readpartial(8192)
        end
      rescue EOFError, IOError
        nil
      end

      status = wait_process(pid, timeout_s)
      reader.join(2)
      [stderr.force_encoding(Encoding::UTF_8).scrub, status]
    ensure
      w_err.close if w_err && !w_err.closed?
      r_err.close if r_err && !r_err.closed?
      reader&.join(1)
    end

    def wait_process(pid, timeout_s)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout_s
      loop do
        res = Process.waitpid2(pid, Process::WNOHANG)
        return res[1] if res

        remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        if remaining <= 0
          kill_process_group(pid)
          reap_quietly(pid)
          raise Error, "chromium timed out after #{timeout_s}s"
        end
        sleep([0.05, remaining].min)
      end
    end

    def kill_process_group(pid)
      Process.kill("TERM", -pid)
      grace_deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + KILL_GRACE_S
      loop do
        return if Process.waitpid2(pid, Process::WNOHANG)
        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= grace_deadline

        sleep(0.05)
      end
      Process.kill("KILL", -pid)
    rescue Errno::ESRCH, Errno::EPERM, Errno::ECHILD
      nil
    end

    def reap_quietly(pid)
      Process.waitpid2(pid)
    rescue Errno::ECHILD
      nil
    end
  end
end
