# DS Pro 1.5.0 APK 构建与验证记录

- 日期：2026-12-14
- 产物：`dist/DS-Pro-1.5.0-arm64.apk`
- 大小：274,834,479 bytes
- SHA-256：`9D7728ABA48730E4BB986004724E285595B34C60F477B0FDC5F709CCC9252ED1`
- package：`com.dspro.app`，versionName `1.5.0`，versionCode `12140135`（2026-12-14 01:35 UTC+8）
- 签名：与 1.4.0 同一把发布证书（证书 SHA-256 `32d9aa566cfee878a3600dc8dcce149f95eb92456ba7a03650b575a6200f21e6`），可直接覆盖安装；versionCode 高于 1.4.0（12131651）。

## 1. 这一版改了什么

1. **内置引擎升到 DSH 0.3.0-rc.1**（Android arm64）。
   - rootfs 直接采用上游 dsh-Go 1.9.0 的预构建产物，再用 `D:\dspro-sdk\engine-03\build_runtime_assets.py` 重打（逐成员校验：39,664 项，仅 2 个 app-facing 文件被改写）。
   - 只改 `etc/dsh-app/dsh-web.patch.yml`（补 0.3 原生 `preset-chat` 完整 config + `agent-preset-registry default: chat`，避免 App 的 RuntimeOverlay 再插 0.2.2 版）和 `etc/dsh-app/runtime.json`（runtimeVersion 与 manifest 对齐）。
   - `jniLibs` 换成上游 proot 5.1.107.105 四件套；manifest 仍是 schema 1，`upgrade` 块与 0.2.2 相同。
2. **轻点消息看时间 / 回复带模型名**（对齐上游 1.8.2 #3434 + #3437）：新增 `message_stamp.dart`，改 `message_selection/assistant_message/user_bubble/chat_list`；点消息展开发送时间，回复追加当时模型名，再点收起，不影响双击选词/长按选字/链接。
3. **DeepSeek 导入改走 0.3 官方导入器**（`@deepseek-ai/dsh-deepseek-chat-import`，rootfs 内已默认挂载进 `dsh-web-app/cordis.patch.yml`）：
   - dsh_client 新增 `deepseek_import_api.dart`（`deepseekChatImport/limits` + `/api/deepseek-chat-import/{account,archive}`，NDJSON 流），连接层新增流式上传 `postStream`/`_DshHttpStream.upload`。
   - App 新增 `state/deepseek_chat_import.dart`，`ui/settings/deepseek_import_page.dart` 重写：账号导入/ ZIP 导入都直接进当前 workspace（无选择器，无 workspace 时自动建默认的），导入结束刷新会话并打开第一条。
   - 这修掉 bug 2（默认 workspace）和 bug 3（原生 `sessionData.create` + `agents.createFromData` 会物化投影，导入的多条对话打开即完整）。
   - 酒馆导入保留 ZIP 方式（0.3 bridge 已删除 DS Pro 的 `/deepseek-export`、`/deepseek-import/local` 私有路由）。
4. **App 端 0.3 兼容最小集**（依据 `docs/design/engine-0.3-app-compat.md`）：
   - 模型目录：`models/catalog`（旧 Host 回落 `session/modelCatalog`），`models/initializeDefaultModel`（回落 session 命名空间）；新增 `endpoint_compat.dart`、`BackgroundListKind.legacyModels`。
   - `account/watch` 兼容 0.3 的 `{type, state}` 包装与旧裸对象，新增 `credentialsChanged`。
   - Android 手机操控：`skills.mjs` 用 `context.toolStep` + `ctx.tools.registered` 探测；`PhoneGuest.kt` 接受 `dsh-mcp-client.diff` 作为 caller 可用条件，并在存在 `@deepseek-ai/dsh-tool-registry-native` 时替换诊断 preset 里的旧 executor 名。
5. 版本号/README/changelog/内置使用指南同步到 1.5.0；`runtime/patches/pins.json` 换成上游 1.9.0 的 119 项清单（与 bundled rootfs 的 manifest 一致；旧 0.2.2 清单备份在 `D:\备份\dspro-1.5.0_20261214\pins-0.2.2.json`）。

## 2. 已执行的验证

| 检查 | 结果 |
|---|---|
| `flutter analyze lib` | No issues found |
| `dart analyze` 触及的 dsh_client 文件（`deepseek_import_api.dart`、`connection.dart`、`dsh_client.dart`） | No issues found |
| `python -I tooling/check_runtime_bundle.py arm64` | `runtime verified: arm64 (arm64-v8a), schema 1, 5 files` |
| `python app/tool/l10n_merge.py` | 82 parts / 9231 keys，gen-l10n 成功 |
| `python app/tool/guide_sync.py` | 38 files checked and built |
| 新增 widget 测试 `test/chat/message_stamp_test.dart` | 2/2 通过；`message_selection_live_test` + `message_selection_test` 回归 10/10 通过 |
| APK `aapt2 dump badging` | package/versionName/versionCode/minSdk 26 与预期一致 |
| `apksigner verify --print-certs` | 与 1.4.0 同一发布证书 |
| APK 内 `assets/runtime/manifest.json` | `r16-dsh0.3.0-rc.1-node24.22.3-…-dspro3`、dsh 0.3.0-rc.1、node 24.22.3、proot 5.1.107.105、119 patches |
| APK 内 rootfs 归档 | 197,816,972 bytes，SHA-256 与 manifest 完全一致 |
| APK 内 `lib/arm64-v8a/*.so` | 21 个 |

说明：`chat_screen_test` / `message_actions_test` 有 3 个用例在**本机桌面测试环境**因 `jobsProvider` 走真实 WebSocket（flutter_test 的 mock HttpClient 不支持）失败，属于既有环境限制；与本版改动无关（未触碰 jobs/连接路径）。

## 3. 未验证 / 已知残留（无真机）

- **0.3 引擎启动、聊天、工具、插件、手机操控均未在真机跑过**；rootfs/overlay/manifest 只做了结构、哈希与逐成员一致性验证。
- **bug 1（退出后重新下载）只算部分修复**：0.3 原生账号导入会复用 DeepSeek 服务端的导出任务（`reusedExportAt`），但 Host 把 ZIP 写进匿名 staging 文件，导入结束或取消就释放；若在导入中途退出，下次仍会重新下载 ZIP（网络耗时），只是不重新生成导出。彻底修需要在 Host 侧给 `dsh-deepseek-chat-import` 加持久缓存（改上游包），或保留 `account-export` 路由由 App 缓存 ZIP；两条路都要后续单独做。
- 插件插槽目录 `app/lib/plugins/seams/slot_catalog.dart` 仍是 0.2.2/109 项：不崩，但 0.3 新增 42 个 slot 会退化为「网页版入口」，插件原生座位不完整。
- 0.3 的工具身份（`callSeq`/`phoneRunId`/surface replacement）没有移植，重复工具调用/手机任务可能合并显示。
- `runtime/media/dsh-media` 源码仍是 0.3.0 peer 范围（不在 APK 内，属市场插件；0.3 引擎需 0.3.3 才判兼容）。
- 仓库 `runtime/build-runtime.sh`/`runtime/locks` 仍是 0.2.2 重建链；本版 rootfs 来自上游 1.9.0 预构建包。以后要用脚本重建 0.3，需要从上游 v1.9.0 取 runtime/patches + locks + 对齐 rtbuild.py（见 `D:\dspro-sdk\engine-03\REPORT.md`）。
- 老用户升级：runtimeVersion 从 r15 变 r16，会触发一次性运行时替换；对话/工作区/apt 安装内容保留。签名一致可直接覆盖安装。