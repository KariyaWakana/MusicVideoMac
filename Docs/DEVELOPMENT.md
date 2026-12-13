# 构建与测试

[返回首页](../README.md) · [实现说明](V2_REFACTOR_GUIDE.md) · [仓库维护](MAINTENANCE.md)

## 第一次运行

在 Mac 上安装完整的 Xcode。工程目标为 macOS 14，工程配置使用 Xcode 27，最近在 Xcode 27.2 上验证。仓库包含生成好的 [Xcode 工程](../MusicVideoMacApp.xcodeproj)，首次运行无需重新生成。

1. 打开 `MusicVideoMacApp.xcodeproj`，选择本机 Mac。
2. 日常使用选择 `MusicVideoMacApp-Fast`，按 `⌘R`。该方案使用 Release 并关闭调试器，首次编译仍需等待。要打断点时选 `MusicVideoMacApp`。
3. 想在不动个人曲库的情况下试用，可以复制 [三首合成音轨](../Tests/Fixtures/Standard_MP3_Album) 到可写文件夹，拖入应用。试听请先调低音量，它们是单频测试音。

两个共享方案构建完成后会执行 [登记脚本](../Scripts/reconcile_app_registration.swift)，合并同一 Bundle ID 的 Launch Services 搜索入口。脚本优先保留运行中的应用，否则保留本次构建。运行前切换至即将启动的构建。脚本不删除、关闭或激活应用。手动打开其他副本可能重新产生多个入口。

## 修改工程

[project.yml](../project.yml) 是工程配置来源。新增源码、调整资源或修改构建选项后，在仓库根目录用 XcodeGen 执行 `xcodegen generate`，一并提交配置和生成的工程。检查生成差异，保留两个共享方案。

| 目录 | 职责 |
| --- | --- |
| [Sources](../Sources) | 应用入口、模型、音频、渲染、专辑会话和界面 |
| [Resources](../Resources) | 运行时图标、语言目录与 Info.plist |
| [DesignAssets](../DesignAssets) | Illustrator 图标源文件和独立设计版本 |
| [Tests](../Tests) | 自动回归及[合成素材说明](../Tests/Fixtures/README.md) |
| [Scripts](../Scripts) | 独立测试入口、检查脚本和开发工具 |
| [Docs](.) | 操作说明、发布待办和[历史评估](V2_REASSESSMENT.md) |

## 命令行验证

在仓库根目录运行。以下命令只为当前终端指定完整 Xcode。按实际安装位置调整路径。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -scheme MusicVideoMacApp -destination 'platform=macOS' build-for-testing
xcodebuild -scheme MusicVideoMacApp-Fast -configuration Release -destination 'platform=macOS' build
```

共享方案会执行上述登记动作。只检查编译且希望跳过方案动作时，可分别使用 `xcodebuild -target MusicVideoMacAppTests -configuration Debug build` 和 `xcodebuild -target MusicVideoMacApp -configuration Release build`。

独立脚本还用到 ripgrep（`rg`）和 Python 3。架构测试可选用 FFmpeg 做独立解码比对。日常测试读取仓库内的素材，无需提前生成音频或挂载磁盘映像。

```sh
bash Scripts/test_architecture.sh
bash Scripts/test_core_behavior.sh
bash Scripts/test_localization.sh
bash Scripts/test_localization_ui.sh
bash Scripts/check_concurrency.sh
```

- 架构测试涵盖持久化、会话切换、导入和导出。需要单独排查持久化时运行 `bash Scripts/test_persistence.sh`。
- 核心测试和四语言界面测试需要可用的 macOS 图形会话。每次运行的截图目录会打印在终端。Bandcamp 真实联网检查默认跳过，只有显式设置 `MV_BANDCAMP_FIXTURES_ROOT` 才启用。
- 严格并发检查针对应用源码，使用 Swift 5 语言模式。旧 SDK 接口警告另行跟踪。
- 系统面板、真实拖放、辅助功能、外置卷与网站转码仍需[人工验收](V2_REFACTOR_TODO.md)。历史报告的数量与限制只对应各自记录日期。
