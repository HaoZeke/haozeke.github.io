# frozen_string_literal: true

require "cgi"
require "digest"
require "fileutils"
require "image_size"
require "securerandom"
require_relative "process_group"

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
  DEFAULT_DIAGRAM_WIDTH = 800
  DEFAULT_DIAGRAM_HEIGHT = 450
  DEFAULT_DOT_TIMEOUT_S = 60
  MAX_ERR_CHARS = 1000
  DEFAULT_STYLE = <<~CSS
    @media (prefers-color-scheme: dark) {
      svg { color-scheme: dark; }
    }
  CSS

  PAGE_TOKENS = /
    (?<skip>
      \A---[ \t]*\r?\n(?:.*?\r?\n)?---[ \t]*(?:\r?\n|\z)
      | \A\+\+\+[ \t]*\r?\n(?:.*?\r?\n)?\+\+\+[ \t]*(?:\r?\n|\z)
      | ^(?<bt_indent>[ \t]*)(?<bt_fence>\x60{3,})[^\n\x60]*\n.*?^(?:\k<bt_indent>)?[ ]{0,3}\k<bt_fence>\x60*[ \t]*\r?$
      | ^(?<tl_indent>[ \t]*)(?<tl_fence>~{3,})[^\n]*\n.*?^(?:\k<tl_indent>)?[ ]{0,3}\k<tl_fence>~*[ \t]*\r?$
      | (?<ticks>\x60+)[^\n]*?\k<ticks>
      | <pre\b[^>]*>.*?<\/pre>
      | <code\b[^>]*>.*?<\/code>
      | <!--.*?-->
    )
    | \{\{<\s*(?:figure|paired-plot)\s+(?<fig_args>.*?)\s*>\}\}
    | \{\{%\s*(?:figure|paired-plot)\s+(?<fig_pct_args>.*?)\s*%\}\}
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

  def style_path
    site_css = File.join(__dir__, "../assets/figures/diagram.css")
    return site_css if File.file?(site_css)

    theme_css = File.join(__dir__, "../themes/hello-friend-ng-hz/assets/figures/diagram.css")
    File.file?(theme_css) ? theme_css : nil
  end

  def style
    path = style_path
    path ? File.read(path, encoding: "UTF-8") : DEFAULT_STYLE
  end

  def style_tag(css = style)
    safe_css = css.to_s.gsub("]]>", "]]]]><![CDATA[>")
    "<style><![CDATA[\n#{safe_css}\n]]></style>"
  end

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

  def render(body, timeout: nil)
    # Use a font available to the layout engine on the build host.
    dot = body.gsub(/fontname\s*=\s*"[^"]+"/, 'fontname="DejaVu Sans"')
    svg = run_dot(dot, timeout: timeout)
    postprocess_svg(svg)
  end

  def postprocess_svg(raw_svg)
    svg = raw_svg.dup.force_encoding(Encoding::UTF_8)
    svg = svg.sub(/\A.*?(?=<svg\b)/m, "")
    raise "Graphviz did not return an SVG" unless svg.match?(/\A<svg\b/)

    # No raster background or remote font is needed in either colour scheme.
    svg = svg.sub(/<svg\b[^>]*>/m) { |start| "#{start}\n#{style_tag}" }
    width, height = extract_rendered_dimensions(svg)
    [svg, width, height]
  end

  def extract_rendered_dimensions(svg)
    if (vb_attr = svg.match(/viewBox\s*=\s*(?:"([^"]+)"|'([^']+)')/i))
      vb_w, vb_h = svg_viewbox(vb_attr[1] || vb_attr[2])
      return [(vb_w * 2).round, (vb_h * 2).round] if vb_w && vb_h
    end

    if (tag = svg.match(/<svg\b((?:"[^"]*"|'[^']*'|[^>"'])*)>/im))
      attrs = parse_attrs(tag[1])
      w = svg_length(attrs["width"])
      h = svg_length(attrs["height"])
      return [w.round, h.round] if w && h
    end

    [DEFAULT_DIAGRAM_WIDTH, DEFAULT_DIAGRAM_HEIGHT]
  end

  def run_dot(dot_src, timeout: nil)
    timeout_s = resolve_dot_timeout(timeout)
    r_in, w_in = IO.pipe
    r_out, w_out = IO.pipe
    r_err, w_err = IO.pipe

    pid = Process.spawn(
      "dot", "-Tsvg",
      in: r_in,
      out: w_out,
      err: w_err,
      pgroup: true
    )
    r_in.close
    w_out.close
    w_err.close

    writer = Thread.new do
      w_in.write(dot_src)
    rescue Errno::EPIPE, IOError
      nil
    ensure
      w_in.close unless w_in.closed?
    end

    out = +"".b
    out_reader = Thread.new do
      loop { out << r_out.readpartial(8192) }
    rescue EOFError, IOError
      nil
    end

    err = +""
    err_reader = Thread.new do
      loop { err << r_err.readpartial(8192) }
    rescue EOFError, IOError
      nil
    end

    status = wait_dot(pid, timeout_s)
    writer.join(2)
    out_reader.join(2)
    err_reader.join(2)

    unless status.success?
      reason = if status.exitstatus
                 "exit #{status.exitstatus}"
               elsif status.termsig
                 "signal #{status.termsig}"
               else
                 "status #{status.to_i}"
               end
      excerpt = err.force_encoding(Encoding::UTF_8).scrub.strip
      excerpt = "#{excerpt[0, MAX_ERR_CHARS]}... (truncated)" if excerpt.length > MAX_ERR_CHARS
      raise "Graphviz failed (#{reason}): #{excerpt}"
    end

    out
  ensure
    [r_in, w_in, r_out, w_out, r_err, w_err].each do |io|
      io.close if io && !io.closed?
    end
    [writer, out_reader, err_reader].each { |th| th&.join(1) }
  end

  def resolve_dot_timeout(timeout)
    if timeout
      val = timeout.to_f
      return val if val.positive?
    end
    raw = ENV["ARTICLE_FIGURES_DOT_TIMEOUT_S"].to_s.strip
    return raw.to_i if raw.match?(/\A\d+\z/) && raw.to_i.positive?

    DEFAULT_DOT_TIMEOUT_S
  end

  def wait_dot(pid, timeout_s)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout_s
    loop do
      res = Process.waitpid2(pid, Process::WNOHANG)
      return res[1] if res

      remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      if remaining <= 0
        ProcessGroup.stop(pid)
        raise "Graphviz timed out after #{timeout_s}s"
      end
      sleep([0.05, remaining].min)
    end
  end

  def diagram(root, name, body)
    svg, width, height = render(body)
    digest = Digest::SHA256.hexdigest(svg)[0, 12]
    stem = File.basename(name).sub(/\.png\z/i, "")
    src = "/ox-hugo/#{stem}.#{digest}.svg"
    output = File.join(root, "static", src)
    dir = File.dirname(output)
    FileUtils.mkdir_p(dir)
    tmp = File.join(dir, ".#{File.basename(output)}.tmp.#{Process.pid}.#{SecureRandom.hex(6)}")
    File.write(tmp, svg, encoding: "UTF-8")
    File.rename(tmp, output)
    [src, width, height]
  rescue StandardError
    FileUtils.rm_f(tmp) if tmp && File.exist?(tmp)
    raise
  end

  def escape_attr(value)
    CGI.escapeHTML(value.to_s)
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
    escaped = escape_attr(path)
    str.gsub(ATTR) do |token|
      if !replaced && Regexp.last_match(1).casecmp?("src")
        replaced = true
        %(src="#{escaped}")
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

    base_dir = clean.start_with?("/") ? File.join(root, "static") : page_dir
    path = File.join(base_dir, clean)
    return unless File.file?(path)

    begin
      real_base = File.realpath(base_dir)
      real_path = File.realpath(path)
      return unless real_path == real_base || real_path.start_with?(File.join(real_base, ""))
    rescue SystemCallError
      return
    end

    path.downcase.end_with?(".svg") ? svg_dimensions(path) : raster_dimensions(path)
  end

  def resolve_image(root, src, page_dir, diagrams, cache)
    name = File.basename(src)
    diagram_key = if diagrams.key?(name)
                    name
                  else
                    diagrams.keys.find { |k| k.casecmp?(name) }
                  end
    if src.start_with?("/ox-hugo/") && diagram_key
      path, width, height = cache[diagram_key] ||= diagram(root, diagram_key, diagrams.fetch(diagram_key))
      [path, width, height, true]
    else
      width, height = dimensions(root, src, page_dir)
      [src, width, height, false]
    end
  end

  # Org exports the linked image. Copy its dark companion from the same source
  # directory so the web page and both PDF editions use the same pair.
  def prepare_pair(root, src)
    raise ArgumentError, "Expected a local plot: #{src}" unless src.match?(%r{\A/ox-hugo/[\w-]+\.(?:png|webp)\z})

    name = File.basename(src)
    base = File.realpath(File.join(root, "content-org/images"))
    paths = Dir.glob(File.join(base, "**", name))
    raise ArgumentError, "Expected one plot called #{name}" unless paths.one?

    source = paths.first
    dark = source.sub(/(\.[^.]+)\z/) { |extension| "-dark#{extension}" }
    [source, dark].each do |path|
      unless File.file?(path) && File.realpath(path).start_with?(base + "/") && raster_dimensions(path)
        raise ArgumentError, "Missing or invalid plot: #{path}"
      end
    end
    directory = File.join(root, "static/ox-hugo")
    target = File.join(directory, File.basename(dark))
    unless File.realpath(directory).start_with?(File.realpath(root) + "/") && !File.symlink?(target)
      raise ArgumentError, "Unsafe plot destination: #{target}"
    end

    FileUtils.cp(dark, target) unless File.file?(target) && FileUtils.compare_file(dark, target)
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
    args += %( class="#{escape_attr(kind)}") if kind && !attrs.key?("class")
    args += %( link="#{escape_attr(src)}") if %w[plot drawing].include?(kind) && !attrs.key?("link")
    args += %( loading="lazy") if count > 1 && !attrs.key?("loading")
    if width && height && !attrs.key?("width") && !attrs.key?("height")
      args += %( width="#{width}" height="#{height}")
    end
    shortcode = kind == "paired-plot" ? "paired-plot" : "figure"
    prepare_pair(root, src) if kind == "paired-plot"
    ["{{#{open} #{shortcode} #{args} #{close}}}", count]
  end

  def prepare_markdown_image(match, raw_alt, raw_src, raw_title, page_dir, root, diagrams, cache, count)
    src = raw_src.start_with?("<") && raw_src.end_with?(">") ? raw_src[1..-2] : raw_src
    return [match, count] if src.empty?

    count += 1
    resolved, width, height, is_diagram = resolve_image(root, src, page_dir, diagrams, cache)
    lazy = count > 1
    return [match, count] unless is_diagram || lazy || (width && height)

    alt = raw_alt.gsub(/\\([\\\[\]"'])/) { Regexp.last_match(1) }
    parts = [%(src="#{escape_attr(resolved)}"), %(alt="#{escape_attr(alt)}")]
    if raw_title
      title = raw_title.gsub(/\\([\\"'])/) { Regexp.last_match(1) }
      parts << %(title="#{escape_attr(title)}")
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
