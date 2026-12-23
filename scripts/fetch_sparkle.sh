#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

SPARKLE_VERSION="${SPARKLE_VERSION:-2.11.1}"
SPARKLE_DIR="${SPARKLE_DIR:-build/sparkle}"
MARKER="$SPARKLE_DIR/.version-${SPARKLE_VERSION}"

if [ -d "$SPARKLE_DIR/Sparkle.framework" ] && [ -f "$MARKER" ]; then
    exit 0
fi

mkdir -p "$SPARKLE_DIR"
TMP_ARCHIVE=$(mktemp "${TMPDIR:-/tmp}/Sparkle-${SPARKLE_VERSION}.XXXXXX.tar.xz")
trap 'rm -f "$TMP_ARCHIVE"' EXIT

URL="https://github.com/sparkle-project/Sparkle/releases/download/${SPARKLE_VERSION}/Sparkle-${SPARKLE_VERSION}.tar.xz"
echo "Fetching Sparkle ${SPARKLE_VERSION} from ${URL}..."
curl -fL "$URL" -o "$TMP_ARCHIVE"

rm -rf "$SPARKLE_DIR"
mkdir -p "$SPARKLE_DIR"
tar -xJf "$TMP_ARCHIVE" -C "$SPARKLE_DIR"

if [ ! -d "$SPARKLE_DIR/Sparkle.framework" ]; then
    echo "Error: Sparkle.framework not found after extracting ${URL}" >&2
    exit 1
fi

touch "$MARKER"
echo "Installed Sparkle ${SPARKLE_VERSION} into ${SPARKLE_DIR}."
