# frozen_string_literal: true

require_relative "test_helper"

class TestMathJax < Minitest::Test
  def test_its_files_are_those_of_the_site
    tags = PostPdf::MathJax.head_tags
    packages = PostPdf::Chromium.file_uri(File.join(ROOT, "node_modules"))
    assert_includes tags, %(<script src="#{packages}/mathjax/tex-svg.js" async></script>)
    assert_includes tags, %("fontPath":"#{packages}/@mathjax/%%FONT%%-font")
    refute_match(/https?:/, tags)
  end

  def test_a_single_dollar_starts_a_formula_only_when_the_text_has_one
    assert_includes PostPdf::MathJax.head_tags, '"inlineMath":[["\\\\(","\\\\)"]]'
    assert_includes PostPdf::MathJax.head_tags(inline_dollar: true), '"inlineMath":[["\\\\(","\\\\)"],["$","$"]]'
  end

  # The letters of \mathfrak are in a part of the font that MathJax loads only for them.
  def test_a_printed_formula_is_drawn_and_named_with_its_tex
    printer = PostPdf::Chromium.new
    skip "Chromium is not installed" unless printer.available?

    # Ubuntu's Chromium is a snap and has a /tmp of its own, so the page lies where the export has its pages.
    work = File.join(ROOT, ".tmp")
    FileUtils.mkdir_p(work)
    Dir.mktmpdir("mathjax-", work) do |dir|
      page = File.join(dir, "page.html")
      File.write(page, <<~HTML)
        <!DOCTYPE html>
        <html lang="en">
        <head><meta charset="utf-8"><title>Post</title>#{PostPdf::MathJax.head_tags}</head>
        <body><p>Let \\(\\alpha + \\mathfrak{g}\\) be given.</p></body>
        </html>
      HTML
      pdf = File.binread(printer.print(page, File.join(dir, "page.pdf")))
      assert_includes pdf, '/Alt (\\\\alpha + \\\\mathfrak{g})'
    end
  end
end
