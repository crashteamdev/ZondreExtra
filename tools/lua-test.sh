#!/usr/bin/env bash
# Runs the Lua test suites of every mod under mods/*/tests in Lua 5.1 (Docker).
#
#   tools/lua-test.sh                 # all suites
#   tools/lua-test.sh mods/foo/tests/test_bar.lua ...
#
# Lua 5.1 is the closest stock interpreter to Project Zomboid's Kahlua.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IMAGE="zondre-lua51-test:1"

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
    docker build -q -t "$IMAGE" - >/dev/null <<'EOF'
FROM alpine:3.20
RUN apk add --no-cache lua5.1
EOF
fi

cd "$ROOT"
if [ "$#" -gt 0 ]; then
    files=("$@")
else
    files=()
    while IFS= read -r f; do files+=("$f"); done < <(find mods -path '*/tests/test_*.lua' | sort)
fi

lua_files=()
while IFS= read -r f; do lua_files+=("$f"); done < <(find mods tools -name '*.lua' | sort)

exec docker run --rm -e VERBOSE="${VERBOSE:-}" -v "$ROOT":/repo -w /repo "$IMAGE" sh -c '
    set -e
    for f in "$@"; do
        case "$f" in --) break ;; esac
        luac5.1 -p "$f"
    done
    shift_to_tests=0
    tests=""
    for f in "$@"; do
        if [ "$shift_to_tests" = 1 ]; then tests="$tests $f"; fi
        if [ "$f" = "--" ]; then shift_to_tests=1; fi
    done
    timeout 300 lua5.1 tools/testlib/runner.lua $tests
' sh "${lua_files[@]}" -- "${files[@]}"
