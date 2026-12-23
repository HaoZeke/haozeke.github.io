# frozen_string_literal: true

require "kramdown"
require "kramdown-parser-gfm"

module Kramdown
  module Parser
    # Hugo reads the posts with Goldmark, which follows CommonMark. Kramdown has other rules in some
    # places. This parser takes the CommonMark rule there, so that a PDF says the same as the page.
    class SiteGfm < GFM
      # A line that starts with an address, <https://...>, is text and not an HTML element.
      LAZY_END = /
        #{BLANK_LINE} | #{IAL_BLOCK_START} | #{EOB_MARKER} | \Z
        | ^#{OPT_SPACE}#{LAZY_END_HTML_STOP} | ^#{OPT_SPACE}(?!<[\w.+-]+[:@])#{LAZY_END_HTML_START}
      /x

      # In the middle of a paragraph only "1." starts a numbered list. "2013. We ..." is text.
      PARAGRAPH_END_GFM = Regexp.union(
        LAZY_END, LIST_START_UL, /^#{OPT_SPACE}1\.[ \t].*?\n/, ATX_HEADER_START,
        DEFINITION_LIST_START, BLOCKQUOTE_START, FENCED_CODEBLOCK_START
      )

      # Attributes may follow the language of a code block: ```nix { hl_lines=["4"] }
      FENCED_CODEBLOCK_MATCH = /
        ^[ ]{0,3}(([~`]){3,})[ \t]*+(([^\s`]+?)(?:\?[^\s`]*)?)?(?:[ \t][^\n`]*)?\n
        (.*?)^[ ]{0,3}\1\2*\s*?\n
      /mx

      # One of the attributes is the name of the file that the code is from: ```nix { title="shell.nix" }
      CODE_TITLE = /\A[^\n]*?[{\s]title="((?:[^"\\\n]|\\.)*)"/

      # A table has a row of dashes under its head. Kramdown makes one of every line with a pipe.
      TABLE_HEAD = /[^\n]*\n(?=[^\n]*\|)[|: \t-]*-[|: \t-]*\n/

      # An HTML block ends at a blank line, and Markdown starts again within the open elements.
      HTML_THEN_MARKDOWN = /[ \t]*\n(?:[ \t]*<[^\n]*\n)*[ \t]*\n/

      # The id of a heading may start with a digit.
      HEADING_ID = /[ \t]\{#(?<id>[^\s{}]+)\}\z/

      def parse_table
        @src.match?(TABLE_HEAD) ? super : false
      end

      # The name of a file stands over its code, as in the bar on the page.
      def parse_codeblock_fenced
        title = @src.check(self.class::FENCED_CODEBLOCK_MATCH)&.slice(CODE_TITLE, 1)
        if title
          name = Element.new(:p, nil, { "class" => "code-title" })
          name.children << Element.new(:text, title.gsub(/\\(.)/, '\1'))
          @tree.children << name
        end
        super
      end

      def handle_kramdown_html_tag(el, closed, handle_body)
        if !closed && HTML_CONTENT_MODEL[el.value] == :block && @src.match?(HTML_THEN_MARKDOWN)
          el.attr["markdown"] ||= "block"
        end
        super
      end

      protected

      def parse_header_contents
        text = @src["contents"].rstrip
        id = text[HEADING_ID, "id"]
        [id ? text.sub(HEADING_ID, "").rstrip : text, id]
      end
    end
  end
end
