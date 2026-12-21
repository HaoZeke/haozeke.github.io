# frozen_string_literal: true

require "cgi"
require "digest"
require "fileutils"
require "image_size"
require "open3"

# The PNGs remain available at their original URLs and in social cards.
# The article and its PDFs use a scalable rendering of the same DOT source.
module ArticleFigures
  module_function

  DOT_BLOCK = /^#\+begin_src[ \t]+dot[ \t]+([^\n]*)\n(.*?)^#\+end_src/im
  LOCAL_IMAGE = %r{\A(?!//)[\w./~+-]+\.(?:png|jpe?g|gif|webp|svg)\z}i
  ATTR = /(?<![\w:-])([a-zA-Z][\w:-]*)\s*=\s*(?:"((?:\\.|[^"\\])*)"|'([^']*)'|([^\s"'<>]+))/
  SVG_UNIT_PX = {
    "" => 1.0,
    "px" => 1.0,
    "pt" => 96.0 / 72.0,
    "pc" => 96.0 / 6.0,
    "in" => 96.0,
    "cm" => 96.0 / 2.54,
    "mm" => 96.0 / 25.4
  }.freeze
  PAGE_TOKENS = /
    (?<skip>
      \A---[ \t]*\r?\n(?:.*?\r?\n)?---[ \t]*(?:\r?\n|\z)
      | \A\+\+\+[ \t]*\r?\n(?:.*?\r?\n)?\+\+\+[ \t]*(?:\r?\n|\z)
      | ^[ ]{0,3}(?<bt_fence>\x60{3,})[^\n\x60]*\n.*?^[ ]{0,3}\k<bt_fence>[ \t]*\r?$
      | ^[ ]{0,3}(?<tl_fence>~{3,})[^\n]*\n.*?^[ ]{0,3}\k<tl_fence>[ \t]*\r?$
      | (?<ticks>\x60+)[^\n]*?\k<ticks>
      | <pre\b[^>]*>.*?<\/pre>
      | <code\b[^>]*>.*?<\/code>
      | <!--.*?-->
    )
    | \{\{<\s*figure\s+(?<fig_args>.*?)\s*>\}\}
    | \{\{%\s*figure\s+(?<fig_pct_args>.*?)\s*%\}\}
    | !\[(?<md_alt>(?:\\.|[^\]\\\n])*)\]\(
        (?<md_src><[^>\n]+>|[^\s)]+)
        (?:[ \t]+(?:"(?<md_title_dq>(?:\\.|[^"\\\n])*)"|'(?<md_title_sq>(?:\\.|[^'\\\n])*)'))?
      [ \t]*\)
    | <img\b(?<img_attrs>(?:"[^"]*"|'[^']*'|[^>"'])*)>
  /mix
  STYLE_PATH = begin
    site_css = File.join(__dir__, "../assets/figures/diagram.css")
    File.file?(site_css) ? site_css : File.join(__dir__, "../themes/hello-friend-ng-hz/assets/figures/diagram.css")
  end
  STYLE = File.read(STYLE_PATH)

  def sources(files)
    diagrams = {}
    files.each do |file|
      File.read(file, encoding: "UTF-8").scan(DOT_BLOCK) do |options, body|
        path = options[/:file\s+(\S+\.png)\b/i, 1]
        next unless path && options.match?(/:exports\s+none\b/i)

        name = File.basename(path)
        raise "Duplicate diagram #{name} in #{file}" if diagrams.key?(name)

        diagrams[name] = body
      end
    end
    diagrams
  end

  def render(body)
    # Use a font available to the layout engine on the build host.
    dot = body.gsub(/fontname\s*=\s*"[^"]+"/, 'fontname="DejaVu Sans"')
    svg, err, status = Open3.capture3("dot", "-Tsvg", stdin_data: dot)
    raise "Graphviz failed: #{err}" unless status.success?

    svg.force_encoding(Encoding::UTF_8)
    svg = svg.sub(/\A.*?(?=<svg )/m, "")
    raise "Graphviz did not return an SVG" unless svg.start_with?("<svg ")

    # No raster background or remote font is needed in either colour scheme.
    svg = svg.sub(/<svg [^>]*>/m) { |start| "#{start}\n<style>#{STYLE}</style>" }
    width, height = svg.match(/viewBox="[^ ]+ [^ ]+ ([\d.]+) ([\d.]+)"/).captures
    [svg, (width.to_f * 2).round, (height.to_f * 2).round]
  end

  def diagram(root, name, body)
    svg, width, height = render(body)
    digest = Digest::SHA256.hexdigest(svg)[0, 12]
    src = "/ox-hugo/#{File.basename(name, '.png')}.#{digest}.svg"
    output = File.join(root, "static", src)
    FileUtils.mkdir_p(File.dirname(output))
    File.write(output, svg, encoding: "UTF-8")
    [src, width, height]
  end

  def parse_attrs(str)
    attrs = {}
    str.scan(ATTR) do |name, dq, sq, bare|
      key = name.downcase
      next if attrs.key?(key)

      attrs[key] = dq ? dq.gsub('\\"', '"') : (sq || bare)
    end
    attrs
  end

  def replace_src(str, path)
    replaced = false
    str.gsub(ATTR) do |token|
      if !replaced && Regexp.last_match(1).casecmp?("src")
        replaced = true
        %(src="#{path}")
      else
        token
      end
    end
  end

  def svg_length(value)
    return unless value

    match = value.strip.match(/\A((?:\d+(?:\.\d+)?|\.\d+)(?:e[+-]?\d+)?)\s*([a-z%]*)\z/i)
    return unless match

    factor = SVG_UNIT_PX[match[2].downcase]
    return unless factor

    px = match[1].to_f * factor
    px if px.positive?
  end

  def svg_viewbox(value)
    return unless value

    nums = value.strip.split(/[\s,]+/)
    return unless nums.length == 4
    return unless nums.all? { |n| n.match?(/\A[+-]?(?:\d+(?:\.\d+)?|\.\d+)(?:e[+-]?\d+)?\z/i) }

    width = nums[2].to_f
    height = nums[3].to_f
    [width, height] if width.positive? && height.positive?
  end

  def svg_dimensions(path)
    raw = File.binread(path, 16_384)
    return unless raw

    head = raw.force_encoding(Encoding::UTF_8).scrub("").gsub(/<!--.*?-->/m, "")
    match = head.match(/<svg\b((?:"[^"]*"|'[^']*'|[^>"'])*)>/im)
    return unless match

    attrs = parse_attrs(match[1])
    width = svg_length(attrs["width"])
    height = svg_length(attrs["height"])
    vb_w, vb_h = svg_viewbox(attrs["viewbox"])

    if width && !height && vb_w && vb_h
      height = width * vb_h / vb_w
    elsif height && !width && vb_w && vb_h
      width = height * vb_w / vb_h
    elsif !width && !height && vb_w && vb_h
      width = vb_w
      height = vb_h
    end
    return unless width && height

    w = width.round
    h = height.round
    [w, h] if w.positive? && h.positive?
  end

  def raster_dimensions(path)
    width, height = ImageSize.path(path).size
    [width, height] if width&.positive? && height&.positive?
  rescue ImageSize::FormatError
    nil
  end

  def dimensions(root, src, page_dir)
    clean = src.to_s.sub(/[?#].*\z/, "")
    return unless clean.match?(LOCAL_IMAGE)
    return if clean.split("/").include?("..")

    path = File.join(clean.start_with?("/") ? File.join(root, "static") : page_dir, clean)
    return unless File.file?(path)

    path.downcase.end_with?(".svg") ? svg_dimensions(path) : raster_dimensions(path)
  end

  def resolve_image(root, src, page_dir, diagrams, cache)
    name = File.basename(src)
    if src.start_with?("/ox-hugo/") && diagrams.key?(name)
      path, width, height = cache[name] ||= diagram(root, name, diagrams.fetch(name))
      [path, width, height, true]
    else
      width, height = dimensions(root, src, page_dir)
      [src, width, height, false]
    end
  end

  def prepare_figure(match, raw_args, open, close, page, root, diagrams, cache, count)
    # Pandoc may quote the figure-number span as an HTML attribute.
    # Its class belongs to the caption, never to the figure shortcode.
    args = raw_args.gsub('<span class="&quot;figure-number&quot;">',
                         '<span class=\"figure-number\">')
    attrs = parse_attrs(args)
    src = attrs["src"]
    return [match, count] unless src && !src.empty?

    count += 1
    page_dir = File.dirname(page)
    resolved, width, height, is_diagram = resolve_image(root, src, page_dir, diagrams, cache)
    kind = attrs["class"]
    if is_diagram
      args = replace_src(args, resolved)
      kind ||= "diagram"
    else
      kind ||= "plot" if src.start_with?("/islr/") || File.basename(page).start_with?("sr2-ch")
    end
    args += %( class="#{kind}") if kind && !attrs.key?("class")
    args += %( link="#{src}") if %w[plot drawing].include?(kind) && !attrs.key?("link")
    args += %( loading="lazy") if count > 1 && !attrs.key?("loading")
    if width && height && !attrs.key?("width") && !attrs.key?("height")
      args += %( width="#{width}" height="#{height}")
    end
    ["{{#{open} figure #{args} #{close}}}", count]
  end

  def prepare_markdown_image(match, raw_alt, raw_src, raw_title, page_dir, root, diagrams, cache, count)
    src = raw_src.start_with?("<") && raw_src.end_with?(">") ? raw_src[1..-2] : raw_src
    return [match, count] if src.empty?

    count += 1
    resolved, width, height, is_diagram = resolve_image(root, src, page_dir, diagrams, cache)
    lazy = count > 1
    return [match, count] unless is_diagram || lazy || (width && height)

    alt = raw_alt.gsub(/\\([\\\[\]"'])/, '\1')
    parts = [%(src="#{CGI.escapeHTML(resolved)}"), %(alt="#{CGI.escapeHTML(alt)}")]
    if raw_title
      title = raw_title.gsub(/\\([\\"'])/, '\1')
      parts << %(title="#{CGI.escapeHTML(title)}")
    end
    parts << %(loading="lazy") if lazy
    if width && height
      parts << %(width="#{width}")
      parts << %(height="#{height}")
      parts << %(style="height:auto")
    end
    ["<img #{parts.join(' ')}>", count]
  end

  def prepare_html_image(match, raw_attrs, page_dir, root, diagrams, cache, count)
    close = ">"
    attrs_str = raw_attrs
    if attrs_str.match?(%r{(?:\s+|(?<=["']))/\z})
      attrs_str = attrs_str.sub(%r{(?:\s+|(?<=["']))/\z}, "")
      close = " />"
    else
      attrs_str = attrs_str.rstrip
    end

    attrs = parse_attrs(attrs_str)
    src = attrs["src"]
    return [match, count] unless src && !src.empty?

    count += 1
    resolved, width, height, is_diagram = resolve_image(root, src, page_dir, diagrams, cache)
    attrs_str = replace_src(attrs_str, resolved) if is_diagram

    additions = +""
    additions << %( loading="lazy") if count > 1 && !attrs.key?("loading")
    if width && height && !attrs.key?("width") && !attrs.key?("height")
      additions << %( width="#{width}" height="#{height}")
      additions << %( style="height:auto") unless attrs.key?("style")
    end
    return [match, count] if additions.empty? && !is_diagram

    ["<img#{attrs_str}#{additions}#{close}", count]
  end

  def prepare_page(original, page, root, diagrams, cache)
    page_dir = File.dirname(page)
    count = 0
    original.gsub(PAGE_TOKENS) do |match|
      m = Regexp.last_match
      next match if m[:skip]

      replacement, count =
        if m[:fig_args]
          prepare_figure(match, m[:fig_args], "<", ">", page, root, diagrams, cache, count)
        elsif m[:fig_pct_args]
          prepare_figure(match, m[:fig_pct_args], "%", "%", page, root, diagrams, cache, count)
        elsif m[:md_src]
          title = m[:md_title_dq] || m[:md_title_sq]
          prepare_markdown_image(match, m[:md_alt], m[:md_src], title, page_dir, root, diagrams, cache, count)
        else
          prepare_html_image(match, m[:img_attrs], page_dir, root, diagrams, cache, count)
        end
      replacement
    end
  end

  def prepare(root, files)
    diagrams = sources(files)
    cache = {}
    Dir.glob(File.join(root, "content/**/*.md")).each do |page|
      original = File.read(page, encoding: "UTF-8")
      text = prepare_page(original, page, root, diagrams, cache)
      File.write(page, text, encoding: "UTF-8") if text != original
    end
    puts "Prepared #{cache.length} Graphviz figures"
  end
end
