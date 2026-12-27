# frozen_string_literal: true

require_relative "test_helper"

class TestChromium < Minitest::Test
  def setup
    @dir = Dir.mktmpdir("postpdf-chromium")
    @html = File.join(@dir, "page.html")
    File.write(@html, "<!DOCTYPE html><html><body>hi</body></html>")
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def write_stub(name, script)
    path = File.join(@dir, name)
    File.write(path, script)
    File.chmod(0o755, path)
    path
  end

  def test_explicit_browser_takes_precedence_and_must_exist
    path = write_stub("test browser", "#!/bin/sh\nexit 0\n")
    assert_equal path, PostPdf::Chromium.find_binary(browser: path)
    [@dir, @html, "missing", File.join(@dir, "missing")].each do |invalid|
      assert_raises(PostPdf::Chromium::Error) { PostPdf::Chromium.find_binary(browser: invalid) }
    end
  end

  def test_available_requires_executable_regular_file
    refute PostPdf::Chromium.new(binary: @dir).available?

    non_exec = File.join(@dir, "not-exec")
    File.write(non_exec, "#!/bin/sh\nexit 0\n")
    File.chmod(0o644, non_exec)
    refute PostPdf::Chromium.new(binary: non_exec).available?

    stub = write_stub("ok.sh", "#!/bin/sh\nexit 0\n")
    assert PostPdf::Chromium.new(binary: stub).available?
  end

  def test_parse_positive_int_validates_and_clamps
    assert_equal 15_000, PostPdf::Chromium.parse_positive_int("15000", default: 20_000, max: 300_000)
    assert_equal 20_000, PostPdf::Chromium.parse_positive_int("abc", default: 20_000, max: 300_000)
    assert_equal 20_000, PostPdf::Chromium.parse_positive_int("-5", default: 20_000, max: 300_000)
    assert_equal 20_000, PostPdf::Chromium.parse_positive_int("0", default: 20_000, max: 300_000)
    assert_equal 20_000, PostPdf::Chromium.parse_positive_int("1000 --evil", default: 20_000, max: 300_000)
    assert_equal 300_000, PostPdf::Chromium.parse_positive_int("999999999", default: 20_000, max: 300_000)
  end

  def test_file_uri_percent_encodes_special_chars_and_utf8
    uri = PostPdf::Chromium.file_uri("/tmp/my post/a#b?c%20d/café.html")
    assert_equal "file:///tmp/my%20post/a%23b%3Fc%2520d/caf%C3%A9.html", uri
  end

  def test_print_writes_atomically_and_verifies_pdf_header
    stub = write_stub("ok-pdf.sh", <<~'SH')
      #!/bin/sh
      for arg in "$@"; do
        case "$arg" in
          --print-to-pdf=*)
            out="${arg#--print-to-pdf=}"
            printf '%s' '%PDF-1.4 stub' > "$out"
            ;;
        esac
      done
      exit 0
    SH

    pdf = File.join(@dir, "out/sample.pdf")
    printer = PostPdf::Chromium.new(binary: stub, timeout: 5)
    assert_equal File.expand_path(pdf), printer.print(@html, pdf)
    assert_equal "%PDF-1.4 stub", File.binread(pdf)
    assert_empty Dir.glob(File.join(@dir, "out/.*.tmp.*"))
  end

  def test_print_rejects_invalid_pdf_header_and_cleans_temp_file
    stub = write_stub("bad-pdf.sh", <<~'SH')
      #!/bin/sh
      for arg in "$@"; do
        case "$arg" in
          --print-to-pdf=*)
            out="${arg#--print-to-pdf=}"
            printf '%s' 'NOT A PDF' > "$out"
            ;;
        esac
      done
      exit 0
    SH

    pdf = File.join(@dir, "out/bad.pdf")
    printer = PostPdf::Chromium.new(binary: stub, timeout: 5)
    err = assert_raises(PostPdf::Chromium::Error) { printer.print(@html, pdf) }
    assert_match(/invalid header/, err.message)
    refute File.exist?(pdf)
    assert_empty Dir.glob(File.join(@dir, "out/.*.tmp.*"))
  end

  def test_missing_pdf_reports_the_browser_diagnostic_even_on_exit_zero
    stub = write_stub("no-output.sh", "#!/bin/sh\necho 'cannot write file' >&2\nexit 0\n")
    printer = PostPdf::Chromium.new(binary: stub, timeout: 5)
    pdf = File.join(@dir, "out/missing.pdf")
    err = assert_raises(PostPdf::Chromium::Error) { printer.print(@html, pdf) }
    assert_includes err.message, "cannot write file"
    refute File.exist?(pdf)
  end

  def test_print_truncates_large_stderr_on_failure
    stub = write_stub("fail.sh", <<~'SH')
      #!/bin/sh
      i=0
      while [ "$i" -lt 200 ]; do
        printf '0123456789' >&2
        i=$((i + 1))
      done
      exit 2
    SH

    pdf = File.join(@dir, "out/fail.pdf")
    printer = PostPdf::Chromium.new(binary: stub, timeout: 5)
    err = assert_raises(PostPdf::Chromium::Error) { printer.print(@html, pdf) }
    assert_includes err.message, "exit 2"
    assert_includes err.message, "... (truncated)"
    assert err.message.length < 1200
  end

  def test_print_enforces_timeout_and_kills_process_group
    stub = write_stub("slow.sh", <<~'SH')
      #!/bin/sh
      exec sleep 10
    SH

    pdf = File.join(@dir, "out/slow.pdf")
    printer = PostPdf::Chromium.new(binary: stub, timeout: 0.3)
    err = assert_raises(PostPdf::Chromium::Error) { printer.print(@html, pdf) }
    assert_match(/timed out/, err.message)
    # Nothing is left to wait for, so the browser is gone.
    assert_raises(Errno::ECHILD) { Process.wait(-1, Process::WNOHANG) }
    refute File.exist?(pdf)
  end
end
