# frozen_string_literal: true

require_relative "test_helper"
require "rbconfig"

class TestSnapshotStore < Minitest::Test
  def setup
    @tmp = Dir.mktmpdir("snapshot-store-test-")
    @src = File.join(@tmp, "src")
    @restore = File.join(@tmp, "restore")
    @remote = File.join(@tmp, "remote")
    FileUtils.mkdir_p([@src, @restore, @remote])
    @fake_cli = write_fake_sync_cli(File.join(@tmp, "fake-sync-cli"))
  end

  def teardown
    FileUtils.remove_entry(@tmp) if @tmp && File.exist?(@tmp)
  end

  def write_fake_sync_cli(path)
    ruby = RbConfig.ruby
    script = <<~RUBY
      #!#{ruby}
      # frozen_string_literal: true

      require "fileutils"

      remote_root = ENV.fetch("FAKE_REMOTE_ROOT")
      mode = ENV["FAKE_SYNC_MODE"].to_s

      if mode == "auth_error"
        warn "fatal: S3 auth failed for AWS_ACCESS_KEY_ID=AKIAIOSFODNN7EXAMPLE https://user:topsecret@s3.example.test/bucket"
        exit 1
      end

      config_path = nil
      args = ARGV.dup
      if args[0] == "--config"
        args.shift
        config_path = args.shift
      end
      abort "missing --config" unless config_path && File.file?(config_path)

      cfg = File.read(config_path)
      prefix = cfg[/^prefix\\s*=\\s*"([^"]+)"/, 1] || "default"
      cmd = args.shift
      opts = {}
      while (flag = args.shift)
        case flag
        when "--source", "--dest", "--snapshot"
          opts[flag] = args.shift
        when "--latest"
          opts[flag] = true
        end
      end

      prefix_dir = File.join(remote_root, prefix)
      case cmd
      when "push"
        src = opts.fetch("--source")
        snap = opts.fetch("--snapshot")
        snap_dir = File.join(prefix_dir, "snapshots", snap)
        FileUtils.rm_rf(snap_dir)
        FileUtils.mkdir_p(snap_dir)
        Dir.children(src).each do |name|
          FileUtils.cp(File.join(src, name), File.join(snap_dir, name))
        end
        File.write(File.join(prefix_dir, "latest.txt"), snap)
        puts "Updated latest.txt -> \#{snap}"
      when "pull"
        dest = opts.fetch("--dest")
        latest_path = File.join(prefix_dir, "latest.txt")
        unless File.file?(latest_path)
          warn "failed to fetch latest.txt: \#{prefix}/latest.txt (404 NoSuchKey)"
          exit 1
        end
        snap = File.read(latest_path).strip
        snap_dir = File.join(prefix_dir, "snapshots", snap)
        FileUtils.mkdir_p(dest)
        Dir.children(snap_dir).each do |name|
          FileUtils.cp(File.join(snap_dir, name), File.join(dest, name))
        end
        File.write(File.join(dest, "manifest.json"), %({"entries":[]}))
        if mode == "inject_symlink"
          File.symlink("/etc/hosts", File.join(dest, "evil-light.pdf"))
        end
      else
        abort "unknown command: \#{cmd}"
      end
    RUBY
    File.write(path, script)
    File.chmod(0o755, path)
    path
  end

  def with_fake_env(extra = {})
    saved = {}
    env = { "FAKE_REMOTE_ROOT" => @remote }.merge(extra)
    env.each do |k, v|
      saved[k] = ENV[k]
      if v.nil?
        ENV.delete(k)
      else
        ENV[k] = v
      end
    end
    yield
  ensure
    saved.each do |k, v|
      if v.nil?
        ENV.delete(k)
      else
        ENV[k] = v
      end
    end
  end

  def write_pdf_artifacts(dir)
    File.write(File.join(dir, "alpha-light.pdf"), "%PDF-light")
    File.write(File.join(dir, "alpha-dark.pdf"), "%PDF-dark")
    File.write(File.join(dir, "index.json"), JSON.generate("entries" => { "alpha" => {} }))
    File.write(
      File.join(dir, ".manifest.json"),
      JSON.generate(
        "entries" => {
          "alpha" => {
            "short_link" => { "urls" => { "light" => "https://s.example/a-l" } },
            "files" => { "light" => "alpha-light.pdf", "dark" => "alpha-dark.pdf" }
          }
        }
      )
    )
  end

  def test_publish_and_restore_pdf_roundtrip_with_generated_config
    write_pdf_artifacts(@src)
    File.write(File.join(@src, "stray-untracked.pdf"), "%PDF-stray")

    with_fake_env do
      pub = PostPdf::SnapshotStore.new(
        source_dir: @src,
        kind: :pdf,
        sync_cmd: @fake_cli,
        prefix: "rgoswami-me/post-pdfs",
        s3_endpoint: "https://s3.example.test",
        s3_bucket: "site-artifacts",
        s3_region: "eu-west-1"
      )
      res = pub.publish!(snapshot: "2026-12-29-abc12345")
      assert_equal :pdf, res[:kind]
      assert_equal 2, res[:pdfs]
      assert_equal "2026-12-29-abc12345", res[:snapshot]

      restorer = PostPdf::SnapshotStore.new(
        source_dir: @restore,
        kind: :pdf,
        sync_cmd: @fake_cli,
        prefix: "rgoswami-me/post-pdfs",
        s3_endpoint: "https://s3.example.test",
        s3_bucket: "site-artifacts",
        s3_region: "eu-west-1"
      )
      r = restorer.restore!
      refute r[:skipped]
      assert_equal 4, r[:restored]
      assert_equal "%PDF-light", File.read(File.join(@restore, "alpha-light.pdf"))
      assert_equal "%PDF-dark", File.read(File.join(@restore, "alpha-dark.pdf"))
      assert File.file?(File.join(@restore, "index.json"))
      assert File.file?(File.join(@restore, ".manifest.json"))
      refute File.exist?(File.join(@restore, "stray-untracked.pdf"))
      refute File.exist?(File.join(@restore, "manifest.json")), "sync tool manifest.json must not leak into static/pdf"
    end
  end

  def test_publish_and_restore_epub_roundtrip
    File.write(File.join(@src, "book-one.epub"), "PK\x03\x04epub-data")
    File.write(File.join(@src, "book-one.svg"), "<svg/>")
    File.write(File.join(@src, "index.json"), "{}")
    File.write(File.join(@src, "notes.txt"), "ignored")

    with_fake_env do
      store = PostPdf::SnapshotStore.new(
        source_dir: @src,
        kind: :epub,
        sync_cmd: @fake_cli,
        prefix: "rgoswami-me/epubs",
        s3_endpoint: "https://s3.example.test",
        s3_bucket: "site-artifacts",
        s3_region: "eu-west-1"
      )
      res = store.publish!(snapshot: "2026-12-29-epub1")
      assert_equal :epub, res[:kind]
      assert_equal 1, res[:epubs]
      assert_equal 3, res[:files]

      restorer = PostPdf::SnapshotStore.new(
        source_dir: @restore,
        kind: :epub,
        sync_cmd: @fake_cli,
        prefix: "rgoswami-me/epubs",
        s3_endpoint: "https://s3.example.test",
        s3_bucket: "site-artifacts",
        s3_region: "eu-west-1"
      )
      r = restorer.restore!
      refute r[:skipped]
      assert_equal 3, r[:restored]
      assert File.file?(File.join(@restore, "book-one.epub"))
      assert File.file?(File.join(@restore, "book-one.svg"))
      assert File.file?(File.join(@restore, "index.json"))
      refute File.exist?(File.join(@restore, "notes.txt"))
    end
  end

  def test_restore_missing_snapshot_returns_skipped
    with_fake_env do
      restorer = PostPdf::SnapshotStore.new(
        source_dir: @restore,
        kind: :pdf,
        sync_cmd: @fake_cli,
        prefix: "empty-prefix",
        s3_endpoint: "https://s3.example.test",
        s3_bucket: "site-artifacts",
        s3_region: "eu-west-1"
      )
      r = restorer.restore!
      assert r[:skipped]
      assert_equal 0, r[:restored]
      assert_equal "snapshot missing", r[:reason]
    end
  end

  def test_restore_raises_and_redacts_secrets_on_auth_error
    with_fake_env("FAKE_SYNC_MODE" => "auth_error") do
      restorer = PostPdf::SnapshotStore.new(
        source_dir: @restore,
        kind: :pdf,
        sync_cmd: @fake_cli,
        prefix: "rgoswami-me/post-pdfs",
        s3_endpoint: "https://s3.example.test",
        s3_bucket: "site-artifacts",
        s3_region: "eu-west-1"
      )
      err = assert_raises(PostPdf::SnapshotStore::Error) { restorer.restore! }
      refute_includes err.message, "AKIAIOSFODNN7EXAMPLE"
      refute_includes err.message, "topsecret"
      assert_includes err.message, "https://***@s3.example.test/bucket"
    end
  end

  def test_restore_refuses_symlinks_from_snapshot
    write_pdf_artifacts(@src)
    with_fake_env do
      store = PostPdf::SnapshotStore.new(
        source_dir: @src,
        kind: :pdf,
        sync_cmd: @fake_cli,
        prefix: "rgoswami-me/post-pdfs",
        s3_endpoint: "https://s3.example.test",
        s3_bucket: "site-artifacts",
        s3_region: "eu-west-1"
      )
      store.publish!(snapshot: "snap-1")
    end

    with_fake_env("FAKE_SYNC_MODE" => "inject_symlink") do
      restorer = PostPdf::SnapshotStore.new(
        source_dir: @restore,
        kind: :pdf,
        sync_cmd: @fake_cli,
        prefix: "rgoswami-me/post-pdfs",
        s3_endpoint: "https://s3.example.test",
        s3_bucket: "site-artifacts",
        s3_region: "eu-west-1"
      )
      restorer.restore!
      assert File.file?(File.join(@restore, "alpha-light.pdf"))
      refute File.exist?(File.join(@restore, "evil-light.pdf"))
      refute File.symlink?(File.join(@restore, "evil-light.pdf"))
    end
  end

  def test_backend_from_env_selection_and_validation
    assert_equal :orphan, PostPdf::SnapshotStore.backend_from_env({})
    assert_equal :orphan, PostPdf::SnapshotStore.backend_from_env({ "POST_PDF_STORE_BACKEND" => "orphan", "SNAPSHOT_SYNC_CMD" => "sync-cli" })
    assert_equal :snapshot, PostPdf::SnapshotStore.backend_from_env({ "SNAPSHOT_SYNC_CMD" => "sync-cli" })
    assert_equal :snapshot, PostPdf::SnapshotStore.backend_from_env({ "POST_PDF_STORE_BACKEND" => "sync-cli" })
    assert_raises(PostPdf::SnapshotStore::Error) do
      PostPdf::SnapshotStore.backend_from_env({ "POST_PDF_STORE_BACKEND" => "bogus" })
    end
  end

  def test_rejects_invalid_inputs
    assert_raises(PostPdf::SnapshotStore::Error) do
      PostPdf::SnapshotStore.new(
        source_dir: @src,
        sync_cmd: "cmd; rm -rf /",
        s3_endpoint: "https://s3.example.test",
        s3_bucket: "site-artifacts",
        s3_region: "eu-west-1"
      )
    end
    assert_raises(PostPdf::SnapshotStore::Error) do
      PostPdf::SnapshotStore.new(
        source_dir: @src,
        sync_cmd: @fake_cli,
        prefix: "../escape",
        s3_endpoint: "https://s3.example.test",
        s3_bucket: "site-artifacts",
        s3_region: "eu-west-1"
      )
    end
    assert_raises(PostPdf::SnapshotStore::Error) do
      PostPdf::SnapshotStore.new(
        source_dir: @src,
        sync_cmd: @fake_cli,
        s3_endpoint: "https://user:pass@s3.example.test",
        s3_bucket: "site-artifacts",
        s3_region: "eu-west-1"
      )
    end
    assert_raises(PostPdf::SnapshotStore::Error) do
      PostPdf::SnapshotStore.new(source_dir: @src, sync_cmd: @fake_cli)
    end
  end
end
