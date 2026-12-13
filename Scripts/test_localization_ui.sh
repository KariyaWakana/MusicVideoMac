#!/bin/bash
set -euo pipefail
mv_repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mv_test_dir="$(mktemp -d "${TMPDIR:-/tmp}/MusicVideoLocalizationUI.XXXXXX")"
cd "$mv_repo_root"
xcrun xcstringstool compile Resources/Localizable.xcstrings --output-directory "$mv_test_dir"
mv_sources=()
while IFS= read -r -d '' mv_source; do mv_sources+=("$mv_source"); done < <(
    find Sources/Models Sources/Core Sources/ViewModels Sources/UI -type f -name '*.swift' -print0
)
xcrun swiftc -parse-as-library -swift-version 5 "${mv_sources[@]}" Scripts/TestFont.swift Scripts/LocalizationUISmoke.swift -o "$mv_test_dir/ui-tests"
for mv_language in en zh-Hans ja fr; do
    "$mv_test_dir/ui-tests" "$mv_test_dir" "$mv_language" -AppleLanguages "($mv_language)" -AppleLocale "$mv_language"
done
printf 'Temporary UI snapshots: %s\n' "$mv_test_dir"
