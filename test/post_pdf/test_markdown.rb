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

  def test_paired_plot_exports_both_local_renderings_once
    require_relative "../../lib/article_figures"
    images = File.join(@root, "content-org/images/model")
    FileUtils.mkdir_p(images)
    FileUtils.cp(@img, images)
    FileUtils.cp(@img, File.join(images, "sample-dark.png"))
    text = '{{< figure src="/ox-hugo/sample.png" class="paired-plot" alt="Energy" caption="Two distances" >}}'
    page = File.join(@root, "content/posts/model.md")
    prepared = ArticleFigures.prepare_page(text, page, @root, {}, {})
    assert_includes prepared, "{{< paired-plot "
    assert_equal prepared, ArticleFigures.prepare_page(prepared, page, @root, {}, {})
    html = PostPdf::Markdown.to_html(prepared, root: @root)
    assert_includes html, 'class="pdf-figure paired-plot"'
    assert_includes html, 'class="for-light"'
    assert_includes html, 'class="for-dark"'
    assert_includes html, "file://#{@img_dir}/sample-dark.png"
    assert_equal 1, html.scan("Two distances").size
  end

  def test_paired_plot_requires_both_originals
    require_relative "../../lib/article_figures"
    images = File.join(@root, "content-org/images/model")
    FileUtils.mkdir_p(images)
    FileUtils.cp(@img, images)
    text = '{{< figure src="/ox-hugo/sample.png" class="paired-plot" alt="Energy" >}}'
    assert_raises(ArgumentError) do
      ArticleFigures.prepare_page(text, "model.md", @root, {}, {})
    end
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

  def test_figure_and_text_link_to_one_note
    FileUtils.cp(@img, File.join(@img_dir, "sample-dark.png"))
    md = <<~'MD'
      See the Hessian[^fn:1].

      {{< paired-plot src="/ox-hugo/sample.png" class="paired-plot" alt="Energy" caption="Energy by image.[^fn:1]" >}}

      [^fn:1]: Check the gradient and count the negative eigenvalues.
    MD
    html = PostPdf::Markdown.to_html(md, root: @root)
    refute_includes html, "[^fn:"
    assert_equal 1, html.scan("Check the gradient").size
    links = html.scan(/href="#(fn:[^"]+)"/).flatten
    assert_equal 2, links.size
    assert_equal 1, links.uniq.size
    assert_includes html, %(id="#{links.first}")
    assert_match(%r{<figcaption>Energy by image\..*?href="##{Regexp.escape(links.first)}".*?</figcaption>}m, html)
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

  def test_markdown_goes_on_in_html_blocks
    html = PostPdf::Markdown.to_html(<<~'MD')
      <div class="note-alert alert">

      <div class="alert-heading">

      **Note**

      </div>

      See [the docs](https://example.org/docs/):

      -   `one`
      -   two

      </div>

      <details>
      <summary>C test <code>(click)</code></summary>
      <div class="details">

      ```c
      #include <stdio.h>
      ```

      </div>
      </details>

      ## After the block {#after}

      <div class="caption">
        Code *1*
      </div>
    MD
    assert_includes html, "<strong>Note</strong>"
    assert_includes html, 'href="https://example.org/docs/"'
    assert_equal 2, html.scan("<li>").size
    assert_includes html, "<details open>"
    assert_includes html, "<summary>C test <code>(click)</code></summary>"
    assert_includes html, "#include &lt;stdio.h&gt;"
    assert_match(%r{</details>\s*<h2 id="after">After the block</h2>}, html)
    assert_includes html, "Code *1*"
  end

  def test_a_line_of_a_paragraph_may_start_with_a_number_or_an_address
    html = PostPdf::Markdown.to_html(<<~'MD')
      We met in
      2013. The paper is at
      <https://example.org/paper>, and the author at
      <first.author@example.org>. It has parts:
      1. One
      2. Two
    MD
    assert_equal 1, html.scan("<p>").size
    assert_includes html, "2013. The paper"
    assert_includes html, 'href="https://example.org/paper"'
    assert_includes html, 'href="mailto:first.author@example.org"'
    assert_equal 2, html.scan("<li>").size
  end

  def test_heading_ids_may_start_with_a_digit
    html = PostPdf::Markdown.to_html("## In 2022 {#2022}\n\n### 5E1 {#5e1}\n\n#### Plain #\n")
    assert_includes html, '<h2 id="2022">In 2022</h2>'
    assert_includes html, '<h3 id="5e1">5E1</h3>'
    assert_includes html, '<h4 id="plain">Plain</h4>'
  end

  def test_code_blocks_may_have_attributes
    html = PostPdf::Markdown.to_html(<<~'MD')
      ```nix { hl_lines=["4"] }
      x = 1;
      ```

      ``` bash
      ls
      ```

      ```one``` and ```two```
    MD
    assert_includes html, %(<pre><code class="language-nix">x = 1;\n</code></pre>)
    assert_includes html, %(<pre><code class="language-bash">ls\n</code></pre>)
    assert_includes html, "<p><code>one</code> and <code>two</code></p>"
  end

  def test_code_blocks_keep_the_names_of_their_files
    html = PostPdf::Markdown.to_html(<<~'MD')
      ```nix { title="nix/shell.nix", hl_lines=["4"] }
      x = 1;
      ```

      1.  Then:

          ```sh { class="wide" title="build <all>.sh" }
          make
          ```

      ````markdown
      ```nix { title="inner.nix" }
      ```
      ````

      ```sh
      echo { title="text" }
      ```
    MD
    assert_equal ["nix/shell.nix", "build &lt;all&gt;.sh"], html.scan(%r{<p class="code-title">(.*?)</p>\s*<pre>}).flatten
    assert_equal 2, html.scan("code-title").size
    assert_includes html, %(<pre><code class="language-nix">x = 1;\n</code></pre>)
    assert_includes html, %(<pre><code class="language-sh">make\n</code></pre>)
  end

  def test_paper_shows_every_tab_with_its_label
    html = PostPdf::Markdown.to_html(<<~'MD')
      {{< code-tabs group="os" label="System" >}}
      {{< tab label="Linux" key="linux" >}}

      ```bash
      apt install ninja
      ```

      {{< /tab >}}
      {{< tab key="macos" label="macOS > 14" >}}

      ```bash
      brew install ninja
      ```

      {{< /tab >}}
      {{< /code-tabs >}}

      Write `{{< tab label="x" >}}` for a tab.
    MD
    assert_equal [["Linux", "apt install ninja\n"], ["macOS &gt; 14", "brew install ninja\n"]],
                 html.scan(%r{<p class="code-title">(.*?)</p>\s*<pre><code class="language-bash">(.*?)</code></pre>}m)
    refute_match(/System|\{\{&lt; \//, html)
    assert_includes html, "<code>{{&lt; tab label=\"x\" &gt;}}</code>"
  end

  def test_a_sidenote_is_a_box_between_the_paragraphs
    html = PostPdf::Markdown.to_html(<<~'MD')
      Before.

      {{< sidenote label="An aside" open="true" >}}
      A *remark* with `code`.

      And more.
      {{< /sidenote >}}

      After.
    MD
    assert_equal '<p>Before.</p><details open class="sidenote"><summary>An aside</summary>' \
                 "<p>A <em>remark</em> with <code>code</code>.</p><p>And more.</p></details><p>After.</p>",
                 html.gsub(/>\s+</, "><").strip
  end

  def test_doubled_asterisks_are_bold_text
    html = PostPdf::Markdown.to_html("****UPDATE:**** see ****two\nlines****, `****` and\n\n****\n")
    assert_includes html, "<p><strong>UPDATE:</strong> see <strong>two\nlines</strong>, <code>****</code> and</p>"
    assert_includes html, "<hr />"
  end

  def test_a_table_has_a_row_of_dashes
    html = PostPdf::Markdown.to_html(<<~'MD')
      P(a|b) and P(b|a)

      | a | b |
      |---|---|
      | 1 | 2 |
    MD
    assert_includes html, "<p>P(a|b) and P(b|a)</p>"
    assert_equal 1, html.scan("<table>").size
    assert_includes html, "<th>a</th>"
  end

  def test_links_lead_to_the_website
    %w[posts/ghNotif.md snippets/cool-tip/index.md about.md].each do |name|
      path = File.join(@root, "content", name)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "")
    end
    html = PostPdf::Markdown.to_html(<<~'MD', root: @root, page_url: "https://rgoswami.me/posts/here/")
      [Post]({{< relref "ghNotif#setup" >}}), [snippet]({{< relref
      "cool-tip" >}}), [about]({{< ref "about" >}}), [below]({{< relref "#below" >}}), [gone]({{< relref "gone" >}}),
      [slides](/revealjs/a.html), [data](data.csv), [host](//example.org/x), [mail](mailto:a@example.org),
      [note](#note) and `{{< relref "about" >}}`.
    MD
    assert_equal %w[
      https://rgoswami.me/posts/ghnotif/#setup
      https://rgoswami.me/snippets/cool-tip/
      https://rgoswami.me/about/
      #below
      https://rgoswami.me/revealjs/a.html
      https://rgoswami.me/posts/here/data.csv
      https://example.org/x
      mailto:a@example.org
      #note
    ], html.scan(/href="([^"]*)"/).flatten
    assert_includes html, ", gone,"
    assert_includes html, '<code>{{&lt; relref "about" &gt;}}</code>'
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

  def test_embeds_become_links
    html = PostPdf::Markdown.to_html(<<~'MD', root: @root)
      {{< youtube H58LOUDPpaU >}}

      <iframe src="https://speakerdeck.com/player/ea09?a=1&amp;b=2" title="Slides, Q&amp;A" loading="lazy" allowfullscreen></iframe>

      <iframe width="560" src="//www.youtube.com/embed/EnrvU6kFp8Q?start=3" title="YouTube video player"></iframe>

      <iframe src="https://www.youtube.com/embed/videoseries?list=PL1" title="Playlist"></iframe>

      <iframe src="javascript:alert(1)" title="Script"></iframe>

      Write `{{< youtube H58LOUDPpaU >}}` for a video.
    MD
    assert_equal [
      ["https://www.youtube.com/watch?v=H58LOUDPpaU", "Video on YouTube"],
      ["https://speakerdeck.com/player/ea09?a=1&amp;b=2", "Slides, Q&amp;A"],
      ["https://www.youtube.com/watch?v=EnrvU6kFp8Q", "YouTube video player"],
      ["https://www.youtube.com/embed/videoseries?list=PL1", "Playlist"]
    ], html.scan(%r{<a href="([^"]*)">([^<]*)</a>})
    refute_match(/<iframe|javascript:/, html)
    assert_includes html, "<code>{{&lt; youtube H58LOUDPpaU &gt;}}</code>"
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

  # TeX reads two backslashes and a percent sign as a new row and a comment.
  def test_signs_that_tex_quotes_stay_in_the_formula
    html = PostPdf::Markdown.to_html(<<~'MARKDOWN')
      Heads \\(70\\%\\) of the time, \\(5\\$ \\# 2\\) and \\(a \\& b\\)

      \\[\begin{pmatrix} a \\\ b \\\\
      c \end{pmatrix}\\]
    MARKDOWN
    assert_includes html, 'Heads \(70\%\) of the time, \(5\$ \# 2\) and \(a \&amp; b\)'
    assert_includes html, "\\[\\begin{pmatrix} a \\\\ b \\\\\nc \\end{pmatrix}\\]"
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

  def test_code_in_a_list_item_stays_literal
    html = PostPdf::Markdown.to_html(<<~'MD', root: @root)
      1.  Write the formula, then the figure:

          ```tex
          \(a\_i\)
          ```

          ~~~markdown
          {{< figure src="/ox-hugo/sample.png" >}}
          ~~~
    MD
    assert_includes html, "\\(a\\_i\\)"
    assert_includes html, "{{&lt; figure src="
    refute_includes html, "<img"
  end

  # Kramdown takes the id of a heading from its text, and the digest of a page covers its HTML.
  def test_the_same_text_gives_the_same_html
    md = "## Energy \\(E = mc^2\\)\n"
    assert_equal PostPdf::Markdown.to_html(md), PostPdf::Markdown.to_html(md)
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

  def test_resolve_asset_rejects_file_uri_traversal_non_images_and_symlink_escapes
    assert_equal "", PostPdf::Markdown.resolve_asset("file:///etc/passwd", root: @root)
    assert_equal "", PostPdf::Markdown.resolve_asset("FILE:///tmp/secret.png", root: @root)
    assert_equal "", PostPdf::Markdown.resolve_asset("javascript:alert(1)", root: @root)
    assert_equal "", PostPdf::Markdown.resolve_asset("../../etc/passwd", root: @root)
    assert_equal "", PostPdf::Markdown.resolve_asset("/ox-hugo/../../../etc/passwd", root: @root)
    assert_equal "", PostPdf::Markdown.resolve_asset("/config.toml", root: @root)
    assert_equal "https://cdn.example.com/plot.png", PostPdf::Markdown.resolve_asset("//cdn.example.com/plot.png", root: @root)

    outside_dir = Dir.mktmpdir("postpdf-outside")
    begin
      outside_png = File.join(outside_dir, "secret.png")
      FileUtils.cp(@img, outside_png)
      File.symlink(outside_png, File.join(@img_dir, "escape.png"))
      assert_equal "", PostPdf::Markdown.resolve_asset("/ox-hugo/escape.png", root: @root)
    ensure
      FileUtils.remove_entry(outside_dir)
    end
  end

  def test_preserves_shortcodes_and_images_inside_code_blocks_and_spans
    md = <<~'MD'
      Inline `{{< figure src="/ox-hugo/sample.png" >}}` and `![alt](/ox-hugo/sample.png)`.

      ```markdown
      {{< figure src="/ox-hugo/sample.png" >}}
      {{< custom-shortcode >}}
      ![fenced](/ox-hugo/sample.png)
      ```

      ~~~markdown
      {{< tilde-shortcode >}}
      ![tilde](/ox-hugo/sample.png)
      ~~~
    MD

    html = PostPdf::Markdown.to_html(md, root: @root)
    assert_includes html, "{{&lt; figure src="
    assert_includes html, "/ox-hugo/sample.png"
    assert_includes html, "{{&lt; custom-shortcode &gt;}}"
    assert_includes html, "{{&lt; tilde-shortcode &gt;}}"
    assert_includes html, "![fenced](/ox-hugo/sample.png)"
    assert_includes html, "![tilde](/ox-hugo/sample.png)"
    refute_includes html, "<figure"
    refute_includes html, "<img"
    refute_includes html, "file://"
  end

  def test_rewrite_html_img_srcs_escapes_src_strips_lazy_and_blocks_raw_file_uri
    html = '<p><img src="https://example.com/a.png?x=1&y=2" loading="lazy" alt="see src=\'/bad.png\' loading=\'lazy\'" />' \
           '<img loading=\'lazy\' data-loading="lazy" src="/ox-hugo/sample.png" />' \
           '<img src="file:///etc/passwd" alt="bad" /></p>'
    out = PostPdf::Markdown.rewrite_html_img_srcs(html, root: @root)
    refute_includes out, ' loading="lazy"'
    refute_includes out, "<img loading='lazy'"
    assert_includes out, '<img src="https://example.com/a.png?x=1&amp;y=2" alt="see src=\'/bad.png\' loading=\'lazy\'" />'
    assert_includes out, '<img data-loading="lazy" src="file://'
    assert_includes out, "file://#{File.expand_path(@img)}"
    refute_includes out, "/etc/passwd"
  end

  def test_attr_value_ignores_data_class_and_caption_attributes
    attrs = 'src="/ox-hugo/sample.png" data-class="plot" caption="Use class=\'diagram\' inside"'
    assert_nil PostPdf::Markdown.attr_value(attrs, "class")
    assert_equal "plot", PostPdf::Markdown.attr_value(attrs, "data-class")

    attrs_with_class = "#{attrs} class=\"drawing\""
    assert_equal "drawing", PostPdf::Markdown.attr_value(attrs_with_class, "class")
  end

  def test_math_placeholders_do_not_collide_or_expand_backreferences
    md = <<~'MD'
      Literal @@MATH0@@ stays literal alongside \(a + b\) and \(c \& \1 \$&\).
    MD
    html = PostPdf::Markdown.to_html(md)
    assert_includes html, "@@MATH0@@"
    assert_includes html, '\(a + b\)'
    assert_includes html, '\(c \&amp; \1 \$&amp;\)'
  end

  def test_nested_pre_code_blocks_stay_literal
    md = "<pre><code>\\(x\\_1\\) and [^fn:1]</code></pre>\n\nReal \\(y\\_2\\)."
    html = PostPdf::Markdown.to_html(md)
    assert_includes html, '<pre><code>\(x\_1\) and [^fn:1]</code></pre>'
    assert_includes html, '\(y_2\)'
  end

  def test_mathjax_needed_ignores_currency_and_code_blocks
    refute PostPdf::MathJax.needed?("<p>Costs $5 and $10 today.</p>")
    refute PostPdf::MathJax.needed?("<p>Price is $100.</p>")
    refute PostPdf::MathJax.needed?("<p>Range $5-$10 or ($5) and ($10).</p>")
    refute PostPdf::MathJax.needed?("<p>Pay $5, $10, or $1,000.50.</p>")
    refute PostPdf::MathJax.needed?("<p><code>$x^2$</code> and <pre><code>\\(E=mc^2\\)</code></pre></p>")
    refute PostPdf::MathJax.needed?("<p>R column d$foo and d$bar.</p>")

    assert PostPdf::MathJax.needed?("<p>Formula $x^2 + 1$ here.</p>")
    assert PostPdf::MathJax.needed?("<p>Sum $1 + x$ here.</p>")
    assert PostPdf::MathJax.needed?("<p>Inline \\(E = mc^2\\) here.</p>")
    assert PostPdf::MathJax.needed?("<p>Display $$a + b$$ here.</p>")
  end
end
