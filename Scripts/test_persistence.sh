#!/bin/bash
set -euo pipefail

mv_repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mv_platform_dir="$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer"
mv_test_dir="$(mktemp -d "${TMPDIR:-/tmp}/MusicVideoPersistenceTests.XXXXXX")"

cd "$mv_repo_root"
xcrun swiftc -emit-library -emit-module -enable-testing \
    -module-name Music_Video_Generator \
    Sources/Models/Models.swift Sources/Models/Localization.swift Sources/Core/Persistence/AlbumSettingsRepository.swift \
    -emit-module-path "$mv_test_dir/Music_Video_Generator.swiftmodule" \
    -o "$mv_test_dir/libMusic_Video_Generator.dylib"

xcrun swiftc -emit-executable -parse-as-library \
    -F "$mv_platform_dir/Library/Frameworks" \
    -I "$mv_platform_dir/usr/lib" -L "$mv_platform_dir/usr/lib" \
    -I "$mv_test_dir" -L "$mv_test_dir" -lMusic_Video_Generator \
    -Xlinker -rpath -Xlinker "$mv_test_dir" \
    -Xlinker -rpath -Xlinker "$mv_platform_dir/Library/Frameworks" \
    -Xlinker -rpath -Xlinker "$mv_platform_dir/usr/lib" \
    Tests/SettingsPersistenceTests.swift Scripts/PersistenceTestRunner.swift \
    -o "$mv_test_dir/tests"

printf 'Temporary test artifacts: %s\n' "$mv_test_dir"
"$mv_test_dir/tests"
