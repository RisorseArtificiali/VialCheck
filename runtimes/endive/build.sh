#!/bin/sh
set -eu

INSTALL_DIR=${1:?usage: build.sh INSTALL_DIR JARS_DIR}
JARS_DIR=${2:?usage: build.sh INSTALL_DIR JARS_DIR}

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)

RUNTIME_JAR=runtime-1.3.1.jar
WASM_JAR=wasm-1.3.1.jar

[ -f "$JARS_DIR/$RUNTIME_JAR" ] || { echo "missing $JARS_DIR/$RUNTIME_JAR" >&2; exit 1; }
[ -f "$JARS_DIR/$WASM_JAR" ] || { echo "missing $JARS_DIR/$WASM_JAR" >&2; exit 1; }

mkdir -p "$INSTALL_DIR/classes" "$INSTALL_DIR/lib"
cp "$JARS_DIR/$RUNTIME_JAR" "$JARS_DIR/$WASM_JAR" "$INSTALL_DIR/lib/"

javac -cp "$INSTALL_DIR/lib/$RUNTIME_JAR:$INSTALL_DIR/lib/$WASM_JAR" \
  -d "$INSTALL_DIR/classes" \
  "$SCRIPT_DIR/EndiveCall.java" "$SCRIPT_DIR/EndiveTrace.java"

cat > "$INSTALL_DIR/endive-call" <<'EOF'
#!/bin/sh
set -eu
SELF_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
exec java -cp "$SELF_DIR/classes:$SELF_DIR/lib/runtime-1.3.1.jar:$SELF_DIR/lib/wasm-1.3.1.jar" EndiveCall "$@"
EOF

cat > "$INSTALL_DIR/endive-trace" <<'EOF'
#!/bin/sh
set -eu
SELF_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
exec java -cp "$SELF_DIR/classes:$SELF_DIR/lib/runtime-1.3.1.jar:$SELF_DIR/lib/wasm-1.3.1.jar" EndiveTrace "$@"
EOF

chmod +x "$INSTALL_DIR/endive-call" "$INSTALL_DIR/endive-trace"
