# frozen_string_literal: true

require "date"
require "strscan"
require "time"
require "yaml"

module PostPdf
  # Front-matter parser for Hugo/ox-hugo markdown (supports YAML `---` and TOML `+++`).
  module FrontMatter
    # Without its front matter, a draft would pass for a finished page.
    class ParseError < StandardError; end

    module_function

    YAML_FRONT_MATTER_RE = /\A\uFEFF?---[ \t]*\r?\n(?:(.*?)\r?\n)?---[ \t]*(?:\r?\n(.*)|\z)/m
    TOML_FRONT_MATTER_RE = /\A\uFEFF?\+\+\+[ \t]*\r?\n(?:(.*?)\r?\n)?\+\+\+[ \t]*(?:\r?\n(.*)|\z)/m
    FRONT_MATTER_RE = YAML_FRONT_MATTER_RE

    def parse(text)
      str = text.to_s
      if (match = YAML_FRONT_MATTER_RE.match(str))
        parse_yaml(match[1], match[2].to_s)
      elsif (match = TOML_FRONT_MATTER_RE.match(str))
        parse_toml(match[1], match[2].to_s)
      else
        [{}, str]
      end
    end

    def parse_yaml(raw, body)
      return [{}, body] if raw.nil? || raw.strip.empty?

      meta = YAML.safe_load(raw, permitted_classes: [Date, Time, DateTime], aliases: true)
      return [{}, body] unless meta.is_a?(Hash)

      [stringify_keys(meta), body]
    rescue Psych::Exception => e
      raise ParseError, "unreadable front matter: #{e.message}"
    end

    def parse_toml(raw, body)
      return [{}, body] if raw.nil? || raw.strip.empty?

      meta = TomlParser.new(raw).parse
      return [{}, body] unless meta.is_a?(Hash)

      [stringify_keys(meta), body]
    rescue TomlParser::ParseError => e
      raise ParseError, "unreadable front matter: #{e.message}"
    end

    def stringify_keys(obj)
      case obj
      when Hash
        obj.each_with_object({}) { |(k, v), h| h[k.to_s] = stringify_keys(v) }
      when Array
        obj.map { |v| stringify_keys(v) }
      else
        obj
      end
    end

    # Minimal stdlib TOML parser for Hugo/ox-hugo front matter.
    class TomlParser
      class ParseError < StandardError; end

      DELIM_AHEAD = /(?=[ \t\r\n,#\]\}]|\z)/
      DATETIME_RE = /\d{4}-\d{2}-\d{2}(?:[Tt ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:[Zz]|[+-]\d{2}:\d{2})?)?#{DELIM_AHEAD}/
      FLOAT_RE = /[+-]?(?:inf|nan|\d(?:_?\d)*(?:\.\d(?:_?\d)*(?:[eE][+-]?\d(?:_?\d)*)?|[eE][+-]?\d(?:_?\d)*))#{DELIM_AHEAD}/
      HEX_INT_RE = /0x[0-9a-fA-F](?:_?[0-9a-fA-F])*#{DELIM_AHEAD}/
      OCT_INT_RE = /0o[0-7](?:_?[0-7])*#{DELIM_AHEAD}/
      BIN_INT_RE = /0b[01](?:_?[01])*#{DELIM_AHEAD}/
      DEC_INT_RE = /[+-]?(?:0|[1-9](?:_?\d)*)#{DELIM_AHEAD}/

      def initialize(src)
        @s = StringScanner.new(src.to_s)
      end

      def parse
        root = {}
        current = root

        until @s.eos?
          skip_ws_and_comments
          break if @s.eos?

          if @s.scan(/\[\[/)
            skip_hws
            keys = parse_key_path
            skip_hws
            raise ParseError, "expected ']]' in TOML array table" unless @s.scan(/\]\]/)

            skip_to_eol
            current = ensure_array_table(root, keys)
          elsif @s.scan(/\[/)
            skip_hws
            keys = parse_key_path
            skip_hws
            raise ParseError, "expected ']' in TOML table" unless @s.scan(/\]/)

            skip_to_eol
            current = ensure_table(root, keys)
          else
            keys = parse_key_path
            skip_hws
            raise ParseError, "expected '=' after TOML key" unless @s.scan(/=/)

            skip_hws
            value = parse_value
            skip_to_eol
            assign_key_path(current, keys, value)
          end
        end

        root
      end

      private

      def skip_hws
        @s.skip(/[ \t]*/)
      end

      def skip_ws_and_comments
        loop do
          @s.skip(/[ \t\r\n]+/)
          break unless @s.skip(/#[^\n]*/)
        end
      end

      def skip_to_eol
        skip_hws
        @s.skip(/#[^\n]*/)
        return if @s.eos? || @s.scan(/\r?\n/)

        raise ParseError, "unexpected trailing token near #{@s.peek(20).inspect}"
      end

      def parse_key_path
        keys = [parse_simple_key]
        loop do
          skip_hws
          break unless @s.scan(/\./)

          skip_hws
          keys << parse_simple_key
        end
        keys
      end

      def parse_simple_key
        case @s.peek(1)
        when '"'
          parse_basic_string
        when "'"
          parse_literal_string
        else
          key = @s.scan(/[A-Za-z0-9_-]+/)
          raise ParseError, "expected TOML key near #{@s.peek(20).inspect}" unless key

          key
        end
      end

      def parse_value
        if @s.peek(3) == '"""'
          parse_multiline_basic_string
        elsif @s.peek(3) == "'''"
          parse_multiline_literal_string
        elsif @s.peek(1) == '"'
          parse_basic_string
        elsif @s.peek(1) == "'"
          parse_literal_string
        elsif @s.peek(1) == "["
          parse_array
        elsif @s.peek(1) == "{"
          parse_inline_table
        elsif @s.scan(/true#{DELIM_AHEAD}/)
          true
        elsif @s.scan(/false#{DELIM_AHEAD}/)
          false
        elsif (dt = @s.scan(DATETIME_RE))
          parse_datetime(dt)
        elsif (hex = @s.scan(HEX_INT_RE))
          hex.delete("_").to_i(16)
        elsif (oct = @s.scan(OCT_INT_RE))
          oct[2..].delete("_").to_i(8)
        elsif (bin = @s.scan(BIN_INT_RE))
          bin[2..].delete("_").to_i(2)
        elsif (int = @s.scan(DEC_INT_RE))
          int.delete("_").to_i(10)
        elsif (flt = @s.scan(FLOAT_RE))
          parse_float(flt)
        else
          raise ParseError, "unexpected TOML value near #{@s.peek(20).inspect}"
        end
      end

      def parse_datetime(raw)
        if raw.match?(/\A\d{4}-\d{2}-\d{2}\z/)
          Date.iso8601(raw)
        else
          Time.parse(raw)
        end
      rescue ArgumentError
        raw
      end

      def parse_float(raw)
        case raw
        when "inf", "+inf" then Float::INFINITY
        when "-inf" then -Float::INFINITY
        when "nan", "+nan", "-nan" then Float::NAN
        else
          raw.delete("_").to_f
        end
      end

      def parse_basic_string
        raise ParseError, "expected '\"'" unless @s.scan(/"/)

        out = +""
        loop do
          raise ParseError, "unterminated TOML basic string" if @s.eos?
          break if @s.scan(/"/)

          if @s.scan(/\\/)
            out << scan_escape
          elsif (chunk = @s.scan(/[^"\\\r\n]+/))
            out << chunk
          else
            raise ParseError, "invalid character in TOML basic string"
          end
        end
        out
      end

      def parse_multiline_basic_string
        raise ParseError, 'expected """' unless @s.scan(/"""/)

        @s.skip(/\r?\n/)
        out = +""
        loop do
          raise ParseError, "unterminated TOML multiline basic string" if @s.eos?

          if @s.scan(/"""(?!")/)
            break
          elsif @s.scan(/""""(?!")/)
            out << '"'
            break
          elsif @s.scan(/"""""(?!")/)
            out << '""'
            break
          elsif @s.scan(/\\/)
            next if @s.scan(/[ \t]*\r?\n[ \t\r\n]*/)

            out << scan_escape
          elsif (chunk = @s.scan(/[^"\\]+/))
            out << chunk
          elsif (q = @s.scan(/"/))
            out << q
          end
        end
        out
      end

      def parse_literal_string
        raise ParseError, "expected \"'\"" unless @s.scan(/'/)

        content = @s.scan(/[^'\r\n]*/)
        raise ParseError, "unterminated TOML literal string" unless @s.scan(/'/)

        content
      end

      def parse_multiline_literal_string
        raise ParseError, "expected '''" unless @s.scan(/'''/)

        @s.skip(/\r?\n/)
        out = +""
        loop do
          raise ParseError, "unterminated TOML multiline literal string" if @s.eos?

          if @s.scan(/'''(?!')/)
            break
          elsif @s.scan(/''''(?!')/)
            out << "'"
            break
          elsif @s.scan(/'''''(?!')/)
            out << "''"
            break
          elsif (chunk = @s.scan(/[^']+/))
            out << chunk
          elsif (q = @s.scan(/'/))
            out << q
          end
        end
        out
      end

      def scan_escape
        ch = @s.getch
        case ch
        when '"' then '"'
        when "\\" then "\\"
        when "b" then "\b"
        when "f" then "\f"
        when "n" then "\n"
        when "r" then "\r"
        when "t" then "\t"
        when "u" then scan_unicode_escape(4)
        when "U" then scan_unicode_escape(8)
        else
          raise ParseError, "invalid escape \\#{ch}"
        end
      end

      def scan_unicode_escape(digits)
        hex = @s.scan(/[0-9a-fA-F]{#{digits}}/)
        raise ParseError, "invalid unicode escape" unless hex

        cp = hex.to_i(16)
        raise ParseError, "invalid unicode scalar" if cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)

        [cp].pack("U")
      end

      def parse_array
        raise ParseError, "expected '['" unless @s.scan(/\[/)

        items = []
        loop do
          skip_ws_and_comments
          break if @s.scan(/\]/)

          items << parse_value
          skip_ws_and_comments
          next if @s.scan(/,/)
          break if @s.scan(/\]/)

          raise ParseError, "expected ',' or ']' in TOML array"
        end
        items
      end

      def parse_inline_table
        raise ParseError, "expected '{'" unless @s.scan(/\{/)

        table = {}
        loop do
          skip_hws
          break if @s.scan(/\}/)

          keys = parse_key_path
          skip_hws
          raise ParseError, "expected '=' in TOML inline table" unless @s.scan(/=/)

          skip_hws
          val = parse_value
          assign_key_path(table, keys, val)
          skip_hws
          next if @s.scan(/,/)
          break if @s.scan(/\}/)

          raise ParseError, "expected ',' or '}' in TOML inline table"
        end
        table
      end

      def assign_key_path(target, keys, value)
        node = target
        keys[0...-1].each do |k|
          existing = node[k]
          if existing.nil?
            node[k] = {}
          elsif !existing.is_a?(Hash)
            raise ParseError, "cannot traverse non-table key #{k.inspect}"
          end
          node = node[k]
        end
        node[keys.last] = value
      end

      def ensure_table(root, keys)
        node = root
        keys.each do |k|
          existing = node[k]
          if existing.nil?
            node[k] = {}
            node = node[k]
          elsif existing.is_a?(Hash)
            node = existing
          elsif existing.is_a?(Array) && existing.last.is_a?(Hash)
            node = existing.last
          else
            raise ParseError, "key #{k.inspect} is not a table"
          end
        end
        node
      end

      def ensure_array_table(root, keys)
        parent = keys.length > 1 ? ensure_table(root, keys[0...-1]) : root
        last = keys.last
        existing = parent[last]
        if existing.nil?
          parent[last] = []
        elsif !existing.is_a?(Array)
          raise ParseError, "key #{last.inspect} is not an array of tables"
        end
        entry = {}
        parent[last] << entry
        entry
      end
    end
  end
end
