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

本地化检查需要 Python 3。核心排版测试会检查 [Lexend 可变字体](https://github.com/google/fonts/tree/main/ofl/lexend) 的实际字重与中日文字形回退，可用「字体册」安装该字体，也可以把环境变量 `MV_TEST_LEXEND_PATH` 指向可变字体的本地 TTF 文件，仅供测试进程使用。架构测试可选用 FFmpeg 做独立解码比对。日常测试读取仓库内的素材，无需提前生成音频或挂载磁盘映像。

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

## GitHub 自动检查

推送分支或更新拉取请求时，[macOS checks](../.github/workflows/macos.yml) 会在独立的 Mac 上并行运行两组检查。打开 [Actions 记录](https://github.com/KariyaWakana/MusicVideoMac/actions/workflows/macos.yml)，按分支和提交选择对应的运行记录。遇到失败时，展开第一个标红的步骤，查看报错和测试名称。

工作流在 [GitHub 的 Xcode 27 环境](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md) 中指定 Xcode 27.2。工作流不发布安装包，不上传测试截图，也不启用 Bandcamp 联网测试。

- `build-and-media` 编译 Debug 应用与测试包、Release 应用，跳过本机搜索入口登记和签名，并检查翻译、并发和媒体行为。
- `rendering` 检查四语言界面及核心渲染。运行机下载 Lexend 并校验 SHA-256，每个测试进程用 Core Text 单独注册。仅在本机已有凸版文久 Gothic 的两个字重时才检查其字形和截图，避免触发系统按需下载。Lexend、苹方与 Hiragino 的混排断言保持启用。

本地排查翻译缺失时，用全新的构建目录检查编译器实际提取的字符串。

```sh
scratch="$(mktemp -d)"
xcodebuild -target MusicVideoMacAppTests -configuration Debug CODE_SIGNING_ALLOWED=NO \
  SYMROOT="$scratch/products" OBJROOT="$scratch/debug" build
bash Scripts/test_localization.sh --stringsdata-root "$scratch/debug"
```
