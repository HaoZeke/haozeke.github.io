# frozen_string_literal: true

require_relative "test_helper"
require_relative "../../lib/article_figures"

class TestArticleFigures < Minitest::Test
  def setup
    @root = Dir.mktmpdir("figures")
    FileUtils.mkdir_p(File.join(@root, "content/posts"))
    @source = File.join(@root, "article.org")
    File.write(@source, <<~ORG, encoding: "UTF-8")
      #+begin_src dot :file images/flow.png :exports none
      digraph demo { a [label="α"]; a -> b; }
      #+end_src
      #+begin_src dot :file images/example.png :exports code
      digraph sample { a -> c; }
      #+end_src
    ORG
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_graphs_keep_utf8_labels_and_public_image_paths_are_stable
    page = File.join(@root, "content/posts/demo.md")
    File.write(page, <<~MD, encoding: "UTF-8")
      {{< figure src="/ox-hugo/flow.png" alt="α feeds b." >}}
      {{< figure src="/ox-hugo/example.png" caption="Example" >}}
      {{< figure src="/ox-hugo/data.png" class="plot" >}}
    MD
    ArticleFigures.prepare(@root, [@source])
    md = File.read(page, encoding: "UTF-8")
    assert_match %r{src="/ox-hugo/flow\.[0-9a-f]{12}\.svg" alt="α feeds b\." class="diagram" width="\d+" height="\d+"}, md
    svg = File.read(File.join(@root, "static", md[/src="([^"]+)"/, 1]), encoding: "UTF-8")
    assert_includes svg, "α"
    assert_includes svg, "prefers-color-scheme: dark"
    assert_includes svg, "<![CDATA["
    assert_includes md, 'src="/ox-hugo/example.png" caption="Example" loading="lazy"'
    assert_includes md, 'class="plot" link="/ox-hugo/data.png" loading="lazy"'
    ArticleFigures.prepare(@root, [@source])
    assert_equal md, File.read(page, encoding: "UTF-8")
  end

  def test_caption_markup_is_not_the_figure_class
    page = File.join(@root, "content/posts/demo.md")
    File.write(page, <<~MD)
      {{< figure src="/ox-hugo/flow.png" caption="<span class="&quot;figure-number&quot;">Figure 1: </span>Flow" >}}
    MD
    ArticleFigures.prepare(@root, [@source])
    md = File.read(page)
    assert_includes md, 'class="diagram"'
    assert_includes md, 'caption="<span class=\"figure-number\">Figure 1: </span>Flow"'
    ArticleFigures.prepare(@root, [@source])
    assert_equal md, File.read(page)
  end

  def test_ambiguous_output_name_reports_the_source
    error = assert_raises(RuntimeError) { ArticleFigures.sources([@source, @source]) }
    assert_includes error.message, "Duplicate diagram flow.png"
    assert_includes error.message, @source
  end

  def test_style_tag_wraps_cdata_and_escapes_terminator
    tag = ArticleFigures.style_tag("g > path { fill: red; } /* ]]> */")
    assert_includes tag, "<style><![CDATA["
    assert_includes tag, "]]]]><![CDATA[>"
    assert_includes tag, "]]></style>"
  end

  def test_postprocess_svg_handles_missing_viewbox_gracefully
    with_wh = '<svg xmlns="http://www.w3.org/2000/svg" width="320" height="240"></svg>'
    svg1, w1, h1 = ArticleFigures.postprocess_svg(with_wh)
    assert_includes svg1, "<![CDATA["
    assert_equal [320, 240], [w1, h1]

    no_dims = '<svg xmlns="http://www.w3.org/2000/svg"></svg>'
    svg2, w2, h2 = ArticleFigures.postprocess_svg(no_dims)
    assert_includes svg2, "<![CDATA["
    assert_equal [ArticleFigures::DEFAULT_DIAGRAM_WIDTH, ArticleFigures::DEFAULT_DIAGRAM_HEIGHT], [w2, h2]
  end

  def test_case_insensitive_extensions_and_uppercase_diagram_stem
    write_png(File.join(@root, "static/ox-hugo/UPPER.PNG"), 320, 240)
    write_jpeg(File.join(@root, "static/ox-hugo/PHOTO.JPG"), 640, 480)
    page_dir = File.join(@root, "content/posts")
    assert_equal [320, 240], ArticleFigures.dimensions(@root, "/ox-hugo/UPPER.PNG", page_dir)
    assert_equal [640, 480], ArticleFigures.dimensions(@root, "/ox-hugo/PHOTO.JPG", page_dir)

    upper_org = File.join(@root, "upper.org")
    File.write(upper_org, <<~ORG, encoding: "UTF-8")
      #+begin_src dot :file images/FlowUpper.PNG :exports none
      digraph demo { a -> b; }
      #+end_src
    ORG
    page = File.join(page_dir, "upper.md")
    File.write(page, '{{< figure src="/ox-hugo/FlowUpper.PNG" alt="Upper" >}}', encoding: "UTF-8")
    ArticleFigures.prepare(@root, [upper_org])
    md = File.read(page, encoding: "UTF-8")
    assert_match %r{src="/ox-hugo/FlowUpper\.[0-9a-f]{12}\.svg"}, md
    refute_includes md, ".PNG."
  end

  def test_shortcode_attributes_are_escaped
    page = File.join(@root, "content/posts/escape.md")
    File.write(page, '{{< figure src="/islr/a&b.png" alt="Plot" >}}', encoding: "UTF-8")
    ArticleFigures.prepare(@root, [])
    md = File.read(page, encoding: "UTF-8")
    assert_includes md, 'link="/islr/a&amp;b.png"'

    replaced = ArticleFigures.replace_src('src="/old.png" alt="x"', '/new"a&b.svg')
    assert_includes replaced, 'src="/new&quot;a&amp;b.svg"'
  end

  def test_leading_figure_stays_eager_and_subsequent_figures_are_lazy
    write_png(File.join(@root, "static/islr/sol1/p1.png"), 640, 480)
    write_png(File.join(@root, "static/islr/sol1/p2.png"), 640, 480)
    write_png(File.join(@root, "static/islr/sol1/p3.png"), 800, 500)
    page = File.join(@root, "content/posts/islr-ch1.md")
    File.write(page, <<~MD, encoding: "UTF-8")
      {{< figure src="/islr/sol1/p1.png" alt="First exercise plot" >}}
      {{< figure src="/islr/sol1/p2.png" alt="Second exercise plot" >}}
      {{< figure src="/islr/sol1/p3.png" alt="Third exercise plot" >}}
    MD

    ArticleFigures.prepare(@root, [])
    lines = File.readlines(page, chomp: true, encoding: "UTF-8")

    assert_includes lines[0], 'width="640" height="480"'
    refute_includes lines[0], 'loading='
    assert_includes lines[1], 'loading="lazy" width="640" height="480"'
    assert_includes lines[2], 'loading="lazy" width="800" height="500"'
    refute_includes lines.join("\n"), "<script"

    ArticleFigures.prepare(@root, [])
    assert_equal lines, File.readlines(page, chomp: true, encoding: "UTF-8")
  end

  def test_explicit_loading_hints_are_preserved
    write_png(File.join(@root, "static/ox-hugo/p.png"), 320, 240)
    page = File.join(@root, "content/posts/hints.md")
    File.write(page, <<~'MD', encoding: "UTF-8")
      {{< figure src="/ox-hugo/p.png" alt="First" loading="lazy" >}}
      {{< figure src="/ox-hugo/p.png" alt="Second" loading="eager" >}}
      {{< figure src="/ox-hugo/p.png" alt="Third" loading='eager' >}}
      {{< figure src="/ox-hugo/p.png" alt="Fourth" caption="Use loading=\"eager\" carefully" >}}
    MD

    ArticleFigures.prepare(@root, [])
    lines = File.readlines(page, chomp: true, encoding: "UTF-8")

    assert_equal '{{< figure src="/ox-hugo/p.png" alt="First" loading="lazy" width="320" height="240" >}}', lines[0]
    assert_equal '{{< figure src="/ox-hugo/p.png" alt="Second" loading="eager" width="320" height="240" >}}', lines[1]
    assert_equal "{{< figure src=\"/ox-hugo/p.png\" alt=\"Third\" loading='eager' width=\"320\" height=\"240\" >}}", lines[2]
    assert_equal '{{< figure src="/ox-hugo/p.png" alt="Fourth" caption="Use loading=\"eager\" carefully" loading="lazy" width="320" height="240" >}}', lines[3]

    ArticleFigures.prepare(@root, [])
    assert_equal lines, File.readlines(page, chomp: true, encoding: "UTF-8")
  end

  def test_local_raster_dimensions_and_explicit_size_preservation
    write_png(File.join(@root, "static/ox-hugo/a.png"), 320, 240)
    write_jpeg(File.join(@root, "static/ox-hugo/b.jpg"), 640, 480)
    write_jpeg(File.join(@root, "static/ox-hugo/c.jpeg"), 200, 150)
    write_gif(File.join(@root, "static/ox-hugo/d.gif"), 160, 120)
    write_webp(File.join(@root, "static/ox-hugo/e.webp"), 500, 300)
    write_png(File.join(@root, "content/posts/local.png"), 90, 60)
    File.binwrite(File.join(@root, "static/ox-hugo/corrupt.png"), "\x89PNG\r\n\x1a\n".b)

    page_dir = File.join(@root, "content/posts")
    assert_equal [320, 240], ArticleFigures.dimensions(@root, "/ox-hugo/a.png", page_dir)
    assert_equal [640, 480], ArticleFigures.dimensions(@root, "/ox-hugo/b.jpg", page_dir)
    assert_equal [200, 150], ArticleFigures.dimensions(@root, "/ox-hugo/c.jpeg", page_dir)
    assert_equal [160, 120], ArticleFigures.dimensions(@root, "/ox-hugo/d.gif", page_dir)
    assert_equal [500, 300], ArticleFigures.dimensions(@root, "/ox-hugo/e.webp", page_dir)
    assert_equal [90, 60], ArticleFigures.dimensions(@root, "local.png", page_dir)
    assert_nil ArticleFigures.dimensions(@root, "https://example.org/a.png", page_dir)
    assert_nil ArticleFigures.dimensions(@root, "//example.org/a.png", page_dir)
    assert_nil ArticleFigures.dimensions(@root, "../static/ox-hugo/a.png", page_dir)
    assert_nil ArticleFigures.dimensions(@root, "/ox-hugo/corrupt.png", page_dir)

    page = File.join(page_dir, "rasters.md")
    File.write(page, <<~MD, encoding: "UTF-8")
      {{< figure src="/ox-hugo/a.png" alt="PNG" width="400" >}}
      {{< figure src="/ox-hugo/b.jpg" alt="JPG" height="200" >}}
      {{< figure src="/ox-hugo/c.jpeg" alt="JPEG" width="100" height="75" >}}
      {{< figure src="/ox-hugo/d.gif" alt="GIF" data-width="999" >}}
      {{< figure src="/ox-hugo/e.webp" alt="WebP" >}}
    MD

    ArticleFigures.prepare(@root, [])
    lines = File.readlines(page, chomp: true, encoding: "UTF-8")

    assert_equal '{{< figure src="/ox-hugo/a.png" alt="PNG" width="400" >}}', lines[0]
    assert_equal '{{< figure src="/ox-hugo/b.jpg" alt="JPG" height="200" loading="lazy" >}}', lines[1]
    assert_equal '{{< figure src="/ox-hugo/c.jpeg" alt="JPEG" width="100" height="75" loading="lazy" >}}', lines[2]
    assert_equal '{{< figure src="/ox-hugo/d.gif" alt="GIF" data-width="999" loading="lazy" width="160" height="120" >}}', lines[3]
    assert_equal '{{< figure src="/ox-hugo/e.webp" alt="WebP" loading="lazy" width="500" height="300" >}}', lines[4]
  end

  def test_local_svg_dimensions_cover_units_and_viewbox
    svg_dir = File.join(@root, "static/ox-hugo")
    FileUtils.mkdir_p(svg_dir)
    File.write(File.join(svg_dir, "px.svg"),
               '<svg xmlns="http://www.w3.org/2000/svg" width="1200" height="620" viewBox="0 0 1200 620"></svg>')
    File.write(File.join(svg_dir, "graphviz-pt.svg"),
               '<svg xmlns="http://www.w3.org/2000/svg" width="1867pt" height="620pt" viewBox="0 0 1866.69 620"></svg>')
    File.write(File.join(svg_dir, "mixed-units.svg"),
               '<svg xmlns="http://www.w3.org/2000/svg" width="1088" height="476pt" viewBox="0 0 816.13 476"></svg>')
    File.write(File.join(svg_dir, "viewbox-only.svg"), <<~SVG)
      <?xml version="1.0" encoding="UTF-8"?>
      <!-- <svg width="999" height="999"> -->
      <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 450"></svg>
    SVG
    File.write(File.join(svg_dir, "percent.svg"),
               '<svg xmlns="http://www.w3.org/2000/svg" width="100%" height="100%" viewBox="-10, -20, 640.4, 360.6"></svg>')
    File.write(File.join(svg_dir, "width-only.svg"),
               '<svg xmlns="http://www.w3.org/2000/svg" width="600" viewBox="0 0 1200 600"></svg>')
    File.write(File.join(svg_dir, "height-only.svg"),
               '<svg xmlns="http://www.w3.org/2000/svg" height="200" viewBox="0 0 800 400"></svg>')
    File.write(File.join(svg_dir, "empty.svg"), "")
    File.write(File.join(svg_dir, "relative-only.svg"),
               '<svg xmlns="http://www.w3.org/2000/svg" width="100%"></svg>')

    page_dir = File.join(@root, "content/posts")
    assert_equal [1200, 620], ArticleFigures.dimensions(@root, "/ox-hugo/px.svg", page_dir)
    assert_equal [2489, 827], ArticleFigures.dimensions(@root, "/ox-hugo/graphviz-pt.svg", page_dir)
    assert_equal [1088, 635], ArticleFigures.dimensions(@root, "/ox-hugo/mixed-units.svg", page_dir)
    assert_equal [800, 450], ArticleFigures.dimensions(@root, "/ox-hugo/viewbox-only.svg", page_dir)
    assert_equal [640, 361], ArticleFigures.dimensions(@root, "/ox-hugo/percent.svg", page_dir)
    assert_equal [600, 300], ArticleFigures.dimensions(@root, "/ox-hugo/width-only.svg", page_dir)
    assert_equal [400, 200], ArticleFigures.dimensions(@root, "/ox-hugo/height-only.svg", page_dir)
    assert_nil ArticleFigures.dimensions(@root, "/ox-hugo/empty.svg", page_dir)
    assert_nil ArticleFigures.dimensions(@root, "/ox-hugo/relative-only.svg", page_dir)

    page = File.join(page_dir, "svgs.md")
    File.write(page, <<~MD, encoding: "UTF-8")
      {{< figure src="/ox-hugo/mixed-units.svg" alt="Mixed" >}}
      {{< figure src="/ox-hugo/viewbox-only.svg" alt="ViewBox" >}}
    MD

    ArticleFigures.prepare(@root, [])
    lines = File.readlines(page, chomp: true, encoding: "UTF-8")

    assert_equal '{{< figure src="/ox-hugo/mixed-units.svg" alt="Mixed" width="1088" height="635" >}}', lines[0]
    assert_equal '{{< figure src="/ox-hugo/viewbox-only.svg" alt="ViewBox" loading="lazy" width="800" height="450" >}}', lines[1]
  end

  def test_markdown_and_html_images_share_order_and_skip_code
    write_png(File.join(@root, "static/ox-hugo/a.png"), 320, 240)
    File.write(File.join(@root, "static/ox-hugo/b.svg"),
               '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 450"></svg>')

    page = File.join(@root, "content/posts/mixed.md")
    File.write(page, <<~'MD', encoding: "UTF-8")
      +++
      title = "Demo"
      summary = "![ignored](/ox-hugo/a.png)"
      +++

      ```markdown
      ![fenced](/ox-hugo/a.png)
      {{< figure src="/ox-hugo/a.png" alt="fenced" >}}
      <img src="/ox-hugo/a.png" alt="fenced">
      ```

      Inline `![code](/ox-hugo/a.png)` and <code><img src="/ox-hugo/a.png" alt="code"></code>.
      <!-- <img src="/ox-hugo/a.png" alt="commented"> -->

      ![First plot](/ox-hugo/a.png)

      {{< figure src="/ox-hugo/b.svg" alt="Second diagram" >}}

      ![Third "quoted"](/ox-hugo/a.png "Plot title")

      <img src="/ox-hugo/a.png" alt="Fourth" />

      <img src="/ox-hugo/a.png" alt="Fifth" loading="eager" style="width:100%;height:auto">
    MD

    ArticleFigures.prepare(@root, [])
    md = File.read(page, encoding: "UTF-8")

    assert_includes md, 'summary = "![ignored](/ox-hugo/a.png)"'
    assert_includes md, "![fenced](/ox-hugo/a.png)\n{{< figure src=\"/ox-hugo/a.png\" alt=\"fenced\" >}}\n<img src=\"/ox-hugo/a.png\" alt=\"fenced\">"
    assert_includes md, 'Inline `![code](/ox-hugo/a.png)` and <code><img src="/ox-hugo/a.png" alt="code"></code>.'
    assert_includes md, '<!-- <img src="/ox-hugo/a.png" alt="commented"> -->'
    assert_includes md, '<img src="/ox-hugo/a.png" alt="First plot" width="320" height="240" style="height:auto">'
    assert_includes md, '{{< figure src="/ox-hugo/b.svg" alt="Second diagram" loading="lazy" width="800" height="450" >}}'
    assert_includes md, '<img src="/ox-hugo/a.png" alt="Third &quot;quoted&quot;" title="Plot title" loading="lazy" width="320" height="240" style="height:auto">'
    assert_includes md, '<img src="/ox-hugo/a.png" alt="Fourth" loading="lazy" width="320" height="240" style="height:auto" />'
    assert_includes md, '<img src="/ox-hugo/a.png" alt="Fifth" loading="eager" style="width:100%;height:auto" width="320" height="240">'
    refute_includes md, "<script"

    ArticleFigures.prepare(@root, [])
    assert_equal md, File.read(page, encoding: "UTF-8")
  end

  def test_code_in_a_list_item_is_left_alone
    write_png(File.join(@root, "static/ox-hugo/a.png"), 320, 240)
    page = File.join(@root, "content/posts/list.md")
    ["```", "~~~"].each do |fence|
      sample = "1.  Write:\n\n    #{fence}markdown\n    ![Plot](/ox-hugo/a.png)\n    #{fence}\n"
      File.write(page, sample)
      ArticleFigures.prepare(@root, [])
      assert_equal sample, File.read(page)
    end
  end

  private

  def write_png(path, width, height)
    FileUtils.mkdir_p(File.dirname(path))
    data = "\x89PNG\r\n\x1a\n".b + [13].pack("N") + "IHDR".b +
           [width, height, 8, 6, 0, 0, 0, 0].pack("NNCCCCCN")
    File.binwrite(path, data)
  end

  def write_jpeg(path, width, height)
    FileUtils.mkdir_p(File.dirname(path))
    data = "\xFF\xD8\xFF\xC0".b + [11, 8, height, width, 1, 1, 0x11, 0].pack("nCnnCCCC") + "\xFF\xD9".b
    File.binwrite(path, data)
  end

  def write_gif(path, width, height)
    FileUtils.mkdir_p(File.dirname(path))
    data = "GIF89a".b + [width, height, 0, 0, 0, 0x3B].pack("vvCCCC")
    File.binwrite(path, data)
  end

  def write_webp(path, width, height)
    FileUtils.mkdir_p(File.dirname(path))
    data = "RIFF".b + [22].pack("V") + "WEBPVP8X".b + [10, 0].pack("VV") +
           [width - 1].pack("V")[0, 3] + [height - 1].pack("V")[0, 3]
    File.binwrite(path, data)
  end
end
