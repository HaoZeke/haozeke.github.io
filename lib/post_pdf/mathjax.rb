# frozen_string_literal: true

require "json"
require_relative "chromium"

module PostPdf
  # MathJax draws the formulas as SVG before Chromium prints. Its files are in node_modules, so the
  # build asks no other host for them.
  module MathJax
    module_function

    PACKAGES = File.expand_path("../../node_modules", __dir__)

    # Single-$ inline math matcher: rejects currency like "$5 and $10", "$100",
    # "$5, $10", "$5-$10", identifiers like "d$col", and escaped dollars "\$".
    INLINE_DOLLAR_RE = /(?<![\\$\w])\$(?!\s|\d+(?:[.,]\d+)*(?:\s+[a-zA-Z(]|[,.;:!?)\]]|\z))[^$\n]+?(?<!\s)\$(?![\w$])/

    def version
      JSON.parse(File.read(File.join(PACKAGES, "mathjax/package.json"), encoding: "UTF-8")).fetch("version")
    end

    def head_tags(inline_dollar: false)
      packages = Chromium.file_uri(PACKAGES)
      settings = {
        tex: {
          inlineMath: [["\\(", "\\)"], *([["$", "$"]] if inline_dollar)],
          displayMath: [["\\[", "\\]"], ["$$", "$$"]],
          processEscapes: true
        },
        output: { fontPath: "#{packages}/@mathjax/%%FONT%%-font" },
        svg: { fontCache: "global" },
        options: {
          enableMenu: false,
          menuOptions: { settings: { assistiveMml: false, enrich: false, speech: false, braille: false } },
          skipHtmlTags: %w[script noscript style textarea pre code]
        }
      }
      <<~HTML
        <script>
          window.MathJax = #{JSON.generate(settings)};
          window.MathJax.startup = {
            async pageReady() {
              await MathJax.startup.defaultPageReady();
              // The print has no MathML, so a screen reader gets the TeX of each formula. One that goes
              // on in the next line is drawn in several pieces.
              for (const { math, typesetRoot } of MathJax.startup.document.math) {
                const [first, ...others] = typesetRoot.querySelectorAll("svg");
                first?.setAttribute("aria-label", math.trim());
                for (const other of others) other.setAttribute("aria-hidden", "true");
              }
            }
          };
        </script>
        <script src="#{packages}/mathjax/tex-svg.js" async></script>
      HTML
    end

    def strip_code(html)
      html.to_s
          .gsub(%r{<pre\b[^>]*>.*?</pre>}mi, "")
          .gsub(%r{<code\b[^>]*>.*?</code>}mi, "")
    end

    def inline_dollar?(html)
      strip_code(html).match?(INLINE_DOLLAR_RE)
    end

    def needed?(html)
      h = strip_code(html)
      h.include?('\\(') || h.include?('\\[') || h.include?('$$') ||
        h.match?(/\\begin\{(?:align|equation|gather|multline)\*?\}/) ||
        h.match?(INLINE_DOLLAR_RE)
    end
  end
end
