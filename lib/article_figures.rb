# frozen_string_literal: true

require "digest"
require "fileutils"
require "image_size"
require "open3"

# The PNGs remain available at their original URLs and in social cards.
# The article and its PDFs use a scalable rendering of the same DOT source.
module ArticleFigures
  module_function

  DOT_BLOCK = /^#\+begin_src[ \t]+dot[ \t]+([^\n]*)\n(.*?)^#\+end_src/im
  FIGURE = /\{\{<\s*figure\s+(.*?)\s*>\}\}/m
  STYLE = File.read(File.join(__dir__, "../assets/figures/diagram.css"))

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

  def dimensions(root, src, page_dir)
    return unless src.match?(%r{\A(?!//)[\w./-]+\.(?:png|jpe?g|gif|webp)\z}i)
    return if src.split("/").include?("..")

    path = File.join(src.start_with?("/") ? File.join(root, "static") : page_dir, src)
    ImageSize.path(path).size if File.file?(path)
  end

  def prepare(root, files)
    diagrams = sources(files)
    cache = {}
    Dir.glob(File.join(root, "content/**/*.md")).each do |page|
      original = File.read(page, encoding: "UTF-8")
      count = 0
      text = original.gsub(FIGURE) do |match|
        # Pandoc may quote the figure-number span as an HTML attribute.
        # Its class belongs to the caption, never to the figure shortcode.
        args = Regexp.last_match(1).gsub('<span class="&quot;figure-number&quot;">',
                                         '<span class=\"figure-number\">')
        src = args[/\bsrc="([^"]+)"/, 1]
        next match unless src

        count += 1
        name = File.basename(src)
        kind = args[/\bclass="([^"]+)"/, 1]
        if src.start_with?("/ox-hugo/") && diagrams.key?(name)
          path, width, height = cache[name] ||= diagram(root, name, diagrams.fetch(name))
          args = args.sub(%(src="#{src}"), %(src="#{path}"))
          kind ||= "diagram"
        else
          width, height = dimensions(root, src, File.dirname(page))
          kind ||= "plot" if src.start_with?("/islr/") || File.basename(page).start_with?("sr2-ch")
        end
        args += %( class="#{kind}") if kind && !args.match?(/\bclass="/)
        args += %( link="#{src}") if %w[plot drawing].include?(kind) && !args.match?(/\blink="/)
        args += %( loading="lazy") if count > 1 && !args.match?(/\bloading="/)
        if width && height && !args.match?(/\b(?:width|height)="/)
          args += %( width="#{width}" height="#{height}")
        end
        "{{< figure #{args} >}}"
      end
      File.write(page, text, encoding: "UTF-8") if text != original
    end
    puts "Prepared #{cache.length} Graphviz figures"
  end
end
