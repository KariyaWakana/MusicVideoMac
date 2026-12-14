# 素材与第三方说明

[English](#english) · [项目首页](../README.md) · [MIT 许可证](../LICENSE)

## 许可范围

本项目的代码、脚本和配套文档采用 MIT 许可证。以下视觉素材不在 MIT 授权范围内。分发自己的版本时，请替换这些素材或另行取得相应许可。

| 目录 | 内容 |
| --- | --- |
| [Resources/MusicVideo.icon](../Resources/MusicVideo.icon) | 构建应用时使用的图标及图层 |
| [DesignAssets](../DesignAssets) | 图标设计源文件和备选图像 |
| [Docs/Images](Images) | 首页图标、界面截图和视频示例画面。虚构专辑《Inland Sea》的封面由 AI 生成。 |

导入的音乐、专辑封面及从外部服务取得的内容由各自的权利和使用条款约束。项目的许可不授予这些内容的使用权。

## 字体、测试与配色

- 应用不打包字体。[云端排版测试](../.github/workflows/macos.yml)下载固定版本的 Lexend，校验后仅在测试进程内注册。字体采用 [SIL Open Font License 1.1](https://github.com/google/fonts/blob/e2332cf862ac3145c0ee5f24f04f4c1819b2410b/ofl/lexend/OFL.txt)。
- [测试音频](../Tests/Fixtures/README.md)由合成音生成。重新生成时需单独安装 FFmpeg，应用不捆绑 FFmpeg。
- [封面配色](../Sources/Core/Rendering/ColorExtractor.swift)使用 Björn Ottosson 的 [Oklab 转换矩阵](https://bottosson.github.io/posts/oklab/)，对比度计算参考 [W3C WCAG](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html)。

## English

The [MIT License](../LICENSE) applies to the project's code, scripts and accompanying documentation. It excludes the app icon and layers in `Resources/MusicVideo.icon/`, the design files in `DesignAssets/` and all images in `Docs/Images/`. Replace these assets or obtain separate permission before redistributing them. The fictional album *Inland Sea* uses AI-generated cover art.

The project grants no rights to imported music, cover art or content retrieved from external services.

The app bundles neither fonts nor FFmpeg. The typography tests register a verified copy of Lexend ([SIL Open Font License 1.1](https://github.com/google/fonts/blob/e2332cf862ac3145c0ee5f24f04f4c1819b2410b/ofl/lexend/OFL.txt)) for the test process. Regenerating the [synthetic audio fixtures](../Tests/Fixtures/README.md) requires FFmpeg.

The palette extractor uses Björn Ottosson’s [Oklab matrices](https://bottosson.github.io/posts/oklab/) and the [WCAG contrast formula](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html).
