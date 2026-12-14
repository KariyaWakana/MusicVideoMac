<p align="center">
  <img src="Docs/Images/app-icon.png" width="96" height="96" alt="">
</p>

<h1 align="center">Music Video Generator</h1>

<p align="center">把一张专辑做成一支视频。保留唱片的封面与曲序，让正在播放的曲目亮起来。</p>

<p align="center">
  简体中文 · <a href="Docs/README.en.md">English</a> · <a href="Docs/DEVELOPMENT.md">构建指南</a> · <a href="https://github.com/KariyaWakana/MusicVideoMac/issues/new/choose">问题与建议</a>
</p>

![《Inland Sea》视频画面。右侧是落日与群岛的封面，左下角曲目表中正在播放同名曲。](Docs/Images/inland-sea.jpg)

**macOS 14 及以上** · 简体中文 / English / 日本語 / Français

2.0 开发中，可查看[更新记录](Docs/CHANGELOG.md)或[从源码构建](Docs/DEVELOPMENT.md)。正式发布前仍需在 macOS 14 上完成运行和交互验收。

## 做第一支视频

1. **打开专辑**　把专辑文件夹拖进窗口，或按 `⌘O` 选择文件夹。核对封面、曲序和碟号。
2. **整理曲目**　修改显示名称，或把几个乐章归入同一部作品。按 `⌘S` 将设置保存到专辑文件夹中的 `.mv_settings.json`。原始音频和标签保持不变。
3. **预览和导出**　按 `⌘E` 打开「导出视频」。切换预览曲目，检查高亮和换行，再选择输出位置。导出进度可在「渲染队列」中查看。

![渲染选项中的实时预览。左侧选中第一首 Morning Ferry，右侧可调整封面位置、字体和配色。](Docs/Images/design-zh-Hans.jpg)

*《Inland Sea》是虚构的示例专辑，封面由 AI 生成。两张图分别展示同名曲和第一首曲目播放时的画面。*

## 唱片里的细节

| 手里的唱片 | 可以这样做 |
| --- | --- |
| 两张碟的现场录音 | 给每张碟加上场次名，保留原碟号，设置换碟时的等待时间。 |
| 收录多部作品的古典专辑 | 为每部作品写上作曲家和作品号。作品跨碟时，可以接着上一张碟的分组。 |
| 最后一首歌后还有隐藏曲 | 分别预览正常曲目、空白段和隐藏曲，检查曲名何时出现。 |
| 封面与曲目中混用多种文字 | 从封面取色，调整中日文字形和播放高亮，检查长标题换行。 |

查看 [作品、章节与隐藏曲](Docs/CHAPTERS_GUIDE.md) 和 [字体与播放高亮](Docs/TYPOGRAPHY_GUIDE.md)。

## 参与开发

应用使用 Swift、SwiftUI 和 AVFoundation。导出时可复用静态片段，单独渲染转场。两条导出路径共用一份曲目时间轴。

- [报告问题、改进翻译或贡献代码](.github/CONTRIBUTING.md)
- [打开工程、运行测试和查找源码](Docs/DEVELOPMENT.md)
- [查看最近的构建与测试结果](https://github.com/KariyaWakana/MusicVideoMac/actions/workflows/macos.yml)
- [了解专辑配置、音频策略与导出流程](Docs/V2_REFACTOR_GUIDE.md)
- [查看发布验收清单](Docs/V2_REFACTOR_TODO.md) 和 [界面待办](Docs/FRONTEND_TODO.md)
- [阅读架构约定](AGENTS.md) 和 [仓库维护规则](Docs/MAINTENANCE.md)

## 许可

代码和配套文档采用 [MIT 许可证](LICENSE)。应用图标、设计源文件和展示图片不在授权范围内。详见[素材与第三方说明](Docs/NOTICES.md)。
