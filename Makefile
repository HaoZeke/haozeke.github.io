# Convenience wrappers for exporting, previewing, building, and checking the site.
# Tool versions are managed by pixi.toml; build rules live in Rakefile.
#
# Run "make" or "make help" to list targets.

PIXI ?= pixi
PORT ?= 1313

.PHONY: help md preview serve server build hugo check check-code check-site test-post-pdf clean

help:
	@echo "Site tasks (via $(PIXI) and Rakefile)"
	@echo "====================================="
	@echo " make md             Export Org sources to Markdown and prepare figures"
	@echo " make preview        Export Org sources and serve a local preview (port $(PORT))"
	@echo " make serve          Serve already-exported content with Hugo (port $(PORT))"
	@echo " make build          Build production site into public/"
	@echo " make check          Run CI unit tests and rendered-site checks against public/"
	@echo " make check-code     Run post_code tests and verify pinned source revisions"
	@echo " make check-site     Check rendered links, anchors, series, math, search and feed"
	@echo " make test-post-pdf  Run figure export and PDF generator unit tests"
	@echo " make clean          Remove public/ and generated content/"
	@echo " make help           Show this help"

md:
	$(PIXI) run org

preview:
	$(PIXI) run org
	$(PIXI) run hugo server --buildDrafts --buildFuture --enableGitInfo --navigateToChanged --port $(PORT)

serve server:
	$(PIXI) run hugo server --buildDrafts --buildFuture --enableGitInfo --navigateToChanged --port $(PORT)

build hugo:
	$(PIXI) run build

check:
	$(PIXI) run check

check-code:
	$(PIXI) run check-code

check-site:
	$(PIXI) run check-site

test-post-pdf:
	$(PIXI) run test-post-pdf

clean:
	$(PIXI) run bundle exec rake clean
