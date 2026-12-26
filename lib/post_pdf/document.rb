# frozen_string_literal: true

require "cgi"
require "date"
require "time"
require_relative "markdown"
require_relative "mathjax"
require_relative "pages"
require_relative "version"

module PostPdf
  # Builds print-ready HTML documents for a given theme.
  class Document
    SITE_LABEL = "rgoswami.me"

    attr_reader :kind, :slug, :title, :meta_line, :url, :body_html, :banner_note, :license

    def initialize(kind:, slug:, title:, meta_line:, url:, body_html:, banner_note: nil, license: nil)
      @kind = kind.to_s
      @slug = slug.to_s
      @title = title.to_s
      @meta_line = meta_line.to_s
      @url = url.to_s
      @body_html = body_html.to_s
      @banner_note = banner_note
      @license = license
    end

    def self.from_post(path, base_url: "https://rgoswami.me", root: nil)
      require_relative "front_matter"
      raw = File.read(path, encoding: "UTF-8")
      meta, body = FrontMatter.parse(raw)
      return nil if truthy?(meta["draft"])
      return nil if meta.key?("pdf") && !truthy?(meta["pdf"])
      return nil if meta["params"].is_a?(Hash) && meta["params"].key?("postPdf") && !truthy?(meta["params"]["postPdf"])

      abs_path = File.expand_path(path)
      site_root = root ? File.expand_path(root) : site_root_for(abs_path)
      slug = slug_for(abs_path)
      url = Pages.url(abs_path, root: site_root, base_url: base_url) || "#{base_url.to_s.chomp("/")}/posts/#{slug}/"

      title = meta["title"] || slug
      raw_authors = meta["author"]
      if raw_authors.nil? || (raw_authors.respond_to?(:empty?) && raw_authors.empty?)
        raw_authors = meta["authors"]
      end
      authors = Array(raw_authors).map(&:to_s).map(&:strip).reject(&:empty?).join(", ")
      authors = "Rohit Goswami" if authors.empty?
      date = format_date(meta["date"])
      tags = Array(meta["tags"]).first(6).join(" · ")
      meta_bits = [authors, date, tags].reject { |s| s.nil? || s.empty? }
      series = Array(meta["series"]).first
      section = url.include?("/snippets/") ? "snippets" : "posts"
      banner = series ? series.to_s : section

      new(
        kind: "post",
        slug: slug,
        title: title,
        meta_line: meta_bits.join(" · "),
        url: url,
        body_html: Markdown.to_html(
          body,
          root: site_root,
          base_url: base_url,
          page_dir: File.dirname(abs_path),
          page_url: url
        ),
        banner_note: banner,
        license: license_for(meta, root: site_root)
      )
    end

    # The license of a page is its own, or else that of one of its categories, or else that of the site, as in
    # layouts/partials/license.html of the theme. "license: false" stands for a page without one.
    def self.license_for(meta, root:)
      return meta["license"] || nil if meta.key?("license")

      Array(meta["categories"]).each do |name|
        page = File.join(root, "content/categories", name.to_s.strip.downcase.gsub(/\s+/, "-"), "_index.md")
        next unless File.file?(page)

        category, = FrontMatter.parse(File.read(page, encoding: "UTF-8"))
        return category["license"] || nil if category.key?("license")
      end

      config = File.join(root, "config.toml")
      File.read(config, encoding: "UTF-8")[/^[ \t]*license[ \t]*=[ \t]*"([^"]+)"/, 1] if File.file?(config)
    end
    private_class_method :license_for

    def self.site_root_for(path)
      start_dir = File.expand_path(File.dirname(path))
      dir = start_dir
      # content/posts/foo.md → site root
      6.times do
        return dir if File.file?(File.join(dir, "hugo.toml")) ||
                      File.file?(File.join(dir, "config.toml")) ||
                      File.directory?(File.join(dir, "static")) ||
                      File.directory?(File.join(dir, "content"))

        parent = File.dirname(dir)
        break if parent == dir

        dir = parent
      end
      start_dir
    end
    private_class_method :site_root_for

    def self.from_packages(yaml_path, base_url: "https://rgoswami.me")
      require "yaml"
      loaded = YAML.safe_load(File.read(yaml_path, encoding: "UTF-8"), permitted_classes: [Date, Time, DateTime])
      data = loaded.is_a?(Hash) ? loaded : {}
      ecosystems = Array(data["ecosystems"])
      retired = data["retired"].is_a?(Hash) ? data["retired"] : {}
      total = ecosystems.sum { |e| Array(e["packages"]).size }
      retired_n = Array(retired["registries"]).sum { |r| Array(r["packages"]).size }

      # Dense ledger: section headers + fixed-column tables. No repeated blurbs.
      body = +%(<div class="catalog">)
      ecosystems.each do |eco|
        pkgs = Array(eco["packages"])
        next if pkgs.empty?

        body << %(<section class="catalog-section">)
        body << %(<h2 class="eco-head">#{h(eco["name"])} <span class="eco-n">#{pkgs.size}</span></h2>)
        body << catalog_table(pkgs)
        body << %(</section>)
      end

      if retired_n.positive?
        body << %(<section class="catalog-section catalog-section--retired">)
        body << %(<h2 class="eco-head">Retired <span class="eco-n">#{retired_n}</span></h2>)
        Array(retired["registries"]).each do |reg|
          pkgs = Array(reg["packages"])
          next if pkgs.empty?

          note = reg["note"].to_s.strip
          body << %(<h3 class="reg-head">#{h(reg["name"])} <span class="eco-n">#{pkgs.size}</span></h3>)
          body << %(<p class="catalog-note">#{h(note)}</p>) unless note.empty?
          body << catalog_table(pkgs, retired: true)
        end
        body << %(</section>)
      end
      body << %(</div>)

      new(
        kind: "catalog",
        slug: "packages",
        title: data["title"] || "Packages",
        meta_line: [
          data["updated"] && "updated #{data["updated"]}",
          "#{total} package#{'s' unless total == 1}",
          "#{ecosystems.size} ecosystem#{'s' unless ecosystems.size == 1}",
          (retired_n.positive? ? "#{retired_n} retired" : nil)
        ].compact.join(" · "),
        url: "#{base_url.to_s.chomp("/")}/packages/",
        body_html: body,
        banner_note: "packages"
      )
    end

    def self.catalog_table(pkgs, retired: false)
      return %(<p class="catalog-note">(empty)</p>) if pkgs.empty?

      rows = pkgs.map do |p|
        name = h(p["name"])
        ver = h(p["version"] || p["last_touched"] || "—")
        summary = h(p["summary"] || "—")
        %(<tr><td class="pkg-name">#{name}</td><td class="pkg-ver">#{ver}</td><td class="pkg-sum">#{summary}</td></tr>)
      end
      col2 = retired ? "touched" : "version"
      <<~HTML
        <table class="catalog-table">
          <colgroup>
            <col class="col-name" />
            <col class="col-ver" />
            <col class="col-sum" />
          </colgroup>
          <thead>
            <tr><th scope="col">package</th><th scope="col">#{col2}</th><th scope="col">summary</th></tr>
          </thead>
          <tbody>
            #{rows.join("\n")}
          </tbody>
        </table>
      HTML
    end

    # Write-access ledger PDF. Reads the *public* artifact from
    # PostPdf::WriteAccess (aggregates may include private counts; listed
    # names are public only). Defense-in-depth: still strip private/internal,
    # and owners without a public repository.
    def self.from_write_access(json_path, base_url: "https://rgoswami.me")
      require "json"
      data = JSON.parse(File.read(json_path, encoding: "UTF-8"))
      # If someone fed a full inventory by mistake, scrub first.
      data = WriteAccess.public_payload(data) if write_access_needs_scrub?(data)

      forges = Array(data["forges"])
      notables = Array(data["notables"]).reject { |n| WriteAccess.private_repo?(n) }
      generated = data["generated"]
      total = data["total"] || forges.sum { |f| f["total"] || 0 }
      public_total = data["public_total"] || forges.sum { |f| f["public_total"] || 0 }
      private_total = data["private_total"] || forges.sum { |f| f["private_total"] || 0 }
      org_n = data["org_count"] || forges.sum { |f| f["org_count"] || Array(f["orgs"]).size }
      forge_n = data["forge_count"] || forges.size

      body = +%(<div class="catalog catalog--write-access">)
      body << %(<p class="catalog-note">Listed names are public. Private repositories, and owners that have no others, appear only in aggregate counts.</p>)

      unless notables.empty?
        body << %(<section class="catalog-section">)
        body << %(<h2 class="eco-head">Notables <span class="eco-n">#{notables.size}</span></h2>)
        body << notables_table(notables)
        body << %(</section>)
      end

      forges.each do |forge|
        orgs = Array(forge["orgs"]).sort_by { |o| -(o["count"] || 0) }
        forge_total = forge["total"] || orgs.sum { |o| o["count"] || 0 }
        next if forge_total.zero?

        forge_priv = forge["private_total"] || orgs.sum { |o| o["private_count"] || 0 }
        body << %(<section class="catalog-section">)
        body << %(<h2 class="eco-head">#{h(forge["name"] || forge["id"])} <span class="eco-n">#{forge_total}</span></h2>)
        if forge_priv.positive?
          body << %(<p class="catalog-note">#{forge_priv} private (not listed by name)</p>)
        end
        orgs.each do |org|
          repos = Array(org["repos"]).reject { |r| WriteAccess.private_repo?(r) }
                    .sort_by { |r| r["name"].to_s.downcase }
          next if repos.empty?

          count = org["count"] || (repos.size + (org["private_count"] || 0))
          priv = org["private_count"] || 0
          body << %(<h3 class="reg-head">#{h(org["org"])} <span class="eco-n">#{count}</span></h3>)
          if priv.positive?
            body << %(<p class="catalog-note">#{priv} private (not listed)</p>)
          end
          body << repos_table(repos)
        end
        body << %(</section>)
      end

      body << %(</div>)

      meta_bits = [
        generated && "updated #{generated}",
        "#{total} repo#{'s' unless total == 1}",
        "#{public_total} public",
        (private_total.positive? ? "#{private_total} private" : nil),
        "#{org_n} org#{'s' unless org_n == 1}",
        "#{forge_n} forge#{'s' unless forge_n == 1}"
      ].compact

      new(
        kind: "catalog",
        slug: "write-access",
        title: "Write access",
        meta_line: meta_bits.join(" · "),
        url: "#{base_url.to_s.chomp("/")}/packages/#pkg-eco-upstream",
        body_html: body,
        banner_note: "write access"
      )
    end

    def self.write_access_needs_scrub?(data)
      return true if Array(data["notables"]).any? { |n| WriteAccess.private_repo?(n) }

      Array(data["forges"]).any? do |f|
        Array(f["orgs"]).any? do |o|
          Array(o["repos"]).any? { |r| WriteAccess.private_repo?(r) }
        end
      end
    end
    private_class_method :write_access_needs_scrub?

    def self.notables_table(notables)
      notables = Array(notables).reject { |n| WriteAccess.private_repo?(n) }
      rows = notables.map do |n|
        name = h(n["name"] || n["full_name"])
        forge = h(n["forge"] || "—")
        access = h(n["access"] || "write")
        %(<tr><td class="pkg-name">#{name}</td><td class="pkg-ver">#{forge}</td><td class="pkg-sum">#{access}</td></tr>)
      end
      <<~HTML
        <table class="catalog-table catalog-table--wa-notable">
          <colgroup>
            <col class="col-name" />
            <col class="col-ver" />
            <col class="col-sum" />
          </colgroup>
          <thead>
            <tr><th scope="col">repository</th><th scope="col">forge</th><th scope="col">access</th></tr>
          </thead>
          <tbody>
            #{rows.join("\n")}
          </tbody>
        </table>
      HTML
    end

    def self.repos_table(repos)
      # Callers must already exclude private/internal; drop any that slipped through.
      repos = Array(repos).reject { |r| WriteAccess.private_repo?(r) }
      return %(<p class="catalog-note">(empty)</p>) if repos.empty?

      rows = repos.map do |r|
        name = h(r["name"] || r["full_name"])
        access = h(r["access"] || "write")
        %(<tr><td class="pkg-name">#{name}</td><td class="pkg-ver">#{access}</td></tr>)
      end
      <<~HTML
        <table class="catalog-table catalog-table--wa-repos">
          <colgroup>
            <col class="col-name" />
            <col class="col-ver" />
          </colgroup>
          <thead>
            <tr><th scope="col">repository</th><th scope="col">access</th></tr>
          </thead>
          <tbody>
            #{rows.join("\n")}
          </tbody>
        </table>
      HTML
    end

    def self.h(str)
      CGI.escapeHTML(str.to_s)
    end

    def self.truthy?(val)
      case val
      when true then true
      when false, nil then false
      else
        %w[1 true yes on].include?(val.to_s.strip.downcase)
      end
    end

    def self.format_date(val)
      return "" if val.nil? || val.to_s.empty?

      t = val.is_a?(Time) || val.is_a?(Date) ? val : Time.parse(val.to_s)
      t.strftime("%Y-%m-%d")
    rescue ArgumentError
      val.to_s
    end

    # Hugo section/_index.md → parent folder; posts/foo.md → foo
    def self.slug_for(path)
      base = File.basename(path, ".*")
      return File.basename(File.dirname(path)) if base == "index"

      base
    end

    def plot_filter
      return "" unless body_html.match?(/<figure class="(?:pdf-figure )?plot"/)

      path = File.join(__dir__, "../../themes/hello-friend-ng-hz/assets/figures/plot-ink.svg")
      @plot_filter ||= File.read(path, encoding: "UTF-8")
    end

    def figure_css
      return "" unless body_html.match?(/<figure class="(?:pdf-figure )?(?:diagram|plot|drawing|paired-plot)"/)

      @figure_css ||= begin
        site_css = File.join(__dir__, "../../assets/post-pdf/figures.css")
        path = File.file?(site_css) ? site_css : File.join(__dir__, "../../themes/hello-friend-ng-hz/assets/post-pdf/figures.css")
        css = File.read(path, encoding: "UTF-8")
        if body_html.include?('class="pdf-figure paired-plot"')
          css += <<~CSS

            .paired-plot img { max-height: 205mm; object-fit: contain; }
            .theme-light .paired-plot .for-dark, .theme-dark .paired-plot .for-light { display: none; }
          CSS
        end
        css
      end
    end

    # The name of a license of Creative Commons says where its text is.
    def license_html
      return "" unless license

      name = self.class.h(license)
      terms, version = license.to_s.match(/\ACC (BY(?:-NC)?(?:-ND|-SA)?) (\d\.\d)\z/)&.captures
      return "<span>#{name}</span>" unless terms

      %(<span><a href="https://creativecommons.org/licenses/#{terms.downcase}/#{version}/">#{name}</a></span>)
    end

    def render_html(theme:, css_text:)
      raise ArgumentError, "unknown theme #{theme}" unless THEMES.include?(theme.to_s)

      theme = theme.to_s
      note = [banner_note, theme, "Atkinson Hyperlegible"].compact.join(" · ")
      math = if kind == "post" && MathJax.needed?(body_html)
               MathJax.head_tags(inline_dollar: MathJax.inline_dollar?(body_html))
             else
               ""
             end
      <<~HTML
        <!DOCTYPE html>
        <html lang="en">
        <head>
          <meta charset="utf-8" />
          <title>#{self.class.h(title)}</title>
          <style>
        #{css_text}
        #{figure_css}
          </style>
          #{math}
        </head>
        <body class="theme-#{theme} kind-#{kind}">
          #{plot_filter if theme == "dark"}
          <article class="pdf-page">
            <div class="pdf-banner">
              <strong>#{SITE_LABEL}</strong>
              <span>#{self.class.h(note)}</span>
            </div>
            <h1>#{self.class.h(title)}</h1>
            <p class="pdf-meta">#{self.class.h(meta_line)}</p>
            #{body_html}
            <div class="pdf-footer">
              <span>#{self.class.h(url)}</span>
              #{license_html}
              <span>template v#{TEMPLATE_VERSION}</span>
            </div>
          </article>
        </body>
        </html>
      HTML
    end
  end
end
