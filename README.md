# Blog and notes at rgoswami.me

This repository stores the Hugo and Org source for [rgoswami.me](https://rgoswami.me). It includes articles, snippets, the reading shelf, and the package catalog.

Org files under `content-org/` export to `content/` via `ox-hugo` (`setup/setup-ox-hugo.el` and `scripts/mkMD.sh`). The site builds with the [hello-friend-ng-hz](themes/hello-friend-ng-hz/README.md) Hugo theme submodule. Full notes on citation styles, figure classes, Reading Room links, and pinned code listings live in [readme.org](readme.org).

## Licenses

- Articles in the [Research](https://rgoswami.me/categories/research/) category use [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- Other written pages use [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/).
- Repository code and inline code listings use the [Massachusetts Institute of Technology (MIT) License](LICENSE).
- Quoted material by other authors keeps its own license terms.

## Setup and build

Initialize the theme submodule and install dependencies inside the Pixi environment defined in [pixi.toml](pixi.toml):

```bash
git submodule update --init
pixi run setup
```

Export Org sources and build the production site:

```bash
pixi run org
pixi run build
pixi run check
```

Run `pixi run preview` to export Org sources and serve a local Hugo preview on port 1313. Pass `POST_PDF_SKIP=1 pixi run build` when Chromium is absent.

## Verification

Run `pixi run check` for the repository verification suite (`check-code`, `check-packages`, `test-post-pdf`, `test-js`, `check-code-site`, and `check-site`). Use `pixi run check-snapper` for semantic line breaks in `content-org/*.org` and `pixi run check-layout` for Chromium viewport measurements.

## Deployment

The `.github/workflows/site_builder.yml` workflow deploys `./public` to Cloudflare Pages (`rgoswami-me`) on every push to `src`. Automation publishes per-page PDFs to `post-pdfs` and metrics to `bot-metrics`. GitHub Pages serves the redirect from `pages-redirect`.
