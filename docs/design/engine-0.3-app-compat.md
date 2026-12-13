# DS Pro × DSH 0.3.0-rc.1 App 端兼容性与最小改动报告

> 只读分析报告（不包含本次未授权的代码修改）。范围：`app/lib`、`packages/dsh_client`、Android phone 原生层；runtime 构建/补丁不在本文范围。
> 基线：DS Pro 1.3.3（`1f2eeca36`）。抽查 `app/lib` 与 `packages/dsh_client` 的 8 个关键文件，blob 均等于上游 `v1.6.1`（`f990e0694`），不是 v1.8.2。
> 0.3 参考：上游 `v1.9.0`（`94dec6671`）；引擎升级提交 `3972a387b`（Engine: DSH 0.3.0-rc.1 #3562），补丁批次 `a74f9c2bd`（#3604）。0.3 运行时资产证据：`D:\dspro-sdk\engine-03\staged\assets\runtime\manifest.json`（`dshVersion: 0.3.0-rc.1`、`nodeVersion: 24.22.3`、`prootVersion: 5.1.107.105`，manifest schema 仍为 1）。

## 0. 结论摘要

- **真正会让 App 基本功能失效的 0.3 变化是 RPC 改名与 account/watch 包装，不是 mux/握手。** 必须改模型目录：`session/modelCatalog → models/catalog`、`session/initializeDefaultModel → models/initializeDefaultModel`；必须改账号流：`account/watch` 从裸 `AccountView` 变为 `{type, state}` 包装。另两个改名 `officeToPdf/render → officeKit/render`、`subagents/interruptByParent → subagents/interruptByUser` 分别为建议/可选（见 §6）。
- `slot_catalog.dart` **不换不会崩**：未知 slot 一律 `SeatPolicy.other`，只是 0.3 新增的 42 个 slot（timeline/connectors/panel 等）全部退化为“网页版入口/隐藏”；**插件功能要完整就必须换**。该文件可以整文件替换（只 import `flutter/foundation.dart`，无 l10n），但要连同 fixture 与 `slot_catalog_test.dart` 一起换。
- 媒体插件必须从内置 `0.3.0` 升到上游 `0.3.3`：前者 peer 范围只有 `0.2.1-rc.4 || 0.2.2-rc.1`，0.3 引擎会判不兼容；协议仍是 media v1，App UI 不变。
- 手机操控必须同步上游 Android 的两处 0.3 改动（原生工具注册表改名、`context.toolStep` 探测），否则手机技能不会被启用。
- **DeepSeek 导入必须迁移到 0.3 原生导入**（`deepseekChatImport/limits` + `/api/deepseek-chat-import/{account,archive}`）：bug 2、bug 3 可解决；bug 1 上游只复用服务端导出任务，Host 的下载 ZIP 是匿名 staging 文件，退出/结束时释放，**不能天然解决“重新下载”**，需要额外缓存（见 §5）。

## 1. 版本门、握手与 mux

- `localRuntimeProvider`（`app/lib/runtime/runtime_state.dart:270`）不读取 `dshVersion` 做任何比较；`RuntimeStatus.dshVersion` 来自 `RuntimeBridge.status()` 的 manifest 字段（`runtime_bridge.dart:340`），只在引擎页/设置/诊断里显示（`ui/engine/engine_screen.dart:124`、`ui/settings/settings_screen.dart:448`）。
- 代码库不存在 `requireDshVersion`；唯一相近的是 l10n 文案 `pluginsRequiresDshVersion`，用于展示引擎返回的 `PluginIncompatibility.requirements['engines.dsh']`（`app/lib/state/plugins/plugin_failures.dart:68`），**App 没有自己的引擎版本门**。插件兼容性判定在 0.3 引擎的 plugin manager，App 只显示结果。
- `RuntimeManifest.kt` 只接受 `schema: 1` 且拒绝 `layers`；0.3 manifest 字段（`runtimeVersion/dshVersion/nodeVersion/prootVersion/upgrade`）与 0.2.2 同构，无 app 改动。`runtimeVersion` 从 `r15-...` 变为 `r16-dsh0.3.0-rc.1-node24.22.3-...`，会触发一次正常重装（预期行为）。
- `packages/dsh_client` 的 RPC 信封（`rpc.dart`/`rpc_envelope.dart`）在 v1.6.1→v1.9.0 **零 diff**；`mux.dart` 只新增可取消的 `MuxReadyWait`，`/api/remote.mux` 的 `open/item/end/error` 帧和 `$events` 的 `ready` 首帧不变；`dsh_go_api.dart` 的 `hello`（v1/v1.2）在 1.9.0 无 diff。故 **mux/握手不构成 0.3 破坏点**。
- **破坏点 1：RPC 改名。** 上游 1.9.0 `endpoint_compatibility_test.dart` 明确给出旧/新对：`models/catalog`（旧 `session/modelCatalog`）、`models/initializeDefaultModel`（旧 `session/initializeDefaultModel`）、`officeKit/render`（旧 `officeToPdf/render`）、`subagents/interruptByUser`（旧 `subagents/interruptByParent`）。DS Pro 的 `background_session_read.dart:24` 仍把 `models` 指向 `session/modelCatalog`，且本地连接 `connection_state.dart:62` 开启 `backgroundLists: true`，0.3 下模型目录会为空，新对话选不到模型。
- **破坏点 2：account/watch 包装。** 0.3 的 `account/watch` 发 `{type:'snapshot'|'credentials-changed', state:{...}}`（`3972a387b` 对 `app/lib/state/account_api.dart` 的改动）；DS Pro `AccountView.fromJson`（`account_api.dart:150-163`）只接受裸对象，状态为 null 时抛 `unknown account status null`，会导致账号页/账号导入不可用。必须同时接受包装与旧裸对象，并处理 `credentialsChanged`。

## 2. 事件、transcript 与 preset

- **transcript 对未知事件安全。** `packages/dsh_client/lib/src/models.dart:1334-1462` 的 `SessionLogEvent.fromJson` 对未知 `type` 返回 `UnknownEvent`（`models.dart:1759-1771`），`Part.fromJson` 对未知块返回 `UnknownPart`，所有字段用 `asString/asInt/asListOrEmpty` 降级；`ChatTranscript.apply`（`transcript.dart:320-414`）和 `_DurableFold.apply`（`transcript.dart:510-582`）都有 `default` 分支。0.3 新增的 timeline/activity/connector 等事件会被安全忽略，不会抛异常，只是不显示。
- **新字段也安全。** 0.3 `models.dart` 新增 `conversationContinuation`、`ToolResultEvent.callSeq/isSurfaceReplacement`、`ToolCallEvent.phoneRunId`、`ModelInfo.minimumReasoning` 等；DS Pro 不解析只会少显示/少一行，不会影响已有字段。
- **建议修 transcript 的工具身份。** 0.3 会复用 provider 的 tool call id、并引入 surface replacement；DS Pro 的 `ToolChatItem.key => 't$callId'` 会把两个调用折叠成一行。上游 1.9.0 用 `callSeq`/`phoneRunId` 区分（`transcript.dart` v1.9.0 diff，`a74f9c2bd`）。这不是聊天阻塞项，但手机任务/重复调用会显示错行。
- **preset 结构：新对话不受影响。** 0.3 引擎内部从旧的声明式 `agents` 迁到 `ctx.agents`，但 App 面向的 `agentPresets/list`、`agentPresets/select`、`session/create { agentPreset }` 字段未变；`3972a387b` 没有改 `new_chat_modes.dart`/`features_state.dart` 的 preset 读取。唯一相关变化是 0.3 每个根会话都有 `agentTeam` 投影，DS Pro `agents_state.dart` 应只在 `team.enabled != false` 时显示团队 UI。

## 3. slot_catalog：是否必须换、能否整文件替换

- 现状：`app/lib/plugins/seams/slot_catalog.dart` 共 721 行、110 个 map key（109 个官方 slot + 自有的 `dsh-go.panel`），`slotCatalogRelease = '0.2.2-rc.1'`，`SlotKind { single, list, keyed, chain }`，无 `wrapsOwnerContent`；文件内容与上游 v1.6.1/v1.8.2 基本一致（仅 3 行文档链接注释不同）。
- 上游 v1.9.0：同文件 890 行、`slotCatalogRelease = '0.3.0-rc.1'`、`SlotKind { single, list, keyed, chain, hoc }`、`SlotInfo.wrapsOwnerContent`、`_legacySlotCatalog`（保留 `settings.plugins.tab`），当前目录 151 key = 150 官方 + `dsh-go.panel`；官方口径见 `v1.9.0:docs/changelog.md`「150 项官方插槽目录」与 `docs/design/plugin-seams.md`「相较 0.2.2-rc.1 新增 42 项、删除 settings.plugins.tab，无已确认重命名」。fixture `app/test/plugins/seams/fixtures/slot-catalog-0.3.0-rc.1.json` 为 150 行，测试期望 `slotCatalog.length == 151`。
- **是否必须：基本功能不必，插件功能必须。** 不换时：`slotInfo` 返回 null、`seatPolicyOf` 回落 `SeatPolicy.other`；不会崩溃，但 0.3 新增的 slot 没有原生座位/网页岛，插件详情只能显示“在网页版打开”；`settings.plugins.tab` 仍按旧 p1 座位规划，但 0.3 不再报告它（空座位，无害）。
- **可以整文件替换。** 该文件唯一 import 是 `package:flutter/foundation.dart`，`SlotInfo`/`SeatPolicy` 全部在同文件内，无 l10n/其他 app import；`Slots` 中 App 用到的 26 个常量在 v1.9.0 全部保留，`settingsPluginsTab` 也在 legacy 表保留。
- **换的连带改动：** 只需同步换 `app/test/plugins/seams/slot_catalog_test.dart`（改为 0.3 期望、加 `wrapsOwnerContent` 校验）并新增 `fixtures/slot-catalog-0.3.0-rc.1.json`；`seat_planner.dart` 只比较 `info?.kind != SlotKind.single`，新增 `hoc` 枚举值安全；`seat_state.dart`/`seat_inventory.dart`/adapters 均无需改。
- 风险：`SlotKind.hoc` 的 owner-wrapping 语义是“不自动成为原生入口”，复制目录只是把它标为 `SeatPolicy.other`，不能据此给 HOC 加岛；`plugins.row.config`/`conversation.chat.commandview` 的 `replacesShippedUi` 在 0.3 变为 true（上游已标），复制目录会改变详情页的风险提示，属于预期。

## 4. 媒体插件、手机操控与 bridge 路由

- **媒体插件（必须，生图/视频）。** `runtime/media/dsh-media/package.json` 现为 `0.3.0`，peer 只有 `0.2.1-rc.4 || 0.2.2-rc.1`；上游 v1.9.0 为 `0.3.3`，把 `>=0.3.0-alpha.1 <0.4.0-0` 加进 `@deepseek-ai/dsh-*`/Cordis/Schemastery 范围（`0.3.2` changelog 明确“保持现有 media runtime 源码与 protocol”）。App 侧 media UI 依赖 `dsh-media`/`media` settings namespace、`MEDIA-CATALOG-CONTRACT`（`state/media_catalog.dart`、`state/media_generation.dart`），协议 v1 不变；版本不升会导致插件不兼容/不加载，媒体工具消失。
- **手机操控（Android 必须）。** 0.3 把原生工具注册表包 `@deepseek-ai/dsh-tool-executor-native` 换为 `@deepseek-ai/dsh-tool-registry-native`，且 phone 技能改用 `context.toolStep` 判断 scoped 注册（上游 `3972a387b`：`app/android/.../phone/PhoneGuest.kt` + `app/assets/phone/skills.mjs`）。不同步：诊断 preset 可能引用不存在的 executor 包而启动失败；`mcp__phone__screen` 探测为 false，手机技能不启用。`PhoneGuest.patchYaml` 还需接受 `dsh-mcp-client.diff` 作为 caller 可用条件。App 侧 MethodChannel 仍期望 `taskProtocol: 1` + `task/tasks`，字段为 `sessionId/runId/generation/id/app/waitingForScreen/waitingForApp/waitingForMs/pendingCalls/completion/stopSource/cleanupFailed` 等（`app/lib/phone/phone_channel.dart:355-470`），0.3 无改名；工具事件层新增的 `phoneRunId` 只影响 transcript 行身份。OHOS 侧需由 runtime/ArkTS 同步检查（未在本次 app 文件范围）。
- **bridge 路由。** App 现有 `/dsh-go/v1/*` 调用族（inventory/occupancy/contributions/views/invoke/stream/media/files/plugin-config/session-deletion/companion/speech）在 v1.9.0 仍全部存在；上游 bridge 仅新增 `exec-hosts` 能力与路由。App 不调用 exec-hosts，未知能力会被忽略。`dsh_go_api.dart` 的 hello/feature 协商无变化。
- **但 1.9.0 bridge 删除了 `lib/deepseek-import.js` 和 `lib/account-export.js`**（`v1.8.2→v1.9.0` 文件树确认），0.3 下旧 App 的 `/dsh-go/v1/deepseek-import/local`、`/dsh-go/v1/deepseek-export` 会 404；这正是导入必须迁移的 runtime 侧原因。
- **schedule/features/usage/share：** `schedule/catalog`、`schedule/run`、`features/*` 字段在 1.9.0 只新增可选字段（如 `last.targetSessionId`），旧 App 可忽略；`schedule/run` 新增返回值，旧调用 `await` 后丢弃也兼容。DS Pro App 期望的 schedule 字段至少包括 `id/title/prompt/sessionId/target/scheduledAt/repeat/timezone/active/last.deliveredAt`（`ScheduleTask.fromJson`），0.3 仍提供；`features` 的 `AgentPresetInfo` 字段（`id/name/description/order` 等）未改。`usage/collect` 是宿主侧采集路由（1.9.0 仅 2 行变化），App 自己展示的用量走 `app/lib/usage/usage_stats.dart` 的本地 `usageEndpoint`/v4 账本，不依赖 0.3 引擎；share 是 App 本地/托管服务，不依赖 0.3 引擎。

## 5. DeepSeek 导入：三个 bug 与迁移方案

### 5.1 现状与根因

- DS Pro 现有链路：`app/lib/ui/settings/deepseek_import_page.dart` → `state/deepseek_export.dart`（`POST /dsh-go/v1/deepseek-export` 拿 URL，下载 ZIP 到 `getTemporaryDirectory()`）→ `state/deepseek_local_import.dart`（逐条 `POST /dsh-go/v1/deepseek-import/local`）→ `ui/settings/deepseek_local_import_sheet.dart`（选会话）。桥 `runtime/bridge/dsh-go-bridge/lib/deepseek-import.js` 用 `sessions.prepare()` + `sessionPersistence.create()` + `workspace.attachSession()` 直写。
- **bug 1**：`deepseek_import_page._fromAccount` 的 `finally` 无条件 `File(path).delete()`（DS Pro 1.3.3 旧实现 `deepseek_import_page.dart` 第 87-97 行；当前工作区已改写，这里是基线说明）；下载文件只在临时目录，App 退出/导入中断即丢失，下次重新请求 `/deepseek-export` 并重新下载。桥的 `/deepseek-export` 只复用 DeepSeek 服务端导出任务（`bizCode 2 = 已有导出`），不缓存 ZIP。
- **bug 2**：页面把 `_target` 当作可选项展示，用户仍看到“导入到”并需要确认 workspace；上游原生导入从具体 workspace 的 actions 入口进入（`DeepSeekImportPane(workspaceId: workspaceId)`），`workspace_actions.dart:230` 直接传当前 workspace，**没有选择器**。这正符合“导入到应直接默认 workspace”。
- **bug 3**：DS Pro 桥的导入只做 `sessionPersistence` 文件写入，不经过 `sessionData`/`agents`，0.2.2 的 Host 内存会话索引和 projection cache 没有创建记录；打开时只有 header/第一条，发一条新消息后引擎才从磁盘重建完整历史。0.3 官方包在 `src/importer.ts` 的 `writeSession` 里先 `sessionData.create(header,{seed,signal})` 再 `agents.createFromData(data,{mode:'create',signal})`（注释明确“the projection cache writes the Session's creation rows”），最后 `workspace.attachSession`；`index.ts` 注入 `sessionData/agents/sessionPersistence/workspaceRegistry`。因此 **切到原生导入即修复 bug 3**。若真机仍复现，先确认 App 没有继续调用旧 bridge 路由（0.3 上该路由应已 404），不要改 Host 存储格式。

### 5.2 上游 1.9.0 原生导入全链路

- App：`app/lib/state/deepseek_import_state.dart`（只读 `deepSeekImportLimitsProvider`，`readListLiveConnectionProvider` 存在即显示入口）→ `app/lib/ui/workspace/deepseek_import_pane.dart`（530 行，账户/归档两种来源，状态机 `DeepSeekImportExport/Download/Progress/Done/Failed`，完成后 `sessionsProvider.refresh()` 并打开第一条）→ workspace actions 注册入口（`workspace_actions.dart`）。
- dsh_client：`packages/dsh_client/lib/src/deepseek_import_api.dart`（332 行）提供 `deepSeekImportLimits()`、`importDeepSeekFromAccount(workspaceId)`、`importDeepSeekArchive(workspaceId, bytes, length)`；走 `DshConnection.postJsonStream` / `postStream`，NDJSON 解析。只有 `DshHttpCarrier` 支持；远程 relay/SSH 不支持时 `limits` 返回 null，入口隐藏。
- 0.3 Host：`@deepseek-ai/dsh-deepseek-chat-import`（0.3.0-rc.1，lock 中已存在）的 `POST /api/deepseek-chat-import/account`（body `{workspaceId, client:{version,locale,timezoneOffsetSeconds}}`）和 `POST /api/deepseek-chat-import/archive?workspaceId=`（`application/octet-stream` 流式 ZIP）。成功 NDJSON 的 `outcome.value` 含 `workspaceId/workspacePath/sessionIds/conversationCount/omittedByLimit/skipped`，账户导入还可带 `reusedExportAt`。
- **bug 1 的官方行为：** `account-export.ts` 每次先 `access.request()`；DeepSeek 返回 `exists` 时用已有导出（`reused: true`，结果带 `reusedExportAt`），所以**不重复导出**；但 `staged-archive.ts` 把 ZIP 写进 staging 目录的**匿名临时文件**，`unlink` 后仅保留 fd，注释明确“导入结束或 Host 进程退出即释放”。所以“已下载 ZIP 跨 App 退出复用”**没有天然解决**，下次仍会重新下载 ZIP（只是不重新导出）。
- **bug 2 默认规则：** 原生 pane 本身要求调用方传 `workspaceId`；官方入口从 workspace actions 传入，等价于“当前 workspace 直接导入”。DS Pro 可继续在设置页进入，但必须用 `selectedWorkspaceIdProvider`/最近 workspace/`LocalPaths.workspace` 自动创建默认 workspace，并去掉选择器。

### 5.3 DS Pro 迁移清单（可直接用上游源码 + 适配点）

1. **新增/整文件替换**：`packages/dsh_client/lib/src/deepseek_import_api.dart`（v1.9.0 332 行；DS Pro 当前已有一版，注意保留 `endpoint_compat` 的 `isRemoteEndpointAbsent` 兼容逻辑）；`app/lib/state/deepseek_import_state.dart`（19 行，`readListLiveConnectionProvider` DS Pro 已有）；`app/lib/ui/workspace/deepseek_import_pane.dart`（530 行）；`app/lib/ui/workspace/workspace_actions.dart` 增加导入入口（17 行）。
2. **dsh_client 前置**：`connection.dart` 增加 `postStream` 与 `_DshHttpStream.upload`（v1.9.0 的 104 行新增）；`dsh_client.dart` 增加 `export 'src/deepseek_import_api.dart';`；`endpoint_compat.dart` 新增 9 行。DS Pro 连接层已有 `postJsonStream`，但流式上传 `postStream` 属于 v1.9 新增。
3. **依赖适配**：DS Pro 缺 `app/lib/ui/common/sliding_number.dart`（上游 1.9 新增），整文件复制，或在 pane 内用普通 `Text` 替代；`feel/feel.dart`、`ui/common/expand_reveal.dart`、`ui/common/list_page_row.dart`、`file_picker`、`path_provider` DS Pro 均已具备。
4. **l10n**：上游 pane 用 `dsImport*` 约 28 个 key（`app/lib/l10n/parts/remote_*.arb`）；DS Pro 现有 `importDeepSeek*`（`session_backup_*.arb`）可映射大部分，需补 `dsImportPhaseExport/PhaseDownload/PhaseWrite/Writing/Skipped/Omitted` 等约 6 个 key，并跑 `app/tool/l10n_merge.py` 生成。
5. **旧文件处理**：`app/lib/state/deepseek_export.dart`、`deepseek_local_import.dart`、`ui/settings/deepseek_local_import_sheet.dart` 迁移后不再被引用；桥 `deepseek-import.js`/`account-export.js` 在 0.3 应删除（1.9.0 bridge 已删除）。Tavern 仍保留 `dsh_tavern` 的 ZIP 解析与 `tavern_deepseek_import.dart`（上游 1.9 也保留 Tavern 自己的导入）。
6. **bug 1 的最小缓存方案（需要额外补，不在上游原实现）**：落点 **App 侧**——在 `getApplicationSupportDirectory()/deepseek-import/` 保存 `account-<exportedAt>.zip` 与 `{exportedAt,size,sha256,accountId?}` 元数据；进入导入页先读缓存，命中且 `exportedAt` 与 Host 当前 `exportedAt` 一致时跳过下载；导入成功后删除或只留最近一份，失败/退出保留。代价：最多一份 5GB ZIP 的磁盘占用；账号切换需清除（元数据带 accountId）；写入用临时文件 + rename 保证完整性。限制：0.3 原生 account route 不把 ZIP 交给 App，因此若坚持纯原生 account 导入，**该缓存落点只能改为 Host/bridge**（保留一个 `/dsh-go/v1/deepseek-export` 类路由或在 `dsh-deepseek-chat-import` 的 staging 目录做 `exportedAt` 命名缓存）；Host 方案风险是改上游包、需随 0.3 版本重打补丁、磁盘清理和账号隔离要自己负责。**纯 App 方案只覆盖“手动 ZIP 导入”，不覆盖账号自动导出。** 推荐优先保留 `account-export` 路由 + App 缓存 + 原生 `archive` 导入，这是同时修 bug 1/2/3 的最小组合，但需要 runtime 保留该路由（当前 1.9 bridge 已删）。

## 6. 最小改动清单（按必要性）

| 文件 | 改什么 | 级别 |
|---|---|---|
| `packages/dsh_client/lib/src/background_session_read.dart` | `models('models/catalog')` + `legacyModels('session/modelCatalog')`，解析分支共用 | **必须** |
| `packages/dsh_client/lib/src/session_api.dart` | `listModels()` 先 `models/catalog`，精确 404/`gateway/invocation-unavailable` 回落 `session/modelCatalog`；新增 `initializeDefaultModel()` 对应 `models/initializeDefaultModel` | **必须** |
| `packages/dsh_client/lib/src/endpoint_compat.dart` | 新增 `isRemoteEndpointAbsent`（错误码/HTTP 404 判定） | **必须**（与上两项配套） |
| `app/lib/state/account_api.dart` | `AccountView.fromJson` 兼容 `{type:'snapshot'|'credentials-changed',state}` 与旧裸对象；`credentialsChanged` 字段；`initializeDefaultModel()` 改走新客户端方法 | **必须** |
| `app/android/app/src/main/kotlin/.../phone/PhoneGuest.kt` | 诊断 preset 优先 `@deepseek-ai/dsh-tool-registry-native`；接受 `dsh-mcp-client.diff` 作为 caller 可用 | **必须（手机操控）** |
| `app/android/app/src/main/assets/phone/skills.mjs` | `context.toolStep ? ctx.tools.registered('mcp__phone__screen', context.agent) !== undefined : context.toolSet?.view(...)` | **必须（手机操控）** |
| `runtime/media/dsh-media/package.json` | `version: 0.3.3`，peer/deps 加 `>=0.3.0-alpha.1 <0.4.0-0` | **必须（媒体）** |
| `packages/dsh_client/lib/src/deepseek_import_api.dart` + `connection.dart` + `dsh_client.dart` + `app/lib/state/deepseek_import_state.dart`/`deepseek_chat_import.dart` + 导入页 | 原生导入（§5.3）；bug 2/3 修复 | **必须（用户导入功能）** |
| `app/lib/plugins/seams/slot_catalog.dart` + `app/test/plugins/seams/slot_catalog_test.dart` + `fixtures/slot-catalog-0.3.0-rc.1.json` | 整文件复制 v1.9.0 + 0.3 fixture/期望 151/150 | **建议（插件功能必须）** |
| `packages/dsh_client/lib/src/models.dart` + `transcript.dart` | `callSeq`/`phoneRunId`/`surfaceOp`/`sourceEventSeqs`、工具 key 与 surface replacement | **建议**（0.3 工具卡/手机任务正确性） |
| `app/lib/state/chat_state.dart` | `_putBack`/重发时生成新 requestId（0.3 Host 保留所有旧 id）；`continueFailedTurn` 可选 | **建议** |
| `app/lib/state/agents_state.dart` | 仅 `agentTeam.enabled != false` 显示团队 | **建议** |
| `packages/dsh_client/lib/src/files_api.dart` | `officeKit/render` 当前、`officeToPdf/render` 回落 | **建议**（Office 预览，非核心） |
| `packages/dsh_client/lib/src/agents_api.dart` | `interruptByUser` 当前/`interruptByParent` 回落 | **可选**（App 无直接调用，仅 stopSession 子代理路径） |
| `app/lib/ui/workspace/deepseek_import_pane.dart`/`sliding_number.dart`/l10n | 若采用整文件上游 pane 的依赖补齐 | **可选**（采用 §5.3 方案 1 时必需） |
| timeline/connectors/exec-hosts/account notices/auto-resume/html blocks | 0.3 新功能，不影响聊天/工具/会话/插件基本功能 | **可选** |

## 7. 风险与无法在无真机条件下验证的部分

- 无构建、无真机：本文所有 0.3 结论来自上游 1.9.0 源码、0.3 引擎包解包源码与 lock/manifest，未在真机验证 `@deepseek-ai/dsh-deepseek-chat-import` 是否实际挂载、0.3 运行时插件组合是否包含它；需真机确认 `deepSeekImportLimits()` 非 null。
- `models/catalog`/`officeKit/render` 等新端点的回落依赖 0.3 的 404/`gateway/invocation-unavailable` 语义；若实际返回其它错误码，模型目录会保持空。必须用 0.3 真机 log 验证。
- `slot_catalog` 复制后只是目录/座位规划，不证明 0.3 的 slot 注册与网页岛实际可用；`SeatPolicy.other` 对 HOC 不能加岛。
- 媒体 0.3.3 与 0.3 引擎的 peer 匹配需在 runtime build 阶段验证；0.3 engine 的 `@deepseek-ai/schemastery`/Cordis 版本可能继续漂移，需按上游 1.9 lock 对齐。
- 手机操控的 Kotlin 改动只覆盖 Android；OHOS/iOS 的原生工具注册路径不同，需各自真机验证。
- bug 1 的 App 持久缓存涉及最大 5GB 磁盘、账号切换隔离、下载中断的临时文件/rename、缓存老化；无真机无法验证存储配额和用户可见体验。Host 侧缓存则需改上游 `dsh-deepseek-chat-import` 包，升级 0.3.x 时需重打补丁，维护风险更高。
- account/watch 包装改动会影响登录/账号状态页；需用 0.3 真机抓 `account/watch` 原始帧确认 `type` 字段和旧 Host 回退。
- 本文建议的 `deepseek_import_api.dart` 等导入迁移尚未在本报告内执行（工作区已有并行改动），最终需以实际 diff 与编译 `flutter analyze`/`dart analyze` 结果为准。
