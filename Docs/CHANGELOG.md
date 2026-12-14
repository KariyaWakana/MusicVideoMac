# 更新记录 · Changelog

[中文首页](../README.md) · [English](README.en.md)

## 2.0.0 · 开发中 / Unreleased

以下内容对应开发中的源码。正式发布前仍需完成[系统交互和发布验收](V2_REFACTOR_TODO.md)。

### 专辑与画面

- 每张专辑独立保存外观与导出设置。切换专辑后，上一张唱片的配色不会带入新会话。封面加载也保留已保存的颜色。
- 可以为碟片命名，把曲目归入作品或章节，并在下一张碟继续同一部作品。支持分别预览正常曲目、空白段和隐藏曲。
- 播放高亮考虑中日文字形与不同字重的宽度。渲染面板用唱片、人物和音符区分三种字号。
- 界面支持简体中文、英语、日语和法语。

### 导出与文件保护

- 分段导出复用静态片段，单独渲染转场。两条导出路径共用曲目时间轴。
- 「保留音质」根据音源、切分点和间隔选择直通、PCM 或 ALAC。导出结果说明实际处理方式。详情见[音频策略](V2_REFACTOR_GUIDE.md#音频策略和结果报告)。
- 导出先写入临时位置，完成验证后才替换目标。任务结束时可从渲染队列主动定位文件。

### English summary

Version 2.0 is in development. Each album keeps its own appearance and export settings. You can name discs, group tracks into works across discs and preview hidden tracks. The interface supports Simplified Chinese, English, Japanese and French.

Segmented export reuses static clips. Both render paths share a timeline. Preserve Audio Quality selects passthrough, PCM or ALAC according to the source and edits. The app validates a temporary video before replacing an existing export.
