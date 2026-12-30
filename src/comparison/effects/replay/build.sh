#!/bin/sh
set -eu

INSTALL=$1
if [ -z "$INSTALL" ]; then
  echo "usage: build.sh INSTALL" >&2
  exit 2
fi

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
SRC_DIR=$(CDPATH= cd -- "$SCRIPT_DIR/../simulation" && pwd)

mkdir -p "$INSTALL"
INSTALL=$(CDPATH= cd -- "$INSTALL" && pwd)

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/vialcheck-build.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT

CAPTURE_DIR="$SCRATCH/capture"
mkdir -p "$CAPTURE_DIR/workspace/simulation" "$CAPTURE_DIR/workspace/replay"

cp "$SRC_DIR/package.blood" "$SRC_DIR/simulation.blood" "$CAPTURE_DIR/workspace/simulation/"
cp "$SCRIPT_DIR/capture.blood" "$CAPTURE_DIR/workspace/replay/replay.blood"

cat > "$CAPTURE_DIR/workspace/workspace.blood" <<'EOF'
Workspace {
  members: ["simulation", "replay"]
}
EOF

cat > "$CAPTURE_DIR/workspace/replay/package.blood" <<'EOF'
Package {
  name: "replay",
  deps: [Dep { name: "simulation", allow_ffi: true }],
  entry: "replay.main",
  ffi: Ffi {}
}
EOF

(
  cd "$CAPTURE_DIR/workspace/replay"
  blood build --dev replay.main -o "$INSTALL/vialcheck-record-effects"
)

CLI_DIR="$SCRATCH/cli"
mkdir -p "$CLI_DIR"
cp "$SCRIPT_DIR/replay.blood" "$SCRIPT_DIR/replay_cli.blood" "$CLI_DIR/"

cat > "$CLI_DIR/package.blood" <<'EOF'
Package {
  name: "replay",
  entry: "replay.main",
  ffi: Ffi {}
}
EOF

(
  cd "$CLI_DIR"
  blood build --dev replay.main -o "$INSTALL/vialcheck-replay-effects"
)
