
# Builds the site into the repo root. `make help` lists the targets.
#
# Requires: odin, node and cmark-gfm (brew install odin cmark-gfm).
# The Node side is installed automatically on first build.
#
# Every recipe runs from the repo root, which matters: the generator resolves
# content/, src/templates and src/bridge/render.mjs relative to the working
# directory.

CMARK_GFM_LIBDIR ?= $(shell brew --prefix 2>/dev/null || echo /usr/local)/lib

GEN          := .build/gen
NODE_MODULES := src/bridge/node_modules
PORT         ?= 8321
GENFLAGS     ?=

.PHONY: build drafts serve deps clean help

build: $(NODE_MODULES)
	@mkdir -p .build
	odin build src/gen -out:$(GEN) -extra-linker-flags:"-L$(CMARK_GFM_LIBDIR)"
	$(GEN) $(GENFLAGS)

# Target-specific variables propagate to prerequisites, so this reuses the
# `build` recipe rather than repeating the compile-and-run.
drafts: GENFLAGS += --drafts
drafts: build

# Deliberately has no `build` prerequisite: restarting a server should not
# recompile the generator. Compose when you do want fresh output —
# `make build serve`, or `make drafts serve` to include drafts.
serve:
	python3 -m http.server $(PORT)

deps: $(NODE_MODULES)

clean:
	rm -rf .build .cache

# A real-file target, not a phony one: that is what keeps the install lazy.
# npm does not reliably bump the directory mtime last, hence the touch.
$(NODE_MODULES): src/bridge/package.json src/bridge/package-lock.json
	@echo "installing the Node bridge in src/bridge"
	cd src/bridge && npm install
	@touch $@

help:
	@echo "make build     build the site into the repo root (skips drafts)"
	@echo "make drafts    build including draft posts"
	@echo "make serve     serve the repo root on http://127.0.0.1:$(PORT)"
	@echo "make deps      install the Node bridge in src/bridge"
	@echo "make clean     remove .build/ and .cache/"
	@echo
	@echo "make build serve               build, then serve"
	@echo "make drafts serve              build with drafts, then serve"
	@echo "make -B deps                   force a reinstall"
