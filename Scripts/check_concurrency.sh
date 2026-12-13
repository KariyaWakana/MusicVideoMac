#!/bin/bash
set -euo pipefail
mv_repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
cd "$mv_repo_root"
mv_sources=()
while IFS= read -r -d '' mv_source; do mv_sources+=("$mv_source"); done < <(find Sources -type f -name '*.swift' -print0)
# Compile through SIL so region-isolation diagnostics match an actual build;
# typecheck alone misses some sending/deinit warnings. No app or binary is run.
# Check the supported deployment target. Any concurrency warning must fail this
# check; deprecated SDK APIs remain warnings and are a separate migration task.
# Swift 5 with complete checking is not a claim of full Swift 6 readiness.
xcrun swiftc -emit-sil -whole-module-optimization -o /dev/null -parse-as-library -swift-version 5 \
    -target "$(uname -m)-apple-macosx14.0" \
    -strict-concurrency=complete -warn-concurrency \
    -warnings-as-errors -Wwarning DeprecatedDeclaration "${mv_sources[@]}"
