# PostPdf

Incremental light/dark PDF export for rgoswami.me posts, snippets, and the
packages catalog. Pure Ruby (+ headless Chromium for print). No shell scripts.

## Storage: orphan `post-pdfs` branch

PDF binaries **do not live on `src`**. They are force-pushed as a **single
orphan commit** on `post-pdfs`, same pattern as the CV repo’s `pdfs` branch
(`HaoZeke/CV`).

```
src (source)  ──build──►  static/pdf/ (workdir, gitignored)
                              │
                              ├── hugo copies into public/pdf for deploy
                              └── rake postPdfPublish  →  force-push orphan post-pdfs
```

Incremental rebuild restores the previous tip first:

```
rake postPdfRestore   # fetch post-pdfs → static/pdf
rake postPdf          # depends on restore; only re-renders changed digests
rake postPdfMintLinks # reuse saved links or mint with ANTICS_API_KEY
rake postPdfPublish   # orphan commit + force-push
```

## Commands

```bash
bundle exec rake test_post_pdf    # unit tests (temp bare git; one prints a formula with Chromium)
bundle exec rake postPdf          # restore + incremental build
POST_PDF_FORCE=1 rake postPdf     # rebuild everything
POST_PDF_SKIP=1 rake hugoBuild    # skip PDFs entirely
bundle exec rake postPdfPublish   # force-push orphan branch
```

Env knobs:

| Variable | Default | Meaning |
|----------|---------|---------|
| `POST_PDF_BROWSER` | Search `PATH` | Absolute path to the Chromium or Chrome executable for printing and the formula test. A missing or non-executable path fails the build. |
| `POST_PDF_OUT` | `static/pdf` | Workdir for PDF artifacts |
| `POST_PDF_BRANCH` | `post-pdfs` | Orphan branch name |
| `POST_PDF_REMOTE_URL` | `git remote get-url origin` | Override remote (tests/CI token URL) |
| `POST_PDF_FORCE` | unset | Rebuild all |
| `POST_PDF_SKIP` | unset | No-op all PDF tasks |
| `ANTICS_API_KEY` | unset | With a key, request a short link for each PDF. Without one, reuse the links in the index. |
| `POST_PDF_LINKS` | `data/pdf_links.json` | Written table of `slug -> {light,dark}` short URLs. |
| `POST_PDF_STORE_BACKEND` | auto (`orphan` unless sync cmd set) | Storage backend: `orphan` (Git orphan branch) or `sync-cli` (S3/CAS snapshot sync CLI). |
| `SNAPSHOT_SYNC_CMD` / `POST_PDF_SYNC_CMD` / `EPUB_SYNC_CMD` | unset | Path or name of a snapshot sync binary supporting `--config <toml> push` and `pull --latest`. |
| `SNAPSHOT_SYNC_CONFIG` / `POST_PDF_SYNC_CONFIG` / `EPUB_SYNC_CONFIG` | unset | Explicit TOML config file for the snapshot sync binary. |
| `SNAPSHOT_S3_ENDPOINT` / `SNAPSHOT_S3_BUCKET` / `SNAPSHOT_S3_REGION` | unset | S3-compatible endpoint, bucket, and region used to generate a temporary `0600` config when no config file is passed. |
| `POST_PDF_SYNC_PREFIX` / `EPUB_SYNC_PREFIX` | `post-pdfs` / `epubs` | Snapshot prefix inside the bucket. |

### Optional S3/CAS snapshot store

When `POST_PDF_STORE_BACKEND=sync-cli` (or `POST_PDF_SYNC_CMD` / `SNAPSHOT_SYNC_CMD` is set),
`rake postPdfRestore` and `rake postPdfPublish` delegate to `PostPdf::SnapshotStore`, keeping
manifest-tracked incremental builds and `.manifest.json` / `index.json` short-link replay state
without force-pushing binary artifacts to a Git branch. `rake epubPublish` and `rake epubRestore`
archive generated series EPUBs and covers (`public/epub`) using the same content-addressed store.

Each page has separate light and dark links. A build without a key reads
`short_link.urls` from the restored PDF index. It checks the file name,
theme and short URL before merging each link into `data/pdf_links.json`.
It makes no Antics requests. `POST_PDF_SKIP=1` leaves the table alone.

Keep the title and year of the first request in `short_link` when you
rename a post. Antics uses them to recognise the request. If the service
is down or its quota runs out, the build keeps the links it knows.
A page without a short link offers the PDF itself.

## Page kinds

| Kind | Source | UI |
|------|--------|-----|
| `post` | `content/posts/*.md`, `content/snippets/**/index.md` | Title-cluster **Download PDF** |
| `catalog` | `data/packages.yaml` | Packages tools → **Packages PDF** |
| `catalog` | `static/data/write-access.json` | Packages tools → **Write-access PDF** (separate) |

Opt out: `pdf: false` in front matter, or `params.postPdf = false`.

## Typography

Atkinson Hyperlegible (`static/fonts/atkinson/`), print CSS in
`assets/post-pdf/print.css`, site chrome bundled by the theme (`hello-friend-ng-hz`).

## Write-access inventory (public artifact)

Full forge inventory (may include private repo *names*) stays local:

- `data/write-access.full.json` or `.tmp/write-access.full.json` (gitignored)
- or `WRITE_ACCESS_FULL=/path/to/full.json`

```bash
bundle exec rake writeAccessExport   # also runs before postPdf
```

Writes `static/data/write-access.json` with:

- **aggregates**: `total`, `public_total`, `private_total`, `org_count` (and per-org counts)
- **names**: public repositories, and the owners that have at least one

To keep an owner off the list, write it as `forge:owner` on a line of `data/write-access.unlisted.txt`
(gitignored). Its repositories are then in none of the figures. The export says which owners are
new on the list.

PDF and site UI both consume the public file. Private names never ship, and an owner whose
repositories are all private is part of the aggregates only.
The totals and their date also go into `upstream` in `data/packages.yaml`, where the page reads them.

## Markdown and links

Hugo reads the posts with Goldmark, the PDFs come from kramdown. `site_gfm.rb` takes the
CommonMark rule wherever the two differ on a post, so that both say the same.

Links within the site, `{{< relref >}}` included, get the full web address, since a PDF is
read away from the site. Folded blocks (`<details>`) print open.

## Images

Hugo `{{< figure src="..." >}}` shortcodes are expanded to real figures (not stripped).
Relative `src` values resolve next to the page bundle (`index.md`), then
`content-org/`, `static/`, and `public/`.
Site-relative paths resolve to `static/` / `public/` as `file://` when present; otherwise
`https://rgoswami.me/...` so CI can still embed images that already ship on the site.

Embedded videos and slides (`{{< youtube >}}` and `<iframe>`) become links to them.

## Formulas

MathJax draws them as SVG before Chromium prints. It comes from `node_modules/mathjax`, so run
`npm ci` first. Each formula carries its TeX as alternative text, which screen readers read out.
A new version of MathJax in `package-lock.json` prints the posts with formulas again.
