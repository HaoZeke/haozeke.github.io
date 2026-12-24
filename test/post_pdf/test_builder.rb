# frozen_string_literal: true

require_relative "test_helper"

class FakePrinter
  attr_reader :calls

  def initialize
    @calls = []
  end

  def available?
    true
  end

  def print(html_path, pdf_path)
    @calls << [html_path, pdf_path]
    FileUtils.mkdir_p(File.dirname(pdf_path))
    File.write(pdf_path, "%PDF-1.4 fake #{File.basename(pdf_path)}")
    pdf_path
  end
end

class TestBuilder < Minitest::Test
  def setup
    @root = Dir.mktmpdir("postpdf-builder")
    setup_site(@root)
    @printer = FakePrinter.new
    @out = File.join(@root, "static/pdf")
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def setup_site(root)
    FileUtils.mkdir_p(File.join(root, "content/posts"))
    FileUtils.mkdir_p(File.join(root, "data"))
    FileUtils.mkdir_p(File.join(root, "assets/post-pdf"))
    FileUtils.mkdir_p(File.join(root, "static/fonts/atkinson"))
    File.write(File.join(root, "assets/post-pdf/print.css"), "body { color: red; } /* FONTDIR */")
    File.write(File.join(root, "content/posts/alpha.md"), <<~MD)
      ---
      title: "Alpha"
      date: "2021-01-01"
      draft: false
      ---

      Alpha body.
    MD
    File.write(File.join(root, "content/posts/beta.md"), <<~MD)
      ---
      title: "Beta"
      date: "2021-02-01"
      draft: false
      ---

      Beta body.
    MD
    File.write(File.join(root, "data/packages.yaml"), <<~YAML)
      updated: "2026-01-01"
      title: Packages
      intro: Intro.
      ecosystems:
        - id: aur
          name: AUR
          packages:
            - name: pkg
              version: "1"
              summary: s
    YAML
    FileUtils.mkdir_p(File.join(root, "static/data"))
    File.write(File.join(root, "static/data/write-access.json"), <<~JSON)
      {
        "generated": "2026-01-01",
        "total": 1,
        "org_count": 1,
        "forge_count": 1,
        "notables": [],
        "forges": [
          {
            "id": "github",
            "name": "GitHub",
            "orgs": [
              {
                "org": "HaoZeke",
                "count": 1,
                "repos": [{"name": "x", "access": "admin", "private": false}]
              }
            ]
          }
        ]
      }
    JSON
  end

  def builder(force: false, root: @root, out: @out, printer: @printer)
    PostPdf::Builder.new(root: root, out_dir: out, printer: printer, force: force)
  end

  def test_section_indexes_are_not_articles
    dir = File.join(@root, "content/snippets")
    FileUtils.mkdir_p(File.join(dir, "example"))
    File.write(File.join(dir, "_index.md"), "Snippets.")
    File.write(File.join(@root, "content/posts/_index.md"), "Posts.")
    File.write(File.join(dir, "example/index.md"), "Example.")
    result = builder.run
    assert_empty result.errors
    refute_includes result.built, "_index"
    assert_includes result.built, "example"
  end

  def test_preserves_the_minted_title_across_rebuilds
    builder.run
    manifest = builder.manifest
    manifest["alpha"].delete("short_link") # Published legacy manifest.
    manifest.save!
    path = File.join(@root, "content/posts/alpha.md")
    %w[Revised Corrected].each do |title|
      File.write(path, File.read(path).sub(/^title: .*/, "title: #{title}"))
      assert_includes builder.run.built, "alpha"
      entry = JSON.parse(File.read(File.join(@out, "index.json")))["entries"]["alpha"]
      assert_equal title, entry["title"]
      assert_equal "Alpha", entry.dig("short_link", "title")
    end
  end

  def test_incremental_skips_unchanged
    r1 = builder.run
    assert_equal 4, r1.built.size # alpha, beta, packages, write-access
    assert_empty r1.skipped
    assert_empty r1.errors
    first_calls = @printer.calls.size
    assert_equal 8, first_calls # 4 docs × 2 themes

    r2 = builder.run
    assert_empty r2.built
    assert_equal 4, r2.skipped.size
    assert_equal first_calls, @printer.calls.size # no new prints
  end

  def test_rebuild_on_content_change
    builder.run
    File.write(File.join(@root, "content/posts/alpha.md"), <<~MD)
      ---
      title: "Alpha"
      date: "2021-01-01"
      draft: false
      ---

      Alpha body changed.
    MD
    r = builder.run
    assert_includes r.built, "alpha"
    assert_includes r.skipped, "beta"
    assert_includes r.skipped, "packages"
    assert_includes r.skipped, "write-access"
  end

  def test_a_new_version_of_mathjax_changes_only_posts_with_formulas
    File.write(File.join(@root, "content/posts/beta.md"), <<~'MD')
      ---
      title: "Beta"
      date: "2021-02-01"
      draft: false
      ---

      Let \\(x\\) be given.
    MD
    with_mathjax("4.0.0") { builder.run }
    r = with_mathjax("4.0.1") { builder.run }
    assert_empty r.errors
    assert_equal ["beta"], r.built
  end

  def with_mathjax(version)
    original = PostPdf::MathJax.method(:version)
    PostPdf::MathJax.define_singleton_method(:version) { version }
    yield
  ensure
    PostPdf::MathJax.define_singleton_method(:version, original)
  end

  def test_force_rebuilds_all
    builder.run
    r = builder(force: true).run
    assert_equal 4, r.built.size
  end

  def test_prunes_removed_sources
    builder.run
    FileUtils.rm(File.join(@root, "content/posts/beta.md"))
    r = builder.run
    assert_includes r.removed, "beta"
    refute File.exist?(File.join(@out, "beta-light.pdf"))
    assert File.exist?(File.join(@out, "alpha-light.pdf"))
  end

  def test_an_unreadable_page_is_reported_and_keeps_its_pdf
    builder.run
    File.write(File.join(@root, "content/posts/alpha.md"), "---\ntitle: [Alpha\ndraft: true\n---\n\nBody.\n")
    File.binwrite(File.join(@root, "content/posts/beta.md"), "---\ntitle: Beta\n---\n\n\xFF\n")
    r = builder.run
    assert_equal %w[alpha beta], r.errors.map { |e| e["slug"] }
    assert_match %r{\Acontent/posts/alpha\.md: unreadable front matter: }, r.errors[0]["error"]
    assert_match %r{\Acontent/posts/beta\.md: \S}, r.errors[1]["error"]
    assert_equal %w[packages write-access], r.skipped
    assert_empty r.removed
    assert File.exist?(File.join(@out, "alpha-light.pdf"))
  end

  def test_prune_rejects_path_traversal_and_symlinks
    builder.run
    victim = File.join(@root, "Rakefile")
    File.write(victim, "# keep me\n")
    sym_target = File.join(@root, "keep.pdf")
    File.write(sym_target, "%PDF-1.4 keep")
    sym_link = File.join(@out, "evil-sym.pdf")
    File.symlink(sym_target, sym_link)

    b = builder
    b.manifest.record!("poison", {
      "digest" => "deadbeef",
      "files" => {
        "light" => "../../Rakefile",
        "dark" => victim,
        "sym" => "evil-sym.pdf"
      }
    })
    b.manifest.save!

    removed = builder.prune!(%w[alpha beta packages write-access])
    assert_includes removed, "poison"
    assert File.exist?(victim), "prune! must never delete files outside out_dir"
    assert File.exist?(sym_target), "prune! must never follow symlinks"
    assert File.symlink?(sym_link), "prune! must skip symlink entries"
  end

  def test_prune_bails_when_active_slugs_empty
    builder.run
    b = builder
    removed = b.prune!([])
    assert_empty removed
    assert File.exist?(File.join(@out, "alpha-light.pdf"))
    refute_nil b.manifest["alpha"]
  end

  def test_digest_is_portable_across_checkout_paths
    other = Dir.mktmpdir("postpdf-builder-other")
    begin
      setup_site(other)
      [@root, other].each do |dir|
        img_dir = File.join(dir, "static/ox-hugo")
        FileUtils.mkdir_p(img_dir)
        File.binwrite(File.join(img_dir, "pic.png"), "\x89PNG\r\n\x1a\nPAYLOAD")
        File.write(File.join(dir, "content/posts/alpha.md"), <<~MD)
          ---
          title: "Alpha"
          date: "2021-01-01"
          draft: false
          ---

          ![pic](/ox-hugo/pic.png)
        MD
      end

      b1 = builder(root: @root, out: File.join(@root, "static/pdf"), printer: FakePrinter.new)
      b2 = builder(root: other, out: File.join(other, "static/pdf"), printer: FakePrinter.new)
      b1.run
      b2.run

      assert_equal b1.manifest["alpha"]["digest"], b2.manifest["alpha"]["digest"]
      assert_equal b1.manifest["packages"]["digest"], b2.manifest["packages"]["digest"]
    ensure
      FileUtils.remove_entry(other)
    end
  end

  def test_asset_and_font_edits_invalidate_digest
    img_dir = File.join(@root, "static/ox-hugo")
    FileUtils.mkdir_p(img_dir)
    img = File.join(img_dir, "café.png")
    File.binwrite(img, "\x89PNG\r\n\x1a\nV1")
    font = File.join(@root, "static/fonts/atkinson/regular.woff2")
    File.binwrite(font, "font-v1")
    File.write(File.join(@root, "content/posts/alpha.md"), <<~MD)
      ---
      title: "Alpha"
      date: "2021-01-01"
      draft: false
      ---

      ![pic](/ox-hugo/café.png)
    MD

    builder.run
    d_initial = builder.manifest["alpha"]["digest"]

    # Editing image invalidates only alpha
    File.binwrite(img, "\x89PNG\r\n\x1a\nV2")
    r_img = builder.run
    assert_includes r_img.built, "alpha"
    assert_includes r_img.skipped, "beta"
    refute_equal d_initial, builder.manifest["alpha"]["digest"]

    # Editing font invalidates all docs
    File.binwrite(font, "font-v2")
    r_font = builder.run
    assert_includes r_font.built, "alpha"
    assert_includes r_font.built, "beta"
  end

  def test_detects_duplicate_slugs
    snip_dir = File.join(@root, "content/snippets/alpha")
    FileUtils.mkdir_p(snip_dir)
    File.write(File.join(snip_dir, "index.md"), <<~MD)
      ---
      title: "Duplicate Alpha"
      draft: false
      ---

      Snippet body.
    MD

    r = builder.run
    assert_equal 1, r.errors.size
    assert_equal "alpha", r.errors.first["slug"]
    assert_match(/duplicate slug/, r.errors.first["error"])
  end

  def test_digest_error_records_per_doc_error_without_aborting_run
    failing_builder_class = Class.new(PostPdf::Builder) do
      def digest_for(doc, css_digest, fonts_digest: nil)
        raise Errno::ENOENT, "missing theme asset" if doc.slug == "alpha"

        super
      end
    end

    b = failing_builder_class.new(root: @root, out_dir: @out, printer: @printer)
    r = b.run
    assert_equal 1, r.errors.size
    assert_equal "alpha", r.errors.first["slug"]
    assert_match(/missing theme asset/, r.errors.first["error"])
    assert_includes r.built, "beta"
    assert_includes r.built, "packages"
    assert_includes r.built, "write-access"
  end

  def test_writes_index_json
    builder.run
    index = JSON.parse(File.read(File.join(@out, "index.json")))
    assert_equal %w[light dark], index["themes"]
    assert index["entries"].key?("packages")
    assert index["entries"].key?("write-access")
    assert index["entries"].key?("alpha")
  end
end
