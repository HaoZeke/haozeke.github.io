# frozen_string_literal: true

require_relative "test_helper"

class TestFrontMatter < Minitest::Test
  def test_parses_yaml_and_body
    text = <<~MD
      ---
      title: "Hello"
      draft: false
      tags: ["a", "b"]
      ---

      Body *here*.
    MD
    meta, body = PostPdf::FrontMatter.parse(text)
    assert_equal "Hello", meta["title"]
    assert_equal false, meta["draft"]
    assert_equal %w[a b], meta["tags"]
    assert_includes body, "Body"
  end

  def test_parses_yaml_with_crlf
    text = "---\r\ntitle: \"CRLF\"\r\ndraft: true\r\n---\r\n\r\nBody\r\n"
    meta, body = PostPdf::FrontMatter.parse(text)
    assert_equal "CRLF", meta["title"]
    assert_equal true, meta["draft"]
    assert_includes body, "Body"
  end

  def test_parses_toml_front_matter_with_draft_author_arrays_dates_and_tables
    text = <<~TOML
      +++
      title = "Everyone Should Get an A — \\"MacKay\\""
      author = ["David MacKay"]
      date = 2020-03-16T02:24:00-06:00
      lastmod = 2026-12-20
      draft = true # do not publish
      weight = 42
      ratio = 3.5
      slug = 'mackay-all-a'
      tags = [
        "academia",
        "teaching", # inline comment
      ]
      categories = ["notes"]

      [params]
      postPdf = false
      note = "C# and F#"

      [[resources]]
      name = "fig1"
      src = "fig1.png"

      [[resources]]
      name = "fig2"
      src = "fig2.png"
      +++

      Body content here.
    TOML

    meta, body = PostPdf::FrontMatter.parse(text)
    assert_equal 'Everyone Should Get an A — "MacKay"', meta["title"]
    assert_equal ["David MacKay"], meta["author"]
    assert_equal true, meta["draft"]
    assert_equal 42, meta["weight"]
    assert_in_delta 3.5, meta["ratio"], 1e-9
    assert_equal "mackay-all-a", meta["slug"]
    assert_equal %w[academia teaching], meta["tags"]
    assert_equal ["notes"], meta["categories"]
    assert_kind_of Time, meta["date"]
    assert_equal "2020-03-16", meta["date"].strftime("%Y-%m-%d")
    assert_kind_of Date, meta["lastmod"]
    assert_equal "2026-12-20", meta["lastmod"].strftime("%Y-%m-%d")
    assert_equal false, meta.dig("params", "postPdf")
    assert_equal "C# and F#", meta.dig("params", "note")
    assert_equal 2, meta["resources"].size
    assert_equal "fig1", meta["resources"][0]["name"]
    assert_equal "fig2", meta["resources"][1]["name"]
    assert_includes body, "Body content here."
  end

  def test_parses_toml_with_crlf_and_multiline_strings
    text = "+++\r\ntitle = \"Demo\"\r\nsummary = \"\"\"\r\nLine 1\r\nLine 2\"\"\"\r\nauthors = ['Alice', 'Bob']\r\ndraft = false\r\n+++\r\nBody\r\n"
    meta, body = PostPdf::FrontMatter.parse(text)
    assert_equal "Demo", meta["title"]
    assert_equal "Line 1\r\nLine 2", meta["summary"]
    assert_equal %w[Alice Bob], meta["authors"]
    assert_equal false, meta["draft"]
    assert_equal "Body\r\n", body
  end

  def test_non_hash_yaml_returns_empty_meta_and_body
    list_yaml = "---\n- one\n- two\n---\nBody text\n"
    meta, body = PostPdf::FrontMatter.parse(list_yaml)
    assert_equal({}, meta)
    assert_equal "Body text\n", body

    scalar_yaml = "---\njust a string\n---\nBody text\n"
    meta2, body2 = PostPdf::FrontMatter.parse(scalar_yaml)
    assert_equal({}, meta2)
    assert_equal "Body text\n", body2
  end

  def test_malformed_and_disallowed_yaml_is_guarded
    bad_syntax = "---\ntitle: [unclosed\n---\nBody\n"
    meta, body = PostPdf::FrontMatter.parse(bad_syntax)
    assert_equal({}, meta)
    assert_equal bad_syntax, body

    disallowed = "---\nobj: !ruby/object:Object {}\n---\nBody\n"
    meta2, body2 = PostPdf::FrontMatter.parse(disallowed)
    assert_equal({}, meta2)
    assert_equal disallowed, body2

    bad_alias = "---\na: *missing\n---\nBody\n"
    meta3, body3 = PostPdf::FrontMatter.parse(bad_alias)
    assert_equal({}, meta3)
    assert_equal bad_alias, body3
  end

  def test_malformed_toml_returns_empty_meta
    bad = "+++\ntitle = \"unterminated\n+++\nBody\n"
    meta, body = PostPdf::FrontMatter.parse(bad)
    assert_equal({}, meta)
    assert_equal bad, body
  end

  def test_missing_front_matter
    meta, body = PostPdf::FrontMatter.parse("just text")
    assert_equal({}, meta)
    assert_equal "just text", body
  end
end
