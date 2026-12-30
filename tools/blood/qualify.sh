#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

resolve_path() {
  local p="$1"
  if [[ "$p" = /* ]]; then
    printf '%s\n' "$p"
  else
    printf '%s\n' "$PWD/$p"
  fi
}

STOCK_CC="$(resolve_path "${1:?usage: $0 <stock-cc> <instrumented-cc> <instrumented-std-store>}")"
INST_CC="$(resolve_path "${2:?usage: $0 <stock-cc> <instrumented-cc> <instrumented-std-store>}")"
INST_STORE="$(resolve_path "${3:?usage: $0 <stock-cc> <instrumented-cc> <instrumented-std-store>}")"

STOCK_STORE="$(resolve_path "${BLOOD_STD_STORE:?BLOOD_STD_STORE not set}")"
BOOTSTRAP_CC="$(resolve_path "${BLOOD_CC:?BLOOD_CC not set}")"

cd "$ROOT"

FIXTURE="experiments/e2/fixture"
FIXTURE_PKG="$FIXTURE/package.blood"

[ -f "$FIXTURE_PKG" ] || { echo "fixture package missing: $FIXTURE_PKG" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/blood-qual.XXXXXX")"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

hash_file() {
  if command -v shasum >/dev/null 2>&1; then
    digest=$(shasum -a 256 "$1" | cut -d' ' -f1)
  elif command -v sha256sum >/dev/null 2>&1; then
    digest=$(sha256sum "$1" | cut -d' ' -f1)
  else
    echo "hash_file: no sha256 tool available" >&2
    return 1
  fi
  if [[ ! "$digest" =~ ^[0-9a-f]{64}$ ]]; then
    echo "hash_file: invalid digest" >&2
    return 1
  fi
  printf '%s\n' "$digest"
}

STOCK_CAPTURE_OK=0

for profile in minimal production; do
  if [ "$profile" = "minimal" ]; then
    profile_flags=(--dev --opt 0)
  else
    profile_flags=(--release --opt 3)
  fi

  for compiler in stock instrumented; do
    if [ "$compiler" = "stock" ]; then
      CC="$STOCK_CC"
      STORE="$STOCK_STORE"
    else
      CC="$INST_CC"
      STORE="$INST_STORE"
    fi

    OUT="$WORK/$profile.$compiler"
    HOME_DIR="$WORK/home.$profile.$compiler"
    BUILD_SOURCE="$WORK/src.$profile.$compiler"
    CACHE_DIR="$WORK/cache.$profile.$compiler"
    mkdir -p "$OUT" "$HOME_DIR" "$BUILD_SOURCE" "$CACHE_DIR"
    chmod 700 "$CACHE_DIR"

    cp "$FIXTURE/package.blood" "$FIXTURE/budget.blood" "$BUILD_SOURCE/"

    rc=0
    (cd "$BUILD_SOURCE" && env HOME="$HOME_DIR" BLOOD_STD_STORE="$STORE" BLOOD_CC="$BOOTSTRAP_CC" BLOOD_CAPTURE_BIR="$OUT/bir.out" BLOOD_CACHE_DIR="$CACHE_DIR" "$CC" build budget --target wasm32-unknown-unknown --emit cdylib "${profile_flags[@]}" -o "$OUT/out.wasm") 2>"$OUT/stderr.log" || rc=$?

    bir_ok=0
    if [ -s "$OUT/bir.out" ]; then bir_ok=1; fi

    if [ "$compiler" = "stock" ]; then
      if [ "$bir_ok" = "1" ]; then
        STOCK_CAPTURE_OK=$((STOCK_CAPTURE_OK+1))
      fi
      echo "stock $profile: rc=$rc bir_captured=$bir_ok"
    else
      echo "instrumented $profile: rc=$rc bir_captured=$bir_ok"
    fi

    if [ "$rc" != "0" ]; then
      echo "FAIL: $compiler $profile native compiler exited nonzero (rc=$rc)" >&2
      cat "$OUT/stderr.log" >&2
      exit 1
    fi

    if [ "$compiler" = "instrumented" ] && [ "$bir_ok" != "1" ]; then
      echo "FAIL: instrumented $profile did not produce BIR capture" >&2
      exit 1
    fi

    if [ ! -s "$OUT/out.wasm" ]; then
      echo "FAIL: $compiler $profile produced no Wasm output" >&2
      exit 1
    fi

    if ! wasm-tools validate "$OUT/out.wasm" >/dev/null 2>&1; then
      echo "FAIL: $compiler $profile Wasm failed wasm-tools validate" >&2
      exit 1
    fi
  done
done

for profile in minimal production; do
  STOCK_WASM="$WORK/$profile.stock/out.wasm"
  INST_WASM="$WORK/$profile.instrumented/out.wasm"
  if ! cmp -s "$STOCK_WASM" "$INST_WASM"; then
    echo "FAIL: $profile Wasm bytes differ between stock and instrumented" >&2
    echo "stock: $(hash_file "$STOCK_WASM")" >&2
    echo "instrumented: $(hash_file "$INST_WASM")" >&2
    exit 1
  fi
  echo "$profile: wasm bytes identical"
  echo "  stock digest: $(hash_file "$STOCK_WASM")"
  echo "  instrumented digest: $(hash_file "$INST_WASM")"
done

if [ "$STOCK_CAPTURE_OK" = "2" ]; then
  STRATEGY="stock"
else
  STRATEGY="instrumented"
fi
echo "preferred strategy: $STRATEGY"

echo "TOOLCHAIN QUALIFICATION PASS"
