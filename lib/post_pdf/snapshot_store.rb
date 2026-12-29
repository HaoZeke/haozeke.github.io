# frozen_string_literal: true

require "fileutils"
require "json"
require "time"
require "tmpdir"
require "uri"
require_relative "../process_group"
require_relative "orphan_branch"

module PostPdf
  # Offload generated PDFs or EPUB books to an external content-addressed
  # snapshot sync CLI backed by S3-compatible object storage.
  #
  # Compatible with snapshot sync CLIs exposing:
  #   <cmd> --config <toml> pull --dest <dir> --latest
  #   <cmd> --config <toml> push --source <dir> --snapshot <name>
  #
  # When configured, replaces force-pushing binary artifacts to an orphan Git
  # branch while preserving manifest-tracked incremental rebuilds and
  # deterministic short-link replay state (.manifest.json / index.json).
  class SnapshotStore
    class Error < StandardError; end

    DEFAULT_TIMEOUT_S = 300
    MAX_ERROR_CHARS = 2000
    KINDS = %i[pdf epub].freeze
    PREFIX_RE = /\A[A-Za-z0-9][A-Za-z0-9._\/-]{0,127}\z/
    SNAPSHOT_RE = /\A[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z/
    BUCKET_RE = /\A[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]\z/
    REGION_RE = /\A[a-z0-9][a-z0-9-]{0,62}\z/
    CMD_RE = /\A[^\s\x00-\x1f\x7f;&|`$<>]+\z/
    MISSING_SNAPSHOT_RE = /latest\.txt.*(?:404|NoSuchKey|NotFound|not found)|failed to fetch latest\.txt.*(?:404|NoSuchKey|NotFound|not found)/im
    EPUB_EXTENSIONS = %w[.epub .svg .png .webp .json].freeze
    SECRET_PATTERNS = [
      /(AWS_SECRET_ACCESS_KEY|AWS_ACCESS_KEY_ID|secret_access_key|access_key_id)\s*[:=]\s*\S+/i,
      /\b(?:AKIA|ASIA)[0-9A-Z]{16}\b/
    ].freeze

    attr_reader :source_dir, :kind, :sync_cmd, :config_path, :prefix, :s3_endpoint, :s3_bucket, :s3_region

    def self.redact(text)
      redacted = OrphanBranch.redact(text.to_s)
      SECRET_PATTERNS.each do |pattern|
        redacted = redacted.gsub(pattern) do |match|
          if Regexp.last_match(1)
            "#{Regexp.last_match(1)}=***"
          else
            "***"
          end
        end
      end
      redacted
    end

    def self.backend_from_env(env = ENV)
      raw = env["POST_PDF_STORE_BACKEND"].to_s.strip.downcase
      case raw
      when ""
        cmd = env["POST_PDF_SYNC_CMD"].to_s.strip
        cmd = env["SNAPSHOT_SYNC_CMD"].to_s.strip if cmd.empty?
        cmd.empty? ? :orphan : :snapshot
      when "orphan", "git"
        :orphan
      when "sync-cli", "snapshot", "s3"
        :snapshot
      else
        raise Error, "unknown POST_PDF_STORE_BACKEND: #{raw.inspect}"
      end
    end

    def self.from_env(source_dir:, kind: :pdf, env: ENV)
      prefix_var = kind == :epub ? "EPUB_SYNC_PREFIX" : "POST_PDF_SYNC_PREFIX"
      cmd_var = kind == :epub ? "EPUB_SYNC_CMD" : "POST_PDF_SYNC_CMD"
      cfg_var = kind == :epub ? "EPUB_SYNC_CONFIG" : "POST_PDF_SYNC_CONFIG"
      default_prefix = kind == :epub ? "epubs" : "post-pdfs"

      sync_cmd = env[cmd_var].to_s.strip
      sync_cmd = env["SNAPSHOT_SYNC_CMD"].to_s.strip if sync_cmd.empty?

      config_path = env[cfg_var].to_s.strip
      config_path = env["SNAPSHOT_SYNC_CONFIG"].to_s.strip if config_path.empty?

      prefix = env[prefix_var].to_s.strip
      prefix = default_prefix if prefix.empty?

      new(
        source_dir: source_dir,
        kind: kind,
        sync_cmd: sync_cmd,
        config_path: config_path.empty? ? nil : config_path,
        prefix: prefix,
        s3_endpoint: blank_to_nil(env["SNAPSHOT_S3_ENDPOINT"]),
        s3_bucket: blank_to_nil(env["SNAPSHOT_S3_BUCKET"]),
        s3_region: blank_to_nil(env["SNAPSHOT_S3_REGION"]),
        timeout: env["POST_PDF_SYNC_TIMEOUT_S"]
      )
    end

    def self.blank_to_nil(value)
      s = value.to_s.strip
      s.empty? ? nil : s
    end

    def initialize(
      source_dir:,
      kind: :pdf,
      sync_cmd:,
      config_path: nil,
      prefix: nil,
      s3_endpoint: nil,
      s3_bucket: nil,
      s3_region: nil,
      timeout: nil
    )
      @source_dir = File.expand_path(source_dir)
      @kind = validate_kind!(kind)
      @sync_cmd = validate_cmd!(sync_cmd)
      @config_path = config_path ? validate_config_path!(config_path) : nil
      default_prefix = @kind == :epub ? "epubs" : "post-pdfs"
      @prefix = validate_prefix!(prefix.nil? || prefix.to_s.strip.empty? ? default_prefix : prefix)
      @s3_endpoint = s3_endpoint ? validate_endpoint!(s3_endpoint) : nil
      @s3_bucket = s3_bucket ? validate_bucket!(s3_bucket) : nil
      @s3_region = s3_region ? validate_region!(s3_region) : nil
      @network_timeout = parse_timeout(timeout)

      unless @config_path || (@s3_endpoint && @s3_bucket && @s3_region)
        raise Error, "snapshot store needs config_path or s3_endpoint, s3_bucket, and s3_region"
      end
    end

    # Pull latest snapshot from remote CAS store into a clean staging directory,
    # then copy verified regular artifacts into source_dir.
    # Returns skipped: true only when latest.txt genuinely does not exist yet.
    def restore!
      FileUtils.mkdir_p(@source_dir)
      Dir.mktmpdir("snapshot-restore-") do |tmp|
        stage = File.join(tmp, "snapshot")
        with_config_file(tmp, target: stage) do |cfg_path|
          out, status = run_command(
            [@sync_cmd, "--config", cfg_path, "pull", "--dest", stage, "--latest"],
            chdir: tmp,
            timeout: @network_timeout
          )
          unless status.success?
            if out.match?(MISSING_SNAPSHOT_RE)
              return { restored: 0, skipped: true, reason: "snapshot missing" }
            end

            raise Error, "snapshot restore failed:\n#{truncate_error(self.class.redact(out))}"
          end

          restored = copy_restored_artifacts(stage)
          { restored: restored, skipped: false, prefix: @prefix }
        end
      end
    end

    # Stage publishable regular artifacts and push an immutable content-addressed snapshot.
    def publish!(snapshot: nil)
      files = publishable_files
      primary = primary_files(files)
      raise Error, "no #{@kind} artifacts in #{@source_dir}" if primary.empty?

      snapshot_name = validate_snapshot!(snapshot || default_snapshot_name)

      Dir.mktmpdir("snapshot-publish-") do |tmp|
        stage = File.join(tmp, "stage")
        FileUtils.mkdir_p(stage)

        files.each do |path|
          next if File.symlink?(path)
          next unless File.file?(path)

          base = File.basename(path)
          next unless safe_artifact_name?(base)

          FileUtils.cp(path, File.join(stage, base))
        end

        with_config_file(tmp, target: stage) do |cfg_path|
          run!(
            [@sync_cmd, "--config", cfg_path, "push", "--source", stage, "--snapshot", snapshot_name],
            chdir: tmp,
            timeout: @network_timeout
          )
        end

        result = {
          kind: @kind,
          prefix: @prefix,
          snapshot: snapshot_name,
          count: primary.size,
          files: files.size
        }
        result[:pdfs] = primary.size if @kind == :pdf
        result[:epubs] = primary.size if @kind == :epub
        result
      end
    end

    def default_snapshot_name(now: Time.now.utc, sha: ENV["GITHUB_SHA"])
      stamp = now.strftime("%Y-%m-%d-%H%M%S")
      short = sha.to_s.strip[/\A([0-9a-f]{7,40})\z/i, 1]
      short ? "#{stamp}-#{short[0, 8].downcase}" : stamp
    end

    def run!(argv, chdir:, env: {}, timeout: nil)
      out, status = run_command(argv, chdir: chdir, env: env, timeout: timeout)
      unless status.success?
        safe_argv = argv.map { |a| self.class.redact(a) }
        safe_out = truncate_error(self.class.redact(out))
        raise Error, "command failed: #{safe_argv.inspect}\n#{safe_out}"
      end

      out
    end

    private

    def validate_kind!(kind)
      sym = kind.to_sym
      raise Error, "unsupported snapshot kind: #{kind.inspect}" unless KINDS.include?(sym)

      sym
    end

    def validate_cmd!(cmd)
      c = cmd.to_s.strip
      if c.empty? || c.start_with?("-") || !c.match?(CMD_RE)
        raise Error, "invalid sync command: #{self.class.redact(c).inspect}"
      end

      c
    end

    def validate_config_path!(path)
      p = path.to_s.strip
      if p.empty? || p.start_with?("-") || p.match?(/[\x00-\x1f\x7f]/)
        raise Error, "invalid config path: #{p.inspect}"
      end

      File.expand_path(p)
    end

    def validate_prefix!(prefix)
      p = prefix.to_s.strip.gsub(%r{\A/+|/+\z}, "")
      if p.empty? || !p.match?(PREFIX_RE) || p.include?("..") || p.include?("//")
        raise Error, "invalid snapshot prefix: #{prefix.inspect}"
      end

      p
    end

    def validate_snapshot!(name)
      s = name.to_s.strip
      if s.empty? || !s.match?(SNAPSHOT_RE) || s.include?("..")
        raise Error, "invalid snapshot name: #{name.inspect}"
      end

      s
    end

    def validate_endpoint!(url)
      u = url.to_s.strip
      if u.empty? || u.match?(/[\x00-\x1f\x7f\s]/)
        raise Error, "invalid S3 endpoint: #{self.class.redact(u).inspect}"
      end

      uri = URI.parse(u)
      unless %w[https http].include?(uri.scheme) && uri.host && !uri.host.empty? && uri.userinfo.nil?
        raise Error, "invalid S3 endpoint: #{self.class.redact(u).inspect}"
      end

      u
    rescue URI::InvalidURIError
      raise Error, "invalid S3 endpoint: #{self.class.redact(u).inspect}"
    end

    def validate_bucket!(bucket)
      b = bucket.to_s.strip
      raise Error, "invalid S3 bucket: #{b.inspect}" unless b.match?(BUCKET_RE)

      b
    end

    def validate_region!(region)
      r = region.to_s.strip
      raise Error, "invalid S3 region: #{r.inspect}" unless r.match?(REGION_RE)

      r
    end

    def with_config_file(tmp_dir, target:)
      if @config_path
        raise Error, "config file not found: #{@config_path}" unless File.file?(@config_path)

        return yield @config_path
      end

      cfg_path = File.join(tmp_dir, "storage.toml")
      body = <<~TOML
        [s3]
        endpoint = #{JSON.generate(@s3_endpoint)}
        bucket = #{JSON.generate(@s3_bucket)}
        region = #{JSON.generate(@s3_region)}

        [sync]
        prefix = #{JSON.generate(@prefix)}
        target = #{JSON.generate(target)}
      TOML
      File.write(cfg_path, body, perm: 0o600)
      yield cfg_path
    end

    def copy_restored_artifacts(stage)
      return 0 unless File.directory?(stage)

      restored = 0
      Dir.children(stage).sort.each do |base|
        next unless safe_artifact_name?(base)

        src = File.join(stage, base)
        next if File.symlink?(src)
        next unless File.file?(src)

        dest = File.join(@source_dir, base)
        next if File.symlink?(dest)

        FileUtils.cp(src, dest)
        restored += 1
      end
      restored
    end

    def safe_artifact_name?(name)
      return false unless name.is_a?(String) && !name.empty?
      return false if name == "." || name == ".." || name.include?("/") || name.include?("\\") || name.include?("\0")
      return false if name == "manifest.json" # Reserved for the snapshot sync tool itself.

      if @kind == :pdf
        name == "index.json" || name == ".manifest.json" || name.end_with?(".pdf")
      else
        ext = File.extname(name).downcase
        EPUB_EXTENSIONS.include?(ext)
      end
    end

    def primary_files(files)
      ext = @kind == :pdf ? ".pdf" : ".epub"
      files.select { |p| File.basename(p).downcase.end_with?(ext) }
    end

    def publishable_files
      return [] unless File.directory?(@source_dir)

      if @kind == :pdf
        tracked = manifest_tracked_pdfs
        if tracked
          files = tracked.dup
          %w[index.json .manifest.json].each do |meta_name|
            meta_path = File.join(@source_dir, meta_name)
            files << meta_path if !File.symlink?(meta_path) && File.file?(meta_path)
          end
          return files.uniq
        end
      end

      files = []
      Dir.children(@source_dir).sort.each do |base|
        next unless safe_artifact_name?(base)

        path = File.join(@source_dir, base)
        next if File.symlink?(path)
        next unless File.file?(path)

        files << path
      end
      files.uniq
    end

    def manifest_tracked_pdfs
      manifest_path = File.join(@source_dir, ".manifest.json")
      return nil if File.symlink?(manifest_path) || !File.file?(manifest_path)

      data = JSON.parse(File.read(manifest_path, encoding: "UTF-8"))
      entries = data.is_a?(Hash) ? data["entries"] : nil
      return nil unless entries.is_a?(Hash) && !entries.empty?

      out_prefix = File.join(@source_dir, "")
      pdfs = []
      entries.each_value do |entry|
        next unless entry.is_a?(Hash)

        files_map = entry["files"]
        next unless files_map.is_a?(Hash)

        files_map.each_value do |rel|
          next unless safe_artifact_name?(rel) && rel.end_with?(".pdf")

          path = File.expand_path(rel, @source_dir)
          next unless path.start_with?(out_prefix)
          next if File.symlink?(path) || !File.file?(path)

          pdfs << path
        end
      end
      pdfs.uniq
    rescue JSON::ParserError
      nil
    end

    def parse_timeout(timeout)
      if timeout
        val = timeout.to_f
        return val if val.positive?
      end
      raw = ENV["POST_PDF_SYNC_TIMEOUT_S"].to_s.strip
      return raw.to_i if raw.match?(/\A\d+\z/) && raw.to_i.positive?

      DEFAULT_TIMEOUT_S
    end

    def truncate_error(text)
      s = text.to_s
      return s if s.length <= MAX_ERROR_CHARS

      "#{s[0, MAX_ERROR_CHARS]}... (truncated)"
    end

    def run_command(argv, chdir:, env: {}, timeout: nil)
      full_env = ENV.to_h.merge(env)
      r_out, w_out = IO.pipe
      pid = Process.spawn(
        full_env,
        *argv,
        chdir: chdir,
        in: File::NULL,
        out: w_out,
        err: w_out,
        pgroup: true
      )
      w_out.close

      out = +""
      reader = Thread.new do
        loop do
          out << r_out.readpartial(8192)
        end
      rescue EOFError, IOError
        nil
      end

      status = wait_process(pid, timeout, argv)
      reader.join(2)
      [out.force_encoding(Encoding::UTF_8).scrub, status]
    ensure
      w_out.close if w_out && !w_out.closed?
      r_out.close if r_out && !r_out.closed?
      reader&.join(1)
    end

    def wait_process(pid, timeout, argv)
      if timeout.nil?
        _, status = Process.waitpid2(pid)
        return status
      end

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        res = Process.waitpid2(pid, Process::WNOHANG)
        return res[1] if res

        remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        if remaining <= 0
          ProcessGroup.stop(pid)
          safe_argv = argv.map { |a| self.class.redact(a) }
          raise Error, "command timed out after #{timeout}s: #{safe_argv.inspect}"
        end
        sleep([0.05, remaining].min)
      end
    end
  end
end
