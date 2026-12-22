# frozen_string_literal: true

require_relative "test_helper"

class TestManifest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir("postpdf-manifest")
    @path = File.join(@dir, ".manifest.json")
    @out = File.join(@dir, "out")
    FileUtils.mkdir_p(@out)
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def test_stale_when_missing
    m = PostPdf::Manifest.new(@path)
    assert m.stale?("x", "digest", %w[light dark], @out)
  end

  def test_fresh_when_files_present
    m = PostPdf::Manifest.new(@path)
    light = File.join(@out, "x-light.pdf")
    dark = File.join(@out, "x-dark.pdf")
    File.write(light, "%PDF")
    File.write(dark, "%PDF")
    m.record!("x", {
      "digest" => "abc",
      "files" => { "light" => "x-light.pdf", "dark" => "x-dark.pdf" }
    })
    refute m.stale?("x", "abc", %w[light dark], @out)
    assert m.stale?("x", "changed", %w[light dark], @out)
    FileUtils.rm(light)
    assert m.stale?("x", "abc", %w[light dark], @out)
  end

  def test_stale_on_zero_byte_pdf
    m = PostPdf::Manifest.new(@path)
    light = File.join(@out, "x-light.pdf")
    dark = File.join(@out, "x-dark.pdf")
    File.write(light, "")
    File.write(dark, "%PDF-1.4")
    m.record!("x", {
      "digest" => "abc",
      "files" => { "light" => "x-light.pdf", "dark" => "x-dark.pdf" }
    })
    assert m.stale?("x", "abc", %w[light dark], @out)
  end

  def test_stale_on_traversal_or_symlink_in_manifest
    outside = File.join(@dir, "outside.pdf")
    File.write(outside, "%PDF-1.4")
    dark = File.join(@out, "x-dark.pdf")
    File.write(dark, "%PDF-1.4")

    m = PostPdf::Manifest.new(@path)
    m.record!("trav", {
      "digest" => "abc",
      "files" => { "light" => "../outside.pdf", "dark" => "x-dark.pdf" }
    })
    assert m.stale?("trav", "abc", %w[light dark], @out)

    sym = File.join(@out, "sym-light.pdf")
    File.symlink(outside, sym)
    m.record!("sym", {
      "digest" => "abc",
      "files" => { "light" => "sym-light.pdf", "dark" => "x-dark.pdf" }
    })
    assert m.stale?("sym", "abc", %w[light dark], @out)
  end

  def test_corrupt_and_non_hash_manifest_recovers_cleanly
    File.write(@path, "{broken json")
    m = PostPdf::Manifest.new(@path)
    assert_equal({}, m.entries)

    File.write(@path, "[1, 2, 3]")
    m2 = PostPdf::Manifest.new(@path)
    assert_equal({}, m2.entries)

    File.write(@path, '{"entries": ["not-a-hash"]}')
    m3 = PostPdf::Manifest.new(@path)
    assert_equal({}, m3.entries)
  end

  def test_roundtrip
    m = PostPdf::Manifest.new(@path)
    m.record!("s", { "digest" => "d", "files" => {} })
    m.save!
    m2 = PostPdf::Manifest.new(@path)
    assert_equal "d", m2["s"]["digest"]
  end
end
