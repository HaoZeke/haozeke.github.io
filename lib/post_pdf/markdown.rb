# frozen_string_literal: true

require "cgi"
require "digest"
require "set"
require_relative "pages"
require_relative "site_gfm"

module PostPdf
  module Markdown
    module_function

    ALLOWED_IMAGE_EXTS = %w[.png .jpg .jpeg .gif .webp .svg .avif].freeze

    # A fence in a list item is indented as far as the text of the item.
    CODE_PAT = <<~'RE'.freeze
      (?<code>
        ^(?<bt_indent>[ \t]*)(?<bt_fence>\x60{3,})[^\n\x60]*\r?\n.*?^(?:\k<bt_indent>)?[ ]{0,3}\k<bt_fence>\x60*[ \t]*\r?$
        | ^(?<tl_indent>[ \t]*)(?<tl_fence>~{3,})[^\n]*\r?\n.*?^(?:\k<tl_indent>)?[ ]{0,3}\k<tl_fence>~*[ \t]*\r?$
        | (?<ticks>\x60+)[^\n]*?\k<ticks>
        | (?i:<(?<ctag>pre|code)\b[^>]*>.*?<\/\k<ctag>>)
      )
    RE

    FIGURE_RE = /\{\{[<%]\s*(?:figure|paired-plot)\s+(.*?)\s*[>%]\}\}/m
    FIGURE_OR_CODE_RE = /#{CODE_PAT}|(?<figure>\{\{[<%]\s*(?:figure|paired-plot)\s+(?<fig_attrs>.*?)\s*[>%]\}\})/mx
    PAGE_REF_OR_CODE_RE = /
      #{CODE_PAT}
      | \{\{[<%]\s*(?:rel)?ref\s+"(?<page>[\w.\/-]*)(?<anchor>\#[^"\s]*)?"\s*[>%]\}\}
    /mx
    SHORTCODE_OR_CODE_RE = /#{CODE_PAT}|(?<shortcode>\{\{[<%].*?[>%]\}\})/mx
    BOX_OR_CODE_RE = /
      #{CODE_PAT}
      | \{\{[<%]\s*(?<box_end>\/\s*)?(?<box>tab|sidenote)\b(?<box_attrs>.*?)[>%]\}\}
    /mx
    EMBED_OR_CODE_RE = /
      #{CODE_PAT}
      | \{\{[<%]\s*youtube\s+(?:id=)?"?(?<video>[\w-]+)"?.*?[>%]\}\}
      | (?i:<iframe\b(?<frame>(?:"[^"]*"|'[^']*'|[^>"'])*)>.*?<\/iframe>)
    /mx
    YOUTUBE_EMBED_RE = %r{\Ahttps?://www\.youtube(?:-nocookie)?\.com/embed/(?!videoseries\b|live_stream\b)([\w-]+).*\z}m
    COLLAPSE_NL_OR_CODE_RE = /#{CODE_PAT}|\r?\n(?:\r?\n){2,}/mx
    MD_IMG_OR_CODE_RE = /#{CODE_PAT}|!\[(?<img_alt>[^\]]*)\]\((?<img_src>[^)\s]+)(?:[ \t]+"(?<img_title>[^"]*)")?\)/mx
    IMG_TAG_RE = /<img\b((?:"[^"]*"|'[^']*'|[^>"'])*)>/im
    ATTR_TOKEN_RE = /(?:\A|\s)([a-zA-Z][\w:-]*)\s*=\s*(?:"((?:\\.|[^"\\])*)"|'((?:\\.|[^'\\])*)')/

    # Convert Markdown (+ Hugo figure shortcodes) to HTML for PDF printing.
    # +root+ is the site root so /ox-hugo/... resolves to static/public files.
    # +page_url+ is the address of the page, where its relative links start.
    def to_html(text, root: nil, base_url: "https://rgoswami.me", page_dir: nil, page_url: "#{base_url}/")
      allowed_file_uris = Set.new
      body = expand_figures(
        text.to_s,
        root: root,
        base_url: base_url,
        page_dir: page_dir,
        allowed_file_uris: allowed_file_uris
      )
      body = link_embeds(body)
      body = resolve_page_refs(body, root: root, base_url: base_url)
      body = unfold_boxes(body)
      body = scrub_remaining_shortcodes(body)
      body = rewrite_markdown_images(
        body,
        root: root,
        base_url: base_url,
        page_dir: page_dir,
        allowed_file_uris: allowed_file_uris
      )
      body, math_slots = prepare_markdown(body)
      html = Kramdown::Document.new(body, input: "SiteGfm", hard_wrap: false, syntax_highlighter: nil).to_html
      html = restore_math(html, math_slots)
      html = unfold_details(html)
      html = absolute_links(html, base_url: base_url, page_url: page_url)
      rewrite_html_img_srcs(
        html,
        root: root,
        base_url: base_url,
        page_dir: page_dir,
        allowed_file_uris: allowed_file_uris
      )
    end

    # ox-hugo quotes Markdown punctuation in TeX. Keep an entire environment
    # together, including its alignment marks, without touching literal code.
    TOKENS = /
      #{CODE_PAT}
      | \\begin\{(?<environment>(?:align|equation|gather|multline)(?:\\?\*)?)\}
        .*?\\end\{\k<environment>\}
      | \\{1,2}\[.+?\\{1,2}\]
      | \\{1,2}\(.+?\\{1,2}\)
      | \$\$.+?\$\$
      | (?<definition>^\[\^fn:[\w-]+\]:)
      | (?<note>\[\^fn:[\w-]+\])
      | (?<bold>(?<![*\\])\*{4}(?=[^\s*])|(?<=[^\s*])\*{4}(?!\*))
    /mx

    # Kramdown footnote names accept letters, digits, underscores and hyphens.
    # Convert the Org prefix on both references and definitions.
    # Org writes doubled asterisks as ****word****, which is bold text on the site.
    def prepare_markdown(text)
      # The mark stays in the id of a heading, so the same text always gets the same mark.
      nonce = Digest::SHA256.hexdigest(text)[0, 16]
      nonce = Digest::SHA256.hexdigest(nonce)[0, 16] while text.include?(nonce)
      slots = []
      body = text.gsub(TOKENS) do |token|
        match = Regexp.last_match
        next token if match[:code]
        # A definition following an indented line needs a paragraph break.
        next "\n" + token.sub("[^fn:", "[^org-fn-") if match[:definition]
        next token.sub("[^fn:", "[^org-fn-") if match[:note]
        next "**" if match[:bold]

        placeholder = math_token(slots.size, nonce)
        slots << [placeholder, normalize_tex(token)]
        placeholder
      end
      [body, slots]
    end

    def math_token(i, nonce = "MATH")
      "XPOSTPDF#{nonce}X#{i}X"
    end

    def restore_math(html, slots)
      slots.each_with_index do |entry, i|
        placeholder, tex = entry.is_a?(Array) ? entry : [math_token(i), entry]
        escaped = CGI.escapeHTML(tex)
        html = html.gsub(placeholder) { escaped }
      end
      html
    end

    # Markdown takes the backslash from in front of a punctuation mark, so ox-hugo writes \\% for \%
    # and \\\\ for the end of a row. One pass from left to right gives the TeX back, as on the pages
    # of the site. Between \( and \) with a single backslash only the marks of emphasis are quoted.
    def normalize_tex(tex)
      quoted = tex.match?(/\A\\[(\[]/) ? /\\([_*^])/ : /\\([!-\/:-@\[-`{-~])/
      tex.gsub(quoted) { Regexp.last_match(1) }
    end

    # Expand {{< figure src="..." caption="..." >}} into HTML figures outside code.
    def expand_figures(text, root: nil, base_url: "https://rgoswami.me", page_dir: nil, allowed_file_uris: nil)
      text.gsub(FIGURE_OR_CODE_RE) do |token|
        match = Regexp.last_match
        next token if match[:code]

        attrs = match[:fig_attrs]
        src = attr_value(attrs, "src")
        next "" if src.nil? || src.empty?

        href = resolve_asset(src, root: root, base_url: base_url, page_dir: page_dir)
        next "" if href.empty?

        allowed_file_uris << href if allowed_file_uris && href.start_with?("file://")
        caption = attr_value(attrs, "caption")
        caption = clean_caption(caption) if caption
        cap_html = caption && !caption.empty? ? "<figcaption markdown=\"span\">#{caption}</figcaption>" : ""
        alt = attr_value(attrs, "alt") || plain_caption(caption)
        kind = attr_value(attrs, "class")
        if kind == "paired-plot" && src.match?(%r{\A/ox-hugo/[\w-]+\.(?:png|webp)\z})
          variant = src.sub(/(\.[^.]+)\z/) { |extension| "-dark#{extension}" }
          dark = resolve_asset(variant, root: root, base_url: base_url, page_dir: page_dir)
          allowed_file_uris << dark if allowed_file_uris && dark.start_with?("file://")
          images = { "light" => href, "dark" => dark }.map do |theme, url|
            %(<img class="for-#{theme}" src="#{CGI.escapeHTML(url)}" alt="#{CGI.escapeHTML(alt)}" />)
          end
          next %(<figure class="pdf-figure paired-plot">#{images.join}#{cap_html}</figure>\n\n)
        end

        classes = %w[diagram plot drawing].include?(kind) ? "pdf-figure #{kind}" : "pdf-figure"
        %(<figure class="#{classes}"><img src="#{CGI.escapeHTML(href)}" alt="#{CGI.escapeHTML(alt)}" />#{cap_html}</figure>\n\n)
      end
    end

    # Paper plays no videos, and a frame prints as an empty box. Link to what they show.
    def link_embeds(text)
      text.gsub(EMBED_OR_CODE_RE) do |token|
        match = Regexp.last_match
        next token if match[:code]

        attrs = match[:frame]
        url = attrs ? CGI.unescapeHTML(attr_value(attrs, "src").to_s) : "https://www.youtube.com/embed/#{match[:video]}"
        url = "https:#{url}" if url.start_with?("//")
        next "" unless url.match?(%r{\Ahttps?://}i)

        url = url.sub(YOUTUBE_EMBED_RE, 'https://www.youtube.com/watch?v=\1')
        title = attrs ? CGI.unescapeHTML(attr_value(attrs, "title") || url) : "Video on YouTube"
        %(<p><a href="#{CGI.escapeHTML(url)}">#{CGI.escapeHTML(title)}</a></p>\n\n)
      end
    end

    # Replace {{< relref "name" >}} by the address of that page.
    def resolve_page_refs(text, root:, base_url:)
      text.gsub(PAGE_REF_OR_CODE_RE) do |token|
        match = Regexp.last_match
        next token if match[:code]
        next match[:anchor].to_s if match[:page].empty?

        url = Pages.find(match[:page], root: root, base_url: base_url)
        url ? "#{url}#{match[:anchor]}" : token
      end
    end

    # Paper has room for the code of all tabs, one below the other with its label, and for a
    # sidenote as a box between the paragraphs.
    def unfold_boxes(text)
      text.gsub(BOX_OR_CODE_RE) do |token|
        match = Regexp.last_match
        next token if match[:code]
        next match[:box] == "tab" ? "" : "\n</details>\n\n" if match[:box_end]

        label = attr_value(match[:box_attrs], "label")
        next %(<p class="code-title">#{CGI.escapeHTML(label || "Tab")}</p>\n\n) if match[:box] == "tab"

        %(<details class="sidenote">\n<summary>#{CGI.escapeHTML(label || "Note")}</summary>\n\n)
      end
    end

    # A closed block prints without its content.
    def unfold_details(html)
      html.gsub(/<details\b(?![^>]*\sopen\b)/i, "<details open")
    end

    # A PDF is read away from the site, so links within the site need its address.
    # A link without an address leads nowhere and becomes text.
    def absolute_links(html, base_url:, page_url:)
      html.gsub(%r{<a\b[^>]*?\shref=""[^>]*>(.*?)</a>}mi, '\1')
          .gsub(%r{(<a\b[^>]*?\shref=")(?![a-z][a-z0-9+.-]*:|#)(//?)?}i) do
        before, slashes = Regexp.last_match.captures
        start = { "//" => "https://", "/" => "#{base_url.to_s.chomp("/")}/" }.fetch(slashes, page_url)
        "#{before}#{CGI.escapeHTML(start)}"
      end
    end

    def scrub_remaining_shortcodes(text)
      removed = false
      t = text.gsub(SHORTCODE_OR_CODE_RE) do |token|
        next token if Regexp.last_match[:code]

        removed = true
        ""
      end
      return t unless removed

      t.gsub(COLLAPSE_NL_OR_CODE_RE) { |tok| Regexp.last_match[:code] ? tok : "\n\n" }
    end

    # Rewrite markdown image URLs before kramdown, skipping code blocks and spans.
    def rewrite_markdown_images(text, root: nil, base_url: "https://rgoswami.me", page_dir: nil, allowed_file_uris: nil)
      text.gsub(MD_IMG_OR_CODE_RE) do |token|
        match = Regexp.last_match
        next token if match[:code]

        alt = match[:img_alt]
        src = match[:img_src]
        title = match[:img_title]
        href = resolve_asset(src, root: root, base_url: base_url, page_dir: page_dir)
        next "" if href.empty?

        allowed_file_uris << href if allowed_file_uris && href.start_with?("file://")
        title ? "![#{alt}](#{href} \"#{title}\")" : "![#{alt}](#{href})"
      end
    end

    # Rewrite any remaining relative <img src="/..."> after kramdown, escape src,
    # and strip loading="lazy" (which causes blank images in headless PDF print).
    def rewrite_html_img_srcs(html, root: nil, base_url: "https://rgoswami.me", page_dir: nil, allowed_file_uris: nil)
      html.gsub(IMG_TAG_RE) do
        raw_attrs = Regexp.last_match(1)
        trailing_slash = raw_attrs.end_with?("/") ? "/" : ""
        attr_body = trailing_slash.empty? ? raw_attrs : raw_attrs[0...-1]
        rebuilt = attr_body.gsub(/(\s+)([a-zA-Z][\w:-]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'<>]+)))?/) do |tok|
          ws = Regexp.last_match(1)
          name = Regexp.last_match(2)
          dq = Regexp.last_match(3)
          sq = Regexp.last_match(4)
          uq = Regexp.last_match(5)
          val = dq || sq || uq
          lname = name.downcase
          if lname == "loading" && val&.downcase == "lazy"
            ""
          elsif lname == "src" && !val.nil?
            q = sq ? "'" : '"'
            raw_src = CGI.unescapeHTML(val)
            href = if allowed_file_uris&.include?(raw_src)
                     raw_src
                   else
                     resolve_asset(raw_src, root: root, base_url: base_url, page_dir: page_dir)
                   end
            "#{ws}#{name}=#{q}#{CGI.escapeHTML(href)}#{q}"
          else
            tok
          end
        end
        "<img#{rebuilt}#{trailing_slash}>"
      end
    end

    def parse_attrs(attrs)
      parsed = {}
      attrs.to_s.scan(ATTR_TOKEN_RE) do |key, dq, sq|
        k = key.downcase
        next if parsed.key?(k)

        raw = dq || sq
        parsed[k] = raw.gsub('\\"', '"').gsub("\\'", "'")
      end
      parsed
    end

    def attr_value(attrs, name)
      parse_attrs(attrs)[name.to_s.downcase]
    end

    def clean_caption(caption)
      caption
        .gsub(%r{<span[^>]*>}i, "")
        .gsub(%r{</span>}i, "")
        .strip
    end

    def plain_caption(caption)
      return "" if caption.nil?

      clean_caption(caption).gsub(/<[^>]+>/, "").delete("`")
    end

    def safe_realpath(path)
      return nil if path.nil? || path.to_s.empty?

      File.realpath(path)
    rescue SystemCallError
      nil
    end

    def path_within?(real_path, allowed_roots)
      allowed_roots.any? do |root_dir|
        real_path == root_dir || real_path.start_with?(root_dir == "/" ? "/" : "#{root_dir}/")
      end
    end

    def file_uri(path)
      abs = File.expand_path(path)
      encoded = abs.split("/", -1).map do |seg|
        seg.b.gsub(/[^A-Za-z0-9._~-]/) { |ch| format("%%%02X", ch.ord) }
           .force_encoding(Encoding::UTF_8)
      end.join("/")
      "file://#{encoded}"
    end

    # Map site-relative or absolute URL to a printable src (file:// preferred).
    # Rejects file://, traversal (".."), symlink escapes, and non-image extensions.
    def resolve_asset(src, root: nil, base_url: "https://rgoswami.me", page_dir: nil)
      src = src.to_s.strip
      return "" if src.empty?
      return "" if src.match?(/\Afile:/i)
      return "" if src.match?(/\Ajavascript:/i)
      return src if src.match?(%r{\Ahttps?://}i)
      return "https:#{src}" if src.start_with?("//")
      return src if src.match?(%r{\Adata:image/(?:png|jpe?g|gif|webp|svg\+xml|avif);}i)
      return "" if src.match?(/\Adata:/i)
      return "" if src.match?(/\A[A-Za-z][A-Za-z0-9+.-]*:/i)

      clean = src.sub(/[?#].*\z/, "")
      return "" if clean.split(%r{[/\\]}).include?("..")

      ext = File.extname(clean).downcase
      return "" unless ALLOWED_IMAGE_EXTS.include?(ext)

      rel = clean.sub(%r{\A\./}, "").sub(%r{\A/}, "")
      allowed_roots = [safe_realpath(root), safe_realpath(page_dir)].compact

      candidates = []
      if page_dir && !clean.start_with?("/")
        candidates << File.join(page_dir, clean.sub(%r{\A\./}, ""))
      end
      if root
        candidates.concat(
          [
            File.join(root, "static", rel),
            File.join(root, "public", rel),
            File.join(root, "content-org", rel),
            File.join(root, rel)
          ]
        )
        if page_dir && !clean.start_with?("/")
          abs_root = File.expand_path(root)
          abs_page = File.expand_path(page_dir)
          content_prefix = File.join(abs_root, "content", "")
          if abs_page.start_with?(content_prefix)
            content_rel = abs_page.delete_prefix(content_prefix)
            candidates << File.join(root, "public", content_rel, rel) unless content_rel.empty?
          end
        end
      end

      symlink_escape = false
      found = candidates.find do |p|
        next false unless File.file?(p)

        real = safe_realpath(p)
        unless real && !allowed_roots.empty? && path_within?(real, allowed_roots)
          symlink_escape = true if File.symlink?(p)
          next false
        end
        ALLOWED_IMAGE_EXTS.include?(File.extname(real).downcase)
      end
      return "" if symlink_escape
      return file_uri(found) if found

      base = base_url.to_s.chomp("/")
      "#{base}/#{rel}"
    end
  end
end
