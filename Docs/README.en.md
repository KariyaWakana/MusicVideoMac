<p align="center">
  <img src="Images/app-icon.png" width="96" height="96" alt="">
</p>

<h1 align="center">Music Video Generator</h1>

<p align="center">Turn an album into a video. Keep the cover art and track order, and highlight each song as it plays.</p>

<p align="center">
  <a href="../README.md">简体中文</a> · English · <a href="#build-from-source">Build from source</a> · <a href="https://github.com/KariyaWakana/MusicVideoMac/issues/new/choose">Bugs and suggestions</a>
</p>

![A video frame from Inland Sea. The cover shows an island sunset on the right, with the title track highlighted at the lower left.](Images/inland-sea.jpg)

**macOS 14 or later** · English / 简体中文 / 日本語 / Français

Version 2.0 is in development. See the [changelog](CHANGELOG.md#english-summary) or [build it from source](#build-from-source). Testing on macOS 14 hardware is still pending.

## Make your first video

1. **Open an album.** Drop an album folder into the window or press `⌘O`. Check the artwork, track order and disc numbers.
2. **Edit the track list.** Change display titles or group movements into works. Press `⌘S` to save your settings in `.mv_settings.json` in the album folder. The original audio and tags stay intact.
3. **Preview and export.** Press `⌘E` to open Export Video. Switch tracks to check highlights and line breaks, then choose where to save the video. Follow the export in Render Queue.

![Render Options with Morning Ferry selected in the live preview and controls for layout, typography and colors on the right.](Images/design-en.jpg)

*Inland Sea is a fictional album with AI-generated cover art. The video frame shows the title track, while the editor previews the opening track.*

## Details that matter on a full album

| For an album with… | You can… |
| --- | --- |
| A live set on two discs | Name each set, keep the original disc numbers and add a pause between discs. |
| Several classical works | Add a composer and opus number to each work, even when the movements span two discs. |
| A hidden track | Preview the silence and the reveal separately to check when the title appears. |
| Multilingual titles | Choose colors from the artwork, adjust Chinese and Japanese glyphs and check how long titles wrap. |

## Build from source

Open [MusicVideoMacApp.xcodeproj](../MusicVideoMacApp.xcodeproj) in Xcode, select **My Mac** and press `⌘R`. Choose `MusicVideoMacApp` for debugging or `MusicVideoMacApp-Fast` for a Release build without the debugger. The project has been built with Xcode 27.2.

Both shared schemes run a [helper](../Scripts/reconcile_app_registration.swift) to keep a single Launch Services entry for builds with the same bundle identifier. It leaves the app files in place. To compile without running these scheme actions, use `xcodebuild -target MusicVideoMacApp -configuration Release build`.

The app uses Swift, SwiftUI and AVFoundation. Both export paths share a track timeline. The segmented path reuses static video clips and renders transitions separately.

[macOS checks](https://github.com/KariyaWakana/MusicVideoMac/actions/workflows/macos.yml) builds the app and runs tests for media export, editing, typography, concurrency and localization. Local typography tests require the [Lexend variable font](https://github.com/google/fonts/tree/main/ofl/lexend). Install it in Font Book or set `MV_TEST_LEXEND_PATH` to the local TTF file for the test process.

Further documentation is available in Chinese, including the [development guide](DEVELOPMENT.md), [chapter guide](CHAPTERS_GUIDE.md), [typography notes](TYPOGRAPHY_GUIDE.md) and [architecture guidelines](../AGENTS.md).

## Contributing

See the [contribution guide](../.github/CONTRIBUTING.md#english) to report a problem, suggest a translation or submit a code change.

## License

The [MIT License](../LICENSE) covers the code and accompanying documentation. It excludes the app icon, design files and showcase images. See [assets and third-party notices](NOTICES.md#english) for details.
