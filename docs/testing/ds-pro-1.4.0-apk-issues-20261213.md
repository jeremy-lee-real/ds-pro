# DS Pro 1.4.0 APK 问题清单（2026-12-13 构建）

- 日期：2026-12-13
- 对象：`dist/DS-Pro-1.4.0-arm64.apk`
- 大小：234,792,240 bytes
- SHA-256：`f52e978e02304c03beec6d276d2cbfab896c9fbbab24c18c7062a157dff12cba`
- APK 构建时间：2026-12-13 16:55:37（与 `app/build/app/outputs/flutter-apk/app-arm64-release.apk` 同大小、同时间）
- 包名 / 版本：`com.dspro.app` / `versionName=1.4.0` / `versionCode=12131651`（按 `tooling/build_number.py` 解码为 **2026-12-13 16:51 UTC+8**）
- 编译来源：工作树 `dspro/1.4.0`（HEAD `1f2eeca3`，另有约 249 个未提交的 1.4.0 改动；主要源码文件最后修改时间 ≤ 2026-12-13 16:52）
- 检查方式：APK 解包、Manifest/签名/zipalign 检查、`assets/runtime` rootfs 解包与哈希核对、APK 内 bridge 实际 Node import、HTTP 路由最小复现、源码静态审查（含 `git diff HEAD`）、`flutter analyze`、`guide_sync.py --check`、发布脚本静态核对
- 未覆盖：真机安装/启动/交互（检查时 `adb devices` 为空）；真实 DeepSeek 账号在线导出/导入；iOS、OHOS 不在本次范围

## 结论

**当前 APK 的打包自洽性已经修好，但仍不适合直接发布。** 上一版清单里的两个 P0（APK 内 bridge 缺 27 个文件、`versionCode` 落到 2027 年）以及旧包名、runtime 补丁缺失、版本注入问题均已确认修复；但本轮仍确认：

- APK 内 1 个 **P1** 运行时缺陷：新加的 `deepseek-import` 路由命中后仍会落到兜底 404，每次请求都在 bridge 内部抛 `ERR_HTTP_HEADERS_SENT`，触发 webserver 在响应已发出后 `res.destroy()`（日志刷错、连接被服务端销毁、连续导入/轮询可能被连接重置）。
- APK 的 Android 启动链另有 1 个 **P1**：`RuntimeOverlay.ensureChatPreset()` 无异常保护且用非原子 append；`etc/dsh-app/dsh-web.patch.yml` 不可写或半写时，普通启动与安全模式会一起失败，最坏每次启动都失败、只能重置 runtime。还有 3 个 tawcroot 归因/体验问题（P2）和 2 个 P3（冷启动判定、震动收尾）。
- APK 内若干 **P2/P3** 功能完整性问题（导入/导出/更新/诊断入口）：账号导出无超时导致导出槽可能卡死、导出/导入临时文件不清理、导入映射写入失败被静默吞、导入图片按目录预算收集会产出坏附件卡、导入请求体上限两端不一致等。
- 2 个 Flutter/资源问题：**设置 → 诊断页的「导出诊断包 / 复制诊断 / 让 AI 看诊断」入口在 1.4.0 中被移除**（只剩故障页可达）；**内置用户说明仍是 1.3.0**，`guide_sync.py --check` 已有 38 项失败。
- 发布链路另有 **2 个 P0、3 个 P1**：如果按 `docs/release.md` 的流程发布 1.4.0，`publish-release.sh` 会把 Release 建到上游 `ccch1mneyyy/dsh-go`（而不是 App 实际检查的 `jeremy-lee-real/ds-pro`），`release_assets.py` 默认的增量流程又会在唯一已发布版 `v1.3.0` 上失败，导致 `update.json`/`SHA256SUMS` 产不出来；`build-apk.sh --debug` 被新增版本检查卡死；内测通道配置为空、文档却仍承诺 `--beta` 可用。

对应的修复步骤见 [ds-pro-1.4.0-apk-remediation-20261213.md](../design/ds-pro-1.4.0-apk-remediation-20261213.md)。

## 问题总览

| ID | 级别 | 区域 | 问题 | 状态 | 直接后果 |
|---|---|---|---|---|---|
| BUG-01 | P1 | runtime bridge | `deepseek-import` 路由 `handle()` 返回 `undefined`，分发继续落到 404，二次 `writeHead` 抛 `ERR_HTTP_HEADERS_SENT` | 已复现 | 每次导入/状态查询都刷错误日志；webserver 在响应已发出后销毁连接，连续导入可能遭遇连接重置 |
| BUG-02 | P2 | runtime bridge | 账号导出对 DeepSeek 的 `fetch` 无单请求超时、也不随 App 断开而中止；一次挂起就把导出槽占成 409 busy | 代码路径确认 | 弱网/中途取消后导出功能卡死，只能重启引擎恢复 |
| BUG-03 | P2 | runtime bridge | 导出状态机偏离官方 0.3 实现：`FAILED` / biz 2/3 直接 502，官方会重新发起一次再判定 | 代码对照确认 | 服务端可恢复状态在 DS Pro 上表现为“导出失败”，需要等服务器状态过期 |
| BUG-04 | P2 | Flutter 客户端 | 账号导出下载的 `deepseek_data-<ts>.zip` 写到缓存后没有任何删除，也没有下载体积上限 | 代码路径确认 | 反复导出占满缓存/存储；大账号可能写爆 `/data` |
| BUG-05 | P2 | runtime bridge | 导入映射写失败的异常被 `catch` 后吞掉，接口仍返回 200 | 代码路径确认 | 会话已导入但 GET 永远报“未导入”，用户再导一次 → 重复会话 |
| BUG-06 | P2 | Flutter 客户端 | 1.3.x 用户持久化的 `update_mirror=github` 让 1.4.0 新的“最快镜像探测”永久短路 | 代码 + HEAD diff 确认 | github.com 被限速/封锁时，每次下载先白等约 30–45 秒才回退镜像 |
| BUG-07 | P2 | Flutter 资源 | 设置 → 诊断页的“导出诊断包 / 复制诊断 / 让 AI 看诊断”入口被删，只剩引擎失败卡可达 | 代码 diff + APK 字符串确认 | App 正常运行时无法生成/复制脱敏诊断，反馈问题时无日志证据 |
| BUG-08 | P2 | 内置文档 | APK 内置用户说明仍是 `dsh-go 1.3.0`，`guide_sync.py --check` 38 项失败 | 已复现 | 用户看到旧版本和 DS Pro 已移除的功能说明；发版文档门禁直接红 |
| BUG-09 | P3 | runtime bridge | `attachSession` 失败时会话已落盘但不返回 sessionId，重试产生孤儿/重复会话 | 代码路径确认 | 磁盘泄漏 + 同一对话导入出两份 |
| BUG-10 | P3 | runtime bridge + 客户端 | 导入图片按“整个会话目录”收集并 32 MiB 预算 `break`，服务端只认所选分支，缺图落成指不到字节的假附件卡 | 代码路径确认 | 导入后图片丢失且点开是坏附件，用户看不到原因 |
| BUG-11 | P3 | runtime bridge | 导入映射用 conversation `id` 做对象键且未过 `cleanId`：`__proto__` 静默丢记录，超长 id 无上限 | 代码路径确认 | 映射静默丢失、缓存膨胀；属数据完整性缺陷 |
| BUG-12 | P3 | runtime bridge + 客户端 | 请求体 64 MiB 上限与客户端 128 MiB 会话 + 32 MiB 图片不一致；`8MiB*4/3` 浮点阈值会静默丢掉恰好 8 MiB 的图片 | 常量对比确认 | 合法导出被 413 `too-large`；边界图片静默丢失 |
| BUG-13 | P3 | Flutter 客户端 | 镜像探测只认 HTTP 200/206，不校验 `content-type`/`content-range`，代理返回 200 HTML 也会被选为最快源 | 代码路径确认 | 先写 HTML 到 `.part`、校验失败再回退，多一次失败与延迟 |
| BUG-14 | P3（疑似） | Flutter 客户端 | 后台完成自动更新检查时更新提示被丢弃；回前台后 `autoCheckIfDue()` 被节流挡住，弹窗不再出现 | 代码推断 | 一次更新提醒丢失，可能长期停留在旧版本 |
| BUG-15 | P1 | Android 启动链 | `RuntimeOverlay.ensureChatPreset()` 无 try/catch、用 `appendText` 非原子追加；patch 文件不可写/半写会让普通启动和安全模式一起失败 | 代码路径确认（未真机复现） | 引擎无法启动；半写后每次启动都失败，只能重置 runtime |
| BUG-16 | P2 | tawcroot 启动 | `DshProcess.start()` 在真正 spawn 前就把 `tawc=true`，之后任意异常都被记成 “tawcroot launch failed” 并持久禁用 tawcroot | 代码路径确认 | 错误归因 + 默认启动方式被无理由关闭 |
| BUG-17 | P2 | tawcroot 启动 | tawcroot 进入 RUNNING 后的崩溃不归因、不回退：`CrashClassifier.classify` 只接收 `source.direct`，tawc 只在 `readyAt == null` 分支处理 | 代码路径确认 | tawcroot 兼容差的设备反复崩溃/进安全模式，自动恢复帮不上 |
| BUG-18 | P2 | tawcroot 启动 | tawcroot 首次启动沿用 PRoot 的 180s 无 token 预算，不兼容设备白等 3 分钟才回退 | 代码路径确认 | 首次升级后冷启动可能 5 分钟以上，用户以为卡死强杀（强杀不记失败，下次重复） |
| BUG-19 | P3 | 启动画面 | 冷启动判定等待从 HEAD 的 400ms 砍到 80ms；慢设备上 `LaunchStart` 还没 decided 时被判成非冷启动 | 代码 + HEAD diff 确认 | 冷启动观感退化（启动画面提前交接/闪一下） |
| BUG-20 | P3 | 声音/触感 | `FeelPlugin.onDetachedFromEngine` 不 `vibrator.cancel()`/置空；`load` 失败后 `sounds` 保留坏 id，`play` 反复塞 `wanted` 且本进程内无声 | 代码确认 | 极短场景震动越过 UI 生命周期；音效偶发静默不报错 |
| GAP-01 | P3 | 构建/验证 | 完整 `flutter analyze` 有 205 个错误（全部在 `test/`，引用已删除的 companion/usage/remote API），`CI` 的 `flutter analyze --no-pub` 会红；这是基线遗留问题 | 已复现 | CI 不能作为 1.4.0 回归门禁；本次缺陷因此只能靠人工审查 |
| GAP-02 | P3 | 工作区 | `app/build/app/outputs/flutter-apk/app-arm64-debug.apk` 仍是旧包名 `io.github.ccch1mneyyy.dsh_app` / `versionCode=10400000` | 已确认（旧产物） | 直接跑 `dev-run.sh` 会找不到 `com.dspro.app` 包 |
| REL-01 | P0 | 发布脚本 | `publish-release.sh` 的 `REPO=ccch1mneyyy/dsh-go`、标题 `DSH Go $VERSION`、`update.json.page` 都指向上游仓库 | 代码确认 | 发布人员按文档执行时，1.4.0 要么上传失败，要么发到上游，App 永远看不到更新 |
| REL-02 | P0 | 发布脚本 | `release_assets.py` 默认 `--delta-from 3` 需要旧版 `SHA256SUMS`；`v1.3.0` 的 Release 只有 APK、没有 `SHA256SUMS` | 代码 + GitHub API 确认 | 按文档标准命令执行会抛 `ReleaseError`，`update.json`/`SHA256SUMS` 无法生成 |
| REL-03 | P1 | 构建脚本 | `build-apk.sh` 无条件执行 `check_app_version.py`；debug 包没有 `lib/*/libapp.so`，检查必失败 | 代码 + 现有 debug APK 确认 | `build-apk.sh --debug` 与 `dev-run.sh` 无法再出调试包 |
| REL-04 | P1 | 内测/发布 | DS Pro 的 `updateMirrorOrigin`/`updateDownloadOrigin` 为空，`--beta` 只编入 token、没有编入通道地址，beta 通道是死配置 | 代码确认 | `--beta` 包永远走不到内测更新；发布脚本上传的 `beta/update.json` 对它无效 |
| REL-05 | P2 | 分享页 | `services/share-worker/src/routes.ts` 的 `GITHUB_REPO='ccch1mneyyy/dsh-go'`，下载页“GitHub 线路”会 404 | 代码确认 | 用户从公开下载页选 GitHub 线路下载失败 |
| REL-06 | P2 | 发布脚本 | `publish-release.sh` 的 GitHub 上传列表不含 iOS IPA；`release_assets.py` 又用 `dist/*` 上传，可能把旧的 1.3.2 IPA 一并带上 | 代码 + `dist/` 实况确认 | iOS 包缺失或被错误标成 1.4.0 提供下载 |
| REL-07 | P3 | 设计文档 | `docs/design/delta-update.md` 示例仍是 `dsh-go-*` 文件名，与实际 `DS-Pro-*` 不一致 | 代码/文档对照 | 发布人员可能按旧名查找/校验补丁 |

## A. APK 运行时（内置 bridge JavaScript）

### BUG-01（P1）`deepseek-import` 路由命中后仍落到 404，每次请求抛 `ERR_HTTP_HEADERS_SENT`

#### 现象

`runtime/bridge/dsh-go-bridge/lib/deepseek-import.js` 的 `handle()` 在每条出口都写成 `return send(res, ...)`；而 `send()` 没有返回值（`runtime/bridge/dsh-go-bridge/lib/index.js:159-170`）。于是：

- `deepseek-import.handle()` 命中路由、写好响应后返回 `undefined`；
- `index.js:441` 的 `if (await deepSeekImport.handle(req, res, path, url)) return;` 判断为假，继续执行其余 handler；
- 最终走到 `index.js:478` 的兜底 `return send(res, 404, ...)`，对已经 `writeHead` 过的 `res` 再写头，抛 `ERR_HTTP_HEADERS_SENT`。

同文件族的其它路由（`session-deletion.js`、`account-export.js`）命中后返回 `true`，所以只有这条新路由有问题。

#### 复现

用 APK 内解出的 bridge 做最小 HTTP 复现（脚本在 `.tmp/apk-check-20261213/repro_import_route.mjs`）：

```text
[server] GET /dsh-go/v1/deepseek-import/local handle()=undefined headersSent=true
[server] caught: ERR_HTTP_HEADERS_SENT Cannot write headers after they are sent to the client
client status: 200 body: {"v":1,"imported":{}}
server-side errors: [ 'ERR_HTTP_HEADERS_SENT: Cannot write headers after they are sent to the client' ]
```

#### 影响

APK 的 runtime 使用打过 `route-guard` 补丁的 webserver：handler Promise 被 `.catch` 后，`res.headersSent` 为真时执行 **`res.destroy()`**（`dsh-host-webserver/lib/index.js:475-485`）。所以每次导入状态查询/导入请求都会：

- 在引擎日志里留下一条 `ERR_HTTP_HEADERS_SENT`；
- 服务端在响应写完后主动销毁 keep-alive 连接。客户端已经拿到 200 body 时通常还能读到响应，但紧接着在同一连接上发的下一个请求存在被重置的竞态；批量导入（逐个会话 POST）时最可能命中。

#### 根因

新路由没有遵守 bridge 的 handler 契约（“命中返回 `true`，未命中返回 `false`”）。（对应修复见修复方向文档 §1。）

### BUG-02（P2）账号导出上游请求无超时/无取消，一次挂起把导出槽永久占成 409

#### 位置

`runtime/bridge/dsh-go-bridge/lib/account-export.js:80-92`、`:130-160`。

#### 现象

- `waitForExport()` 对 `https://harness.deepseek.com/api/v0/chat_history/*` 的 `fetch` 只带 `controller.signal`；
- `controller.abort()` 只在 bridge `dispose()`（引擎退出）时调用，请求路径没有挂 `req/res.on('close')`；
- `fetch` 没有 `AbortSignal.timeout(...)`，遇到 TCP 挂起时会一直不返回；
- `active` 槽在 `finally` 才清空，`while (Date.now() < deadline)` 也只在 fetch 返回后才推进。

#### 影响

移动网络下请求挂起，或 App 在 31 分钟客户端超时/退页/杀进程时断开后，bridge 仍认为导出在跑；之后每次导出都立刻收到：

```json
{"error":{"code":"deepseek-export/busy","message":"another export is already running"}}
```

用户只能等 30 分钟等待窗口过去或重启引擎。

#### 根因

没有隔离“上游超时”与“客户端断开”两个生命周期，也没有给单次上游请求设上限。（修复见 §2。）

### BUG-03（P2）导出状态机偏离官方 0.3：`FAILED` / biz 2/3 直接失败，官方会重试一次

#### 位置

`runtime/bridge/dsh-go-bridge/lib/account-export.js:80-103`。

#### 现象

- `started.bizCode === 1` 处理为“账号没有聊天记录”；
- download 返回 `bizCode 2`（没有导出任务）直接 `throw upstream("DeepSeek has no export task ...")`；
- download 返回 `bizCode 3`（导出过期）直接 `throw upstream("DeepSeek says the export expired")`；
- 任务 `status === "FAILED"` 直接 `throw upstream("DeepSeek could not write the export")`。

官方 DSH 0.3 的导出实现把 `biz 2/3` 与 `FAILED` 视为可恢复状态：会重新 `request` 一次导出再判定（`Request again`），只重试一次；`start` 的 `exists` 也有对应处理。bridge 这里没有这层状态机。

#### 影响

服务端“已有导出被回收/过期”“任务失败”这类官方能自愈的状态，在 DS Pro 上直接表现为“导出失败”；如果服务端持续返回 `exists`（biz 2）而 download 报 none/expired，用户每次点导出都失败，直到服务器自己把状态过期。

#### 根因

移植官方导出接口时只搬了成功路径，没搬“recover once”的恢复路径。（修复见 §3。）

### BUG-09（P3）`attachSession` 失败时会话已落盘、无 sessionId 返回，重试产生重复会话

#### 位置

`runtime/bridge/dsh-go-bridge/lib/deepseek-import.js:861-878`。

#### 现象

导入顺序是：`sessions.prepare()` → `persistence.create()` → `append()`/`flush()`/`close()` → `workspace.attachSession(sessionId)`。如果最后一步失败（workspace 被删/不可写、attach 校验失败），接口返回：

```json
{"error":{"code":"attach-failed","message":"The session was stored but could not be added to the workspace."}}
```

但不返回已写入的 `sessionId`；客户端 `deepseek_local_import_sheet.dart` 对每对话是 `catch` 后继续、最后计入 `failed`。用户重试整段导入 → 再写一个新 session，第一个成为永远不会被打开的孤儿。

#### 影响

磁盘泄漏 + 同一对话出现多份会话；错误码没有携带恢复所需信息。

#### 根因

“写入成功”和“挂到工作区成功”不是一个原子步骤，失败时也没有把中间结果告诉调用方。（修复见 §4。）

### BUG-05（P2）导入映射写失败被静默吞掉，接口仍 200

#### 位置

`runtime/bridge/dsh-go-bridge/lib/deepseek-import.js:740-747`（`remember` 的 `.catch(...)` 把异常转成已解决的 Promise）、`:880`（`await remember(...)` 后仍返回 200）。

#### 现象

`DSH_HOME/cache/dsh-go-bridge/deepseek-import.json` 写入/rename 失败（磁盘满、目录只读、Android 配额/权限）时，`remember` 的 catch 只记一条 warn；会话本身已经落到 `persistence`，接口返回 200 + `sessionId`。

之后 `GET /dsh-go/v1/deepseek-import/local?ids=...` 读同一个 map 永远查不到该对话，App 行标仍是“未导入”；用户再导一次，就生成重复会话。

#### 影响

成功响应与实际状态不一致（静默 200），是“导入后列表仍显示未导入”的直接原因之一。

#### 根因

“会话已写”与“映射已持久化”两个成功条件被拆开，后者失败被降级成日志。（修复见 §4。）

### BUG-11（P3）导入映射的 conversation id 未校验，`__proto__` 静默丢记录

#### 位置

`runtime/bridge/dsh-go-bridge/lib/deepseek-import.js:732-734`（`cleanId` 只用于 `workspaceId`）、`:742-743`（`sessions[conversationId] = entry`）、`:802`（body 校验只查 `cleanId(body.workspaceId)`）。

#### 现象

导出 JSON 的 `chat_sessions/<id>.json` 里 `id` 没有经过 `cleanId`；`"__proto__"` 作为对象键写入普通对象时不会产生自有属性，`JSON.stringify({__proto__: x})` 后该条消失；`contentId` 也没有长度上限（`cleanId` 允许 ≤256，但这里根本没用上）。

#### 影响

映射静默丢失（与 BUG-05 叠加后更难排查）；恶意/损坏的导出可以撑大缓存文件与内存。不是提权（没有污染 `Object.prototype`）。

#### 根因

只校验了 `workspaceId`，没有对 `conversation.id` 走同一套校验；map 使用了普通对象而不是 `Map`/`Object.create(null)`。（修复见 §4。）

### BUG-10（P3）导入图片按目录预算收集，缺图落成假附件卡

#### 位置

客户端：`packages/dsh_tavern/lib/src/io/deepseek_export.dart:205-223`（按 `chat_sessions/<id>_files/` 全目录收集图片，`bytes + file.size > 32 MiB` 时 `break`）。
bridge：`runtime/bridge/dsh-go-bridge/lib/deepseek-import.js:817-840`（只按 `imagePlan` 的所选分支匹配）、`:389-392` + `:566`（匹配不到图片时生成 `syntheticFileRef`，`attachmentId` 是伪造 sha256，磁盘上没有字节）。

#### 现象

- 客户端按 zip 条目顺序收图，预算耗尽就停；被放弃分支的图可能先占满预算；
- 服务端只接收“当前分支计划内”的图；
- 计划内但未被客户端送到的图，会被转成 `{type:"file", attachment: syntheticFileRef(file)}` 的假附件卡。

#### 影响

导入后的对话里图片丢失；用户点开附件是坏图/坏文件，且没有任何提示；同时 bridge 的 `MAX_IMAGES=200` 会在服务端 `slice` 静默丢弃。

#### 根因

客户端不知道服务端的分支计划，只能按目录猜；服务端对“计划内缺数据”没有告警字段。（修复见 §5。）

### BUG-12（P3）导入请求体上限两端不一致，8 MiB 边界图片被静默丢弃

#### 位置

- bridge：`runtime/bridge/dsh-go-bridge/lib/deepseek-import.js:22`（`MAX_BODY = 64 MiB`）、`:823`（`image.data.length > MAX_IMAGE_BYTES * 4 / 3`）；`MAX_IMAGE_BYTES = 8 MiB`；
- 客户端：`packages/dsh_tavern/lib/src/io/deepseek_export.dart:22`（会话文件 128 MiB）、`:26`（单图 8 MiB）、`:212`（图片总预算 32 MiB）。

#### 现象

会话 JSON（最多 128 MiB）+ 图片 base64（最多 32 MiB → 约 42.7 MB）可能超过 bridge 的 64 MiB `MAX_BODY`，服务端直接 413 `too-large`；客户端没有在发送前检查整包大小。

另外，客户端允许的“恰好 8 MiB”图片经 base64 后长度为 `4*ceil(8MiB/3) = 11184812`，而 bridge 预检阈值 `8MiB*4/3 = 11184810.67`，**合法的 8 MiB 边界图片会在预检被跳过**（后面按解码后字节数的检查本来已经够用）。

#### 影响

大会话/图多的用户会遇到“这个会话就是导不进来”（界面只写失败数，不写原因）；边界图片静默丢失。

#### 根因

两端上限各自维护、没有对齐；bridge 用浮点乘法做 base64 预检。（修复见 §5。）

## B. Flutter App 与资源

### BUG-04（P2）账号导出 ZIP 写到缓存后不删除，也没有下载体积上限

#### 位置

`app/lib/state/deepseek_export.dart:57-58`：

```dart
final directory = await getTemporaryDirectory();
final file = File('${directory.path}/deepseek_data-${DateTime.now().millisecondsSinceEpoch}.zip');
```

调用方 `app/lib/ui/settings/deepseek_import_page.dart:60-77` 拿到路径后直接交给导入流程，用完不删；全仓 grep 没有对 `deepseek_data-*.zip` 的删除调用。

#### 影响

每导出一次留一个带时间戳的新 zip（历史+图片可达数百 MB）；反复使用会占满 App 缓存/存储，大账号可能直接写爆 `/data`，影响引擎与 App。

#### 根因

下载/导入闭环缺“临时文件生命周期”设计；也没有流式写盘时的总字节上限。（修复见 §6。）

### BUG-06（P2）1.3.x 持久化的 `update_mirror=github` 让 1.4.0 最快镜像探测永久短路

#### 位置

- `app/lib/state/update_state.dart:834`：`String? mirror = _prefs?.getString(_mirrorKey);`
- `:869-871`：只有 `mirror == null && asset.url.host == 'github.com'` 才执行 `pickFastestSource()`；
- HEAD（1.3.3 基线）的旧逻辑：`if (endpoint.mirrorId case final mirror?) unawaited(prefs?.setString(_mirrorKey, mirror));`，即**任何**端点（包括 `mirrorId='github'` 的 `api` / `manifest:github`）成功都会存 `github`；
- 1.4.0 只把写入条件收窄成 `when endpoint.isAccelerator`，但没有清除/迁移旧值。

#### 影响

从 1.3.x 升级、且之前成功走过 GitHub 直连的用户，`update_mirror` 已是非空 `github`，1.4.0 的探测分支永不执行。在中国大陆等 github.com 被限速/封锁的网络里，`ApkDownloader` 会先对 github.com 做 `retriesPerUrl=2` 次、每次 15s 的连接尝试，约 30–45 秒停在 0% 后才回退 ghfast/gh-proxy；“自动选最快镜像”对这些老用户实际不生效。

#### 根因

新增“加速镜像探测”时只改了写入侧，没有处理存量数据；`github` 被当成“已选镜像”。（修复见 §7。）

### BUG-07（P2）设置 → 诊断页的导出/复制/AI 诊断入口被移除

#### 位置与证据

`git diff HEAD -- app/lib/ui/settings/diagnostics_page.dart` 删除了 50 行：`DiagnosticsExportCard(...)`（含 `copyReport()`、`publishForAi()`）、`DiagnosticsBundleNote` 及相关 import；当前页只剩 `AutomaticDiagnosticsSection` 与 `SystemImeDiagnosticsSection`（`app/lib/ui/settings/diagnostics_page.dart:108-113`）。

`showDiagnosticsExportSheet()` 现在只在这两处可达：

- `app/lib/ui/engine/...` 的引擎失败卡（`engine_failure_card.dart:267`）；
- 引导页运行时安装失败页（`runtime_setup_page.dart:289`）。

APK 的 `lib/arm64-v8a/libapp.so` 里也确认：`Copy diagnostics`、`Let the AI read diagnostics`、`Diagnostics copied` 都不存在，而 `Export diagnostics bundle`/`Share diagnostics bundle` 仍在（来自故障卡）。对应 l10n key 仍留在 `app/lib/l10n/parts/catalog_{zh,en}.arb`。

#### 影响

App 正常运行时（引擎没失败）用户无法生成/分享/复制脱敏诊断包，也无法触发“让 AI 看诊断”；反馈 issue 时缺关键日志证据。1.4.0 changelog 没有提到这是产品裁剪，疑似合并中的回归。

#### 根因

1.4.0 改诊断页时把整块导出卡片删掉，没有在别处补入口，也没有删掉对应文案和测试。（修复见 §8。若这是有意的产品裁剪，至少要在 changelog/使用说明里写明替代入口。）

### BUG-08（P2）内置用户说明仍是 1.3.0，`guide_sync.py --check` 38 项失败

#### 现象

- APK 的 `assets/flutter_assets/assets/skills/dsh-go-guide/README.md` 第 3 行是 `> dsh-go 1.3.0`；
- `docs/guide/README.md` / `docs/guide/harmony/README.md` / 生成物 `app/assets/skills/dsh-go-guide/README.md` 也都是 1.3.0；
- 运行 `python3 app/tool/guide_sync.py --check` → exit 1，38 行错误，包含 `dshgo://open/remote is not a page link the app opens`、`**Start when DSH Go opens** is not a en UI label`、旧品牌名等。

#### 影响

用户打开内置说明会看到旧版本号、DS Pro 已移除的远程主机/旧品牌页；`docs/release.md` 把 `guide_sync.py --check` 列为打包前置，直接红；如果跳过，就会把旧说明随 APK 发出去。

#### 根因

1.4.0 改了功能和品牌，但没有同步 `docs/guide/`（含 harmony）和重新生成内置 skill。（修复见 §9。）

### BUG-13（P3）镜像探测把 HTTP 200 的 HTML 错误页当作可用源

#### 位置

`app/lib/update/mirror_pick.dart:46`：

```dart
final ok = response.status == HttpStatus.ok || response.status == HttpStatus.partialContent;
```

`_probe` 只判断状态码，不检查 `content-type`/`content-range`。ghfast/gh-proxy 对不可达资源可能返回 200 的 HTML 拦截页。

#### 影响

探测会优先选中错误源；下载器先往 `.part` 写 HTML，SHA-256 校验失败后再回退下一个镜像，多一次失败与延迟。现有测试 `app/test/update/mirror_pick_test.dart` 名称写着 “404 or HTML error page is not a source”，但只构造 404/403，没有 200 HTML 用例。

（修复见 §10。）

### BUG-14（P3，疑似）后台完成自动更新检查时，更新提示丢失

#### 位置

`app/lib/ui/update/update_launch_check.dart:53-69`：`_run()` 在 `! _foreground` 时直接 `return`；`_onResume()` 只再调一次 `_run()`，而 `_run()` 里 `autoCheckIfDue()` 受 4 小时节流。

#### 推理

启动后 6 秒触发检查，用户在这一窗口把 App 切到后台：检查在后台完成并写入 `lastAttempt`，但 `_run()` 因 `!_foreground` 丢弃展示；回到前台时 `_onResume()` 的 `autoCheckIfDue()` 已被节流挡住，不会返回 offer，弹窗不再出现，直到下个检查窗口或用户手动检查。

#### 状态

未写 repro；代码路径成立，但触发窗口窄，列为疑似。（修复见 §11。）

## C. Android 启动链（tawcroot / RuntimeOverlay / 启动画面 / 触感）

说明：`TawcrootLaunch.kt`、`TawcrootLinks.kt`、`GuestFiles.kt`、`DirectLaunch.kt`、`L2sMigration.kt` 在 1.3.3 基线（HEAD）里已存在、本次工作树没有 diff；APK 里 `lib/arm64-v8a/libtawcroot.so` 与 `runtime/out-tawcroot/manifest.json` 的 SHA-256 一致，commonjni 打包路径也正常。以下问题来自 1.4.0 改动的调用侧与新增文件。

### BUG-15（P1）RuntimeOverlay 写启动 patch 文件无异常保护、非原子追加

#### 位置

- `app/android/app/src/main/kotlin/.../runtime/RuntimeOverlay.kt:51-57`：`file.isFile` / `readText()` / `appendText(...)`，无 try/catch；
- `app/android/app/src/main/kotlin/.../runtime/DshProcess.kt:118`：`RuntimeOverlay.ensureChatPreset(rootfs)` 在 `start()` 里、`TawcrootLaunch.prepare` 和进程创建之前，直接暴露异常；
- `RuntimeController.kt:690-723` 的 catch 只走 `publishStartupFailure`，没有针对它的降级。

#### 触发

`etc/dsh-app/dsh-web.patch.yml` 存在但 App 写不进去（被 `chmod`、`ENOSPC`、EIO），或 append 过程中进程被杀/被系统杀掉。

#### 期望 vs 实际

- 期望：加一行聊天预设失败最多少这一个功能，引擎仍能启动；
- 实际：`readText/appendText` 的 `IOException` 冒泡出 `DshProcess.start` → 启动失败卡；安全模式（`start(safe=true)`）也走同一行，救援路径一起坏。
- 追加不是原子写：半写后下一次启动第 55 行 `text.contains("id: preset-chat")` 已经为真，直接跳过修复；残尾让 `dsh web --patch` 解析失败，之后每次启动都失败，只能重置 runtime。

#### 根因

把一个“可选增强”做成了启动硬依赖；文件更新没有用临时文件 + 原子替换。

（修复见 §18。）

### BUG-16（P2）tawcroot 失败被误判：spawn 前就置 `tawc=true`

#### 位置

- `DshProcess.kt:107`：`tawc = tawcReady && selection.direct`（在 RuntimeOverlay、pidFile、pickPort、ProcessBuilder 之前）；
- `RuntimeController.kt:700-710`：catch 里 `if (launched?.tawc == true && ...)` 无条件写 `K_TAWC_FAILED = manifest.runtimeVersion` 并 `restartNow("with compatible launch")`。

#### 影响

tawcroot 被选中后，任何“与 tawcroot 无关”的异常（RuntimeOverlay 写失败、pid 文件删不掉、端口选择失败、`ProcessBuilder.start()` 的 ENOSPC/EACCES）都会被记成“tawcroot launch failed”，并把 tawcroot 在**当前 runtime 内持久禁用**；诊断和用户都会以为是 tawcroot 的锅。

#### 根因

`tawc` 标志在真正 exec 之前就被置位，失败归因没有阶段信息。

（修复见 §19。）

### BUG-17（P2）tawcroot 进入 RUNNING 后崩溃不归因、不回退

#### 位置

- `RuntimeController.kt:1186-1195`：`source.tawc && readyAt == null` 才回退；
- `RuntimeController.kt:1221`：`CrashClassifier.classify(..., source.direct)`，没有 tawc 参数；
- `CrashClassifier.kt:177-184` 的签名里只有 `directEngine`。

#### 影响

tawcroot 成功打印 token、进入 RUNNING 后，引擎因 tawc 的路径/系统调用语义差异崩溃时，会被当成普通 plugin/引擎崩溃：计 strike、可能自动进安全模式；`tawcRecoveryAvailable` 也永远覆盖不到这类失败。tawcroot 兼容性差的设备会反复崩溃，用户和自动恢复都不知道根因。

（修复见 §20。）

### BUG-18（P2）tawcroot 首次启动沿用 PRoot 的 180s 无 token 预算

#### 位置

`DshProcess.kt:587`（`TOKEN_TIMEOUT_MS = 180_000L`）、`:278-287`（`startupSignal.await`）；tawcroot 失败标记只在 `RuntimeController.onExit`（`:1186`）写。

#### 影响

API ≥29、`libtawcroot.so` 存在（默认开启 tawcroot）但不兼容的设备，tawcroot 挂住且无输出时要等满 180s 才回退 proot，再叠一次 PRoot 启动时间；用户在首次升级后的冷启动可能等 5 分钟以上，以为卡死强杀。强杀时 `K_TAWC_FAILED` 还没写，下次再来一遍。

（修复见 §21。）

### BUG-19（P3）LaunchScreen 冷启动判定等待从 400ms 砍到 80ms

#### 证据

- HEAD 的 `LaunchScreen.kt`：`START_WAIT_MS = 400L`，轮询 `RuntimeController.get(activity).phase`；
- 当前工作树 `LaunchScreen.kt:298-300`：`LaunchStart.awaitDecision(80L)` + `RuntimeController.peekPhase()?.wire`；
- `LaunchStart.kt:59-62` 的决定依赖后台线程 `DevicePerformance.read` + 主线程 post，`decisionLatch` 在 `finally` 才 countDown。

#### 影响

慢设备/低内存设备上，80ms 内后台探测可能还没完成，`decided` 为 null 且 `phaseNow` 为 null → `LaunchEngine.cold(...)` 判成非冷启动，启动画面提前交接，露出加载态/闪一下。不影响功能，属于 1.4.0 观感回归。

（修复见 §22。）

### BUG-20（P3）FeelPlugin 生命周期收尾不全

#### 位置

- `FeelPlugin.kt:75-83`：`onDetachedFromEngine` 只 `pool.release()` + 清 `sounds/ready/playing/wanted`，没有 `vibrator?.cancel()`/`vibrator = null`；
- `FeelPlugin.kt` 的 `load` 失败分支直接 return，`sounds[name]` 保留坏 id；`play` 在 `id !in ready` 时把 (name, now) 塞进 `wanted`，该音效本进程内永远不响。

#### 影响

极短场景（启动/停止触感是 >2s 的 swell 时 engine detach）震动可能越过 UI 生命周期；音效偶发静默且无错误提示。严重度低，但应在 1.4.0 补原生层这一版一并清理。

#### 疑似（未列为正式项）

- `TawcrootLinks.recoverNewNames` 读取不足 32 字节的 `intent` 时可能抛 `EOFException`，`DshProcess.untangleTawcroot()` 没有修复/降级分支 → 每次 PRoot 启动失败、只能重置 runtime（取决于 tawc 写 intent 是否原子，未验证）；
- `LaunchThemeSync.syncAsync` 用 `apply()` 提交 `KEY_APPLIED`，启动后立刻被杀可能导致下次 splash 仍用旧主题（P3，未验证）。

## D. 验证缺口与工作区

### GAP-01（P3）完整 `flutter analyze` 有 205 个错误，CI 门禁为红（基线遗留）

#### 证据

- `cd app && flutter analyze --no-pub` → **205 issues found**，全部是 `test/` 下的 `uri_does_not_exist` / `undefined_getter` / `undefined_named_parameter`，指向删除已久的 API（`package:dsh_app/ui/companion/companion_page.dart`、`ui/settings/usage_stats_section.dart`、`ui/shell/usage_upgrade_notice.dart`、旧 launch API、`SettingsPageId.remote` 等）；
- `flutter analyze lib` 0 issues；说明 `lib/` 本身可以过分析；
- `git cat-file -e HEAD:app/lib/ui/companion/companion_page.dart` → 不存在；这些测试引用在 1.3.3 基线（HEAD）时就已经断了，属基线遗留，不是 1.4.0 新增；
- `.github/workflows/ci.yml:138` 的 `flutter analyze --no-pub` 会包含 `test/`，所以 CI 目前不可能绿；`.github/workflows/ci.yml:243` 的 `flutter test` 也会在编译这些文件时失败。

#### 影响

发布前唯一自动化的回归门禁失效；本次能够发现的问题全部依赖人工审查。不直接改变 APK 行为，但会让“1.4.0 测试通过”的说法不可验证（changelog 只写了 `analyze lib` 和少量定向测试）。

（修复见 §12。）

### GAP-02（P3）工作区遗留旧包名 debug APK

`app/build/app/outputs/flutter-apk/app-arm64-debug.apk`（2026-12-12 03:21）仍是：

```text
package: name='io.github.ccch1mneyyy.dsh_app' versionCode='10400000' versionName='1.4.0'
```

而 `tooling/dev-run.sh` 的 `PKG` 已改成 `com.dspro.app`。直接拿它做启动/安装验证时，脚本会找不到包；也会让“当前包名”相关结论混乱。它不是发布 APK。（修复见 §12。）

## E. 发布/构建链路（APK 之外，但会直接阻塞 1.4.0 发布）

### REL-01（P0）`publish-release.sh` 把 GitHub Release 建到上游仓库

#### 位置

- `services/share-worker/scripts/publish-release.sh:110`：`REPO=ccch1mneyyy/dsh-go`
- `:450`：`gh release create "$TAG" ... --repo "$REPO" --title "DSH Go $VERSION" ...`
- `:293`：写入 `github/update.json` 的 `page` 也使用该仓库

而 App 实际检查的仓库是 `app/lib/update/update_config.dart:23` 的 `jeremy-lee-real/ds-pro`；`tooling/release_assets.py:43` 已改成 `jeremy-lee-real/ds-pro`、`PRODUCT = "DS-Pro"`。

#### 影响

按 `docs/release.md:96-103` 的标准流程执行时：

- 没有上游写权限的机器会直接失败；
- 有权限时会把 DS Pro 1.4.0 资产发到上游，而 App 只查 `jeremy-lee-real/ds-pro`，用户永远看不到 1.4.0；
- `update.json.page` 也指向上游，和 App 的更新源不一致。

（修复见 §13。）

### REL-02（P0）`release_assets.py` 默认增量流程在唯一已发布版上必失败

#### 证据

- `tooling/release_assets.py:226-231`：`--delta-from` 默认 **3**；
- `:160-177` `published_apk()`：必须下载旧版 APK 和 `SHA256SUMS`，`listed(sums, name) != sha256(apk)` 就 `raise ReleaseError`；
- GitHub API `jeremy-lee-real/ds-pro/releases` 显示 `v1.3.0` 只有 **`DS-Pro-1.3.0-arm64.apk`** 一个 asset，没有 `SHA256SUMS`；
- `docs/release.md:96` 的标准命令是 `python3 tooling/release_assets.py --notes notes.md`（不带 `--delta-from 0`）。

#### 影响

按文档标准命令执行会在 `published_apk()` 抛 `ReleaseError` 退出，`update.json`/`SHA256SUMS` 不会写出，1.4.0 无法按流程发布。只有知道要加 `--delta-from 0` 的人能绕过。

（修复见 §13。）

### REL-03（P1）`build-apk.sh --debug` / `dev-run.sh` 被新增版本检查卡死

#### 位置

- `tooling/build-apk.sh:239-240`：`python3 -I tooling/check_app_version.py "$apk" "$name+$code" || die ...` 在 loop 里无条件执行（不在 `mode == release` 分支内）；
- `tooling/check_app_version.py:22-25`：要求 APK 含 `lib/*/libapp.so`；
- debug APK 只有 `assets/flutter_assets/kernel_blob.bin`，没有 `libapp.so` → 返回 1；
- `tooling/dev-run.sh:112` 内部走 `build-apk.sh --debug`。

#### 影响

`build-apk.sh --debug -f arm64` 与 `dev-run.sh` 每次都在版本检查处 `die`，调试包/热重载流程不可用。测试夹具伪造了 debug 的 `libapp.so`（`tooling/test_build_apk_runtime.py:64-66`），所以现有测试发现不了。

（修复见 §14。）

### REL-04（P1）`--beta` 内测通道是死配置

#### 位置

- `app/lib/update/update_config.dart:42` `updateMirrorOrigin = ''`、`:50` `updateDownloadOrigin = ''`；`UpdateChannel.tryCreate()` 因空 origin 返回 null；
- `tooling/build-apk.sh:199-203` 只把令牌写成 `DSH_BETA_CHANNEL_TOKEN` JSON，没有传 `DSH_BETA_CHANNEL_ORIGIN`；
- `docs/release.md:102-105` 仍把 `--beta` 和 `beta/update.json` 作为可用流程。

#### 影响

带 `--beta` 的包永远走不到内测通道；发布脚本上传的 `beta/update.json` 对这些包无效。文档会让发布人员误以为内测可更新。若 DS Pro 不再使用 beta，应删除对应文档/选项，避免误导。

（修复见 §14。）

### REL-05（P2）公开下载页的 GitHub 线路仍指向 `ccch1mneyyy/dsh-go`

`services/share-worker/src/routes.ts:28` `GITHUB_REPO = 'ccch1mneyyy/dsh-go'`，`routes.ts:58-60` 的 `githubUrl()` 直接使用它。公开下载页选择“GitHub 线路”会 404；统计也会记到上游仓库。`services/share-worker/scripts/github-downloads.sh:15` 同样是旧仓库。

（修复见 §15。）

### REL-06（P2）iOS IPA 漏传，旧 IPA 可能被当 1.4.0 上传

- `services/share-worker/scripts/publish-release.sh:439-441` 的 GitHub 上传列表只来自 `SHA256SUMS` 和 `$TMP/github/update.json`，不包含 IPA；
- `tooling/release_assets.py:328` 用 `{args.out}/*` 生成 `gh release create dist/*` 命令；当前 `dist/` 里只有旧的 `DS-Pro-1.3.2-ios-unsigned.ipa`（138,184,866 bytes）。

（修复见 §15。）

### REL-07（P3）增量补丁设计文档仍写 `dsh-go-*`

`docs/design/delta-update.md:41` 的示例文件名是 `dsh-go-<新版本>-from-<旧版本>-arm64.dshdelta`，而 `tooling/release_assets.py:205` 实际生成 `DS-Pro-...`。容易拿错名字检查上传结果。

## 上一版清单核对（APK-001 ~ APK-012）

| 上版问题 | 当前 APK 核对结果 | 证据 |
|---|---|---|
| APK-001 bridge 缺 27 个文件 | **已修复**：APK rootfs 内 bridge 与源码 65/65 个文件 SHA-256 全同（排除 `node_modules`），含 `lib/usage.js`、`lib/companion/task-service.js`、`lib/vendor/receipt-sheet/*`、`lib/account-export.js`、`lib/deepseek-import.js`；Node 实际 import 输出 `loaded dsh-go-bridge` | 从 APK 解出 rootfs 后逐个 sha256；`node --input-type=module -e "import('./lib/index.js')..."` |
| APK-002 versionCode 落在 2027 | **已修复**：`12131651` → `2026-12-13 16:51 UTC+8` | `aapt2 dump badging` + `python3 tooling/build_number.py --decode 12131651` |
| APK-003 runtime 缺 75 个 pinned 补丁 | **已修复**：APK manifest `dshPatches=229`，与 `runtime/patches/pins.json targetSets.android`（229）完全一致；`runtimeVersion=r15-dsh0.2.2-rc.1-node24.22.1-ubuntu24.04.5-04d2b996cb36-dspro1` | APK `assets/runtime/manifest.json` + pins.json |
| APK-004 `SelfUpdatePolicy.PACKAGE` 旧包名 | **已修复**：`val PACKAGE = BuildConfig.APPLICATION_ID`（`SelfUpdatePolicy.kt:31`） | 源码 |
| APK-005 `PrivilegedProtocol.APP_PACKAGE` 旧包名 | **已修复**：`val APP_PACKAGE = BuildConfig.APPLICATION_ID`（`PrivilegedProtocol.kt:138`） | 源码 |
| APK-006 `SafetyRules.OWN_PACKAGE` 旧包名 | **已修复**：`val OWN_PACKAGE = BuildConfig.APPLICATION_ID`（`SafetyGate.kt:118`） | 源码 |
| APK-007 `SystemImeEvidence.APP_PACKAGE` 旧包名 | **已修复**：`val APP_PACKAGE = BuildConfig.APPLICATION_ID`（`SystemImeEvidence.kt:20`） | 源码 |
| APK-008 `ProbeActivityContract.PACKAGE` 旧包名 | **已修复**：`PACKAGE = BuildConfig.APPLICATION_ID`，`ACTIVITY` 保持旧 namespace class 名（`BackgroundProbeActivity.kt:144-146`） | 源码 |
| APK-009 `AppInfo.version` 未注入 | **已修复**：`libapp.so` 含 `1.4.0+12131651`（`check_app_version.py` 也通过） | APK 字节扫描 + `check_app_version.py` |
| APK-010 发布脚本指向上游/旧文件名 | **部分修复**：`tooling/release_assets.py:43-47` 已改为 `jeremy-lee-real/ds-pro` / `DS-Pro` / `dsh-go` legacy；但 `publish-release.sh` 仍是旧仓库（REL-01），`release_assets` 默认 delta 也失败（REL-02） | 源码 + GitHub API |
| APK-011 发布文档/README 版本信息过期 | **部分修复**：README 徽章已 `v1.4.0`、`docs/release.md` 仓库已 `jeremy-lee-real/ds-pro`；但 `docs/guide` 仍 1.3.0（BUG-08）、发布脚本仍旧名 | 文件实读 |
| APK-012 工作区遗留 debug APK 旧包名 | **未修复**：`app-arm64-debug.apk` 仍是 `io.github.ccch1mneyyy.dsh_app` / `10400000` | `aapt2 dump badging` |

## 已确认不是问题、不要误改

| 项 | 原因 |
|---|---|
| Kotlin namespace 仍为 `io.github.ccch1mneyyy.dsh_app`，Manifest 里大量 `io.github...` 类名/action | namespace/class 名合法；包身份比较已全部改用 `BuildConfig.APPLICATION_ID`，不要全局替换 |
| `targetSdk=28` | 仓库有意为旧安装器/PRoot 兼容保留 |
| `extractNativeLibs=true`、native `.so` 压缩存放 | legacy packaging 的正常形态；签名/安装检查均通过 |
| APK 内 `assets/runtime/rootfs-arm64-v8a.tar.xz` 约 158 MB（未压缩存储） | 运行时镜像本来就大，与 manifest 的 `rootfsBytes=157,804,140` 一致 |
| v1/v2/v3 签名、证书 `CN=DS Pro` | 校验全部 `true`，不是 debug 签名 |
| APK 的 `dshPatches` 为 229 项 | 与 `pins.json` 完全一致，不是裁剪版 |
| `usr/local/bin/node` 等“缺失” | 它们是 rootfs 里的符号链接（`-> ../../../opt/node/bin/node` 等），解包脚本只统计普通文件；不要当缺失修 |
| Flutter `AssetManifest.bin`/`FontManifest.json` 引用的资源 | 269 个资产路径、17 个字体都在 APK 内；`progressive_blur.frag` 也在 |
| 内置 runtime bridge 的 `package.json files` 与 import 图 | 当前一致，`bridge-package` 测试通过；不是上一版的缺文件状态 |

## 检查记录

| 检查 | 结果 |
|---|---|
| `aapt2 dump badging dist/DS-Pro-1.4.0-arm64.apk` | `com.dspro.app`, `versionCode=12131651`, `versionName=1.4.0`, minSdk 26, targetSdk 28 |
| `apksigner verify -v --min-sdk-version 21 --print-certs` | v1/v2/v3 全 `true`，证书 `CN=DS Pro`，RSA 4096 |
| `zipalign -c -v 4` | `Verification successful` |
| `ZipFile.testzip()` | `None`（760 个 entry 完整） |
| APK SHA-256 | `f52e978e02304c03beec6d276d2cbfab896c9fbbab24c18c7062a157dff12cba` |
| APK `assets/runtime/manifest.json` | `dshPatches=229`；`rootfsSha256` 与实际 rootfs 一致；`rootfsBytes=157,804,140` 一致 |
| `runtime/patches/pins.json` `targetSets.android` | 229（与 APK 一致） |
| APK rootfs 内 bridge 文件 | 255 个（含 `node_modules/pdfjs-dist`）；运行文件与源码 65/65 SHA 相同 |
| 从 APK 解出的 bridge 做 Node import | `loaded dsh-go-bridge`（exit 0） |
| `libapp.so` 版本字符串 | 含 `1.4.0+12131651` |
| `cd app && flutter analyze --no-pub` | 205 个 error，全在 `test/`；`flutter analyze lib` 0 issue |
| `python3 app/tool/l10n_merge.py --check` | 通过：`82 parts, 9228 keys` |
| `python3 app/tool/guide_sync.py --check` | **exit 1，38 行错误**（版本行、旧品牌、已移除页面链接） |
| `node .tmp/apk-check-20261213/repro_import_route.mjs` | 复现 `ERR_HTTP_HEADERS_SENT`（BUG-01） |
| `adb devices` | 空，未做真机安装/启动/交互 |
| `git status --porcelain` | 检查期间保持 249 行，未修改任何已有文件 |