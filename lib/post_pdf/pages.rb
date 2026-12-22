# frozen_string_literal: true

module PostPdf
  # Addresses of the pages on the website.
  module Pages
    module_function

    # Address of the page that a file becomes. Hugo writes addresses in lower case, so
    # content/posts/ghNotif.md is /posts/ghnotif/. A file outside content/ has none.
    def url(file, root:, base_url:)
      rel = File.expand_path(file).delete_prefix(File.join(root.to_s, ""))
      page = rel[%r{\A(?:.*/)?content/(.+?)(?:/_?index)?\.md\z}, 1]
      page && "#{base_url.to_s.chomp("/")}/#{page.downcase}/"
    end

    # Address of the page that {{< relref "name" >}} leads to.
    def find(name, root:, base_url:)
      return if root.nil?

      stem = name.delete_prefix("/").delete_suffix(".md")
      file = Dir.glob("content/**/#{stem}{.md,/index.md,/_index.md}", base: root).first
      file && url(File.join(root, file), root: root, base_url: base_url)
    end
  end
end
