# frozen_string_literal: true

require_relative "test_helper"
require "open3"

class TestOrphanBranch < Minitest::Test
  def setup
    @orig_git_config_global = ENV["GIT_CONFIG_GLOBAL"]
    @orig_git_config_nosystem = ENV["GIT_CONFIG_NOSYSTEM"]
    ENV["GIT_CONFIG_GLOBAL"] = File::NULL
    ENV["GIT_CONFIG_NOSYSTEM"] = "1"
    @bare = Dir.mktmpdir("postpdf-bare")
    @src = Dir.mktmpdir("postpdf-src")
    @restore = Dir.mktmpdir("postpdf-restore")
    _out, status = Open3.capture2e("git", "init", "--bare", @bare)
    flunk "git init bare failed" unless status.success?
  end

  def teardown
    FileUtils.remove_entry(@bare)
    FileUtils.remove_entry(@src)
    FileUtils.remove_entry(@restore)
    if @orig_git_config_global.nil?
      ENV.delete("GIT_CONFIG_GLOBAL")
    else
      ENV["GIT_CONFIG_GLOBAL"] = @orig_git_config_global
    end
    if @orig_git_config_nosystem.nil?
      ENV.delete("GIT_CONFIG_NOSYSTEM")
    else
      ENV["GIT_CONFIG_NOSYSTEM"] = @orig_git_config_nosystem
    end
  end

  def write_artifacts(dir)
    File.write(File.join(dir, "alpha-light.pdf"), "%PDF-light")
    File.write(File.join(dir, "alpha-dark.pdf"), "%PDF-dark")
    File.write(File.join(dir, "index.json"), %({"entries":{}}))
    File.write(File.join(dir, ".manifest.json"), %({"entries":{}}))
  end

  def test_publish_and_restore_roundtrip
    write_artifacts(@src)
    pub = PostPdf::OrphanBranch.new(
      source_dir: @src,
      branch: "post-pdfs",
      remote_url: @bare
    )
    result = pub.publish!(message: "test pdfs")
    assert_equal "post-pdfs", result[:branch]
    assert_equal 2, result[:pdfs]

    # orphan tip is a single commit
    out, status = Open3.capture2("git", "--git-dir=#{@bare}", "rev-list", "--count", "post-pdfs")
    assert status.success?
    assert_equal "1", out.strip

    restorer = PostPdf::OrphanBranch.new(
      source_dir: @restore,
      branch: "post-pdfs",
      remote_url: @bare
    )
    r = restorer.restore!
    refute r[:skipped]
    assert r[:restored] >= 2
    assert_equal "%PDF-light", File.read(File.join(@restore, "alpha-light.pdf"))
    assert File.file?(File.join(@restore, "index.json"))
  end

  def test_restore_missing_branch_is_noop
    restorer = PostPdf::OrphanBranch.new(
      source_dir: @restore,
      branch: "does-not-exist",
      remote_url: @bare
    )
    r = restorer.restore!
    assert r[:skipped]
    assert_equal 0, r[:restored]
    assert_equal "branch missing", r[:reason]
  end

  def test_the_tip_is_found_behind_a_warning_of_ssh
    tip = "0123456789" * 4
    answer = "Warning: Permanently added 'example.org' to the list of known hosts.\n#{tip}\trefs/heads/post-pdfs\n"
    success = Struct.new(:success?).new(true)
    pub = PostPdf::OrphanBranch.new(source_dir: @src, remote_url: @bare)
    pub.define_singleton_method(:run_command) { |*_argv, **_options| [answer, success] }
    assert_equal tip, pub.send(:remote_branch_tip, @src)
  end

  def test_restore_raises_on_unreachable_remote
    missing_remote = File.join(@restore, "no-such-remote.git")
    restorer = PostPdf::OrphanBranch.new(
      source_dir: @restore,
      branch: "post-pdfs",
      remote_url: missing_remote
    )
    assert_raises(PostPdf::OrphanBranch::Error) { restorer.restore! }
  end

  def test_publish_requires_pdfs
    pub = PostPdf::OrphanBranch.new(source_dir: @src, remote_url: @bare)
    assert_raises(PostPdf::OrphanBranch::Error) { pub.publish! }
  end

  def test_force_push_replaces_history
    write_artifacts(@src)
    pub = PostPdf::OrphanBranch.new(source_dir: @src, branch: "post-pdfs", remote_url: @bare)
    pub.publish!(message: "first")
    File.write(File.join(@src, "beta-light.pdf"), "%PDF-beta")
    pub.publish!(message: "second")

    out, status = Open3.capture2("git", "--git-dir=#{@bare}", "rev-list", "--count", "post-pdfs")
    assert status.success?
    assert_equal "1", out.strip, "orphan tip must stay a single commit after force-push"

    # only latest tree
    restorer = PostPdf::OrphanBranch.new(source_dir: @restore, branch: "post-pdfs", remote_url: @bare)
    restorer.restore!
    assert File.file?(File.join(@restore, "beta-light.pdf"))
  end

  def test_rejects_invalid_and_protected_branches
    %w[main master src gh-pages bot-metrics pages-redirect -bad a..b foo.lock a/b.lock a//b .hidden].each do |bad|
      assert_raises(PostPdf::OrphanBranch::Error, "expected rejection for branch #{bad.inspect}") do
        PostPdf::OrphanBranch.new(source_dir: @src, branch: bad, remote_url: @bare)
      end
    end
  end

  def test_rejects_invalid_remote_and_remote_url
    ["-origin", "bad remote", "origin;id", ""].each do |bad_remote|
      assert_raises(PostPdf::OrphanBranch::Error, "expected rejection for remote #{bad_remote.inspect}") do
        PostPdf::OrphanBranch.new(source_dir: @src, remote: bad_remote, remote_url: @bare)
      end
    end

    ["--upload-pack=sh", "-u", "ext::sh -c true", "https://example.com/\nfoo"].each do |bad_url|
      assert_raises(PostPdf::OrphanBranch::Error, "expected rejection for url #{bad_url.inspect}") do
        PostPdf::OrphanBranch.new(source_dir: @src, remote_url: bad_url)
      end
    end
  end

  def test_redacts_credentials_in_error_messages
    secret_url = "https://x-access-token:ghp_TOPSECRET999@github.com/org/repo.git"
    assert_equal "https://***@github.com/org/repo.git", PostPdf::OrphanBranch.redact(secret_url)

    pub = PostPdf::OrphanBranch.new(source_dir: @src, branch: "post-pdfs", remote_url: @bare)
    err = assert_raises(PostPdf::OrphanBranch::Error) do
      pub.run!(["sh", "-c", 'echo "fatal: auth failed for $1" >&2; exit 1', "sh", secret_url], chdir: @src)
    end
    refute_includes err.message, "ghp_TOPSECRET999"
    refute_includes err.message, "x-access-token"
    assert_includes err.message, "https://***@github.com/org/repo.git"
  end

  def test_publish_skips_symlinks_and_untracked_pdfs_when_manifest_populated
    secret = File.join(@restore, "secret.txt")
    File.write(secret, "top-secret")

    # Symlink-only source_dir must not publish
    File.symlink(secret, File.join(@src, "evil.pdf"))
    pub = PostPdf::OrphanBranch.new(source_dir: @src, branch: "post-pdfs", remote_url: @bare)
    assert_raises(PostPdf::OrphanBranch::Error) { pub.publish! }

    # Populated manifest publishes only tracked regular PDFs + metadata
    File.write(File.join(@src, "alpha-light.pdf"), "%PDF-light")
    File.write(File.join(@src, "stray-untracked.pdf"), "%PDF-stray")
    File.write(File.join(@src, "index.json"), JSON.generate("entries" => { "alpha" => {} }))
    File.write(
      File.join(@src, ".manifest.json"),
      JSON.generate("entries" => { "alpha" => { "files" => { "light" => "alpha-light.pdf" } } })
    )

    result = pub.publish!(message: "manifest tracked")
    assert_equal 1, result[:pdfs]

    tree_out, status = Open3.capture2("git", "--git-dir=#{@bare}", "ls-tree", "--name-only", "post-pdfs")
    assert status.success?
    names = tree_out.lines.map(&:strip)
    assert_includes names, "alpha-light.pdf"
    assert_includes names, ".manifest.json"
    assert_includes names, "index.json"
    refute_includes names, "evil.pdf"
    refute_includes names, "stray-untracked.pdf"
  end

  def test_restore_refuses_symlinks_from_remote_branch
    secret = File.join(@src, "secret.txt")
    File.write(secret, "not-a-pdf")

    Dir.mktmpdir("postpdf-poison-") do |tmp|
      Open3.capture2e("git", "init", "-q", chdir: tmp)
      Open3.capture2e("git", "checkout", "-q", "--orphan", "post-pdfs", chdir: tmp)
      File.write(File.join(tmp, "good-light.pdf"), "%PDF-good")
      File.symlink(secret, File.join(tmp, "evil-light.pdf"))
      Open3.capture2e("git", "add", "-A", chdir: tmp)
      Open3.capture2e(
        "git",
        "-c", "user.name=test",
        "-c", "user.email=test@example.com",
        "-c", "commit.gpgsign=false",
        "commit", "-m", "poison",
        chdir: tmp
      )
      Open3.capture2e("git", "remote", "add", "origin", @bare, chdir: tmp)
      _out, status = Open3.capture2e("git", "push", "origin", "HEAD:refs/heads/post-pdfs", chdir: tmp)
      flunk "setup push failed" unless status.success?
    end

    restorer = PostPdf::OrphanBranch.new(source_dir: @restore, branch: "post-pdfs", remote_url: @bare)
    r = restorer.restore!
    refute r[:skipped]
    assert_equal 1, r[:restored]
    assert File.file?(File.join(@restore, "good-light.pdf"))
    refute File.exist?(File.join(@restore, "evil-light.pdf"))
    refute File.symlink?(File.join(@restore, "evil-light.pdf"))
  end
end
