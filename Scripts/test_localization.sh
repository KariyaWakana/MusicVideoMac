#!/bin/bash
set -euo pipefail
mv_repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mv_test_dir="$(mktemp -d "${TMPDIR:-/tmp}/MusicVideoLocalizationTests.XXXXXX")"
cd "$mv_repo_root"
python3 Scripts/audit_localization.py "$@"
mkdir -p "$mv_test_dir/resources"
xcrun xcstringstool compile Resources/Localizable.xcstrings --output-directory "$mv_test_dir/resources"
xcrun xcstringstool compile Resources/InfoPlist.xcstrings --output-directory "$mv_test_dir/resources"
xcrun swiftc -parse-as-library Sources/Models/Localization.swift Scripts/LocalizationTestRunner.swift -o "$mv_test_dir/tests"
"$mv_test_dir/tests" "$mv_test_dir/resources" "$mv_repo_root/Resources/Localizable.xcstrings"
printf 'Temporary localization test artifacts: %s\n' "$mv_test_dir"
