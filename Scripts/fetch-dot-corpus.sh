#!/usr/bin/env bash
#
# Fetches the DOT corpus used by the layout benchmark from Graphviz's own test
# suite. Only the `tests/` directory is checked out; that is where Graphviz
# keeps its real-world and regression graphs, including the heavy
# `2475_1.dot` / `2475_2.dot` cases.
#
# Usage:
#   Scripts/fetch-dot-corpus.sh [tag] [destination]
#
# Environment:
#   GRAPHVIZ_TAG       Graphviz tag to check out (default: 14.1.5)
#   DOT_CORPUS_DIR     Destination directory (default: .dot-corpus/graphviz)
#   GRAPHVIZ_REPO      Repository URL (default: GitLab Graphviz)
#   FORCE=1            Replace an existing checkout of a different tag
#
# The checkout is shallow and blob-filtered. It is git-ignored; the benchmark
# finds it automatically at .dot-corpus/graphviz/tests.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TAG="${1:-${GRAPHVIZ_TAG:-14.1.5}}"
DEST="${2:-${DOT_CORPUS_DIR:-$ROOT/.dot-corpus/graphviz}}"
REPO="${GRAPHVIZ_REPO:-https://gitlab.com/graphviz/graphviz.git}"

fail() {
    echo "error: $*" >&2
    exit 1
}

command -v git >/dev/null 2>&1 || fail "git is required"

if [[ -e "$DEST" ]]; then
    if [[ -d "$DEST/.git" ]] && [[ "$(git -C "$DEST" describe --tags --exact-match 2>/dev/null || true)" == "$TAG" ]]; then
        echo "DOT corpus already at $DEST (Graphviz $TAG)"
        exit 0
    fi

    if [[ "${FORCE:-0}" != "1" ]]; then
        fail "$DEST already exists and is not a checkout of Graphviz $TAG; set FORCE=1 to replace it"
    fi
    rm -rf -- "$DEST"
fi

mkdir -p "$(dirname "$DEST")"

echo "Cloning Graphviz $TAG from $REPO"
# `--filter=blob:none` keeps the download small: the graph corpus is fetched
# lazily when `sparse-checkout` materializes `tests/`.
git clone \
    --filter=blob:none \
    --depth 1 \
    --branch "$TAG" \
    --sparse \
    "$REPO" \
    "$DEST"

git -C "$DEST" sparse-checkout set tests

[[ -f "$DEST/tests/2475_1.dot" ]] || fail "checkout is missing tests/2475_1.dot"
[[ -f "$DEST/tests/2475_2.dot" ]] || fail "checkout is missing tests/2475_2.dot"

dot_count="$(find "$DEST/tests" -type f \( -name '*.dot' -o -name '*.gv' \) | wc -l | tr -d ' ')"
echo "DOT corpus ready: $DEST/tests ($dot_count .dot/.gv files)"
