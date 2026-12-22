# frozen_string_literal: true

require "cgi"
require "fileutils"
require "json"
require "securerandom"
require_relative "version"
require_relative "fingerprint"
require_relative "manifest"
require_relative "document"
require_relative "mathjax"
require_relative "sources"
require_relative "chromium"

module PostPdf
  # Incremental PDF builder. Only re-renders when digests change or outputs missing.
  class Builder
    Result = Struct.new(:built, :skipped, :removed, :errors, keyword_init: true)

    attr_reader :root, :out_dir, :work_dir, :manifest, :printer, :css_path, :font_dir, :force

    def initialize(
      root:,
      out_dir: nil,
      work_dir: nil,
      printer: nil,
      force: false,
      base_url: "https://rgoswami.me"
    )
      @root = File.expand_path(root)
      @out_dir = File.expand_path(out_dir || File.join(@root, "static/pdf"))
      @work_dir = File.expand_path(work_dir || File.join(@root, ".tmp/post-pdf"))
      @manifest = Manifest.new(File.join(@out_dir, ".manifest.json"))
      @printer = printer || Chromium.new
      @force = force
      @base_url = base_url
      site_css = File.join(@root, "assets/post-pdf/print.css")
      @css_path = if File.file?(site_css)
                    site_css
                  else
                    File.join(@root, "themes/hello-friend-ng-hz/assets/post-pdf/print.css")
                  end
      @font_dir = File.join(@root, "static/fonts/atkinson")
    end

    def run
      raise Chromium::Error, "chromium binary not found" unless @printer.available?

      FileUtils.mkdir_p(@out_dir)
      FileUtils.mkdir_p(@work_dir)

      raw_css = File.read(@css_path, encoding: "UTF-8")
      css_digest = Fingerprint.string_sha256(raw_css)
      css_text = prepared_css(raw_css)
      fonts_digest = compute_fonts_digest
      sources = Sources.new(@root)
      docs = sources.documents(base_url: @base_url)

      built = []
      skipped = []
      errors = sources.errors.dup

      # The PDFs of a page that cannot be read stay as they are.
      active_slugs = errors.map { |e| e["slug"] }
      seen_slugs = {}

      docs.each do |doc|
        if seen_slugs.key?(doc.slug)
          msg = "duplicate slug #{doc.slug}"
          warn "PostPdf::Builder: #{msg}"
          errors << { "slug" => doc.slug, "error" => msg }
          next
        end
        seen_slugs[doc.slug] = true
        active_slugs << doc.slug

        begin
          digest = digest_for(doc, css_digest, fonts_digest: fonts_digest)
          if !@force && !@manifest.stale?(doc.slug, digest, THEMES, @out_dir)
            skipped << doc.slug
            next
          end

          files = {}
          THEMES.each do |theme|
            rel = "#{doc.slug}-#{theme}.pdf"
            html_path = File.join(@work_dir, "#{doc.slug}-#{theme}.html")
            pdf_path = File.join(@out_dir, rel)
            File.write(html_path, doc.render_html(theme: theme, css_text: css_text))
            @printer.print(html_path, pdf_path)
            files[theme] = rel
          end
          # Antics uses the complete request to check a replay. Older manifests
          # only have the title used to mint the link, alongside the PDF.
          prior = @manifest[doc.slug] || {}
          @manifest.record!(doc.slug, {
            "short_link" => prior.fetch("short_link") { prior.slice("title", "year") },
            "digest" => digest,
            "kind" => doc.kind,
            "title" => doc.title,
            "files" => files,
            "url" => doc.url
          })
          built << doc.slug
        rescue StandardError => e
          errors << { "slug" => doc.slug, "error" => e.message }
        end
      end

      removed = prune!(active_slugs)
      @manifest.save!

      # Public index for Hugo partials / debugging
      write_index!

      Result.new(built: built, skipped: skipped, removed: removed, errors: errors)
    end

    def digest_for(doc, css_digest, fonts_digest: nil)
      fonts_hash = fonts_digest.nil? ? compute_fonts_digest : fonts_digest
      math_part = if doc.kind == "post" && MathJax.needed?(doc.body_html)
                    {
                      "src" => MathJax.script_src,
                      "sri" => MathJax.script_sri,
                      "inline_dollar" => MathJax.inline_dollar?(doc.body_html)
                    }
                  end

      Fingerprint.document_digest(
        "slug" => doc.slug,
        "kind" => doc.kind,
        "title" => doc.title,
        "meta" => doc.meta_line,
        "url" => doc.url,
        "banner_note" => doc.banner_note.to_s,
        "body" => Fingerprint.string_sha256(canonicalize_html(doc.body_html) + doc.figure_css + doc.plot_filter),
        "assets" => asset_digests(doc.body_html),
        "css" => css_digest,
        "fonts" => fonts_hash,
        "mathjax" => math_part,
        "themes" => THEMES
      )
    end

    def prepared_css(raw = nil)
      source = raw || File.read(@css_path, encoding: "UTF-8")
      font_uri = Chromium.file_uri(@font_dir)
      source.gsub("FONTDIR") { font_uri }
    end

    def prune!(active_slugs)
      return [] if active_slugs.nil? || active_slugs.empty?

      out_prefix = File.join(File.expand_path(@out_dir), "")
      removed = []
      (@manifest.slugs - active_slugs).each do |slug|
        entry = @manifest[slug]
        files = entry.is_a?(Hash) ? entry["files"] : nil
        (files.is_a?(Hash) ? files.values : []).each do |rel|
          next unless safe_output_rel?(rel)

          path = File.expand_path(rel, @out_dir)
          next unless path.start_with?(out_prefix)
          next if File.symlink?(path)

          FileUtils.rm_f(path)
        end
        @manifest.delete!(slug)
        removed << slug
      end
      removed
    end

    def write_index!
      index = {
        "version" => TEMPLATE_VERSION,
        "themes" => THEMES,
        "entries" => @manifest.entries
      }
      target = File.join(@out_dir, "index.json")
      tmp = File.join(@out_dir, ".index.json.tmp.#{Process.pid}.#{SecureRandom.hex(6)}")
      File.write(tmp, JSON.pretty_generate(index) + "\n")
      File.rename(tmp, target)
    rescue StandardError
      FileUtils.rm_f(tmp) if tmp && File.exist?(tmp)
      raise
    end

    private

    def safe_output_rel?(rel)
      rel.is_a?(String) &&
        !rel.empty? &&
        !rel.include?("/") &&
        !rel.include?("\\") &&
        !rel.include?("\0") &&
        rel != "." &&
        rel != ".."
    end

    def canonicalize_html(html)
      prefixes = [@root]
      real_root = begin
        File.realpath(@root)
      rescue SystemCallError
        nil
      end
      prefixes << real_root if real_root && real_root != @root

      result = html.to_s
      prefixes.uniq.each do |prefix|
        uri_prefix = Chromium.file_uri(prefix)
        raw_prefix = "file://#{prefix}"
        result = result.gsub(uri_prefix) { "file://<ROOT>" }
        result = result.gsub(raw_prefix) { "file://<ROOT>" } if raw_prefix != uri_prefix
      end
      result
    end

    def asset_digests(html)
      uris = html.to_s.scan(%r{file://[^"'\s<>)]+}).uniq
      digests = {}
      uris.each do |raw_uri|
        unescaped = CGI.unescapeHTML(raw_uri)
        encoded_path = unescaped.delete_prefix("file://")
        path = encoded_path.b.gsub(/%([0-9A-Fa-f]{2})/) { [Regexp.last_match(1).to_i(16)].pack("C") }
                           .force_encoding(Encoding::UTF_8)
        next unless File.file?(path)

        digests[canonical_asset_key(path)] = Fingerprint.file_sha256(path)
      end
      digests.sort.to_h
    end

    def canonical_asset_key(path)
      abs = File.expand_path(path)
      root_prefix = File.join(@root, "")
      return abs.delete_prefix(root_prefix) if abs.start_with?(root_prefix)

      real_root = begin
        File.realpath(@root)
      rescue SystemCallError
        nil
      end
      real_abs = begin
        File.realpath(abs)
      rescue SystemCallError
        nil
      end
      if real_root && real_abs && real_abs.start_with?(File.join(real_root, ""))
        return real_abs.delete_prefix(File.join(real_root, ""))
      end

      File.basename(abs)
    end

    def compute_fonts_digest
      return "" unless File.directory?(@font_dir)

      font_prefix = File.join(File.expand_path(@font_dir), "")
      pairs = Dir.glob(File.join(@font_dir, "**", "*")).sort.filter_map do |path|
        next if File.symlink?(path) || !File.file?(path)

        rel = File.expand_path(path).delete_prefix(font_prefix)
        [rel, Fingerprint.file_sha256(path)]
      end
      return "" if pairs.empty?

      Fingerprint.string_sha256(JSON.generate(pairs))
    end
  end
end
