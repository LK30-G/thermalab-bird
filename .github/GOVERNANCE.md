# GitHub 仓库治理变更记录（2026-12-13）

本文记录 2026-12-13 对 `LK30-G/thermalab-bird` 仓库做的治理优化。
背景：单人 admin 仓库、公开、仅 `main` 分支。权限矩阵 / CODEOWNERS / 强制
review 对单人仓库无收益，故不引入；本次聚焦真正有价值的四项：tag 一致性、
CI、Release 自动化、merge 设置。

基线：`e70cb31` / `v1.10.1`（1.10.1+17）。

## 1. 修复 tag 一致性

**问题**

| 项 | 修改前 | 修改后 |
|---|---|---|
| 版本 tag 数量 | 本地 7 / 远端仅 3 | 本地 7 / 远端 7，完全一致 |
| 命名大小写 | `V1.0.0`、`V1.1.0` 大写；其余小写 | 全部小写 `vX.Y.Z` |
| tag 类型 | 前两个 lightweight，后五个 annotated | 全部 annotated（含 tagger 与说明） |

`v1.4.1`～`v1.7.0` 四个 tag 此前只存在于本地，GitHub 上看不到历史版本节点，
`.cindy/project-knowledge/notes.md` 里写的「随 v1.5.0 发布」在远端无法追溯。

**做法**

- 用与旧 tag 相同的 commit 重建 `v1.0.0`（`4f30bfa`）、`v1.1.0`（`0c34239`）
  为 annotated tag，指向逐一校验一致。
- 推送全部 7 个小写 tag，再删除远端的 `V1.0.0` / `V1.1.0`（已有小写等价物，
  无数据丢失）。
- `git tag` 与 `git ls-remote --tags` 比对，确认本地远端均为：
  `v1.0.0 v1.1.0 v1.4.1 v1.5.0 v1.6.0 v1.7.0 v1.10.1`。

**踩坑（重要）**：macOS 文件系统默认大小写不敏感，`V1.0.0` 与 `v1.0.0`
的 ref 是同一个文件。创建小写 tag 会覆盖大写 ref，随后 `git tag -d V1.0.0`
把同一文件删掉，导致本地两个小写 tag 消失。远端 Git 服务端大小写敏感，
不受影响；本地用 `git fetch origin --tags` 即从远端恢复。以后在 macOS 上
重命名 tag 时，务必「先建新→推送→删除旧 tag（小写）→fetch 校验」，不要
依赖本地大小写区分。

Git 身份：`user.name` / `user.email` 全局未配置（历史 commit 作者为
`林坤 <linkun@Mac.lan>`）。本次用 `git -c user.name=林坤 -c user.email=linkun@Mac.lan`
临时指定，未改全局配置。

## 2. CI workflow（`.github/workflows/ci.yml`）

push 到 `main` 或任意 PR 触发：checkout → Flutter 3.50.2（带 pub 缓存）→
`flutter pub get` → `flutter analyze` → `flutter test`。加 `concurrency`
做同 ref 去重，避免重复跑。

**关键细节**：`flutter analyze` 即使只有 info 级问题也返回退出码 1。本项目当前
有 8 条 Flutter 3.50 起 `material.dart` 弃用 info（跟踪于 issue #9）。若 CI
直接跑 `flutter analyze` 会永久红灯。故用 `flutter analyze --no-fatal-infos`
（实测退出码 0），warning/error 仍会失败。本地复现：pub get OK、analyze 8 info、
test 148/148 全绿。

## 3. Release 自动化（`.github/workflows/build-release.yml`）

推送 `v*` tag 触发：checkout → JDK 21 → `android-actions/setup-android` →
Flutter 3.50.2 → 安装 Android SDK 36 / build-tools 36 / NDK 27.0.12077973 →
pub get → analyze → `flutter build apk --release --target-platform android-arm64`
→ 按 tag 重命名 APK → `softprops/action-gh-release` 创建 Release 并上传 APK。

`permissions: contents: write` 允许创建 Release。仓库尚未配置签名 secrets，
`android/app/build.gradle.kts` 在无 `key.properties` 时用 debug key 签名，APK 可
安装（见 README「Release signing」）。日后加入 release keystore secrets 并生成
`android/key.properties`，此 workflow 无需改动即可用正式签名。

这一步同时解决 issue #3 的一部分：README 的安装链接此前指向 upstream 的
releases 页，现在本项目自己的 Release 有真实 APK 可下载（README 文案更新仍
待 issue #3 完成）。

## 4. merge 设置

通过 `gh repo edit` 开启：

- `delete_branch_on_merge = true`：PR 合并后自动删除源分支，防止分支堆积。
- `allow_auto_merge = true`：允许 CI 通过后自动合并。

## 未做（及原因）

- 分支保护 / 强制 review / CODEOWNERS：单人仓库无第二个 reviewer，强开只会
  让自己每次绕过。
- GPG 提交签名：单人小项目收益低，历史 commit 均未签名。
- Projects 看板 / Wiki / issue 模板：现有治理在 `.cindy/` 本地文档，迁入会
  重复工作流；除非引入外部协作者，否则保持现状。

## 验证清单

- [x] 本地与远端 tag 完全一致（7 个小写 annotated）
- [x] 两个 workflow YAML 语法通过（PyYAML + Ruby 双重校验）
- [x] 本地复现 CI：pub get / analyze(--no-fatal-infos) / test 全通过（macOS）
- [x] `delete_branch_on_merge` / `allow_auto_merge` 均为 true
- [x] CI 首次在 GitHub 上运行（Run `49128492335`）：**147 通过 / 1 失败，见下**
- [ ] 核验 #2 修复提交的 Linux CI，确认 148/148 通过后关闭 issue
- [ ] Release workflow 首次触发（待下次打 `v*` tag 验证）

## CI 已知问题 #2：温标单位标签越界（已修复，待 Linux CI 验证）

首次运行（`49128492335`）和重跑均有 147 项通过、1 项失败。
`test/viewer_layout_test.dart` 的横屏导出测试在 Linux 上检测到 7 个底板范围外的像素变化。

Ahem 测试字体下，`°C` 按色条中心对齐时，右缘超出底板约 1 px，
恰好落在 `plate.inflate(1)` 的边界上。`_paintColourScale` 现将
`unitLabel` 的横坐标钳位到左右各留 `2 * unit` 的范围，并确保上限不小于下限。
保留原有 `plate.inflate(1)` 和 `expect(changedOutside, 0)`。
