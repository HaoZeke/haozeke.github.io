# frozen_string_literal: true

require_relative "test_helper"

class TestMarkdown < Minitest::Test
  def setup
    @root = Dir.mktmpdir("postpdf-md")
    @img_dir = File.join(@root, "static/ox-hugo")
    FileUtils.mkdir_p(@img_dir)
    # minimal valid PNG (1x1)
    png = ["89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c489" \
           "0000000a49444154789c63000100000500010d0a2db40000000049454e44ae426082"].pack("H*")
    @img = File.join(@img_dir, "sample.png")
    File.write(@img, png, mode: "wb")
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_expands_hugo_figure_to_img
    text = <<~MD
      Hello

      {{< figure src="/ox-hugo/sample.png" caption="<span class=\\"figure-number\\">Figure 1: </span>A plot" >}}

      More **bold**.
    MD
    html = PostPdf::Markdown.to_html(text, root: @root)
    refute_includes html, "{{<"
    assert_includes html, "<figure"
    assert_includes html, "sample.png"
    assert_includes html, "file://"
    assert_includes html, "Figure 1:"
    assert_includes html, "<strong>bold</strong>"
  end

  def test_exported_footnotes_preserve_prose_and_links
    md = <<~'MD'
      A dimension[^fn:1] and a standard[^fn:spec]. Again[^fn:1].

      [^fn:1]: Two should suffice. Getting [down to two
          dimensions](https://example.org/two/) has kept me occupied.
      [^fn:spec]: I use the numbering in
          [J3](https://example.org/j3/) throughout.
    MD
    html = PostPdf::Markdown.to_html(md)
    refute_includes html, "[^fn:"
    assert_equal 3, html.scan(/class="footnote"/).size
    assert_includes html, "Two should suffice."
    assert_includes html, 'href="https://example.org/two/"'
    assert_includes html, 'href="https://example.org/j3/"'
    assert_match(/href="#fnref[^"]+"/, html)
    assert_empty html.scan(/href="#([^"]+)"/).flatten - html.scan(/\bid="([^"]+)"/).flatten
  end

  def test_markers_in_code_are_literal
    md = <<~'MD'
      This is `[^fn:1]`.

      ```markdown
      [^fn:2]: Example
      ```
    MD
    html = PostPdf::Markdown.to_html(md)
    assert_includes html, "<code>[^fn:1]</code>"
    assert_includes html, "[^fn:2]: Example"
    refute_includes html, "org-fn-"
  end

  def test_reference_entries_use_markdown_but_keep_their_targets
    md = <<~'MD'
      [See the article](#ref-f90).

      <div id="refs" class="references csl-bib-body hanging-indent">

      <div id="ref-f90" class="csl-entry">

      Decyk. *ACM SIGPLAN Fortran Forum* 27. <https://doi.org/10.1145/1408643.1408644>.

      </div>

      </div>
    MD
    html = PostPdf::Markdown.to_html(md)
    assert_includes html, 'id="ref-f90"'
    assert_includes html, 'href="#ref-f90"'
    assert_includes html, '<em>ACM SIGPLAN Fortran Forum</em>'
    assert_includes html, 'href="https://doi.org/10.1145/1408643.1408644"'
  end

  def test_inline_code_in_figure_caption
    html = PostPdf::Markdown.to_html('{{< figure src="/demo.svg" caption="Calling `m.compute_area(c)`." >}}')
    assert_includes html, '<figcaption>Calling <code>m.compute_area(c)</code>.</figcaption>'
    assert_includes html, 'alt="Calling m.compute_area(c)."'
  end

  def test_scrubs_unknown_shortcodes
    text = "Before {{< foo bar >}} after"
    html = PostPdf::Markdown.to_html(text, root: @root)
    refute_includes html, "{{<"
    assert_includes html, "Before"
    assert_includes html, "after"
  end

  def test_markdown_image_resolved
    text = "![alt text](/ox-hugo/sample.png)"
    html = PostPdf::Markdown.to_html(text, root: @root)
    assert_includes html, "file://"
    assert_includes html, "sample.png"
  end

  def test_tex_rows_survive_the_markdown_and_html_readers
    md = <<~'MARKDOWN'
      \begin{align\*}
      y\_i &\sim \mathrm{Normal}(\mu,1) \\\\
      \mu &= a\\,x\_i
      \end{align\*}
    MARKDOWN
    html = PostPdf::Markdown.to_html(md)
    assert PostPdf::MathJax.needed?(html)
    assert_includes html, 'y_i &amp;\sim'
    assert_includes html, '\begin{align*}'
    assert_includes html, '\end{align*}'
    assert_includes html, "\\\\\n"
    assert_includes html, 'a\,x_i'
    refute_includes html, "<em>"
    assert_equal 1, html.scan("<p>").length
  end

  def test_math_delimiters_and_literal_less_than
    md = <<~'MARKDOWN'
      \\(p < 0.5\\), \(p > 0\) and \\[a\_i+b\_i\\]
    MARKDOWN
    html = PostPdf::Markdown.to_html(md)
    assert_includes html, '\(p &lt; 0.5\)'
    assert_includes html, '\(p &gt; 0\)'
    assert_includes html, '\[a_i+b_i\]'
  end

  def test_normalize_tex_unescapes_caret_braces_and_bar
    md = <<~'MARKDOWN'
      \\[x\^2 \in \\{a, b\\} \\| y\\]
    MARKDOWN
    html = PostPdf::Markdown.to_html(md)
    assert_includes html, '\[x^2 \in \{a, b\} \| y\]'
  end

  def test_code_in_a_tex_tutorial_is_literal
    md = <<~'MARKDOWN'
      Use `\(a\_i\)` in the paragraph.

      ```tex
      \begin{align\*}
      y\_i &= 1 \\\\
      \end{align\*}
      ```
    MARKDOWN
    html = PostPdf::Markdown.to_html(md)
    assert_includes html, '<code>\(a\_i\)</code>'
    assert_includes html, '\begin{align\*}'
    assert_includes html, 'y\_i &amp;= 1'
  end

  def test_missing_asset_falls_back_to_site_url
    text = '{{< figure src="/ox-hugo/missing.png" >}}'
    html = PostPdf::Markdown.to_html(text, root: @root, base_url: "https://rgoswami.me")
    assert_includes html, "https://rgoswami.me/ox-hugo/missing.png"
  end

  def test_bundle_relative_figure_resolves_beside_index
    bundle = File.join(@root, "content/snippets/rm2-ss")
    img_dir = File.join(bundle, "images/reMarkable_Screen_Sharing")
    FileUtils.mkdir_p(img_dir)
    dest = File.join(img_dir, "shot.png")
    FileUtils.cp(@img, dest)

    text = '{{< figure src="images/reMarkable_Screen_Sharing/shot.png" caption="Figure 1: shot" >}}'
    html = PostPdf::Markdown.to_html(text, root: @root, page_dir: bundle)
    refute_includes html, "https://rgoswami.me/images/"
    assert_includes html, "file://"
    assert_includes html, "shot.png"
    assert html.include?(File.expand_path(dest))
  end

  def test_content_org_images_are_candidates
    org = File.join(@root, "content-org/images/reMarkable_Screen_Sharing")
    FileUtils.mkdir_p(org)
    dest = File.join(org, "shot.png")
    FileUtils.cp(@img, dest)

    text = "![alt](images/reMarkable_Screen_Sharing/shot.png)"
    html = PostPdf::Markdown.to_html(text, root: @root)
    assert_includes html, "file://"
    assert html.include?(File.expand_path(dest))
  end
end
