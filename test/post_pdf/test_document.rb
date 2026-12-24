# frozen_string_literal: true

require_relative "test_helper"

class TestDocument < Minitest::Test
  def setup
    @dir = Dir.mktmpdir("postpdf-doc")
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def write_post(name, body, **meta)
    path = File.join(@dir, "#{name}.md")
    fm = meta.map { |k, v| "#{k}: #{v.inspect}" }.join("\n")
    File.write(path, "---\n#{fm}\n---\n\n#{body}\n")
    path
  end

  def test_from_post_basic
    path = write_post(
      "hello-world",
      "Intro paragraph.\n\n## Section\n\nCode `x`.",
      title: "Hello World",
      author: ["Rohit Goswami"],
      date: "2020-01-02",
      tags: %w[emacs orgmode],
      draft: false
    )
    # path must look like content/posts for section detection
    posts = File.join(@dir, "content/posts")
    FileUtils.mkdir_p(posts)
    dest = File.join(posts, "hello-world.md")
    FileUtils.mv(path, dest)

    doc = PostPdf::Document.from_post(dest)
    assert_equal "post", doc.kind
    assert_equal "hello-world", doc.slug
    assert_equal "Hello World", doc.title
    assert_includes doc.meta_line, "2020-01-02"
    assert_includes doc.body_html, "Intro paragraph"
    assert_includes doc.body_html, "<h2"
    html = doc.render_html(theme: "light", css_text: "body{}")
    assert_includes html, "theme-light"
    assert_includes html, "Hello World"
    assert_includes html, "Atkinson Hyperlegible"
  end

  def test_skips_draft
    path = write_post("d", "x", title: "D", draft: true)
    assert_nil PostPdf::Document.from_post(path)
  end

  def test_skips_toml_draft_and_attributes_guest_author
    posts = File.join(@dir, "content/posts")
    FileUtils.mkdir_p(posts)

    draft_path = File.join(posts, "secret-draft.md")
    File.write(draft_path, <<~MD)
      +++
      title = "Unpublished"
      draft = true
      +++

      Secret body.
    MD
    assert_nil PostPdf::Document.from_post(draft_path, root: @dir)

    guest_path = File.join(posts, "mackay-all-a.md")
    File.write(guest_path, <<~MD)
      +++
      title = "Everyone Should Get an A"
      author = ["David MacKay"]
      date = 2020-03-16T02:24:00-06:00
      draft = false
      +++

      Guest article body.
    MD
    doc = PostPdf::Document.from_post(guest_path, root: @dir)
    refute_nil doc
    assert_equal "Everyone Should Get an A", doc.title
    assert_includes doc.meta_line, "David MacKay"
    refute_includes doc.meta_line, "Rohit Goswami"
    assert_includes doc.meta_line, "2020-03-16"
  end

  def test_footer_names_the_license_of_the_page
    write = lambda do |name, text|
      path = File.join(@dir, name)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, text)
      path
    end
    write.call("config.toml", "[params]\n  license = \"CC BY-NC-SA 4.0\"\n")
    write.call("content/categories/research/_index.md", "---\ntitle: Research\nlicense: CC BY 4.0\n---\n")
    write.call("content/categories/notes/_index.md", "---\ntitle: Notes\n---\n")
    footer = lambda do |front_matter|
      path = write.call("content/posts/a.md", "---\ntitle: A\n#{front_matter}\n---\n\nText.\n")
      doc = PostPdf::Document.from_post(path, root: @dir)
      doc.render_html(theme: "light", css_text: "")[%r{<div class="pdf-footer">.*?</div>}m]
    end

    assert_includes footer.call("categories: [notes]"),
                    '<a href="https://creativecommons.org/licenses/by-nc-sa/4.0/">CC BY-NC-SA 4.0</a>'
    assert_includes footer.call("categories: [notes, Research]"),
                    '<a href="https://creativecommons.org/licenses/by/4.0/">CC BY 4.0</a>'
    assert_includes footer.call("categories: [Research]\nlicense: Mine & yours"), "<span>Mine &amp; yours</span>"
    refute_match(/CC BY|<a /, footer.call("categories: [Research]\nlicense: false"))
  end

  def test_skips_pdf_false_and_params_post_pdf_false
    path = write_post("d", "x", title: "D", pdf: false)
    assert_nil PostPdf::Document.from_post(path)

    toml_opt_out = File.join(@dir, "optout.md")
    File.write(toml_opt_out, <<~MD)
      +++
      title = "No PDF"
      draft = false

      [params]
      postPdf = false
      +++

      Body.
    MD
    assert_nil PostPdf::Document.from_post(toml_opt_out)
  end

  def test_from_packages
    yaml = File.join(@dir, "packages.yaml")
    File.write(yaml, <<~YAML)
      updated: "2026-07-09"
      title: Packages I maintain
      intro: Hello catalog.
      ecosystems:
        - id: aur
          name: AUR
          description: Arch packages.
          packages:
            - name: klfc
              version: "1.0"
              summary: Keyboard layouts.
      retired:
        registries:
          - id: nixpkgs
            name: nixpkgs
            packages:
              - name: rang
                last_touched: "2022"
                summary: Old.
    YAML
    doc = PostPdf::Document.from_packages(yaml)
    assert_equal "catalog", doc.kind
    assert_equal "packages", doc.slug
    assert_includes doc.body_html, "klfc"
    assert_includes doc.body_html, "catalog-table"
    assert_includes doc.body_html, "col-name"
    assert_includes doc.body_html, "Retired"
    assert_includes doc.body_html, "rang"
    # no repeated ecosystem essay blurbs in the dense ledger
    refute_includes doc.body_html, "Arch packages"
    dark = doc.render_html(theme: "dark", css_text: "/*css*/")
    assert_includes dark, "theme-dark"
    assert_includes dark, "kind-catalog"
  end

  def test_unknown_theme_raises
    doc = PostPdf::Document.new(
      kind: "post", slug: "x", title: "T", meta_line: "", url: "u", body_html: "<p>x</p>"
    )
    assert_raises(ArgumentError) { doc.render_html(theme: "neon", css_text: "") }
  end

  def test_index_md_slug_uses_parent_dir_and_nested_snippet_url
    snip = File.join(@dir, "content/snippets/cool-tip")
    FileUtils.mkdir_p(snip)
    File.write(File.join(snip, "index.md"), <<~MD)
      ---
      title: "Cool Tip"
      draft: false
      ---

      Tip body.
    MD
    doc = PostPdf::Document.from_post(File.join(snip, "index.md"))
    assert_equal "cool-tip", doc.slug
    assert_equal "https://rgoswami.me/snippets/cool-tip/", doc.url

    nested = File.join(@dir, "content/snippets/nix/deep-tip")
    FileUtils.mkdir_p(nested)
    File.write(File.join(nested, "index.md"), <<~MD)
      ---
      title: "Deep Tip"
      draft: false
      ---

      Nested snippet body.
    MD
    doc2 = PostPdf::Document.from_post(File.join(nested, "index.md"), root: @dir)
    assert_equal "deep-tip", doc2.slug
    assert_equal "https://rgoswami.me/snippets/nix/deep-tip/", doc2.url
    assert_equal "snippets", doc2.banner_note
  end

  # Hugo writes addresses in lower case. The PDF keeps the name of the file.
  def test_the_address_of_a_page_is_in_lower_case
    posts = File.join(@dir, "content/posts")
    FileUtils.mkdir_p(posts)
    post = File.join(posts, "ghNotif.md")
    File.write(post, "---\ntitle: \"Bot\"\n---\n\nSee [the notes](notes.txt).\n")

    doc = PostPdf::Document.from_post(post)
    assert_equal "ghNotif", doc.slug
    assert_equal "https://rgoswami.me/posts/ghnotif/", doc.url
    assert_includes doc.body_html, 'href="https://rgoswami.me/posts/ghnotif/notes.txt"'
  end

  def test_parent_directory_named_snippets_does_not_reclassify_posts
    site = File.join(@dir, "snippets/my-site")
    posts = File.join(site, "content/posts")
    FileUtils.mkdir_p(posts)
    File.write(File.join(site, "hugo.toml"), "")
    post = File.join(posts, "real-post.md")
    File.write(post, "---\ntitle: \"Real Post\"\ndraft: false\n---\n\nHello.\n")

    doc = PostPdf::Document.from_post(post)
    assert_equal "https://rgoswami.me/posts/real-post/", doc.url
    assert_equal "posts", doc.banner_note
  end

  def test_from_write_access_excludes_private_and_internal_in_repos_and_notables
    path = File.join(@dir, "write-access.json")
    File.write(path, <<~JSON)
      {
        "generated": "2026-07-09",
        "total": 4,
        "org_count": 2,
        "forge_count": 1,
        "notables": [
          {"name": "numpy/numpy", "forge": "github", "access": "write"},
          {"name": "corp/secret-notable", "forge": "gitlab", "access": "admin", "private": true},
          {"name": "corp/internal-notable", "forge": "gitlab", "access": "write", "visibility": "internal"}
        ],
        "forges": [
          {
            "id": "github",
            "name": "GitHub",
            "orgs": [
              {
                "org": "HaoZeke",
                "count": 3,
                "repos": [
                  {"name": "anneal", "access": "admin", "private": false},
                  {"name": "ST_secret", "access": "admin", "private": true},
                  {"name": ".password-store", "access": "admin", "private": true},
                  {"name": "corp_internal", "access": "write", "private": false, "visibility": "internal"}
                ]
              },
              {
                "org": "metatensor",
                "count": 1,
                "repos": [
                  {"name": "metatensor", "access": "write", "private": false}
                ]
              }
            ]
          }
        ]
      }
    JSON
    doc = PostPdf::Document.from_write_access(path)
    assert_equal "write-access", doc.slug
    assert_equal "catalog", doc.kind
    assert_equal "Write access", doc.title
    assert_match(/2 public/, doc.meta_line)
    assert_includes doc.body_html, "Notables"
    assert_includes doc.body_html, "numpy/numpy"
    assert_includes doc.body_html, "anneal"
    assert_includes doc.body_html, "metatensor"
    assert_includes doc.body_html, "aggregate"
    assert_includes doc.body_html, "private (not listed"
    # names must never appear; the word "private" may appear in aggregate copy only
    refute_includes doc.body_html, "ST_secret"
    refute_includes doc.body_html, "password-store"
    refute_includes doc.body_html, "corp_internal"
    refute_includes doc.body_html, "secret-notable"
    refute_includes doc.body_html, "internal-notable"
    html = doc.render_html(theme: "dark", css_text: "/*css*/")
    assert_includes html, "kind-catalog"
    assert_includes html, "write access"
  end

  def test_from_write_access_counts_owners_without_public_repositories_and_does_not_name_them
    path = File.join(@dir, "write-access.json")
    File.write(path, <<~JSON)
      {
        "total": 6,
        "public_total": 1,
        "private_total": 5,
        "org_count": 3,
        "forge_count": 2,
        "forges": [
          {
            "id": "github",
            "name": "GitHub",
            "total": 3,
            "private_total": 2,
            "orgs": [
              {"org": "only-private", "count": 2, "private_count": 2, "repos": []},
              {"org": "HaoZeke", "count": 1, "private_count": 0, "repos": [{"name": "anneal", "access": "admin"}]}
            ]
          },
          {"id": "gitlab", "name": "GitLab", "total": 3, "private_total": 3, "orgs": []}
        ]
      }
    JSON
    doc = PostPdf::Document.from_write_access(path)
    refute_includes doc.body_html, "only-private"
    assert_includes doc.body_html, "HaoZeke"
    assert_includes doc.body_html, %(GitHub <span class="eco-n">3</span>)
    assert_includes doc.body_html, "2 private (not listed by name)"
    assert_includes doc.body_html, %(GitLab <span class="eco-n">3</span>)
    assert_includes doc.body_html, "3 private (not listed by name)"
    assert_match(/6 repos .* 3 orgs/, doc.meta_line)
  end

  def test_mathjax_injected_when_math_present
    path = write_post(
      "mathy",
      "Inline \\(E = mc^2\\) and more.",
      title: "Mathy",
      draft: false
    )
    posts = File.join(@dir, "content/posts")
    FileUtils.mkdir_p(posts)
    dest = File.join(posts, "mathy.md")
    FileUtils.mv(path, dest)
    doc = PostPdf::Document.from_post(dest)
    html = doc.render_html(theme: "light", css_text: "body{}")
    assert_includes html, "MathJax"
    assert_includes html, "tex-svg"
    assert_includes doc.body_html, "\\("
  end

  def test_diagrams_and_plots_keep_their_alternative_text_and_print_scheme
    path = write_post("plot", <<~MD, title: "Plot")
      {{< figure src="/a.svg" class="diagram" alt="A & B" caption="Dispatch" >}}

      {{< figure src="/b.png" class="plot" alt="Error falls" >}}
    MD
    doc = PostPdf::Document.from_post(path)
    dark = doc.render_html(theme: "dark", css_text: "")
    light = doc.render_html(theme: "light", css_text: "")
    assert_includes dark, 'class="pdf-figure diagram"'
    assert_includes dark, 'alt="A &amp; B"'
    assert_includes dark, '<figcaption>Dispatch</figcaption>'
    assert_includes dark, 'class="pdf-figure plot"'
    assert_includes dark, 'color-scheme: dark'
    assert_includes dark, 'id="plot-ink"'
    refute_includes light, 'id="plot-ink"'
    assert_includes light, 'alt="Error falls"'
  end

  def test_screenshots_do_not_get_the_plot_filter
    path = write_post("screen", '{{< figure src="/shot.png" caption="A screenshot" >}}', title: "Shot")
    doc = PostPdf::Document.from_post(path)
    assert_empty doc.plot_filter
    assert_empty doc.figure_css
    assert_includes doc.body_html, 'alt="A screenshot"'
  end

  def test_no_mathjax_without_math
    path = write_post("plain", "No formulas here. Prices are $5 and $10.", title: "Plain", draft: false)
    posts = File.join(@dir, "content/posts")
    FileUtils.mkdir_p(posts)
    dest = File.join(posts, "plain.md")
    FileUtils.mv(path, dest)
    doc = PostPdf::Document.from_post(dest)
    html = doc.render_html(theme: "light", css_text: "body{}")
    refute_includes html, "MathJax"
  end
end
