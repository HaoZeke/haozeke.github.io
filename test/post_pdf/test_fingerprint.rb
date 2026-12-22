# frozen_string_literal: true

require_relative "test_helper"

class TestFingerprint < Minitest::Test
  def test_stable_digest
    a = PostPdf::Fingerprint.document_digest("x" => 1, "y" => "z")
    b = PostPdf::Fingerprint.document_digest("x" => 1, "y" => "z")
    c = PostPdf::Fingerprint.document_digest("x" => 2, "y" => "z")
    assert_equal a, b
    refute_equal a, c
    assert_match(/\A[0-9a-f]{64}\z/, a)
  end

  def test_a_new_template_version_changes_the_digest
    version = PostPdf::TEMPLATE_VERSION
    digest = PostPdf::Fingerprint.document_digest("a" => 1)
    replace_template_version("#{version}-next")
    refute_equal digest, PostPdf::Fingerprint.document_digest("a" => 1)
  ensure
    replace_template_version(version)
  end

  private

  def replace_template_version(version)
    PostPdf.send(:remove_const, :TEMPLATE_VERSION)
    PostPdf.const_set(:TEMPLATE_VERSION, version)
  end
end
