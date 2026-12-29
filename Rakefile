# frozen_string_literal: true

require "rake"

# Variables
ORG_FILES = Rake::FileList.new("content-org/**/*.*org") do |fl|
  fl.exclude("**/tmp/*")
end

# Debug
Rake.application.options.trace_rules = true
oxTmp = File.join(Dir.pwd, ".tmp/ox-hugo-dev")
oxSetup = File.join(Dir.pwd, "setup")
rgScripts = File.join(Dir.pwd, "scripts")

# Tasks
task default: :hugoServe

desc "Clean the generated content"
task :clean do
  rm_rf "public"
  rm_rf "content"
end

desc "Serve site with Hugo"
task :hugoServe, [:port] => [:md] do |_t, args|
  args.with_defaults(port: ENV.fetch("PORT", "1313"))
  bind = ENV.fetch("HUGO_BIND", "127.0.0.1")
  sh "hugo", "server",
     "--bind", bind.to_s,
     "--port", args.port.to_s,
     "--buildDrafts", "--buildFuture", "--enableGitInfo", "--navigateToChanged"
end

desc "Build site with Hugo"
task :hugoBuild, [:cachedir] => %i[md postPdf postPdfMintLinks] do |_t, args|
  args.with_defaults(cachedir: File.expand_path("cacheDir/images", Dir.pwd))
  sh "hugo", "--minify", "--enableGitInfo", "--gc", "--buildFuture",
     "--cacheDir", File.expand_path(args.cachedir.to_s, Dir.pwd)
end

desc "Orgmode to markdown with Emacs"
task md: ORG_FILES.ext(".md") do
  require_relative "lib/article_figures"
  ArticleFigures.prepare(Dir.pwd, ORG_FILES)
end

rule ".md" => ->(f) { source_for_md(f) } do |t|
  file t.name => t.source do
    sh "#{rgScripts}/mkMD.sh", t.source, oxSetup, oxTmp
  end
  Rake::Task[t.name].invoke
end

# For zsh:
# rake optImages\[content-org\]
desc "Optimize images"
task :optImages, [:sources] do |_t, args|
  require "image_optim"
  image_optim = ImageOptim.new(skip_missing_workers: true)
  args.with_defaults(sources: "public")
  pattern = File.join(args.sources.to_s, "**", "*.{png,jpg,jpeg,svg,gif}")
  image_optim.optimize_images!(Dir.glob(pattern)) do |unoptimized, optimized|
    puts "Testing #{unoptimized}"
    puts "==> Optimized inplace" if optimized
  end
end

# --- Post PDF (Ruby, incremental, unit-tested) ---

$LOAD_PATH.unshift(File.expand_path("lib", __dir__))

desc "Unit tests for figure export and post PDF generator (one prints a formula with Chromium)"
task :test_post_pdf do
  ruby "-Ilib:test", "test/post_pdf/run.rb"
end

def post_pdf_out_dir
  File.expand_path(ENV.fetch("POST_PDF_OUT", "static/pdf"), Dir.pwd)
end

def post_pdf_branch
  ENV.fetch("POST_PDF_BRANCH", PostPdf::OrphanBranch::DEFAULT_BRANCH)
end

def epub_out_dir
  File.expand_path(ENV.fetch("EPUB_OUT", "public/epub"), Dir.pwd)
end

desc "Restore PDFs from snapshot store or orphan branch for incremental rebuild"
task :postPdfRestore do
  require "post_pdf"
  skip = ENV["POST_PDF_SKIP"] == "1"
  if skip
    puts "postPdfRestore: skipped (POST_PDF_SKIP=1)"
    next
  end

  out = post_pdf_out_dir
  if PostPdf::SnapshotStore.backend_from_env == :snapshot
    store = PostPdf::SnapshotStore.from_env(source_dir: out, kind: :pdf)
    result = store.restore!
    if result[:skipped]
      puts "postPdfRestore: no snapshot at #{store.prefix} yet (#{result[:reason]})"
    else
      puts "postPdfRestore: restored #{result[:restored]} files from snapshot #{store.prefix}"
    end
  else
    branch = post_pdf_branch
    orphan = PostPdf::OrphanBranch.new(
      source_dir: out,
      branch: branch,
      remote_url: ENV["POST_PDF_REMOTE_URL"],
      repo_dir: Dir.pwd
    )
    result = orphan.restore!
    if result[:skipped]
      puts "postPdfRestore: no #{branch} yet (#{result[:reason]})"
    else
      puts "postPdfRestore: restored #{result[:restored]} files from #{branch}"
    end
  end
end

desc "Export public write-access JSON from full inventory (aggregates keep private counts; names public-only)"
task :writeAccessExport do
  require "post_pdf"
  result = PostPdf::WriteAccess.export!(root: Dir.pwd)
  if result[:skipped]
    puts "writeAccessExport: skipped (#{result[:reason]})"
  else
    puts "writeAccessExport: #{result[:total]} total · #{result[:public_total]} public · #{result[:private_total]} private → #{result[:public_path]}"
    puts "writeAccessExport: new on the list: #{result[:new_owners].join(", ")}" if result[:new_owners].any?
  end
end

desc "Build per-page light/dark PDFs (incremental; needs chromium)"
task postPdf: %i[postPdfRestore writeAccessExport] do
  require "post_pdf"
  force = ENV["POST_PDF_FORCE"] == "1"
  skip = ENV["POST_PDF_SKIP"] == "1"
  if skip
    puts "postPdf: skipped (POST_PDF_SKIP=1)"
    next
  end

  printer = PostPdf::Chromium.new
  unless printer.available?
    warn "postPdf: chromium not found — skipping PDF generation (set POST_PDF_SKIP=1 to silence)"
    next
  end

  builder = PostPdf::Builder.new(
    root: Dir.pwd,
    out_dir: post_pdf_out_dir,
    force: force,
    printer: printer
  )
  result = builder.run
  puts "postPdf: built=#{result.built.size} skipped=#{result.skipped.size} removed=#{result.removed.size} errors=#{result.errors.size}"
  result.built.first(10).each { |s| puts "  + #{s}" }
  puts "  … #{result.built.size - 10} more" if result.built.size > 10
  result.errors.each { |e| warn "  ! #{e["slug"]}: #{e["error"]}" }
  abort "postPdf: #{result.errors.size} error(s)" unless result.errors.empty?
end

desc "Force rebuild all post PDFs"
task :postPdfForce do
  ENV["POST_PDF_FORCE"] = "1"
  Rake::Task[:postPdf].invoke
end

desc "Restore PDF short links and mint new ones when ANTICS_API_KEY is set"
task :postPdfMintLinks do
  require "post_pdf"
  require "json"

  if ENV["POST_PDF_SKIP"] == "1"
    puts "postPdfMintLinks: skipped (POST_PDF_SKIP=1)"
    next
  end

  index_path = File.join(post_pdf_out_dir, "index.json")
  unless File.file?(index_path)
    warn "postPdfMintLinks: no #{index_path} — nothing to mint"
    next
  end

  index = JSON.parse(File.read(index_path, encoding: "UTF-8"))
  entries = index["entries"] || {}
  dest = File.expand_path(ENV.fetch("POST_PDF_LINKS", "data/pdf_links.json"), Dir.pwd)
  token = ENV["ANTICS_API_KEY"].to_s.strip
  if token.empty?
    count = PostPdf::AnticsLinks.restore_known!(dest, entries)
    puts "postPdfMintLinks: found #{count} short links in the PDF index (ANTICS_API_KEY unset)"
    next
  end

  PostPdf::AnticsLinks.enrich_years!(entries, root: Dir.pwd)
  minter = PostPdf::AnticsLinks.new(token: token)
  result = minter.mint(entries)
  manifest = PostPdf::Manifest.new(File.join(post_pdf_out_dir, ".manifest.json"))
  result.table.each_key do |slug|
    entry = manifest[slug]
    short_link = entries.dig(slug, "short_link")
    entry["short_link"] = short_link if entry && short_link
  end
  manifest.save! unless manifest.slugs.empty?
  minter.write_result_json!(dest, result, entries)
  puts "postPdfMintLinks: created=#{result.created} replayed=#{result.replayed} errors=#{result.errors.size} → #{dest}"
  result.errors.each { |e| warn "  ! #{e["slug"]}/#{e["theme"]}: #{e["error"]}" }
  blocking = PostPdf::AnticsLinks.blocking_link_errors(result.errors)
  abort "postPdfMintLinks: #{blocking.size} error(s)" unless blocking.empty?
  unless result.errors.empty?
    warn "postPdfMintLinks: the link service is down or its quota is used up; the remaining links were not minted"
  end
end

desc "Publish static/pdf to snapshot store or orphan branch"
task :postPdfPublish do
  require "post_pdf"
  skip = ENV["POST_PDF_SKIP"] == "1"
  if skip
    puts "postPdfPublish: skipped (POST_PDF_SKIP=1)"
    next
  end

  out = post_pdf_out_dir
  pdf_count = Dir.glob(File.join(out, "*.pdf")).count { |p| !File.symlink?(p) && File.file?(p) }
  if pdf_count.zero?
    warn "postPdfPublish: no PDFs in #{out} -- nothing to publish"
    next
  end

  if PostPdf::SnapshotStore.backend_from_env == :snapshot
    store = PostPdf::SnapshotStore.from_env(source_dir: out, kind: :pdf)
    result = store.publish!
    puts "postPdfPublish: pushed #{result[:pdfs]} PDFs -> #{result[:prefix]} (#{result[:snapshot]})"
  else
    branch = post_pdf_branch
    orphan = PostPdf::OrphanBranch.new(
      source_dir: out,
      branch: branch,
      remote_url: ENV["POST_PDF_REMOTE_URL"],
      repo_dir: Dir.pwd
    )
    result = orphan.publish!
    puts "postPdfPublish: force-pushed #{result[:pdfs]} PDFs -> #{result[:branch]} (#{result[:message]})"
  end
end

desc "Archive generated EPUB books to snapshot store when configured"
task :epubPublish do
  require "post_pdf"
  cmd = ENV["EPUB_SYNC_CMD"].to_s.strip
  cmd = ENV["SNAPSHOT_SYNC_CMD"].to_s.strip if cmd.empty?
  if cmd.empty?
    puts "epubPublish: skipped (EPUB_SYNC_CMD / SNAPSHOT_SYNC_CMD unset)"
    next
  end

  out = epub_out_dir
  epub_count = Dir.glob(File.join(out, "*.epub")).count { |p| !File.symlink?(p) && File.file?(p) }
  if epub_count.zero?
    warn "epubPublish: no EPUBs in #{out} -- nothing to publish"
    next
  end

  store = PostPdf::SnapshotStore.from_env(source_dir: out, kind: :epub)
  result = store.publish!
  puts "epubPublish: pushed #{result[:epubs]} EPUBs -> #{result[:prefix]} (#{result[:snapshot]})"
end

desc "Restore archived EPUB books from snapshot store when configured"
task :epubRestore do
  require "post_pdf"
  cmd = ENV["EPUB_SYNC_CMD"].to_s.strip
  cmd = ENV["SNAPSHOT_SYNC_CMD"].to_s.strip if cmd.empty?
  if cmd.empty?
    puts "epubRestore: skipped (EPUB_SYNC_CMD / SNAPSHOT_SYNC_CMD unset)"
    next
  end

  store = PostPdf::SnapshotStore.from_env(source_dir: epub_out_dir, kind: :epub)
  result = store.restore!
  if result[:skipped]
    puts "epubRestore: no snapshot at #{store.prefix} yet (#{result[:reason]})"
  else
    puts "epubRestore: restored #{result[:restored]} files from snapshot #{store.prefix}"
  end
end

# From https://avdi.codes/rake-part-3-rules/
def source_for_md(md_file)
  ORG_FILES.detect { |f| f.ext("") == md_file.ext("") }
end
