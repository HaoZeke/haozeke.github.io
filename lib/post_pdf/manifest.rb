# frozen_string_literal: true

require "fileutils"
require "json"
require "securerandom"
require "time"

module PostPdf
  # On-disk map of slug → {digest, themes → paths, kind, ...}.
  class Manifest
    attr_reader :path, :entries

    def initialize(path)
      @path = path.to_s
      @entries = {}
      load!
    end

    def load!
      if File.file?(@path)
        data = JSON.parse(File.read(@path, encoding: "UTF-8"))
        entries = data.is_a?(Hash) ? data["entries"] : nil
        if entries.is_a?(Hash)
          @entries = entries
        else
          warn "PostPdf::Manifest: invalid manifest structure in #{@path}; starting empty"
          @entries = {}
        end
      else
        @entries = {}
      end
      self
    rescue JSON::ParserError => e
      warn "PostPdf::Manifest: corrupt manifest #{@path} (#{e.message}); starting empty"
      @entries = {}
      self
    end

    def [](slug)
      @entries[slug]
    end

    def record!(slug, entry)
      @entries[slug] = entry
    end

    def delete!(slug)
      @entries.delete(slug)
    end

    def slugs
      @entries.keys
    end

    def save!
      dir = File.dirname(@path)
      FileUtils.mkdir_p(dir)
      payload = {
        "version" => 1,
        "updated" => Time.now.utc.iso8601,
        "entries" => @entries
      }
      tmp = File.join(dir, ".#{File.basename(@path)}.tmp.#{Process.pid}.#{SecureRandom.hex(6)}")
      File.write(tmp, JSON.pretty_generate(payload) + "\n")
      File.rename(tmp, @path)
    rescue StandardError
      FileUtils.rm_f(tmp) if tmp && File.exist?(tmp)
      raise
    end

    def stale?(slug, digest, themes, out_dir)
      entry = @entries[slug]
      return true unless entry.is_a?(Hash)
      return true if entry["digest"] != digest

      out_prefix = File.join(File.expand_path(out_dir), "")
      themes.any? do |theme|
        rel = entry.dig("files", theme)
        next true unless safe_rel?(rel)

        file_path = File.expand_path(rel, out_dir)
        next true unless file_path.start_with?(out_prefix)
        next true if File.symlink?(file_path)

        !File.file?(file_path) || !File.size(file_path).positive?
      end
    end

    private

    def safe_rel?(rel)
      rel.is_a?(String) &&
        !rel.empty? &&
        !rel.include?("/") &&
        !rel.include?("\\") &&
        !rel.include?("\0") &&
        rel != "." &&
        rel != ".."
    end
  end
end
