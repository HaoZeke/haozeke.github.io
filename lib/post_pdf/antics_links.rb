# frozen_string_literal: true

require "date"
require "fileutils"
require "json"
require "net/http"
require "openssl"
require "securerandom"
require "socket"
require "time"
require "timeout"
require "uri"

module PostPdf
  # Mint native Antics short links for PDF files (OokCite collection-share shape).
  #
  # POST https://antics-api.turtletech.us/api/links
  #   Authorization: Bearer $ANTICS_API_KEY
  #   Idempotency-Key / source_id: rgoswami-me-pdf:{slug}-{theme}
  #   target_url: https://rgoswami.me/pdf/{slug}-{theme}.pdf
  #
  # Stores public_url as https://sh.turtletech.us/{antics-slug}.
  class AnticsLinks
    class Error < StandardError
      attr_reader :status

      def initialize(message, status: nil, unavailable: false)
        super(message)
        @status = status
        @unavailable = unavailable || status.to_i == 429 || status.to_i >= 500
      end

      # The service is down or its quota is used up, so the next request would fail as well.
      def unavailable?
        @unavailable
      end
    end

    DEFAULT_API = "https://antics-api.turtletech.us/api/links"
    DEFAULT_SITE = "https://rgoswami.me"
    SOURCE_PREFIX = "rgoswami-me-pdf"
    FOLDER_PREFIX = "Blog/pdf"
    SLUG_RE = /\A[A-Za-z0-9_-]+\z/
    PUBLIC_URL_RE = %r{\Ahttps://sh\.turtletech\.us/[A-Za-z0-9_-]+\z}
    OPEN_TIMEOUT_S = 10
    READ_TIMEOUT_S = 30
    WRITE_TIMEOUT_S = 30
    MAX_ERROR_BODY_CHARS = 200
    DEFAULT_RETRY_DELAY_S = 0.5
    NETWORK_ERRORS = [
      Timeout::Error,
      SocketError,
      IOError,
      EOFError,
      OpenSSL::SSL::SSLError,
      Net::HTTPError,
      Net::ProtocolError,
      Errno::ECONNRESET,
      Errno::ECONNREFUSED,
      Errno::EHOSTUNREACH,
      Errno::ENETUNREACH,
      Errno::ETIMEDOUT,
      Errno::EPIPE
    ].freeze

    Result = Struct.new(:table, :created, :replayed, :errors, keyword_init: true)

    def self.valid_slug?(slug)
      slug.is_a?(String) && slug.match?(SLUG_RE)
    end

    # Minting stops when the service is unavailable. That does not fail the
    # site build; the PDF button stays on the same-origin file.
    def self.blocking_link_errors(errors)
      errors.reject { |err| err["unavailable"] }
    end

    def self.load_json(path)
      return {} unless File.file?(path)

      data = JSON.parse(File.read(path, encoding: "UTF-8"))
      data.is_a?(Hash) ? data : {}
    rescue JSON::ParserError
      {}
    end

    def self.merge_tables(existing, updated)
      merged = {}
      if existing.is_a?(Hash)
        existing.each do |slug, themes|
          next unless themes.is_a?(Hash)

          merged[slug.to_s] = themes.dup
        end
      end
      if updated.is_a?(Hash)
        updated.each do |slug, themes|
          next unless themes.is_a?(Hash)

          merged[slug.to_s] = (merged[slug.to_s] || {}).merge(themes)
        end
      end
      merged
    end

    def initialize(api_url: DEFAULT_API, token:, site: DEFAULT_SITE, post: nil, retry_delay: DEFAULT_RETRY_DELAY_S)
      @api_url = api_url.to_s.chomp("/")
      @token = token.to_s.strip
      raise ArgumentError, "ANTICS API token must not be empty" if @token.empty?

      @site = site.to_s.chomp("/")
      @post = post || method(:http_post)
      @retry_delay = retry_delay.to_f
    end

    def self.enrich_years!(entries, root:)
      entries.each do |slug, meta|
        slug_str = slug.to_s
        next unless valid_slug?(slug_str)
        next unless meta.is_a?(Hash)
        next if year_for(meta)

        year = year_from_content(root, slug_str, meta)
        meta["year"] = year if year
      end
      entries
    end

    def self.year_from_content(root, slug, meta = {})
      slug_str = slug.to_s
      return nil unless valid_slug?(slug_str)

      kind = meta["kind"].to_s
      if slug_str == "write-access"
        return year_for(json_generated(File.join(root, "static/data/write-access.json")))
      end
      if kind == "catalog" || slug_str == "packages"
        return year_for(yaml_updated(File.join(root, "data/packages.yaml")))
      end

      candidates = [
        File.join(root, "content/posts/#{slug_str}.md"),
        File.join(root, "content/posts/#{slug_str}/index.md"),
        File.join(root, "content/snippets/#{slug_str}.md"),
        File.join(root, "content/snippets/#{slug_str}/index.md")
      ]
      Dir.glob(File.join(root, "content/snippets/**/#{slug_str}/index.md")).each do |path|
        candidates << path
      end

      candidates.each do |path|
        next unless File.file?(path)

        year = year_from_markup(File.read(path, encoding: "UTF-8"))
        return year if year
      end

      year_from_org(root, slug_str)
    end

    def self.year_from_markup(text)
      require_relative "front_matter"
      fm, = FrontMatter.parse(text)
      year_for(fm["year"] || fm["date"] || fm["lastmod"])
    rescue FrontMatter::ParseError
      nil
    end

    ORG_DRAWER_RE = /
      (?:^[ \t]*CLOSED:[ \t]*\[(?<closed>[^\]]+)\][ \t]*\r?\n)?
      ^[ \t]*:PROPERTIES:[ \t]*\r?\n
      (?<props>.*?)
      ^[ \t]*:END:[ \t]*\r?$
    /mx

    def self.year_from_org(root, slug)
      return nil unless valid_slug?(slug.to_s)

      org_root = File.join(File.expand_path(root), "content-org")
      org_prefix = File.join(org_root, "")
      escaped = Regexp.escape(slug.to_s)
      file_slug_re = /^#\+export_file_name:[ \t]*#{escaped}[ \t]*\r?$/i
      prop_slug_re = /^[ \t]*:(?:EXPORT_FILE_NAME|EXPORT_HUGO_BUNDLE):[ \t]*#{escaped}[ \t]*\r?$/

      Dir.glob(File.join(org_root, "**", "*.*org")).sort.each do |path|
        next unless File.file?(path)

        rel = File.expand_path(path).delete_prefix(org_prefix)
        next if rel.split("/").include?("tmp")

        text = File.read(path, encoding: "UTF-8")
        if text.match?(file_slug_re)
          if (m = text.match(/^#\+date:[ \t]*(.+?)[ \t]*\r?$/i))
            year = year_for(m[1])
            return year if year
          end
        end

        text.scan(ORG_DRAWER_RE) do
          match = Regexp.last_match
          props = match[:props]
          next unless props.match?(prop_slug_re)

          if (dm = props.match(/^[ \t]*:EXPORT_DATE:[ \t]*(.+?)[ \t]*\r?$/))
            year = year_for(dm[1])
            return year if year
          end
          if match[:closed] && (cm = match[:closed].match(/(\d{4}-\d{2}-\d{2})/))
            year = year_for(cm[1])
            return year if year
          end
          if (lm = props.match(/^[ \t]*:EXPORT_HUGO_LASTMOD:[ \t]*(.+?)[ \t]*\r?$/))
            year = year_for(lm[1])
            return year if year
          end
        end
      end
      nil
    end
    private_class_method :year_from_org

    def self.yaml_updated(path)
      return nil unless File.file?(path)

      require "yaml"
      data = YAML.safe_load(File.read(path, encoding: "UTF-8"), permitted_classes: [Date, Time, DateTime])
      return nil unless data.is_a?(Hash)

      data["updated"] || data["date"]
    rescue Psych::Exception
      nil
    end
    private_class_method :yaml_updated

    def self.json_generated(path)
      return nil unless File.file?(path)

      data = JSON.parse(File.read(path, encoding: "UTF-8"))
      return nil unless data.is_a?(Hash)

      data["generated"] || data["updated"] || data["date"]
    rescue JSON::ParserError
      nil
    end
    private_class_method :json_generated

    def self.source_id(slug, theme)
      "#{SOURCE_PREFIX}:#{slug}-#{theme}"
    end

    def self.target_url(slug, theme, site: DEFAULT_SITE)
      "#{site.to_s.chomp("/")}/pdf/#{slug}-#{theme}.pdf"
    end

    def self.folder_path(year)
      "#{FOLDER_PREFIX}/#{year}"
    end

    def self.link_title(title, theme)
      "#{title} (#{theme})"
    end

    # Publish year (UTC, four digits) from an index row or a date-like value.
    def self.year_for(meta)
      raw = meta.is_a?(Hash) ? (meta["year"] || meta["date"]) : meta
      return nil if raw.nil? || raw.to_s.strip.empty?

      text = raw.to_s.strip
      return text if text.match?(/\A\d{4}\z/)

      Time.parse(text).utc.strftime("%Y")
    rescue ArgumentError
      nil
    end

    # What the last mint of a page asked for, with the links it got.
    def self.short_link(meta)
      link = meta["short_link"] if meta.is_a?(Hash)
      link.is_a?(Hash) ? link : {}
    end

    # A restored PDF index can contain links minted since the last source commit.
    # Use a link only for the file that the builder writes for this page and theme.
    def self.restore_known!(path, entries)
      existing = load_json(path)
      known = {}
      entries.each do |slug, meta|
        next unless valid_slug?(slug) && meta.is_a?(Hash)

        urls = short_link(meta)["urls"]
        files = meta["files"]
        next unless urls.is_a?(Hash) && files.is_a?(Hash)

        THEMES.each do |theme|
          next unless files[theme] == "#{slug}-#{theme}.pdf"
          next unless urls[theme].is_a?(String) && urls[theme].match?(PUBLIC_URL_RE)

          (known[slug] ||= {})[theme] = urls[theme]
        end
      end
      table = merge_tables(existing, known)
      write_json!(path, table) unless known.empty? || table == existing
      known.sum { |_, row| row.size }
    end

    # +entries+ is { slug => { "title" => ..., "year" => "2024", "files" => { ... } } }
    def mint(entries)
      table = {}
      created = 0
      replayed = 0
      errors = []
      unavailable = false

      entries.each do |slug, meta|
        slug_str = slug.to_s
        unless self.class.valid_slug?(slug_str)
          errors << { "slug" => slug_str, "theme" => "", "status" => nil, "error" => "invalid slug #{slug_str.inspect}" }
          next
        end
        unless meta.is_a?(Hash)
          errors << { "slug" => slug_str, "theme" => "", "status" => nil, "error" => "invalid metadata for #{slug_str}" }
          next
        end

        link = self.class.short_link(meta)
        title = (link["title"] || meta["title"] || slug_str).to_s
        year = self.class.year_for(link) || self.class.year_for(meta)
        files = meta["files"].is_a?(Hash) ? meta["files"] : {}
        row = {}
        files.each_key do |theme|
          theme = theme.to_s
          begin
            raise Error, "invalid theme #{theme.inspect}" unless self.class.valid_slug?(theme)
            raise Error, "missing publish year for #{slug_str}" if year.nil?

            url, status = mint_one(slug_str, theme, title, year)
            row[theme] = url
            created += 1 if status == 201
            replayed += 1 if status == 200
          rescue Error => e
            unavailable = e.unavailable?
            errors << {
              "slug" => slug_str, "theme" => theme, "status" => e.status, "error" => e.message, "unavailable" => unavailable
            }
            break if unavailable
          end
        end
        unless row.empty?
          table[slug_str] = row
          meta["short_link"] = { "title" => title, "year" => year, "urls" => (link["urls"] || {}).merge(row) }
        end
        break if unavailable
      end

      Result.new(table: table, created: created, replayed: replayed, errors: errors)
    end

    def write_json!(path, table)
      self.class.write_json!(path, table)
    end

    def self.write_json!(path, table)
      dir = File.dirname(path)
      FileUtils.mkdir_p(dir)
      tmp = File.join(dir, ".#{File.basename(path)}.tmp.#{Process.pid}.#{SecureRandom.hex(6)}")
      File.write(tmp, JSON.pretty_generate(table) + "\n")
      File.rename(tmp, path)
      path
    rescue StandardError
      FileUtils.rm_f(tmp) if tmp && File.exist?(tmp)
      raise
    end

    # After an error, the known links stay. The file lists those of its last commit,
    # and +entries+ remember the later ones.
    def write_result_json!(path, result, entries = {})
      return write_json!(path, result.table) if result.errors.empty?

      minted = entries.transform_values { |meta| self.class.short_link(meta)["urls"] }
      table = [minted, result.table].inject(self.class.load_json(path)) { |known, more| self.class.merge_tables(known, more) }
      table.empty? ? path : write_json!(path, table)
    end

    def mint_one(slug, theme, title, year)
      source_id = self.class.source_id(slug, theme)
      body = {
        "target_url" => self.class.target_url(slug, theme, site: @site),
        "title" => self.class.link_title(title, theme),
        "status_code" => 302,
        "forward_query" => false,
        "enabled" => true,
        "source_id" => source_id,
        "folder_path" => self.class.folder_path(year),
        "tags" => ["blog", "pdf", theme]
      }
      status, payload = post_with_retry(@api_url, headers(source_id), body)
      unless [200, 201].include?(status)
        raise Error.new("POST /api/links #{status}: #{truncate_text(payload)}", status: status)
      end

      url = payload.is_a?(Hash) ? payload["public_url"].to_s.strip : ""
      raise Error.new("missing public_url in #{truncate_text(payload)}", status: status) if url.empty?
      unless url.match?(PUBLIC_URL_RE)
        raise Error.new("unexpected public_url #{url}", status: status)
      end

      [url, status]
    end

    def headers(source_id)
      {
        "Authorization" => "Bearer #{@token}",
        "Content-Type" => "application/json",
        "Idempotency-Key" => source_id,
        "User-Agent" => "rgoswami.me-post-pdf/1"
      }
    end

    def http_post(url, headers, body)
      uri = URI.parse(url)
      req = Net::HTTP::Post.new(uri)
      headers.each { |k, v| req[k] = v }
      req.body = JSON.generate(body)
      res = Net::HTTP.start(
        uri.host,
        uri.port,
        use_ssl: uri.scheme == "https",
        open_timeout: OPEN_TIMEOUT_S,
        read_timeout: READ_TIMEOUT_S,
        write_timeout: WRITE_TIMEOUT_S
      ) do |http|
        http.request(req)
      end
      parsed = begin
        JSON.parse(res.body)
      rescue JSON::ParserError
        { "raw" => truncate_text(res.body.to_s) }
      end
      [res.code.to_i, parsed]
    end

    private

    def post_with_retry(url, hdrs, body)
      attempts = 0
      loop do
        attempts += 1
        begin
          status, payload = @post.call(url, hdrs, body)
          if status.is_a?(Integer) && status >= 500 && status <= 599 && attempts < 2
            sleep(@retry_delay) if @retry_delay.positive?
            next
          end
          return [status, payload]
        rescue *NETWORK_ERRORS => e
          if attempts < 2
            sleep(@retry_delay) if @retry_delay.positive?
            next
          end
          raise Error.new("network error: #{e.class}: #{truncate_text(e.message)}", unavailable: true)
        end
      end
    end

    def truncate_text(obj, limit: MAX_ERROR_BODY_CHARS)
      str = obj.is_a?(String) ? obj : obj.inspect
      return str if str.length <= limit

      "#{str[0, limit]}... (truncated)"
    end
  end
end
