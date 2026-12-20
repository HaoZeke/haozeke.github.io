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
end
