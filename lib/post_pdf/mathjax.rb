# frozen_string_literal: true

require "cgi"

module PostPdf
  # MathJax 3 (SVG) for chromium print. Typesets \( \), \[\], $, $$.
  module MathJax
    module_function

    CDN = "https://cdn.jsdelivr.net/npm/mathjax@3.2.2/es5/tex-svg-full.js"
    SRI = "sha384-4kE/rQ11E8xT9QgrCBTyvenkuPfQo8rXYQvJZuMgxyPOoUfpatjQPlgdv6V5yhUK"

    # Single-$ inline math matcher: rejects currency like "$5 and $10", "$100",
    # "$5, $10", "$5-$10", identifiers like "d$col", and escaped dollars "\$".
    INLINE_DOLLAR_RE = /(?<![\\$\w])\$(?!\s|\d+(?:[.,]\d+)*(?:\s+[a-zA-Z(]|[,.;:!?)\]]|\z))[^$\n]+?(?<!\s)\$(?![\w$])/

    def custom_src
      raw = ENV["POST_PDF_MATHJAX_SRC"].to_s.strip
      raw.empty? ? nil : raw
    end

    def script_src
      custom_src || CDN
    end

    def script_sri
      custom_src ? nil : SRI
    end

    def script_tag
      if (custom = custom_src)
        %(<script src="#{CGI.escapeHTML(custom)}" id="MathJax-script" async></script>)
      else
        %(<script src="#{CDN}" integrity="#{SRI}" crossorigin="anonymous" referrerpolicy="no-referrer" id="MathJax-script" async></script>)
      end
    end

    def head_tags(inline_dollar: false)
      inline_delims = inline_dollar ? "[['\\\\(', '\\\\)'], ['$', '$']]" : "[['\\\\(', '\\\\)']]"
      <<~HTML
        <script>
          window.MathJax = {
            tex: {
              inlineMath: #{inline_delims},
              displayMath: [['\\\\[', '\\\\]'], ['$$', '$$']],
              processEscapes: true
            },
            svg: { fontCache: 'global' },
            options: {
              enableMenu: false,
              skipHtmlTags: ['script', 'noscript', 'style', 'textarea', 'pre', 'code']
            },
            startup: {
              pageReady: function () {
                return MathJax.startup.defaultPageReady().then(function () {
                  document.documentElement.setAttribute('data-mathjax', 'ready');
                });
              }
            }
          };
        </script>
        #{script_tag}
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
