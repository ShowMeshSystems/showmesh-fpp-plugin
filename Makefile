MODULE   := github.com/showmeshsystems/showmesh-fpp-plugin
CMD      := ./cmd/showmesh-fpp-plugin
BIN_DIR  := ./bin
BIN      := $(BIN_DIR)/showmesh-fpp-plugin

VERSION    ?= dev
# --short alone abbreviates to whatever length is unambiguous in the
# clone's own object count, so a shallow CI clone and a full local clone
# stamp different lengths for the same commit. --short=12 fixes the length.
COMMIT     := $(shell git rev-parse --short=12 HEAD 2>/dev/null || echo none)
BUILD_DATE := $(shell date -u +%Y-%m-%dT%H:%M:%SZ)

GOLANGCI_LINT_VERSION ?= v2.6.2

LDFLAGS := -X $(MODULE)/internal/version.Version=$(VERSION) \
           -X $(MODULE)/internal/version.Commit=$(COMMIT) \
           -X $(MODULE)/internal/version.BuildDate=$(BUILD_DATE)

.PHONY: build
build:
	mkdir -p $(BIN_DIR)
	CGO_ENABLED=0 go build -ldflags "$(LDFLAGS)" -o $(BIN) $(CMD)

.PHONY: test
test:
	go test -count=1 ./...

.PHONY: test-race
test-race:
	go test -race -count=1 ./...

.PHONY: vet
vet:
	go vet ./...

.PHONY: fmt
fmt:
	gofmt -w .

.PHONY: fmt-check
fmt-check:
	@unformatted=$$(gofmt -l .); \
	if [ -n "$$unformatted" ]; then \
		echo "gofmt needed on:"; echo "$$unformatted"; exit 1; \
	fi

.PHONY: lint
lint:
	@if command -v golangci-lint >/dev/null 2>&1; then \
		echo "using installed golangci-lint"; \
		golangci-lint run ./...; \
	else \
		echo "golangci-lint not on PATH; using go run github.com/golangci/golangci-lint/v2/cmd/golangci-lint@$(GOLANGCI_LINT_VERSION)"; \
		go run github.com/golangci/golangci-lint/v2/cmd/golangci-lint@$(GOLANGCI_LINT_VERSION) run ./...; \
	fi

.PHONY: native
native:
	$(MAKE) -C native all

.PHONY: native-test
native-test:
	$(MAKE) -C native check-host-neutral
	$(MAKE) -C native test
	$(MAKE) -C native adapter-syntax-check

.PHONY: check
check: fmt-check vet lint test native-test

# Run before merging the current branch's pull request. Needs the network and
# an open PR, so it is not part of `make check`.
.PHONY: pr-ready-check
pr-ready-check:
	@scripts/pr-ready-check.sh

# ---------------------------------------------------------------------------
# Prebuilt FPP 10 adapter objects
#
# FPP 10 checks an API-version integer and four ABI probe sizes at dlopen
# (docs/research/prebuilt-native-plugin-distribution.md), so a `.so` built
# once against the pinned FPP 10 headers can ship instead of compiling on
# every host. Built inside a debian:trixie container, the same base
# FalconChristmas/fpp's own Docker/Dockerfile uses, via
# scripts/build-prebuilt-fpp10.sh, which owns the actual compile flags.
# amd64 is native and cheap and runs in CI; arm64 and armv7 run under QEMU
# emulation and are a release-time build only, not a per-PR one.
# ---------------------------------------------------------------------------
PREBUILT_FPP10_DIR := dist/prebuilt/fpp10

.PHONY: prebuilt-fpp10-amd64
prebuilt-fpp10-amd64:
	scripts/build-prebuilt-fpp10.sh --arch amd64 --version "$(DIST_VERSION)" --out-dir $(PREBUILT_FPP10_DIR)

.PHONY: prebuilt-fpp10-arm64
prebuilt-fpp10-arm64:
	scripts/build-prebuilt-fpp10.sh --arch arm64 --version "$(DIST_VERSION)" --out-dir $(PREBUILT_FPP10_DIR)

.PHONY: prebuilt-fpp10-armv7
prebuilt-fpp10-armv7:
	scripts/build-prebuilt-fpp10.sh --arch armv7 --version "$(DIST_VERSION)" --out-dir $(PREBUILT_FPP10_DIR)

# Release-time only. NOT part of `make check` or the per-PR CI matrix: arm64
# and armv7 build under QEMU emulation, measured at about 9 minutes for
# armv7 on a 4 vCPU x86_64 box (docs/research/prebuilt-native-plugin-distribution.md).
.PHONY: prebuilt-fpp10-all
prebuilt-fpp10-all: prebuilt-fpp10-amd64 prebuilt-fpp10-arm64 prebuilt-fpp10-armv7

# Builds one architecture (default amd64, the one CI checks) twice and
# fails loudly if the two objects are not byte-identical. Proves the build
# is reproducible on this one machine, in this one docker buildx instance;
# it does not prove a different machine or docker version would agree.
.PHONY: verify-prebuilt-fpp10-reproducible
verify-prebuilt-fpp10-reproducible:
	scripts/build-prebuilt-fpp10.sh --arch $(or $(ARCH),amd64) --version "$(DIST_VERSION)" --out-dir $(PREBUILT_FPP10_DIR)/.verify --verify-reproducible

# Bench scaffolding, not the product: stands up a containerized fppd (FPP 9
# or FPP 10; pass MAJOR=fpp10) and runs bench/fpp-plugin-load's assertions
# against it. Requires Docker; not part of `make check` because it needs a
# real container runtime and a multi-minute image build on a fresh machine.
# Override BENCH_ID and BENCH_HTTP_PORT to run more than one at a time.
# CPU selects the container's platform (amd64, the default, or arm64); see
# the README for what each means for emulation.
# Removes its container and network when it ends; pass --keep to the script to
# keep them, then run `scripts/test-plugin-load-fpp.sh --id <id> --down`.
# See bench/fpp-plugin-load/README.md.
.PHONY: test-plugin-load-fpp
test-plugin-load-fpp:
	scripts/test-plugin-load-fpp.sh \
		--major $(or $(MAJOR),fpp9) \
		--cpu $(or $(CPU),amd64) \
		--id $(or $(BENCH_ID),local) \
		--port $(or $(BENCH_HTTP_PORT),8190)

.PHONY: clean
clean:
	rm -rf $(BIN_DIR) $(DIST)
	$(MAKE) -C native clean

# ---------------------------------------------------------------------------
# Release artifacts
#
# FPP hosts carry no Go toolchain, so this binary is installed as a
# prebuilt, sha256-verified static binary. The artifact contract is pinned
# so the packaging repository can fetch and verify against it without a
# coordinated second change:
#   tag:   v<VERSION>, a release on this repository
#   asset: showmesh-fpp-plugin_<VERSION>_linux_<ARCH>.tar.gz, ARCH in
#          {amd64, arm64, armv7}
#   sums:  showmesh-fpp-plugin_<VERSION>_SHA256SUMS, standard sha256sum
#          format ("<hex>  <filename>")
#
# Nothing here publishes anything. A release is published by hand as a
# GitHub pre-release on this repository, with these exact files.
# ---------------------------------------------------------------------------
DIST         := ./dist
DIST_VERSION ?= $(VERSION)

# The pinned commit's own timestamp, not $(BUILD_DATE)'s wall clock, which
# by construction differs on every invocation and would make two builds of
# one commit non-reproducible for no reason connected to the source.
DIST_COMMIT_DATE := $(shell git show -s --format=%cI HEAD 2>/dev/null || echo unknown)
DIST_LDFLAGS := -X $(MODULE)/internal/version.Version=$(DIST_VERSION) \
                -X $(MODULE)/internal/version.Commit=$(COMMIT) \
                -X $(MODULE)/internal/version.BuildDate=$(DIST_COMMIT_DATE)

# The exact toolchain release builds use, so a local go1.26 and CI's
# go1.25 do not produce different bytes for the same commit. Read from
# go.mod's `go` line rather than duplicated here, so the two cannot drift.
# GOTOOLCHAIN names an exact version (no "+auto" suffix), so `go` always
# switches to it, downloading it if needed, even when a newer `go` is on
# PATH; this pin applies only to the release build commands, not to
# `make build`/`make test`, which still exercise whatever `go` is on PATH.
GO_RELEASE_TOOLCHAIN := go$(shell awk '/^go [0-9]/{print $$2; exit}' go.mod)

# Refuses to build a release artifact from a dirty working tree. The
# manifest's sourceCommit and the binaries' stamped commit both name HEAD;
# with uncommitted or untracked changes present, that name would not
# describe what was actually built.
.PHONY: check-clean-tree
check-clean-tree:
	@if [ -n "$$(git status --porcelain)" ]; then \
		echo "release: refusing to build from a dirty working tree" >&2; \
		git status --porcelain >&2; \
		exit 1; \
	fi

# The determinism flags below (--sort, --owner, --group, --numeric-owner,
# --mtime) are GNU tar's, not macOS bsdtar's. TAR_IS_GNU gates on that at
# parse time so a machine with neither still gets a correct tarball, just
# not a byte-reproducible one; CI always has GNU tar.
TAR := $(shell command -v gtar 2>/dev/null || command -v tar 2>/dev/null)
TAR_IS_GNU := $(shell $(TAR) --version 2>/dev/null | grep -qi 'gnu tar' && echo yes)

# $(1) GOARCH, $(2) extra build env, $(3) the asset filename's ARCH label
# (not always $(1): armv7's GOARCH is "arm"), $(4) output directory.
#
# -trimpath makes the binary reproducible; it does not touch the archive.
# A plain `tar -czf` still records each entry's mtime, uid, gid, and
# owner/group NAME, which a GNU tar running as root on the installing host
# would apply to the extracted file, and gzip's own header carries a
# timestamp. Piping to `gzip -n` strips those; tar's built-in -z cannot.
define build_and_package
	mkdir -p $(4)
	rm -f $(4)/showmesh-fpp-plugin
	GOOS=linux GOARCH=$(1) $(2) CGO_ENABLED=0 GOTOOLCHAIN=$(GO_RELEASE_TOOLCHAIN) go build -trimpath -ldflags "$(DIST_LDFLAGS)" -o $(4)/showmesh-fpp-plugin $(CMD)
	chmod 0755 $(4)/showmesh-fpp-plugin
	if [ "$(TAR_IS_GNU)" = "yes" ]; then \
		$(TAR) --sort=name --owner=0 --group=0 --numeric-owner --mtime='@0' -C $(4) -cf - showmesh-fpp-plugin | gzip -n -9 > $(4)/showmesh-fpp-plugin_$(DIST_VERSION)_linux_$(3).tar.gz; \
	else \
		echo "WARNING: GNU tar not found on PATH (checked gtar, tar); building linux_$(3)'s tarball WITHOUT deterministic mtime/owner/group stripping. It is still correct, but will not reproduce byte-for-byte across two local runs. Install GNU tar (e.g. 'brew install gnu-tar' on macOS) to get that locally." >&2; \
		tar -C $(4) -czf $(4)/showmesh-fpp-plugin_$(DIST_VERSION)_linux_$(3).tar.gz showmesh-fpp-plugin; \
	fi
	rm -f $(4)/showmesh-fpp-plugin
endef

# Each arch builds its intermediate binary in its own subdirectory rather
# than $(DIST) directly, so `make -j` running the three release-ARCH
# targets together never has two of them overwrite the same intermediate
# ./dist/showmesh-fpp-plugin path before it is packaged.
.PHONY: release-amd64
release-amd64: check-clean-tree
	$(call build_and_package,amd64,,amd64,$(DIST)/.build-amd64)
	mv $(DIST)/.build-amd64/showmesh-fpp-plugin_$(DIST_VERSION)_linux_amd64.tar.gz $(DIST)/
	rmdir $(DIST)/.build-amd64

.PHONY: release-arm64
release-arm64: check-clean-tree
	$(call build_and_package,arm64,,arm64,$(DIST)/.build-arm64)
	mv $(DIST)/.build-arm64/showmesh-fpp-plugin_$(DIST_VERSION)_linux_arm64.tar.gz $(DIST)/
	rmdir $(DIST)/.build-arm64

.PHONY: release-armv7
release-armv7: check-clean-tree
	$(call build_and_package,arm,GOARM=7,armv7,$(DIST)/.build-armv7)
	mv $(DIST)/.build-armv7/showmesh-fpp-plugin_$(DIST_VERSION)_linux_armv7.tar.gz $(DIST)/
	rmdir $(DIST)/.build-armv7

# The resident component ships as architecture-independent source, not a
# binary: FPP 10 replaces the HTTP framework and revamps the plugin
# manager, so the adapter is compiled on the host against that host's own
# installed headers. The bundle carries the host-neutral core, both
# adapters, their build files, the core tests, the version pins, and the
# license. The tests travel with it so an installer can run them on the
# host after compiling, as a validation step before activation.
NATIVE_BUNDLE := showmesh-fpp-plugin-native_$(DIST_VERSION).tar.gz

# The bundle carries native/release-version, which no commit does, so a build on
# the player reports the release number (native/version.mk).
# $(1) output directory.
define build_native_bundle
	@printf '%s\n' "$(DIST_VERSION)" | LC_ALL=C grep -Eqx '[0-9A-Za-z.+_-]{1,64}' || \
		{ echo "release: VERSION must be 1 to 64 of A-Z a-z 0-9 . + _ -" >&2; exit 1; }
	mkdir -p $(1)/.native-version
	rm -f $(1)/$(NATIVE_BUNDLE)
	printf '%s\n' "$(DIST_VERSION)" > $(1)/.native-version/release-version
	git archive --format=tar --prefix=native/ --add-file=$(1)/.native-version/release-version --prefix= HEAD -- \
		LICENSE native/include native/src native/tests native/adapters native/Makefile native/version.mk \
		| gzip -n -9 > $(1)/$(NATIVE_BUNDLE)
	rm -rf $(1)/.native-version
endef

.PHONY: release-native-bundle
release-native-bundle: check-clean-tree
	$(call build_native_bundle,$(DIST))
	@echo "release-native-bundle: wrote $(DIST)/$(NATIVE_BUNDLE)"

# Builds every artifact, writes the checksums file the pinned contract
# names, then verifies it against what was just produced, on every
# invocation rather than as a trusted one-time claim. The architecture
# check runs here, not only in CI, because sha256sum -c only proves each
# tarball matches what this run just wrote, not that it is for the right CPU.
.PHONY: release
release: release-amd64 release-arm64 release-armv7 release-native-bundle
	cd $(DIST) && sha256sum showmesh-fpp-plugin_$(DIST_VERSION)_linux_*.tar.gz $(NATIVE_BUNDLE) > showmesh-fpp-plugin_$(DIST_VERSION)_SHA256SUMS
	cd $(DIST) && sha256sum -c showmesh-fpp-plugin_$(DIST_VERSION)_SHA256SUMS
	scripts/verify-artifact-arch.sh "$(DIST)" "$(DIST_VERSION)"
	scripts/verify-artifact-version.sh "$(DIST)" "$(DIST_VERSION)"
	$(MAKE) release-manifest
	@echo "release: built and self-verified $(DIST)/showmesh-fpp-plugin_$(DIST_VERSION)_SHA256SUMS"

# The manifest is what the packaging repository turns into its committed
# lock file. It names every artifact, its size, and its SHA-256, so an
# installer verifies against a hash committed beside the install script
# rather than one fetched from the same mutable location as the artifact.
# It carries no timestamp, so two builds of one commit produce the same
# manifest. Written to a temp file and renamed into place only once the
# writer succeeds, so a failed run cannot leave a truncated manifest
# sitting at the path callers trust.
#
# WITH_PREBUILT_FPP10=1 (set by release-with-prebuilt-fpp10 below) tells
# both the writer and the verifier to expect the three prebuilt FPP 10
# objects too, so the verifier's expected-filenames set stays an explicit
# list for whichever release shape actually ran, rather than becoming
# conditional on what the manifest happens to contain.
.PHONY: release-manifest
release-manifest:
	@tmp="$(DIST)/.release-manifest.json.tmp"; \
	if ! scripts/write-release-manifest.sh "$(DIST)" "$(DIST_VERSION)" "$(COMMIT)" $(if $(WITH_PREBUILT_FPP10),--with-prebuilt-fpp10) > "$$tmp"; then \
		rm -f "$$tmp"; \
		exit 1; \
	fi; \
	mv "$$tmp" $(DIST)/release-manifest.json
	@scripts/verify-release-manifest.sh "$(DIST)" "$(DIST_VERSION)" $(if $(WITH_PREBUILT_FPP10),--with-prebuilt-fpp10)

# Copies the three prebuilt FPP 10 objects and their build.json sidecars
# from PREBUILT_FPP10_DIR into $(DIST), alongside the Go helper tarballs
# and native bundle, so the manifest and checksums file can name them the
# same way they name every other release artifact. The sidecars ship as
# informational companions: they are not hashed into SHA256SUMS or the
# manifest, since the sidecar for each object already records that
# object's own sha256 plus its build provenance (FPP tag/commit, compiler,
# compile flags, source date epoch).
.PHONY: release-prebuilt-fpp10
release-prebuilt-fpp10: check-clean-tree prebuilt-fpp10-all
	mkdir -p $(DIST)
	cp $(PREBUILT_FPP10_DIR)/libshowmesh-fpp10-amd64.so $(PREBUILT_FPP10_DIR)/libshowmesh-fpp10-amd64.so.build.json $(DIST)/
	cp $(PREBUILT_FPP10_DIR)/libshowmesh-fpp10-arm64.so $(PREBUILT_FPP10_DIR)/libshowmesh-fpp10-arm64.so.build.json $(DIST)/
	cp $(PREBUILT_FPP10_DIR)/libshowmesh-fpp10-armv7.so $(PREBUILT_FPP10_DIR)/libshowmesh-fpp10-armv7.so.build.json $(DIST)/

# Release-time only, same reason as prebuilt-fpp10-all above: arm64 and
# armv7 build under QEMU emulation, so this never runs on every pull
# request, only when cutting a release that should carry the prebuilt FPP
# 10 objects. `make release` and CI's per-PR release-artifacts job are
# unchanged by this target's existence.
.PHONY: release-with-prebuilt-fpp10
release-with-prebuilt-fpp10: release-amd64 release-arm64 release-armv7 release-native-bundle release-prebuilt-fpp10
	cd $(DIST) && sha256sum showmesh-fpp-plugin_$(DIST_VERSION)_linux_*.tar.gz $(NATIVE_BUNDLE) libshowmesh-fpp10-*.so > showmesh-fpp-plugin_$(DIST_VERSION)_SHA256SUMS
	cd $(DIST) && sha256sum -c showmesh-fpp-plugin_$(DIST_VERSION)_SHA256SUMS
	scripts/verify-artifact-arch.sh "$(DIST)" "$(DIST_VERSION)"
	scripts/verify-artifact-version.sh "$(DIST)" "$(DIST_VERSION)" --with-prebuilt-fpp10
	$(MAKE) release-manifest WITH_PREBUILT_FPP10=1
	@echo "release-with-prebuilt-fpp10: built and self-verified $(DIST)/showmesh-fpp-plugin_$(DIST_VERSION)_SHA256SUMS"

# The stronger claim `release`'s own sha256sum -c cannot make: two
# independent builds of the same commit, both under the pinned release
# toolchain $(GO_RELEASE_TOOLCHAIN), produce byte-identical TARBALLS, not
# merely a manifest matching this run's own output. One platform is enough
# to prove the mechanism; the other two share the build shape.
#
# What this does NOT prove: both builds run in this one invocation's
# shell, on this one machine, sharing one PATH and one filesystem. It
# cannot catch a difference that only shows up across machines or Go
# toolchain versions; that class of non-reproducibility is what pinning
# GO_RELEASE_TOOLCHAIN above is for, not what this target checks.
.PHONY: verify-reproducible
verify-reproducible: check-clean-tree
	rm -rf $(DIST)/.reproducible-a $(DIST)/.reproducible-b
	$(call build_and_package,amd64,,amd64,$(DIST)/.reproducible-a)
	$(call build_and_package,amd64,,amd64,$(DIST)/.reproducible-b)
	$(call build_native_bundle,$(DIST)/.reproducible-a)
	$(call build_native_bundle,$(DIST)/.reproducible-b)
	@if [ "$(TAR_IS_GNU)" != "yes" ]; then \
		echo "verify-reproducible: SKIPPED the byte-for-byte comparison: no GNU tar on PATH, so neither tarball was built deterministically and comparing them would only prove that, not reproducibility" >&2; \
		exit 1; \
	fi
	@if ! cmp -s $(DIST)/.reproducible-a/showmesh-fpp-plugin_$(DIST_VERSION)_linux_amd64.tar.gz $(DIST)/.reproducible-b/showmesh-fpp-plugin_$(DIST_VERSION)_linux_amd64.tar.gz; then \
		echo "two independent builds of the same commit produced DIFFERENT tarballs; the release artifact is not reproducible"; \
		exit 1; \
	fi
	@if ! cmp -s $(DIST)/.reproducible-a/$(NATIVE_BUNDLE) $(DIST)/.reproducible-b/$(NATIVE_BUNDLE); then \
		echo "two independent builds of the same commit produced DIFFERENT native bundles"; \
		exit 1; \
	fi
	rm -rf $(DIST)/.reproducible-a $(DIST)/.reproducible-b
	@echo "verify-reproducible: OK, two independent builds produced byte-identical tarballs"
