#!/usr/bin/env bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
builder="$task_root/tools/build_workshop.py"
exec python3 "$builder" "$@"
