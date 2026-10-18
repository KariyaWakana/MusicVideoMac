#!/bin/bash
set -euo pipefail
mv_repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
cd "$mv_repo_root"
mv_sources=()
while IFS= read -r mv_source; do mv_sources+=("$mv_source"); done < <(rg --files Sources -g '*.swift' | sort)
# Compile through SIL so region-isolation diagnostics match an actual build;
# typecheck alone misses some sending/deinit warnings. No app or binary is run.
# Swift 5 warnings are a baseline, not Swift 6 readiness.
xcrun swiftc -emit-sil -whole-module-optimization -o /dev/null -parse-as-library -swift-version 5 \
    -strict-concurrency=complete -warn-concurrency "${mv_sources[@]}"
