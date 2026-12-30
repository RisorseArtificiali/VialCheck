PREFIX ?= /usr/local
BINDIR ?= $(PREFIX)/bin

.PHONY: setup build test install clean

setup:
	@command -v blood >/dev/null || { echo "blood not found in PATH" >&2; exit 1; }
	@command -v wasm-tools >/dev/null || { echo "wasm-tools not found in PATH" >&2; exit 1; }
	@echo "setup ok"

build:
	sh build.sh build

test: build
	./build/vialcheck validate wasm tests/acceptance/foundation/empty.wasm
	@if ./build/vialcheck validate wasm tests/acceptance/foundation/truncated.wasm; then echo "truncated module unexpectedly passed" >&2; exit 1; else echo "truncated module rejected (expected)"; fi

install: build
	install -d "$(DESTDIR)$(BINDIR)"
	install -m 0755 build/vialcheck "$(DESTDIR)$(BINDIR)/vialcheck"
	@echo "installed to $(DESTDIR)$(BINDIR)/vialcheck"

clean:
	rm -rf build
