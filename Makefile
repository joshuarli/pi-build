export TMPDIR := $(CURDIR)/.work/tmp
XSH ?= sh bootstrap/buildlib-tasks
XSHT ?= sh bootstrap/xsht
TARGET ?= aarch64-apple-darwin
PROFILE ?= full
VERSION ?= 1.10.0
NODE ?= node
PRODUCT := pi-$(PROFILE)
STEM := $(PRODUCT)-$(VERSION)-$(TARGET)
BUILD := .work/build/$(TARGET)/$(PROFILE)
ARTIFACT := dist/$(PROFILE)/$(STEM).tar.xz
MANIFEST := dist/$(PROFILE)/$(STEM).manifest.json
REPRO := .work/repro/$(TARGET)/$(STEM).tar.xz
VERIFY_ROOT := .work/verify/$(TARGET)/$(PROFILE)
SIZE_THRESHOLD ?= 5

.PHONY: prepare build verify repro sizes size-diff test coverage lint clean mutants-diff mutants-xsh

prepare:
	mkdir -p "$(TMPDIR)"
	PREPARE_LOCKS=1 $(NODE) --version
	PREPARE_LOCKS=1 $(XSH) tools/build.xsh "$(TARGET)" "$(PROFILE)" "$(BUILD)" "$(ARTIFACT)" "$(VERSION)"

build:
	mkdir -p "$(TMPDIR)"
	$(NODE) --version
	$(XSH) tools/build.xsh "$(TARGET)" "$(PROFILE)" "$(BUILD)" "$(ARTIFACT)" "$(VERSION)"

verify:
	mkdir -p "$(TMPDIR)"
	$(XSH) tools/archive.xsh verify "$(ARTIFACT)" "$(MANIFEST)" "$(TARGET)" "$(PROFILE)" >/dev/null
	rm -rf -- "$(VERIFY_ROOT)"
	mkdir -p "$(VERIFY_ROOT)"
	$(XSH) tools/archive.xsh unpack "$(ARTIFACT)" "$(VERIFY_ROOT)"
	$(NODE) "$(VERIFY_ROOT)/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js" --version
	TMPDIR="$(CURDIR)/.work/tmp" $(NODE) tools/verify.mjs "$(CURDIR)/$(VERIFY_ROOT)" --pty
	TMPDIR="$(CURDIR)/.work/tmp" $(NODE) tools/verify-providers.mjs "$(CURDIR)/$(VERIFY_ROOT)" "$(PROFILE)"

repro: build
	mkdir -p "$(TMPDIR)"
	$(NODE) --version
	$(XSH) tools/build.xsh "$(TARGET)" "$(PROFILE)" ".work/repro/$(TARGET)/$(PROFILE)" "$(REPRO)" "$(VERSION)"
	cmp "$(ARTIFACT)" "$(REPRO)"

sizes:
	mkdir -p "$(TMPDIR)"
	$(XSH) tools/sizes.xsh "$(PROFILE)"

size-diff:
	mkdir -p "$(TMPDIR)"
	$(XSH) tools/sizes.xsh "$(PROFILE)" "$(REFERENCE)" --threshold "$(SIZE_THRESHOLD)"

test:
	mkdir -p "$(TMPDIR)"
	$(XSHT) test

# XSH mutation check: disable one archive-validation refusal at a time and
# require its native test to fail. With BASE set, only changed modules run.
mutants-diff:
	@test -n "$(BASE)" -a -n "$(SHARD)" || { printf '%s\n' 'set BASE and SHARD'; exit 2; }
	@BASE="$(BASE)" $(XSH) tools/xsh_mutants.xsh

mutants-xsh:
	$(XSH) tools/xsh_mutants.xsh

coverage:
	mkdir -p "$(TMPDIR)/coverage"
	$(XSHT) test --cov --cov-json "$(TMPDIR)/coverage/coverage.json"

lint:
	mkdir -p "$(TMPDIR)"
	$(XSHT) check tools tests

clean:
	@for artifact in ./dist; do \
	  if test -L "$$artifact" || { test -e "$$artifact" && ! test -d "$$artifact"; }; then \
	    printf '%s\n' "make clean: $$artifact must be a local build directory" >&2; exit 1; \
	  fi; \
	done
	rm -rf -- ./dist
