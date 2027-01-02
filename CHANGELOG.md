# Changelog

This file records all notable changes to this repository. Commit messages follow [Conventional Commits](https://www.conventionalcommits.org/).

- - -
## [v1.7.0](https://github.com/HaoZeke/haozeke.github.io/compare/v1.6.2..v1.7.0) - 2027-01-01
#### Features
- A profile at `/.well-known/host-meta.json` tells other programs where the feeds and the accounts of the site are. The list of followed feeds and the page about the author have addresses below `/.well-known/` too.
- The feeds name the accounts of the author, and link to the comments of each article.

#### Performance
- Pages can come from a cache near the reader for up to five minutes.

#### Bug Fixes
- Text stays in its place when a picture with only a width arrives. In the book on email, the page could show other words for a moment while a voice read it.
- Four pictures in the article on switching to Colemak state their size.

- - -
## [v1.6.2](https://github.com/HaoZeke/haozeke.github.io/compare/v1.6.1..v1.6.2) - 2027-01-01
#### Performance
- A phone answers a tap sooner while the scripts of a long article start. On the longest article with code, the browser is blocked for about a tenth of the time it was before.

#### Bug Fixes
- In Safari, a book keeps showing the control that has the keyboard focus, also when the browser reports its own scrolling early.

#### Content
- Some sentences in the articles are plainer.

#### Continuous Integration
- Each build of the site is kept for seven days as an archive, with a checksum for every file.

- - -
## [v1.6.1](https://github.com/HaoZeke/haozeke.github.io/compare/v1.6.0..v1.6.1) - 2027-01-01
#### Bug Fixes
- Browsers keep the stylesheet of the panel for syncing devices, as they do with all other files that are named by their content. They asked for it again each time, and Safari's engine then reported a wrong checksum when a page reloaded itself.

- - -
## [v1.6.0](https://github.com/HaoZeke/haozeke.github.io/compare/v1.5.0..v1.6.0) - 2027-01-01
#### Performance
- Long articles load with far less work for a phone. On the article about NEB projections, the browser is blocked for about a quarter of the time it was before, and it needs about a quarter of the time for styles and layout.

#### Bug Fixes
- The books on the shelf stay in their place when the panel for syncing devices appears.

#### Tests
- A test keeps the home page a splash page without lists of posts or papers.

- - -
## [v1.5.0](https://github.com/HaoZeke/haozeke.github.io/compare/v1.4.1..v1.5.0) - 2027-01-01
#### Features
- The picture viewer has a button for the actual size. A wide plot then scrolls in its frame, so its labels can be read on a phone without leaving the article or the book.

#### Bug Fixes
- The filters on the pages for series, statistics, packages and tags keep the focus in Chrome after going back.
- In Safari, the book reader shows the page with the control that has the keyboard focus, on a busy computer as well.
- The footnote on nanobind has its original reason for Eigen arrays again.

- - -
## [v1.4.1](https://github.com/HaoZeke/haozeke.github.io/compare/v1.4.0..v1.4.1) - 2027-01-01
#### Bug Fixes
- Books open in the browser again. The script policy from v1.3.0 let only the first script of a page register it, so none of the 20 books opened and no page was kept for reading offline.
- Sentence breaks wait until the formulas of a page are drawn.
- The browser uses the stylesheet it has preloaded and does not fetch it twice.

- - -
## [v1.4.0](https://github.com/HaoZeke/haozeke.github.io/compare/v1.3.1..v1.4.0) - 2026-12-31
#### Features
- The Markdown index lists separate downloads for posts, snippets and the research category. Each entry gives the article count, the size in bytes and an estimate of the token count.

#### Bug Fixes
- Browsers check the index and each download for changes before reusing a cached copy.

- - -
## [v1.3.1](https://github.com/HaoZeke/haozeke.github.io/compare/v1.3.0..v1.3.1) - 2026-12-31
#### Bug Fixes
- The site information response links to the CV.
- Four talks retain both PDF links when the short link service is offline.
- Articles accept `text/x-bibtex` as well as `application/x-bibtex`.
- Git ignores Hugo's editor configuration and the image cache that Rake creates.

- - -
## [v1.3.0](https://github.com/HaoZeke/haozeke.github.io/compare/v1.2.1..v1.3.0) - 2026-12-31
#### Features
- Readers can run the Python examples in their browser.
- The search and citation interfaces have a catalogue and an OpenAPI description. Each article links to its data and citation formats.
- Long Markdown archives have smaller sections for individual downloads.
- The site includes slides and supplementary material for talks from 2022 to 2024.
- The theme bundles scripts, preloads fonts and restricts which scripts can write HTML.

- - -
## [v1.2.1](https://github.com/HaoZeke/haozeke.github.io/compare/v1.2.0..v1.2.1) - 2026-12-31
#### Bug Fixes
- The home page identifies `llms.txt` as plain text. The Markdown export leaves that file intact.

- - -
## [v1.2.0](https://github.com/HaoZeke/haozeke.github.io/compare/v1.1.0..v1.2.0) - 2026-12-31
#### Features
- (**agent-webmcp**) add Accept: text/markdown middleware, Search for Agents, api-catalog, favicon.svg, and header hardening - ([b09cffd](https://github.com/HaoZeke/haozeke.github.io/commit/b09cffd31)) - [@HaoZeke](https://github.com/HaoZeke)
- (**theme**) pin hello-friend-ng-hz to v4.55.0 (Agent Skills v0.2.0 SKILL.md, WebMCP, FAIR Signposting, Zotero RDFa, speculation rules) - ([8b1e2b9](https://github.com/HaoZeke/haozeke.github.io/commit/8b1e2b9da)) - [@HaoZeke](https://github.com/HaoZeke)

- - -
## [v1.1.0](https://github.com/HaoZeke/haozeke.github.io/compare/7f902ec64a4efe5137ab107937917986d06e4b0f..v1.1.0) - 2026-12-31
#### Features
- (**seo**) add RFC 8288 Link headers and Agent Skills discovery index - ([7f902ec](https://github.com/HaoZeke/haozeke.github.io/commit/7f902ec64a4efe5137ab107937917986d06e4b0f)) - [@HaoZeke](https://github.com/HaoZeke)

- - -

## [v1.0.2](https://github.com/HaoZeke/haozeke.github.io/compare/06e625cb0734566a1bb1ab4031c221f3f685c63f..v1.0.2) - 2026-12-31
#### Bug Fixes
- (**seo**) omit thin taxonomy roots from sitemap and link SciMap chooser - ([06e625c](https://github.com/HaoZeke/haozeke.github.io/commit/06e625cb0734566a1bb1ab4031c221f3f685c63f)) - [@HaoZeke](https://github.com/HaoZeke)

- - -

## [v1.0.1](https://github.com/HaoZeke/haozeke.github.io/compare/e03255275519c89e3bfbb22c49a810f7da2e71d6..v1.0.1) - 2026-12-31
#### Bug Fixes
- (**archives**) filter every entry under a tag or category on one page - ([e032552](https://github.com/HaoZeke/haozeke.github.io/commit/e03255275519c89e3bfbb22c49a810f7da2e71d6)) - [@HaoZeke](https://github.com/HaoZeke)

- - -

## Release [v1.0.0](https://github.com/HaoZeke/haozeke.github.io/releases/tag/v1.0.0) - 2026-12-30

### Maintenance

- Add repository standards configuration and baseline release tag.

- - -

