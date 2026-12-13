#!/bin/bash
set -euo pipefail

mv_repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mv_platform_dir="$DEVELOPER_DIR/Platforms/MacOSX.platform/Developer"
mv_test_dir="$(mktemp -d "${TMPDIR:-/tmp}/MusicVideoArchitectureTests.XXXXXX")"
cd "$mv_repo_root"

# Compile the production implementation without the App entry point. Tests inject
# private UserDefaults suites; there is no application host, UI launch or real scan.
# Export integration cases synthesize audio and videos only in owned temporary folders.
mv_sources=()
while IFS= read -r -d '' mv_source; do mv_sources+=("$mv_source"); done < <(
    find Sources/Models Sources/Core Sources/ViewModels -type f -name '*.swift' -print0
)
xcrun swiftc -emit-library -emit-module -enable-testing -swift-version 5 \
    -module-name Music_Video_Generator "${mv_sources[@]}" \
    -emit-module-path "$mv_test_dir/Music_Video_Generator.swiftmodule" \
    -o "$mv_test_dir/libMusic_Video_Generator.dylib"

xcrun swiftc -emit-executable -parse-as-library -swift-version 5 \
    -F "$mv_platform_dir/Library/Frameworks" \
    -I "$mv_platform_dir/usr/lib" -L "$mv_platform_dir/usr/lib" \
    -I "$mv_test_dir" -L "$mv_test_dir" -lMusic_Video_Generator \
    -Xlinker -rpath -Xlinker "$mv_test_dir" \
    -Xlinker -rpath -Xlinker "$mv_platform_dir/Library/Frameworks" \
    -Xlinker -rpath -Xlinker "$mv_platform_dir/usr/lib" \
    Tests/TestMedia.swift Tests/SettingsPersistenceTests.swift Tests/AlbumSessionTests.swift Tests/AlbumTransitionTests.swift Tests/VideoExportTests.swift Tests/AudioImportTests.swift Tests/RenderConfigurationTests.swift Tests/EditingBehaviorTests.swift Scripts/ArchitectureTestRunner.swift \
    -o "$mv_test_dir/tests"

printf 'Temporary test artifacts: %s\n' "$mv_test_dir"
"$mv_test_dir/tests"
