# frozen_string_literal: true

module PostPdf
  # Discovers renderable pages from the Hugo content tree + packages data.
  class Sources
    DEFAULT_GLOBS = [
      "content/posts/*.md",
      "content/posts/**/index.md",
      "content/snippets/**/index.md",
      "content/snippets/*.md"
    ].freeze

    attr_reader :root, :errors

    def initialize(root)
      @root = File.expand_path(root)
      @errors = []
    end

    def markdown_paths
      paths = DEFAULT_GLOBS.flat_map do |g|
        Dir.glob(File.join(@root, g))
      end
      paths.select { |p| File.basename(p) != "_index.md" && !File.symlink?(p) && File.file?(p) }.uniq.sort
    end

    def packages_yaml
      path = File.join(@root, "data/packages.yaml")
      !File.symlink?(path) && File.file?(path) ? path : nil
    end

    def write_access_json
      path = File.join(@root, "static/data/write-access.json")
      !File.symlink?(path) && File.file?(path) ? path : nil
    end

    def documents(base_url: "https://rgoswami.me")
      @errors = []
      docs = markdown_paths.map do |path|
        read(Document.slug_for(path), path) { Document.from_post(path, base_url: base_url, root: @root) }
      end
      if (yaml = packages_yaml)
        docs << read("packages", yaml) { Document.from_packages(yaml, base_url: base_url) }
      end
      if (json = write_access_json)
        docs << read("write-access", json) { Document.from_write_access(json, base_url: base_url) }
      end
      docs.compact
    end

    private

    # Name the page that cannot be read, and go on with the others.
    def read(slug, path)
      yield
    rescue StandardError => e
      @errors << { "slug" => slug, "error" => "#{path.delete_prefix(File.join(@root, ""))}: #{e.message}" }
      nil
    end
  end
end
