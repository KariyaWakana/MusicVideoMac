# 参与 Music Video Generator

[English](#english) · [使用说明](../README.md) · [构建与测试](../Docs/DEVELOPMENT.md)

不写代码也可以帮忙。你可以描述遇到的问题、建议更自然的翻译，或说明一张专辑在画面上应该怎样排版。

## 反馈问题或提出建议

先[搜索已有反馈](https://github.com/KariyaWakana/MusicVideoMac/issues)，如果有人遇到相同问题，可以直接补充复现条件。

- [报告问题](https://github.com/KariyaWakana/MusicVideoMac/issues/new?template=bug_report.yml)时，写下应用和系统版本、操作步骤、预期和实际结果。音画不同步时，注明是哪一首、从几分几秒开始偏移，以及使用的播放器。
- [提出建议](https://github.com/KariyaWakana/MusicVideoMac/issues/new?template=feature_request.yml)时，用一个具体场景说明希望得到的结果。翻译建议请附上界面语言、原文和建议译文。

反馈公开可见。请先遮住用户名、绝对路径和私人信息。可以复制[合成测试素材](../Tests/Fixtures/README.md)到临时文件夹复现。无需公开整张唱片、封面、完整配置或日志。

## 贡献代码

1. 从最新的 `main` 创建分支。先看[架构约定](../AGENTS.md)，再按[开发指南](../Docs/DEVELOPMENT.md)打开工程。
2. 一次改动解决一个问题。修复缺陷时，尽量补一条能重现原问题的测试。新增源码或资源后，同步更新 `project.yml` 和生成的 Xcode 工程。
3. 按下表运行相关检查。提交前执行 `git diff --check`，确认没有个人配置、构建缓存、签名文件或私人素材。
4. 提交指向 `main` 的拉取请求，说明可观察到的变化、已验证的内容和仍需手动检查的部分。添加外部代码或资源时请附来源和许可。

| 改动范围 | 推荐检查 |
| --- | --- |
| 导入、会话、保存、音频或视频导出 | `bash Scripts/test_architecture.sh` |
| 排版、高亮、配色、渲染或编辑行为 | `bash Scripts/test_core_behavior.sh` |
| 文案、翻译或界面 | `bash Scripts/test_localization.sh` 和 `bash Scripts/test_localization_ui.sh` |
| 后台任务、取消或生命周期 | `bash Scripts/check_concurrency.sh` 及相关行为测试 |

更改导出流程时，请验证两条渲染路径，并确认取消或失败不会覆盖已有视频。更改配色时，检查从多碟专辑切换到单碟专辑后，后者仍使用自己的设置。

## English

You can help by [reporting a bug](https://github.com/KariyaWakana/MusicVideoMac/issues/new?template=bug_report.yml), [suggesting a feature](https://github.com/KariyaWakana/MusicVideoMac/issues/new?template=feature_request.yml) or improving a translation. Search [existing issues](https://github.com/KariyaWakana/MusicVideoMac/issues) first. For timing issues, include the player, track and timestamp. For a translation, include the language, current text and suggested wording.

Issues are public. Redact names and file paths. To reproduce a problem, copy the [synthetic audio examples](../Tests/Fixtures) to a temporary folder. Keep your library, full logs and private settings off GitHub.

For code changes, branch from `main` and follow the [build instructions](../Docs/README.en.md#build-from-source). Keep each pull request focused. If you add source files or resources, update `project.yml` and run `xcodegen generate`. Include the generated project in the same change.

Add a regression test when practical. Run the relevant scripts in the table above and `git diff --check`. In your pull request, explain the change, how you tested it and any checks still needed. For external code or assets, include the source and license.
