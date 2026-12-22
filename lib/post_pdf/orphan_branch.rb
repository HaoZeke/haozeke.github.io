# frozen_string_literal: true

require "fileutils"
require "json"
require "time"
require "tmpdir"

module PostPdf
  # Store generated PDFs on a single-commit orphan branch (rgCV `pdfs` pattern).
  # Source tree never holds PDF binaries; each publish force-pushes a fresh orphan tip.
  class OrphanBranch
    class Error < StandardError; end

    DEFAULT_BRANCH = "post-pdfs"
    DEFAULT_TIMEOUT_S = 120
    KILL_GRACE_S = 2.0
    MAX_ERROR_CHARS = 2000
    GLOB = ["*.pdf", "index.json", ".manifest.json"].freeze
    PROTECTED_BRANCHES = %w[main master src gh-pages].freeze
    BRANCH_RE = /\A[A-Za-z0-9][A-Za-z0-9._\/-]*\z/
    REMOTE_RE = /\A[A-Za-z0-9][A-Za-z0-9._-]*\z/
    CREDENTIAL_RE = %r{(://)[^/@\s]+@}

    attr_reader :source_dir, :branch, :remote, :remote_url, :repo_dir

    def self.redact(text)
      text.to_s.gsub(CREDENTIAL_RE, '\1***@')
    end

    def initialize(
      source_dir:,
      branch: DEFAULT_BRANCH,
      remote: "origin",
      remote_url: nil,
      repo_dir: nil,
      timeout: nil
    )
      @source_dir = File.expand_path(source_dir)
      @branch = validate_branch!(branch)
      @remote = validate_remote!(remote)
      @remote_url = if remote_url.nil? || remote_url.to_s.strip.empty?
                      nil
                    else
                      validate_remote_url!(remote_url)
                    end
      @repo_dir = File.expand_path(repo_dir || Dir.pwd)
      @network_timeout = parse_timeout(timeout)
    end

    # Copy artifacts from remote orphan branch into source_dir (for incremental rebuild).
    # No-op if the branch genuinely does not exist yet on the remote; raises on
    # network/authentication errors so failures are not mistaken for a missing branch.
    def restore!
      FileUtils.mkdir_p(@source_dir)
      url = resolve_remote_url
      Dir.mktmpdir("post-pdf-restore-") do |tmp|
        run!(["git", "init", "-q"], chdir: tmp)
        run!(["git", "remote", "add", "--", "origin", url], chdir: tmp)

        tip = remote_branch_tip(tmp)
        unless tip
          return { restored: 0, skipped: true, reason: "branch missing" }
        end

        run!(
          ["git", "fetch", "--depth=1", "--", "origin", "refs/heads/#{@branch}"],
          chdir: tmp,
          timeout: @network_timeout
        )
        run!(["git", "checkout", "-q", "FETCH_HEAD"], chdir: tmp)

        n = 0
        GLOB.each do |pattern|
          Dir.glob(File.join(tmp, pattern)).each do |path|
            next if File.symlink?(path)
            next unless File.file?(path)

            base = File.basename(path)
            next unless safe_artifact_name?(base)

            dest = File.join(@source_dir, base)
            next if File.symlink?(dest)

            FileUtils.cp(path, dest)
            n += 1
          end
        end
        { restored: n, skipped: false }
      end
    end

    # Force-push source_dir contents as a brand-new orphan commit on +branch+.
    def publish!(message: nil)
      files = publishable_files
      pdfs = files.select { |p| File.basename(p).end_with?(".pdf") }
      raise Error, "no PDFs in #{@source_dir}" if pdfs.empty?

      message ||= "Update post PDFs (#{Time.now.utc.strftime("%Y-%m-%d")})"
      url = resolve_remote_url

      Dir.mktmpdir("post-pdf-publish-") do |tmp|
        run!(["git", "init", "-q"], chdir: tmp)
        run!(["git", "checkout", "-q", "--orphan", @branch], chdir: tmp)

        files.each do |path|
          next if File.symlink?(path)
          next unless File.file?(path)

          base = File.basename(path)
          next unless safe_artifact_name?(base)

          FileUtils.cp(path, File.join(tmp, base))
        end

        File.write(File.join(tmp, "README.md"), branch_readme)

        # Every file here was chosen above. Without --force, git still reads the
        # user's default ignore file, and a dotfile rule there drops the manifest.
        run!(["git", "add", "--all", "--force"], chdir: tmp)
        env = {
          "GIT_AUTHOR_NAME" => "post-pdf-bot",
          "GIT_AUTHOR_EMAIL" => "bot@users.noreply.github.com",
          "GIT_COMMITTER_NAME" => "post-pdf-bot",
          "GIT_COMMITTER_EMAIL" => "bot@users.noreply.github.com"
        }
        run!(
          [
            "git",
            "-c", "user.name=post-pdf-bot",
            "-c", "user.email=bot@users.noreply.github.com",
            "-c", "commit.gpgsign=false",
            "commit", "--message=#{message}"
          ],
          chdir: tmp,
          env: env
        )

        run!(["git", "remote", "add", "--", "origin", url], chdir: tmp)
        tip = remote_branch_tip(tmp)
        lease = tip ? "--force-with-lease=refs/heads/#{@branch}:#{tip}" : "--force-with-lease=refs/heads/#{@branch}:"
        run!(
          ["git", "push", lease, "--", "origin", "HEAD:refs/heads/#{@branch}"],
          chdir: tmp,
          timeout: @network_timeout
        )

        count = Dir.glob(File.join(tmp, "*.pdf")).count { |p| !File.symlink?(p) && File.file?(p) }
        { branch: @branch, pdfs: count, message: message }
      end
    end

    def resolve_remote_url
      return @remote_url if @remote_url

      out, status = run_command(
        ["git", "remote", "get-url", "--", @remote],
        chdir: @repo_dir,
        isolate_config: false
      )
      raise Error, "cannot resolve remote #{@remote}" unless status.success?

      validate_remote_url!(out.strip)
    end

    def branch_readme
      <<~MD
        # post-pdfs

        Orphan branch of generated light/dark page PDFs for rgoswami.me.
        Single commit, force-pushed on each successful site build (same pattern
        as the CV repo `pdfs` branch).

        Do not edit by hand. Source of truth is the `src` branch builder
        (`lib/post_pdf`, `rake postPdf`).
      MD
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

    def validate_branch!(branch)
      b = branch.to_s
      if b.empty? || !b.match?(BRANCH_RE) || b.include?("..") || b.include?("//") ||
         b.end_with?("/", ".", ".lock") ||
         b.split("/").any? { |seg| seg.empty? || seg.start_with?(".") || seg.end_with?(".lock") }
        raise Error, "invalid branch name: #{b.inspect}"
      end
      if PROTECTED_BRANCHES.include?(b)
        raise Error, "refusing to use protected branch: #{b}"
      end

      b
    end

    def validate_remote!(remote)
      r = remote.to_s
      raise Error, "invalid remote name: #{r.inspect}" unless r.match?(REMOTE_RE)

      r
    end

    def validate_remote_url!(url)
      u = url.to_s.strip
      if u.empty? || u.start_with?("-") || u.match?(/[\x00-\x1f\x7f]/) || u.downcase.start_with?("ext::")
        raise Error, "invalid remote url: #{self.class.redact(u).inspect}"
      end

      u
    end

    def safe_artifact_name?(name)
      return false unless name.is_a?(String) && !name.empty?
      return false if name == "." || name == ".." || name.include?("/") || name.include?("\\") || name.include?("\0")

      name == "index.json" || name == ".manifest.json" || name.end_with?(".pdf")
    end

    def publishable_files
      tracked = manifest_tracked_pdfs
      if tracked
        files = tracked.dup
        %w[index.json .manifest.json].each do |meta_name|
          meta_path = File.join(@source_dir, meta_name)
          files << meta_path if !File.symlink?(meta_path) && File.file?(meta_path)
        end
        return files.uniq
      end

      files = []
      GLOB.each do |pattern|
        Dir.glob(File.join(@source_dir, pattern)).sort.each do |path|
          next if File.symlink?(path)
          next unless File.file?(path)
          next unless safe_artifact_name?(File.basename(path))

          files << path
        end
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

    def remote_branch_tip(tmp)
      out, status = run_command(
        ["git", "ls-remote", "--heads", "--", "origin", "refs/heads/#{@branch}"],
        chdir: tmp,
        timeout: @network_timeout
      )
      unless status.success?
        raise Error, "failed to query remote for #{@branch}: #{truncate_error(self.class.redact(out))}"
      end

      line = out.lines.first
      return nil unless line

      oid = line.split(/\s+/, 2).first
      oid&.match?(/\A[0-9a-f]{40,64}\z/) ? oid : nil
    end

    def parse_timeout(timeout)
      if timeout
        val = timeout.to_f
        return val if val.positive?
      end
      raw = ENV["POST_PDF_GIT_TIMEOUT_S"].to_s.strip
      return raw.to_i if raw.match?(/\A\d+\z/) && raw.to_i.positive?

      DEFAULT_TIMEOUT_S
    end

    def base_git_env(isolate_config: true)
      env = { "GIT_TERMINAL_PROMPT" => "0" }
      if isolate_config
        env["GIT_CONFIG_GLOBAL"] = File::NULL
        env["GIT_CONFIG_NOSYSTEM"] = "1"
      end
      env
    end

    def truncate_error(text)
      s = text.to_s
      return s if s.length <= MAX_ERROR_CHARS

      "#{s[0, MAX_ERROR_CHARS]}... (truncated)"
    end

    def run_command(argv, chdir:, env: {}, timeout: nil, isolate_config: true)
      full_env = ENV.to_h.merge(base_git_env(isolate_config: isolate_config)).merge(env)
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
          kill_process_group(pid)
          reap_quietly(pid)
          safe_argv = argv.map { |a| self.class.redact(a) }
          raise Error, "command timed out after #{timeout}s: #{safe_argv.inspect}"
        end
        sleep([0.05, remaining].min)
      end
    end

    def kill_process_group(pid)
      Process.kill("TERM", -pid)
      grace_deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + KILL_GRACE_S
      loop do
        return if Process.waitpid2(pid, Process::WNOHANG)
        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= grace_deadline

        sleep(0.05)
      end
      Process.kill("KILL", -pid)
    rescue Errno::ESRCH, Errno::EPERM, Errno::ECHILD
      nil
    end

    def reap_quietly(pid)
      Process.waitpid2(pid)
    rescue Errno::ECHILD
      nil
    end
  end
end
