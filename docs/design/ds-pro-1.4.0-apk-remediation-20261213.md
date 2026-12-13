# DS Pro 1.4.0 APK 修复方向（2026-12-13 构建）

- 日期：2026-12-13
- 对象：`dist/DS-Pro-1.4.0-arm64.apk`（SHA-256 `f52e978e…`，`versionCode=12131651`）
- 对应问题清单：[ds-pro-1.4.0-apk-issues-20261213.md](../testing/ds-pro-1.4.0-apk-issues-20261213.md)
- 约束：本文只给修复方向与验收标准；在拿到用户明确授权前不要改已有文件。

## 结论

修复顺序建议：

1. **先修 BUG-01（P1）**：一个函数返回值导致每条导入请求都触发 `ERR_HTTP_HEADERS_SENT`，改动最小、收益最大。
2. **发布前必须修 REL-01 / REL-02（P0）**：否则按文档发布会发错仓库或直接产不出 `update.json`。
3. **启动链优先修 BUG-15（P1）**：RuntimeOverlay 的写文件失败会让普通启动和安全模式一起失效，且半写后每次启动都失败；这是最大的一颗隐性炸弹。
4. **APK 内 P2 依次修**：BUG-02/03（导出卡死/不自愈）、BUG-04（临时包泄漏）、BUG-05（映射静默失败）、BUG-06（老用户镜像探测失效）、BUG-07（诊断入口）、BUG-08（内置说明旧版本）、BUG-16/17/18（tawcroot 归因与首次启动等待）。
5. P3 与验证缺口（BUG-09/10/11/12/13/14/19/20、GAP-01/02、REL-03~07）按下面章节处理。
6. 任何修复完成后重新 `runtime/build-runtime.sh arm64-v8a` + `tooling/build-apk.sh --build-name 1.4.0`，不要手工替换 APK/rootfs 里的单个文件；再用本文末尾的验收命令跑一遍。

---

## 1. BUG-01：让 `deepseek-import` 命中后返回 `true`

### 根因

`send()` 约定是“写响应，无返回值”，而新路由把 `return send(...)` 当布尔结果用。

### 最小修复（二选一）

**推荐 A（一处改动，覆盖所有出口）**：让 bridge 共享的 `send()` 返回 `true`：

```js
// runtime/bridge/dsh-go-bridge/lib/index.js:159
function send(res, status, body) {
  ...
  res.end(text);
  return true;   // 命中并已写响应
}
```

这样 `deepseek-import.js` 所有 `return send(...)` 自动变成 `true`，`index.js:441` 的 `if (await deepSeekImport.handle(...)) return;` 会正确截断。该返回值对 `index.js` 里其它 `return send(...)` 无副作用（它们本来就在最终分支）。

**备选 B（更显式，但 14 处改动）**：把 `deepseek-import.js` 的每处 `return send(...)` 改成 `send(...); return true;`。

### 测试（必须补，避免同类回归）

新增 `runtime/tests/deepseek-import-route.test.mjs`，仿照 `runtime/tests/session-deletion-route.test.mjs:102` 的写法，用真实 `http.createServer` 测：

- `GET /dsh-go/v1/deepseek-import/local?ids=` → 只写一次响应、`handle(...) === true`；
- 非 `POST` → 405 且只写一次；
- 非法 body / 413 / 503 各一次；
- 捕获 server 端 uncaught rejection，断言为空。

已有 `runtime/tests/deepseek-import.test.mjs:262` 的 `assert.notEqual(await handle(...), false)` 必须改成 `assert.equal(await handle(...), true)`，否则 `undefined` 仍会漏过。

### 验收

- `.tmp/apk-check-20261213/repro_import_route.mjs` 不再打印 `ERR_HTTP_HEADERS_SENT`；
- `node --test runtime/tests/deepseek-import-route.test.mjs runtime/tests/deepseek-import.test.mjs` 全绿；
- 重新打包后从 APK rootfs 解出 bridge 再跑一次同测试。

---

## 2. BUG-02：给账号导出的上游请求加超时，并跟随客户端断开取消

### 根因

`waitForExport()` 的 `fetch` 只有 `controller.signal`，而该 controller 只在 bridge dispose 时 abort；没有单请求超时，也没有监听 `req/res` 的 close。

### 修复

在 `runtime/bridge/dsh-go-bridge/lib/account-export.js`：

```js
const REQUEST_TIMEOUT = 30_000;   // 单次上游请求

// handle() 里，进入导出前：
const controller = new AbortController();
res.on("close", () => {
  if (!res.writableFinished) controller.abort();
});

// waitForExport 内每个 fetch：
const signal = AbortSignal.any([controller.signal, AbortSignal.timeout(REQUEST_TIMEOUT)]);
await fetch(`${HARNESS_ORIGIN}${EXPORT_PATH}`, { method: "GET", headers, signal, redirect: "error" });
// download 同理
```

`AbortSignal.any` / `AbortSignal.timeout` 在 APK 的 Node 24.22.1 上可用。`finally` 里保持 `active = undefined`；`dispose()` 继续 abort 整个 controller。

### 测试

- 注入 `fetch` 永不 resolve：第一请求在 30s 内返回 504/499，第二请求不再 409；
- 客户端在请求中途断开：`res.on('close')` 触发 abort，`active` 清空；
- 正常导出：仍返回 200 + URL。

---

## 3. BUG-03：补上官方导出状态机的“再请求一次”

### 根因

移植时只补了成功路径，没搬官方 0.3 的 `next()` 恢复逻辑。

### 修复

在 `waitForExport()` 中把“开始/复用导出”抽成一个函数，遇到可恢复状态时只重试一次：

```js
let retried = false;
async function requestExport() {
  const started = await readAnswer(await fetch(exportUrl, opts));
  if (started.bizCode === 1) throw noChatAccount();
  // 0 = created, 2 = exists：继续轮询 download
}

// download 轮询里：
if (reply.bizCode === 2 || reply.bizCode === 3) {
  if (!retried) { retried = true; await requestExport(); continue; }
  throw upstream(...);
}
if (task.status === "FAILED") {
  if (!retried) { retried = true; await requestExport(); continue; }
  throw upstream(...);
}
// 未知 bizCode（非 0/1/2/3）视为协议错误，不静默忽略
```

与官方 0.3 `@deepseek-ai/dsh-deepseek-chat-import/src/account-export.ts` 的 `EXPORT_OUTCOMES`/`DOWNLOAD_OUTCOMES` 逐项对齐；重试只有一次，避免无限循环。

### 测试

用注入 `fetch` 的假服务端覆盖：biz 2 → 重新 request 后成功；biz 3 → 成功；`FAILED` → 成功；第二次仍可恢复 → 502。

---

## 4. BUG-05 / BUG-09 / BUG-11：导入映射与会话落盘的一致性

### BUG-05：写映射失败不能静默 200

二选一（建议 A，保持错误可执行）：

- **A**：`remember()` 返回 `writeChain`，`handle()` 里：

```js
try {
  await remember(file.id, { sessionId, workspaceId: body.workspaceId, title });
} catch (error) {
  return send(res, 500, {
    error: { code: "map-failed", message: "The session was written but the import record could not be saved." },
    sessionId,   // 让 App 至少能提示/定位
  });
}
```

- **B**：仍返回 200，但 body 带 `"recorded": false`，App 界面明确提示“已导入但记录失败，请重启引擎后重试列表”。

无论哪种，`remember` 的 `.catch` 不能再把错误变成 resolved Promise。

### BUG-09：attach 失败返回已写入的 sessionId

`attachSession` 失败的 500 响应体增加 `sessionId`；客户端在 `DeepSeekLocalImportException` 里保留它，重试时先尝试 `workspace.attachSession(sessionId)`，而不是整段重新导入。若要更彻底，先 `attachSession`，失败则不写 200 并保留可重试的 `sessionId`（会话写入本身无法回滚时，至少不让调用方丢句柄）。

### BUG-11：conversation id 也过 `cleanId`，map 用无原型对象

```js
// parseSessionFile 后 / 使用前
if (!cleanId(file.id)) throw Object.assign(new Error("invalid conversation id"), { status: 400, code: "invalid-conversation" });

// readMap / writeMap 内
const sessions = Object.create(null);
```

`cleanId` 已限制 256 字符并禁控制字符；对 thumbnail / title 的读取保持现状即可。

### 测试

- 只读目录 / 满盘（可用 tmpfs 或 mock `writeFileSync`）：`POST` 返回 500 `map-failed` 且带 `sessionId`；
- `__proto__` 导出：返回 400，不写坏 map；
- attach 失败：响应含 `sessionId`；重试 attach 不新增 session。

---

## 5. BUG-10 / BUG-12：图片分支与请求体上限

### BUG-10：只送“计划内”的图，缺图显式告警

- **客户端**（`packages/dsh_tavern/lib/src/io/deepseek_export.dart:205-223`）：先从会话 JSON 的 `current_message_id` 沿 `parent_id` 回溯当前分支，收集该分支 `FILE.export_path` 引用的图片路径；按这些路径读图（预算仍 32 MiB），不再按整个目录顺序 `break`。这样与服务端 `imagePlan()`（`deepseek-import.js:672`）一致。
- **服务端**：在响应里返回 `imagesDropped`（计划内但无数据）与 `imagesOversize`（超 8 MiB/200 张）；App 导入结果提示“本对话 N 张图片未导入”。
- 如果暂时不改客户端，至少让服务端别再生成假附件卡：`attachments.push` 时若 `image === undefined`，给一个明确的占位卡片类型/文本（例如 `{type:"file", attachment:null, missing:true}`），避免用户点开坏附件。

### BUG-12：统一上限并修浮点边界

- bridge 预检改成精确边界，或直接删掉预检只用解码后字节数：

```js
// 原：if (image.data.length > MAX_IMAGE_BYTES * 4 / 3) continue;
if (image.data.length > Math.ceil(MAX_IMAGE_BYTES / 3) * 4) continue;
```

- 客户端在 POST 前算 `conversationUtf8Bytes + base64ImageBytes`，超过 bridge `MAX_BODY - 4 MiB`（留 JSON 包装余量）就本地拒绝并提示“会话过大/图片过多”，不要发出去等 413；
- 或把 bridge `MAX_BODY` 提升到 192 MiB 并同步内存评估（低端机不建议；优先客户端预检）。

### 测试

- 恰好 8 MiB 的 PNG：bridge 不再静默跳过；
- 128 MiB 会话 + 32 MiB 图片：客户端提示清晰，不发出请求；
- 分支外图片：不再出现在 `imagesDropped` 之外。

---

## 6. BUG-04：导出 ZIP 的临时文件生命周期与体积上限

### 修复

`app/lib/state/deepseek_export.dart` 的导出函数返回路径后，调用方必须在导入结束后删除：

```dart
String? exported;
try {
  exported = await exportDeepSeekAccountArchive(...);
  await _takeLocal(exported);
} finally {
  if (exported != null) {
    try { await File(exported).delete(); } catch (_) {}
  }
}
```

并在 `exportDeepSeekAccountArchive()` 下载循环里加总字节上限：

```dart
const maxDownloadBytes = 2 * 1024 * 1024 * 1024; // 或按产品决定
if (received + chunk.length > maxDownloadBytes) {
  throw const DeepSeekExportException('download/too-large', 'The export is larger than supported');
}
```

超限时关闭 sink、删除文件再抛错。`takeInDeepSeekExport`（酒馆路径）同样在 finally 删除。

### 测试

- 连续导出 3 次后缓存目录无 `deepseek_data-*.zip`；
- 模拟超过上限的响应流 → 403/异常，文件不残留。

---

## 7. BUG-06：把旧 `update_mirror=github` 视为“没有加速镜像”

### 修复

`app/lib/state/update_state.dart:834` 读取处做迁移：

```dart
final stored = _prefs?.getString(_mirrorKey);
String? mirror = stored == UpdateMirror.github.id ? null : stored;
```

也可以在选择成功时顺手清除旧值：

```dart
if (endpoint.isAccelerator && endpoint.mirrorId case final id?) {
  unawaited(_prefs?.setString(_mirrorKey, id));
} else if (endpoint.mirrorId == UpdateMirror.github.id) {
  unawaited(_prefs?.remove(_mirrorKey));
}
```

### 测试

`app/test/update/update_state_test.dart` 增加：

- 预置 `update_mirror=github` → `startDownload()` 会调用 `pickFastestSource`；
- 预置 `update_mirror=ghfast` → 不探测，直接优先 ghfast；
- `update_mirror` 不存在 → 正常探测。

---

## 8. BUG-07：恢复诊断页导出入口

### 修复

把 `git diff HEAD -- app/lib/ui/settings/diagnostics_page.dart` 里删除的块恢复（`DiagnosticsExportCard` + `copyReport` + `publishForAi` + `DiagnosticsBundleNote`），或至少加一个明确入口：

- 引擎正常时也能生成诊断包（故障卡路径不应是唯一入口）；
- `copyReport` 继续做 `redactJson()`，不要把未脱敏内容复制出去；
- 如果这是有意的产品裁剪，则必须在 `docs/changelog.md` 1.4.0 里写明替代入口，并删掉 `catalog_*.arb` 里无引用的 key（当前 key 还在，说明更像漏接）。

### 测试

Widget 测试：打开诊断页 → 存在“导出诊断包”“复制诊断”“让 AI 看诊断”三行；点击复制后剪贴板 JSON 可解析且不含 API key。

---

## 9. BUG-08：同步内置用户说明到 1.4.0

### 修复

1. `docs/guide/README.md`、`docs/guide/harmony/README.md` 的 `> dsh-go <version>` 改为 `> 1.4.0`（或产品要求的 DS Pro 版本行）；
2. 把 `dshgo://open/remote`、`usage-stats` 等 DS Pro 已移除页面/旧品牌（“DSH Go”“回到 DSH Go”）替换成 1.4.0 实际存在的页面与 DS Pro 文案；
3. 运行：

```bash
python3 app/tool/guide_sync.py            # 生成 app/assets/skills/dsh-go-guide/
python3 app/tool/guide_sync.py --check    # 必须 0 行错误
```

4. 把 `guide_sync.py --check` 加进 `tooling/build-apk.sh` release 前置（与 `l10n_merge.py --check` 同级），失败即 `die`。

### 验收

- `guide_sync.py --check` exit 0；
- APK 的 `assets/flutter_assets/assets/skills/dsh-go-guide/README.md` 不再是 `1.3.0`；
- 内置说明里不再出现远程主机/旧品牌链接。

---

## 10. BUG-13：镜像探测要区分“真 APK 源”和“200 HTML”

### 修复

`app/lib/update/mirror_pick.dart:46` 改为：

```dart
final contentType = response.headers['content-type']?.toLowerCase() ?? '';
final range = response.headers['content-range'];
final ok = response.status == HttpStatus.partialContent ||
    (response.status == HttpStatus.ok && !contentType.contains('text/html'));
```

更严的做法：要求 `content-range` 为 `bytes 0-0/...`，或对字节做一次 `PK\x03\x04` 魔数检查（APK 是 zip）。至少把 200 HTML 排除。

### 测试

`mirror_pick_test.dart` 补一条只返回 200 `text/html` 的假源，断言它不被选中。

---

## 11. BUG-14（疑似）：回前台时补展示已发现的更新

### 修复

`update_launch_check.dart` 的 `_onResume()` 不依赖 `autoCheckIfDue()` 的节流结果：

```dart
Future<void> _onResume() async {
  final launchPending = _timer.isActive;
  await ref.read(appUpdateProvider.notifier).onAppResumed();
  if (!launchPending) await _run();
  final state = ref.read(appUpdateProvider);
  if (mounted && _foreground && state.hasUpdate && !state.isSkipped) {
    await _showOffer();   // 不检查节流
  }
}
```

或者在 `autoCheckIfDue()` 返回 false 时暴露“上次已发现但未展示”的标记。补一个 widget 测试：后台完成检查 → 回前台 → 只弹一次。

---

## 12. GAP-01 / GAP-02：测试门禁与工作区产物

### GAP-01

这是 1.3.3 基线遗留（`HEAD` 里被引用的 companion/usage 文件就不存在），但 1.4.0 发布前应至少二选一：

- **清理**：删除/重写引用已移除功能的测试文件（`test/companion/*`、`test/usage/*`、旧 launch/onboarding/settings 测试），让 `flutter analyze` 全量恢复 0 error；或
- **缩小门禁**：CI 把 `flutter analyze` 改为只分析 `lib` + 仍可编译的测试目录，并在 `CONTRIBUTING` 里写明“移除功能时同步删测试”，避免继续积累。

无论哪种，都要让 `.github/workflows/ci.yml:138` 和 `:243` 的检查真实可跑；否则 1.4.0 的“测试通过”无法验证。

### GAP-02

- 删除/重建 `app/build/app/outputs/flutter-apk/app-arm64-debug.apk`，或让 `dev-run.sh` 每次先构建再安装；
- 发布验收时以本次构建的包名 `com.dspro.app` 为准。

---

## 13. REL-01 / REL-02：发布脚本对齐 DS Pro 仓库并兼容无 SHA256SUMS 的旧版

### REL-01

`services/share-worker/scripts/publish-release.sh`：

```bash
# L110
REPO=jeremy-lee-real/ds-pro
PRODUCT="DS Pro"

# L293 生成 update.json 的 page 也用同一 REPO
# L450
run_gh release create "$TAG" ... --repo "$REPO" --title "$PRODUCT $VERSION" ...
```

把仓库/产品名抽成常量（与 `tooling/release_assets.py:43-47` 的 `REPO`/`PRODUCT` 一致），并在脚本启动时打印 `repo=<...> title=<...>` 便于核对。

### REL-02

`tooling/release_assets.py` 的 `published_apk()`：

- 优先用 GitHub Release asset 的 `digest`（`gh api repos/<REPO>/releases/tags/<tag>`）校验旧 APK，不强制依赖 `SHA256SUMS`；
- 旧版本确实没有 `SHA256SUMS` 时 **跳过该版本的增量补丁并在 stderr 明确警告**，不要 `raise` 掉整个 `update.json` 生成；
- 文档把“首次发版/旧版没有校验和”时的标准命令写成 `--delta-from 0`，或在新版本发布时保证上传 `SHA256SUMS`。

### 验收

```bash
bash -n services/share-worker/scripts/publish-release.sh
grep -n "REPO=" services/share-worker/scripts/publish-release.sh   # 必须 jeremy-lee-real/ds-pro
python3 tooling/release_assets.py --notes notes.md --delta-from 0  # 在 dist/ 生成 update.json + SHA256SUMS
```

---

## 14. REL-03 / REL-04：debug 构建检查与 beta 通道

### REL-03

`tooling/build-apk.sh:239-240` 的 `check_app_version.py` 只在 release 模式执行：

```bash
if [[ $mode == release ]]; then
  python3 -I "$ROOT/tooling/check_app_version.py" "$apk" "$name+$code" || die ...
fi
```

debug/profile 若要检查，就改查 `assets/flutter_assets/kernel_blob.bin` 里的 `DSH_APP_VERSION`，而不是要求 `libapp.so`。

### REL-04

二选一：

- **保留内测**：`build-apk.sh --beta` 同时传 `--dart-define=DSH_BETA_CHANNEL_ORIGIN=<beta origin>`，并让 `UpdateChannel.tryCreate()` 能用该地址；在 `mirror_config_test.dart` 补断言；
- **移除内测**：删掉 `--beta` 选项与 `docs/release.md` 的“内测通道”章节/`beta/update.json` 承诺，避免发布人员按死配置操作。

---

## 15. REL-05 / REL-06 / REL-07：分享页、iOS IPA、文档名

### REL-05

`services/share-worker/src/routes.ts:28` 改为 `GITHUB_REPO='jeremy-lee-real/ds-pro'`；同步 `services/share-worker/scripts/github-downloads.sh:15`。补一条 Worker 测试断言 `githubUrl('1.4.0','DS-Pro-1.4.0-arm64.apk')` 的仓库段。

### REL-06

- `publish-release.sh` 显式把 `dist/DS-Pro-<version>-ios-unsigned.ipa`（如果本次存在）加入 `GH_PATHS`，或单独 `gh release upload`；
- `release_assets.py` 不要用裸 `{out}/*` 生成 `gh release create`；至少先过滤出本次版本的文件：`DS-Pro-<version>-*` + `SHA256SUMS` + `update.json`，避免旧的 1.3.2 IPA 被当 1.4.0 上传。

### REL-07

`docs/design/delta-update.md:41` 示例改成 `DS-Pro-<新版本>-from-<旧版本>-arm64.dshdelta`；与 `release_assets.py:205` 的实际产物一致。

---

## 16. 建议的发布门禁

### 构建前

| 检查 | 命令 | 门槛 |
|---|---|---|
| l10n | `python3 app/tool/l10n_merge.py --check` | exit 0 |
| 使用说明 | `python3 app/tool/guide_sync.py --check` | exit 0（当前 38 行错误，必须先修 BUG-08） |
| runtime 补丁 | `python3 tooling/check_runtime_bundle.py arm64` | `dshPatches == pins.targetSets.android` |
| bridge 导入 | 从 `runtime/out/arm64-v8a/assets/runtime/rootfs*.tar.xz` 解出 bridge 后 `node --input-type=module -e "import('./lib/index.js')..."` | `loaded dsh-go-bridge` |

### APK 产出后

| 检查 | 命令 | 门槛 |
|---|---|---|
| 包名/版本 | `aapt2 dump badging` | `com.dspro.app`、`1.4.0`、versionCode 解码为当前时间 |
| 签名 | `apksigner verify -v --min-sdk-version 21 --print-certs` | v1/v2/v3 true、证书非 debug |
| 对齐/完整 | `zipalign -c -v 4` + `ZipFile.testzip()` | 通过 / `None` |
| 版本注入 | `python3 tooling/check_app_version.py <apk> 1.4.0+<code>` | 通过 |
| 内置 bridge | 从 **APK** 解 rootfs，Node import + `bridge-package` 测试 | 通过（不能只查 `runtime/out`） |
| 路由契约 | 新增的 `deepseek-import-route`、`account-export` 测试 | 每个请求只写一次响应、`handle(...) === true` |

### 发布链路

| 检查 | 门槛 |
|---|---|
| `publish-release.sh` 的 `REPO`/标题/`update.json.page` | 全部为 `jeremy-lee-real/ds-pro` / `DS Pro <版本>` |
| `release_assets.py --notes ...` | 在 `dist/` 生成 `update.json`、`SHA256SUMS`；无旧 `SHA256SUMS` 时只跳过补丁并警告 |
| 分享页 GitHub 线路 | `github.com/jeremy-lee-real/ds-pro/...` 可下载 |
| iOS IPA | 只上传本次 `DS-Pro-<版本>-ios-unsigned.ipa`，不带旧 1.3.2 |
| beta | 若保留，`--beta` 包必须能读到 `beta/update.json`；否则删文档/选项 |

### 真机验收（必须补）

1. 全新安装，首次启动完成运行时安装；分别用 **proot** 与 **tawcroot**（如果默认开启）启动引擎，确认 `dsh web` token 行出现、崩溃率为 0。
2. 设置 → 通用 → 本地备份与恢复 → 导入 DeepSeek：选 ZIP 导入 1 个含图片的对话；确认图片显示、不是坏附件；再重复导入一次，确认不会静默生成重复会话。
3. 账号导入：登录 → 导出 → 下载；模拟断网/切后台 30 秒，确认再次导出不报 409 busy。
4. 设置 → 诊断：确认导出/分享/复制诊断入口存在；导出的包可打开且无密钥。
5. 更新：从 1.3.0 覆盖安装 1.4.0（或从 1.3.2 升级），检查更新 → 下载 → 安装成功；国内网络下观察是否先探测镜像。
6. 内置使用说明：版本行 1.4.0、页面/链接可用。
7. 通知、声音、震动、手机操控、聊天模式、工具读图预览各走一次（1.4.0 新功能）。
8. 把 `rootfs/etc/dsh-app/dsh-web.patch.yml` 改成只读（或模拟 ENOSPC）后启动引擎：普通启动与安全模式都必须仍能启动（只少聊天预设），且日志出现降级提示而不是失败卡（BUG-15）。
9. 跑一次 runtime 更新（安装新 runtime）：更新后的 rootfs 里若缺 `preset-chat`，启动应自动补上；若补写失败，引擎仍要能启动（BUG-15 的验收）。
10. 在低端机/低内存设备上冷启动 3 次：启动画面 cold 判定与 1.3.x 一致，不出现提前交接（BUG-19）。
11. 用 Shizuku/root 走一次特权自更新；手机操控自检一次（顺带回归 1.3.x 的包名修复）。

---

## 17. BUG-15：RuntimeOverlay 改成“失败不阻断 + 原子替换”

### 根因

`RuntimeOverlay.ensureChatPreset()` 把一个可选增强当成了启动硬依赖，且用 `appendText` 直接改 rootfs 里的 YAML。

### 修复

`app/android/app/src/main/kotlin/.../runtime/RuntimeOverlay.kt`：

1. 整个函数 `runCatching`，失败只记一条 system 日志（不抛出）：

```kotlin
fun ensureChatPreset(rootfs: File, log: (String) -> Unit = {}) {
    val result = runCatching {
        val file = File(rootfs, WEB_PATCH)
        if (!file.isFile) return
        val text = file.readText()
        if (text.contains("\n- insert:") && text.contains("id: preset-chat")) return
        val temporary = File(file.parentFile, "${file.name}.${Process.myPid()}.tmp")
        temporary.writeText((if (text.endsWith("\n")) "" else "\n") + chatPreset + "\n")
        java.nio.file.Files.move(
            temporary.toPath(), file.toPath(),
            StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE,
        )
    }
    result.exceptionOrNull()?.let { log("[dsh-app] runtime overlay skipped: ${it.message ?: it.javaClass.simpleName}") }
}
```

2. `DshProcess.kt:118` 的调用不再把异常抛进启动路径；同时把它挪到 `untangleTawcroot()` 之后（tawc 链接已经转成普通文件再读写，避免 tawc 状态下读不到真实内容）。
3. 判断“已有预设”时用 `id: preset-chat` 所在 YAML 行（例如 `Regex("(?m)^\\s*- id: preset-chat\\s*$")`），避免注释/其它字符串误命中。

### 测试

- 单测：只读目录/抛 `IOException` 的临时目录 → 函数返回、不抛；
- 单测：模拟写一半后中断（写 tmp 后不 move）→ 原文件保持可解析，下次启动能补齐；
- 真机：装好后 `adb shell` 把 `dsh-web.patch.yml` 改为只读，启动引擎 → 仍能启动（只少聊天预设），安全模式也能进。

---

## 18. BUG-16：只在“启动器本身失败”时禁用 tawcroot

### 根因

`DshProcess.start` 在 spawn 之前就置 `tawc=true`，`RuntimeController` 的 catch 只看这个标志。

### 修复

把“选择 tawcroot”和“tawcroot 启动失败”拆成两个状态：

- `DshProcess` 里新增 `tawcSpawned`/`tawcFailureReason`：只有 `TawcrootLaunch.prepare` 成功、`ProcessBuilder.start()` 成功、且失败发生在 tawc 进程的等待/退出阶段，才允许写 `K_TAWC_FAILED`；
- `tawc = ...` 仍可用于诊断/展示，但 `RuntimeController.kt:700` 的条件改成 `launched?.tawcFailure == true`；
- RuntimeOverlay、pidFile、pickPort 等本地准备错误按普通启动失败处理（不写 `K_TAWC_FAILED`、不 `restartNow("with compatible launch")`）。

### 测试

- 单测/注入：`ensureChatPreset` 抛异常 → `K_TAWC_FAILED` 不被写入；
- 单测：`pickPort` 失败 → 不写；
- 单测：tawc 进程 exit != 0 且无 token → 写入并回退（保持现有行为）。

---

## 19. BUG-17：tawcroot 模式下 RUNNING 后崩溃要归因并自动回退一次

### 修复

1. `CrashClassifier.classify(...)` 增加 `tawcRoot: Boolean` 参数（默认 false），在 `tawcRoot && readyAt != null` 且崩溃特征属于路径/系统调用/loader 类时返回 `tawcIncompatible` 分类；
2. `RuntimeController.onExit` 在 `source.tawc` 且 `readyAt != null`、分类为 `tawcIncompatible` 时：
   - 写 `K_TAWC_FAILED = manifest.runtimeVersion`；
   - 记录 `launchDiagnostics.failed("tawcRuntimeCrash")`；
   - 回退 PRoot 启动一次（不增加 strike、不弹失败卡）；
3. `status()` 的 `tawcRecoveryAvailable` 覆盖该失败类型，设置页可提示“关闭 tawcroot 再试”。

### 测试

- 用 fake `DshProcess` 输出 ready 后崩溃 + 典型 tail → 断言进入 proot 重试、`K_TAWC_FAILED` 写入、strike 不增；
- 普通 plugin 崩溃仍走原分类。

---

## 20. BUG-18：tawcroot 使用更短的首次启动预算

### 修复

在 `DshProcess` 里给 tawcroot 单独预算（例如 20–30 秒无任何 token/输出即判启动器失败）：

```kotlin
private const val TOKEN_TIMEOUT_MS = 180_000L
private const val TAWC_TOKEN_TIMEOUT_MS = 25_000L
val timeout = if (tawc) TAWC_TOKEN_TIMEOUT_MS else TOKEN_TIMEOUT_MS
startupSignal.await(timeout, TimeUnit.MILLISECONDS)
```

或在真正 `exec` 前做一次轻量 liveness 探测（`TawcrootLaunch.probe()`），失败直接 proot。超时后要写 `K_TAWC_FAILED`（不只依赖 onExit），这样用户强杀 App 后下次不会重复等满。

### 测试

- 单测：tawcroot 无输出 → 25s 内回退一次 proot；
- 真机：不兼容设备首次冷启动总时长 < 1 分钟。

---

## 21. BUG-19：LaunchScreen 的冷启动等待恢复为 300–400ms

### 修复

`LaunchScreen.kt:298` 的 `LaunchStart.awaitDecision(80L)` 改为 300–400ms（或直接等 `decided` 到首帧）：

```kotlin
val decided = LaunchStart.awaitDecision(350L)
```

`LaunchStart` 的 `CountDownLatch` 已经是无忙等，恢复等待不会增加主线程负担。

### 测试

冷启动（清后台进程）10 次，记录启动画面 cold 判定：慢设备（可调低 CPU/内存或模拟低端机）不再误判。

---

## 22. BUG-20：FeelPlugin 收尾与失败清理

### 修复

```kotlin
override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    methods.setMethodCallHandler(null)
    runCatching { vibrator?.cancel() }
    vibrator = null
    pool?.release()
    pool = null
    sounds.clear()
    ready.clear()
    playing.clear()
    wanted.clear()
}
```

`load` 的 `onLoadComplete` 里 status != 0 时把该 id 从 `sounds`/`ready` 移除，并在 `play` 前校验 `id != 0`；`play` 时 `wanted` 只保留当前仍在解码中的 id（解码完成即清）。

---

## 23. 不要误改

- **不要全局替换 Kotlin namespace** `io.github.ccch1mneyyy.dsh_app`：class 名、action 名合法；只有“包身份比较/`ComponentName` 的 package/`pm grant` 目标”必须用 `BuildConfig.APPLICATION_ID`。
- **不要为了“看起来干净”关闭 tawcroot**：它是当前 APK 里的另一种启动方式，是否有问题必须真机验证；没有证据前不要改默认值。
- **不要只改 APK 里的单个 JS**：bridge/rootfs 必须由 `runtime/build-runtime.sh` 重新构建；手工覆盖会被下一次构建冲掉，也无法复现。
- **不要为了过 `guide_sync` 直接删检查**：修复 `docs/guide` 输入并重新生成，而不是把门禁去掉。
- `targetSdk=28`、`extractNativeLibs=true`、rootfs 体积、v1 签名都是有意保留项，不要当 bug 改。