# b9s Makefile
#
# Build with SQLite FTS5 (full-text search) support enabled

.PHONY: build install install-harness clean test test-stable web web-dev web-types web-e2e book

# Enable FTS5 for full-text search in SQLite exports
export CGO_CFLAGS := -DSQLITE_ENABLE_FTS5

build:
	go build -o b9s ./cmd/b9s

# go install replaces the b9s on PATH. A linked worktree holds branch code, so
# installing from one would swap the everyday binary for an unreleased build.
# Its git dir differs from the common dir; the main checkout's does not.
install:
	@if [ "$(FORCE)" != "1" ] && [ "$$(git rev-parse --absolute-git-dir)" != "$$(cd "$$(git rev-parse --git-common-dir)" && pwd -P)" ]; then \
		echo "make install: refusing to install from a git worktree, it would replace $$(go env GOPATH)/bin/b9s."; \
		echo "Use 'make build' for a local ./b9s, or 'make install FORCE=1' to install anyway."; \
		exit 1; \
	fi
	go install ./cmd/b9s

# Deploy only a committed main tree so the stamp reproduces the installed code.
install-harness:
	@set -eu; \
	commit=$$(jj log -r @- --no-graph -T 'commit_id'); \
	main=$$(jj log -r main --no-graph -T 'commit_id'); \
	[ "$$commit" = "$$main" ] && [ -z "$$(jj diff --summary)" ] || { \
		echo 'make install-harness: run from a clean main checkout' >&2; exit 1; \
	}; \
	if [ "$${HARNESS_DEPLOY_COMMIT:-}" != "$$commit" ]; then \
		test -z "$${HARNESS_DEPLOY_COMMIT:-}" || { echo "Deployment candidate changed after build admission." >&2; exit 1; }; \
		exec harness deploy b9s "$$commit" -- env HARNESS_DEPLOY_COMMIT="$$commit" bash -c 'cd "$$1" && exec "$$2" install-harness' _ "$(CURDIR)" "$(MAKE)"; \
	fi; \
	dir="$(CURDIR)/.b9s/install"; \
	mkdir -p "$$dir" "$$HOME/.local/bin"; \
	go build -mod=vendor -trimpath \
		-ldflags "-X github.com/vanderheijden86/b9s/pkg/version.Version=fork-$$commit -X github.com/vanderheijden86/b9s/pkg/version.Commit=$$commit" \
		-o "$$dir/b9s-$$commit" ./cmd/b9s; \
	"$$dir/b9s-$$commit" --version; \
	if [ -f "$$HOME/.local/bin/b9s" ] && [ ! -L "$$HOME/.local/bin/b9s" ]; then \
		cp -p "$$HOME/.local/bin/b9s" "$$dir/b9s-before-$$(date +%s%N)"; \
	fi; \
	ln -sfn "$$dir/b9s-$$commit" "$$HOME/.local/bin/b9s"; \
	systemctl --user restart harness-board.service; \
	systemctl --user is-active harness-board.service

clean:
	rm -f b9s
	go clean

# -p 2: on macOS a full run at default parallelism has stalled fresh test
# binaries at launch, which the timeout then kills with no test started
# (bd-zoom.2.1). Two packages at a time has not.
test:
	go test -p 2 ./...

# The suite automated agents run. It leaves out tests/e2e (minutes of PTY runs)
# and tests whose result depends on the host rather than the code: MIME
# detection, the bd binary (init, embedded store), build stamping and timer
# scheduling under CPU load. Each one stays in `make test` and in CI.
STABLE_SKIP := DoltIntegration|TestAdd_MimeSniff_TxtAndMd|TestEmbeddedBD_ReadsAndWatchesARealStore|TestEnterInTestModeRecordsOpenerWithoutRunningIt|TestEnterOpenerAllowlist|TestBDContract_EveryWriteB9sMakes|TestDebouncer_CoalescesRapidTriggers

test-stable:
	go test -timeout 10m -skip '$(STABLE_SKIP)' $$(go list ./... | grep -v /tests/e2e)

# The web UI (b9s web). pkg/web/dist is committed, so only a change under
# web/ needs Node; TestEmbeddedBundleIsCurrent fails when dist is stale.
web:
	npm --prefix web ci
	npm --prefix web run typecheck
	npm --prefix web run build

# Live preview of the web UI: esbuild rebuilds into .b9s/web-dev on every
# save under web/, and b9s web serves that folder and reloads open browsers.
# pkg/web/dist is untouched; run `make web` before committing. Pass server
# flags with WEB_DEV_ARGS, for example WEB_DEV_ARGS="--no-token".
WEB_DEV_DIR := $(CURDIR)/.b9s/web-dev
web-dev:
	@test -d web/node_modules || npm --prefix web ci
	mkdir -p $(WEB_DEV_DIR)
	node web/build.mjs --watch --out $(WEB_DEV_DIR) & trap "kill $$!" EXIT INT TERM; \
	go run ./cmd/b9s web --dev-assets $(WEB_DEV_DIR) $(WEB_DEV_ARGS)

# Regenerates web/src/api.gen.ts from the Go API types.
web-types:
	B9S_UPDATE_TS=1 go test ./pkg/web -run TestGeneratedTypesAreCurrent

# Browser tests: a real b9s web per test, a fake bd, Chromium and WebKit.
web-e2e:
	npm --prefix web run test:e2e

# The projects that gate a pull request (docs/adr/0059): Chromium and WebKit,
# a phone and a desktop each. ci.yml runs this; nightly.yml runs the rest.
web-gate:
	npm --prefix web run test:e2e -- --project tokens --project pixel --project iphone --project desktop --project ipad

# The book on the architecture (docs/book). Needs pandoc; the EPUB is committed.
book:
	cd docs/book && pandoc 00-metadata.yaml [0-9][0-9]-*.md --from markdown --to epub3 \
	  --toc --toc-depth=1 --number-sections --css=style.css -o how-b9s-works.epub
