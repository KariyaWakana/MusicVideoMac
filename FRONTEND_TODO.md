# MusicVideoMacApp Frontend TODO

本清单依据 Apple 当前 macOS Human Interface Guidelines 整理。原则是优先修复会误导用户、造成数据丢失或阻碍键盘与辅助功能使用的问题，再处理窗口结构、表格和本地化。

## P0 — 交互正确性

- [x] 让顶栏在线搜索在提交后真正执行，并在没有载入专辑时隐藏。
- [x] 统一顶栏搜索与“Search Online”按钮的查询来源。
- [x] 将无标签的关闭按钮改为明确的“Close Album”操作。
- [x] 关闭专辑前提供“保存并关闭 / 不保存关闭 / 取消”，避免静默丢弃编辑。
- [x] 在拖入文件夹或音频文件时显示可见的放置目标反馈。

### P0 验收

- 按 Return 能提交搜索，搜索字段与按钮得到相同结果。
- 未载入专辑时不显示无效搜索控件。
- 关闭专辑不会无提示丢弃修改。
- 拖拽进入主窗口时有明确视觉反馈。

## P1 — macOS 原生命令与可访问性

- [x] 在 File 菜单中提供 Open Album…（⌘O）和 Save Album Settings（⌘S）。
- [x] 提供 Album 菜单：Edit Information、Search Online、Revert to Local Metadata、Close Album。
- [x] 提供 Render 菜单：Export Video… 和 Render Queue。
- [x] 为所有图标按钮添加 VoiceOver 标签和必要的提示。
- [x] 为封面裁剪增加可键盘操作的缩放、微调和重置控件。
- [x] 为曲目排序增加“上移 / 下移”替代操作，不只依赖拖拽。
- [x] Factory Reset 使用 destructive role 并要求确认。
- [x] 为数值滑块提供可发现的“恢复默认”按钮。

### P1 验收

- 启用 Full Keyboard Access 后，核心流程可以不用鼠标完成。
- VoiceOver 不会读出“xmark”、“scissors”等符号内部名称。
- 工具栏命令都可从菜单栏访问。

## P2 — 窗口与信息架构

- [x] 将 Render Settings 和 Export Wizard 合并为同一窗口内的两步流程。
- [x] 将 Image Cropper 改为附属于 Edit Album Info 的 sheet。
- [x] 保留 Render Queue 为独立辅助窗口。
- [x] 分离“应用全局默认值”与“当前专辑渲染设置”。
- [x] Settings 只保留全局、性能和高级硬件配置。
- [x] 重新评估主窗口 `.hiddenTitleBar`，改用系统 unified toolbar，确保标题、工具栏和 Liquid Glass 层级清晰。
- [x] 在 macOS 26 使用原生 Liquid Glass 按钮与拖拽提示，并为 macOS 14–25 保留系统材质回退。
- [x] 将 Render Settings 和 Render Queue 的自制操作栏迁移到系统 toolbar。

## P3 — 原生表格与自适应布局

- [ ] 将主界面曲目列表改为 SwiftUI `Table`，支持列宽调整。
- [ ] 评估元数据编辑器是否也应使用 `Table`。
- [ ] 消除不必要的固定窗口宽高，改用 min/ideal/max 尺寸。
- [ ] 将 9pt 文字提升到至少 10pt，优先使用语义化字体。
- [ ] 测试长专辑名、长曲名和 200% 文字放大时的布局。
- [ ] 增加右键菜单，提供编辑、分割、上移和下移等 Mac 常用操作。

## P4 — 本地化与文案

- [x] 补齐英文、简体中文、日语和法语目录；运行时错误、状态和通知接入统一入口。
- [x] 本地化两项隐私权限描述，英文 Info.plist 作为回退；project.yml 保持一致。
- [x] 统一 Album／Disc／Chapter／Render／Export 的界面译法，不翻译存储枚举与专辑内容。
- [x] 补齐保存／覆盖／退出等警告译文和自动格式校验，窄栏长按钮自动换行排列。
- [x] 编译资源的四语言运行时验证及离屏布局冒烟。
- [ ] 母语人工审校、所有菜单／面板、VoiceOver 和最低系统长文案验收；不把目录补齐当作这些验收已完成。

## 回归测试矩阵

- [ ] macOS 14 最低支持版本。
- [ ] 最新 macOS 和最新 Xcode SDK。
- [ ] Light / Dark Appearance。
- [ ] 不同 Accent Color。
- [ ] Increase Contrast。
- [ ] Reduce Transparency。
- [ ] Reduce Motion。
- [ ] Full Keyboard Access。
- [ ] VoiceOver + Accessibility Inspector。
- [ ] 英文、简体中文、日语、法语长文案。
- [ ] 小窗口、全屏和多显示器。
