# frozen_string_literal: true

require "cgi"
require "kramdown"
begin
  require "kramdown-parser-gfm"
rescue LoadError
  # GFM parser optional
end

module PostPdf
  module Markdown
    module_function

    FIGURE_RE = /\{\{[<%]\s*figure\s+(.*?)\s*[>%]\}\}/m

    # Convert Markdown (+ Hugo figure shortcodes) to HTML for PDF printing.
    # +root+ is the site root so /ox-hugo/... resolves to static/public files.
    def to_html(text, root: nil, base_url: "https://rgoswami.me", page_dir: nil)
      body = expand_figures(text.to_s, root: root, base_url: base_url, page_dir: page_dir)
      body = scrub_remaining_shortcodes(body)
      body = rewrite_markdown_images(body, root: root, base_url: base_url, page_dir: page_dir)
      body, math_slots = prepare_markdown(body)
      opts = {
        hard_wrap: false,
        syntax_highlighter: nil
      }
      opts[:input] = "GFM" if defined?(Kramdown::Parser::GFM)
      html = Kramdown::Document.new(body, opts).to_html
      html = restore_math(html, math_slots)
      rewrite_html_img_srcs(html, root: root, base_url: base_url, page_dir: page_dir)
    end

    # ox-hugo quotes Markdown punctuation in TeX. Keep an entire environment
    # together, including its alignment marks, without touching literal code.
    TOKENS = /
      (?<code>
        ^[ ]{0,3}(?<fence>\x60{3,}|~{3,})[^\n]*\n.*?^[ ]{0,3}\k<fence>[ \t]*$
        | (?<ticks>\x60+)[^\n]*?\k<ticks>
        | <(?:pre|code)\b[^>]*>.*?<\/(?:pre|code)>
      )
      | \\begin\{(?<environment>(?:align|equation|gather|multline)(?:\\?\*)?)\}
        .*?\\end\{\k<environment>\}
      | \\{1,2}\[.+?\\{1,2}\]
      | \\{1,2}\(.+?\\{1,2}\)
      | \$\$.+?\$\$
      | (?<definition>^\[\^fn:[\w-]+\]:)
      | (?<note>\[\^fn:[\w-]+\])
      | (?<refs>^<div\b[^>]*\bclass="(?:references\b[^"]*|csl-entry)"[^>]*>)
    /mx

    # Kramdown footnote names accept letters, digits, underscores and hyphens.
    # Convert the Org prefix on both references and definitions. Pandoc wraps
    # bibliography entries in HTML but leaves the journal and DOI in Markdown.
    def prepare_markdown(text)
      slots = []
      body = text.gsub(TOKENS) do |token|
        match = Regexp.last_match
        next token if match[:code]
        # A definition following an indented line needs a paragraph break.
        next "\n" + token.sub("[^fn:", "[^org-fn-") if match[:definition]
        next token.sub("[^fn:", "[^org-fn-") if match[:note]
        next token.sub(/>\z/, ' markdown="block">') if match[:refs]

        slots << normalize_tex(token)
        math_token(slots.size - 1)
      end
      [body, slots]
    end

    def math_token(i)
      "@@MATH#{i}@@"
    end

    def restore_math(html, slots)
      slots.each_with_index do |tex, i|
        html = html.gsub(math_token(i)) { CGI.escapeHTML(tex) }
      end
      html
    end

    def normalize_tex(tex)
      tex.gsub(/\\([_*^])/) { Regexp.last_match(1) }
         .gsub(/\\{4}/) { "\\\\" }
         .sub(/\A\\{2}(?=[(\[])/) { "\\" }
         .sub(/\\{2}(?=[)\]]\z)/) { "\\" }
         .gsub(/\\{2}(?=[,!;:{}\|])/) { "\\" }
    end

    # Expand {{< figure src="..." caption="..." >}} into HTML figures.
    def expand_figures(text, root: nil, base_url: "https://rgoswami.me", page_dir: nil)
      text.gsub(FIGURE_RE) do
        attrs = Regexp.last_match(1)
        src = attr_value(attrs, "src")
        next "" if src.nil? || src.empty?

        caption = attr_value(attrs, "caption")
        caption = clean_caption(caption) if caption
        href = resolve_asset(src, root: root, base_url: base_url, page_dir: page_dir)
        cap_html = caption && !caption.empty? ? "<figcaption markdown=\"span\">#{caption}</figcaption>" : ""
        alt = attr_value(attrs, "alt") || plain_caption(caption)
        kind = attr_value(attrs, "class")
        classes = %w[diagram plot drawing].include?(kind) ? "pdf-figure #{kind}" : "pdf-figure"
        %(<figure class="#{classes}"><img src="#{CGI.escapeHTML(href)}" alt="#{CGI.escapeHTML(alt)}" />#{cap_html}</figure>\n\n)
      end
    end

    def scrub_remaining_shortcodes(text)
      t = text.gsub(/\{\{[<%].*?[>%]\}\}/m, "")
      t.gsub(/\n{3,}/, "\n\n")
    end

    # Rewrite markdown image URLs before kramdown.
    def rewrite_markdown_images(text, root: nil, base_url: "https://rgoswami.me", page_dir: nil)
      text.gsub(/!\[([^\]]*)\]\(([^)\s]+)(?:\s+"[^"]*")?\)/) do
        alt = Regexp.last_match(1)
        src = Regexp.last_match(2)
        href = resolve_asset(src, root: root, base_url: base_url, page_dir: page_dir)
        "![#{alt}](#{href})"
      end
    end

    # Rewrite any remaining relative <img src="/..."> after kramdown.
    def rewrite_html_img_srcs(html, root: nil, base_url: "https://rgoswami.me", page_dir: nil)
      html.gsub(/<img([^>]*?)\ssrc=(["'])([^"']+)\2/i) do
        pre = Regexp.last_match(1)
        q = Regexp.last_match(2)
        src = Regexp.last_match(3)
        href = resolve_asset(src, root: root, base_url: base_url, page_dir: page_dir)
        %(<img#{pre} src=#{q}#{href}#{q})
      end
    end

    def attr_value(attrs, name)
      m = attrs.match(/#{Regexp.escape(name)}\s*=\s*"((?:\\.|[^"\\])*)"/) ||
          attrs.match(/#{Regexp.escape(name)}\s*=\s*'((?:\\.|[^'\\])*)'/)
      return nil unless m

      m[1].gsub('\\"', '"').gsub("\\'", "'")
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

    # Map site-relative or absolute URL to a printable src (file:// preferred).
    def resolve_asset(src, root: nil, base_url: "https://rgoswami.me", page_dir: nil)
      src = src.to_s.strip
      return src if src.empty?
      return src if src.start_with?("file://", "data:")
      return src if src.start_with?("https://", "http://")

      rel = src.sub(%r{\A\./}, "").sub(%r{\A/}, "")
      candidates = []
      if page_dir && !src.start_with?("/")
        candidates << File.join(page_dir, src.sub(%r{\A\./}, ""))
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
        if page_dir
          content_rel = page_dir.sub(%r{\A#{Regexp.escape(File.expand_path(root))}/content/?}, "")
          candidates << File.join(root, "public", content_rel, src.sub(%r{\A\./}, "")) unless content_rel.empty? || content_rel == page_dir
        end
      end
      found = candidates.find { |p| File.file?(p) }
      return "file://#{File.expand_path(found)}" if found

      base = base_url.to_s.chomp("/")
      "#{base}/#{rel}"
    end
  end
end
