#!/usr/bin/env bash
set -euo pipefail

# Fetch pinned upstream LiveContainer source (AGPL-3.0) for reproducible Linux builds.
PINNED_COMMIT="f7965ef83fe281f008de180c2ac4a90f093451f9"
REPO_URL="https://github.com/LiveContainer/LiveContainer.git"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET_DIR="$ROOT_DIR/third_party/LiveContainer"

if [[ -d "$TARGET_DIR/.git" ]]; then
    CUR="$(git -C "$TARGET_DIR" rev-parse HEAD)"
    if [[ "$CUR" == "$PINNED_COMMIT" ]]; then
        echo "LiveContainer already pinned at $PINNED_COMMIT"
        exit 0
    fi
    git -C "$TARGET_DIR" fetch --depth 1 origin "$PINNED_COMMIT"
    git -C "$TARGET_DIR" checkout --detach "$PINNED_COMMIT"
else
    mkdir -p "$ROOT_DIR/third_party"
    git clone --depth 1 "$REPO_URL" "$TARGET_DIR"
    git -C "$TARGET_DIR" fetch --depth 1 origin "$PINNED_COMMIT"
    git -C "$TARGET_DIR" checkout --detach "$PINNED_COMMIT"
fi

ACTUAL="$(git -C "$TARGET_DIR" rev-parse HEAD)"
if [[ "$ACTUAL" != "$PINNED_COMMIT" ]]; then
    echo "ERROR: Expected $PINNED_COMMIT, got $ACTUAL" >&2
    exit 1
fi
echo "Pinned LiveContainer verified at $ACTUAL (AGPL-3.0)"
