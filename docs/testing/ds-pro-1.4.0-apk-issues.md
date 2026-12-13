# DS Pro 1.4.0 APK 问题清单

- 日期：2026-12-12
- 对象：`dist/DS-Pro-1.4.0-arm64.apk`
- SHA-256：`0960326c53d1f40b758b5c00d0b9d2abefa16f9d395fad37db4b6df46cdf6732`
- 大小：235,244,300 bytes
- 检查方式：APK 静态解包、Manifest/签名检查、rootfs 解包、bridge Node 实际导入
- 未覆盖：真机安装/启动/交互（检查时 `adb devices` 为空）；iOS、OHOS 未在本次范围

## 结论

**当前 APK 有 12 项已确认问题，其中 2 个 P0 阻塞发布。** 最严重的两个是：

1. APK 内置 `dsh-go-bridge` 缺 27 个文件，`lib/index.js` 静态导入的 `usage.js` 和 `companion/task-service.js` 不在 APK 中，Node 实际导入直接报 `ERR_MODULE_NOT_FOUND`；
2. APK 的 `versionCode=112120501` 按仓库规则解析为 **2027-12-12**，装过这个包的设备以后无法安装正常编号的 2026 年新版本。

本清单只列已确认问题。对应的修复步骤见 [ds-pro-1.4.0-apk-remediation.md](../design/ds-pro-1.4.0-apk-remediation.md)。

## 问题总览

| ID | 级别 | 问题 | 状态 | 直接后果 |
|---|---|---|---|---|
| APK-001 | P0 | 内置 `dsh-go-bridge` 缺 27 个文件，导入失败 | 已复现 | bridge 插件加载失败，`/dsh-go/v1/*` 能力不可用；loader 严格时引擎启动失败 |
| APK-002 | P0 | `versionCode=112120501` 落在 2027 年 | 已确认 | 后续 2026 正常构建版本号更低，Android 拒绝降级安装 |
| APK-003 | P1 | 内置 runtime 缺 75 个 pinned 补丁 | 已确认 | `tokens/秒`、Web 模式、输入恢复、JSONL、工具 schema 等修复缺失 |
| APK-004 | P1 | `SelfUpdatePolicy.PACKAGE` 仍用旧包名 | 已确认 | 特权自更新永远报 `packageMismatch` |
| APK-005 | P1 | `PrivilegedProtocol.APP_PACKAGE` 仍用旧包名 | 已确认 | 手机操控自检找不到组件，`pm grant` 授权旧包名 |
| APK-006 | P1 | `SafetyRules.OWN_PACKAGE` 仍用旧包名 | 已确认 | 自身应用过滤失效，own-app 安全规则不命中 |
| APK-007 | P2 | `SystemImeEvidence.APP_PACKAGE` 仍用旧包名 | 已确认 | IME 诊断 logcat 永远匹配不到 |
| APK-008 | P2 | `ProbeActivityContract.PACKAGE` 仍用旧包名 | 已确认 | 后台输入探针无法启动 |
| APK-009 | P2 | `AppInfo.version` 只有 `1.4.0+1` | 已确认 | 诊断/回退版本不是实际安装版本 |
| APK-010 | P2 | 发布脚本仍指向上游仓库/旧文件名 | 已确认 | 发布目标、`update.json` page、delta 来源错误 |
| APK-011 | P3 | 发布文档和 README 版本信息过期 | 已确认 | 用户看到的版本/仓库/资产名与实际不一致 |
| APK-012 | P3 | 工作区遗留 debug APK 与当前包名不一致 | 已确认 | 直接拿旧 debug 产物跑 `dev-run.sh` 会找不到包 |

## APK-001（P0）内置 `dsh-go-bridge` 缺 27 个文件，导入失败

### 现象

APK 的 `assets/runtime/rootfs-arm64-v8a.tar.xz` 内：

- `opt/dsh-go/dsh-go-bridge/` 只有 36 个运行文件；
- 当前源码 `runtime/bridge/dsh-go-bridge/` 有 64 个文件（其中 `package-lock.json` 只用于依赖安装，运行文件 63 个）；
- APK 的 `opt/dsh-go/dsh-go-bridge/lib/index.js` 与当前源码一致（SHA-256 前缀 `da36577b`），但它第 1 行导入 `./companion/task-service.js`、第 31 行导入 `./usage.js`，这两个文件都不存在。

### 复现

从 APK 的 rootfs 解出 bridge 后执行：

```text
$ node --input-type=module -e "import('./lib/index.js').then(m => console.log(m.name))"

ERR_MODULE_NOT_FOUND
Cannot find module '.../lib/companion/task-service.js'
imported from '.../lib/index.js'
```

### 缺失文件（27 个）

```text
lib/usage.js
lib/companion/auxiliary.js
lib/companion/compare-drafts-content.js
lib/companion/compare-drafts.js
lib/companion/find-draft.js
lib/companion/task-service.js
lib/companion/task-store.js
lib/companion/task-execution.js
lib/companion/notes-to-todos.js
lib/companion/notes-content.js
lib/companion/lookup-answer.js
lib/companion/lookup-input.js
lib/companion/lookup.js
lib/companion/receipt-content.js
lib/companion/receipt-pdf-worker.js
lib/companion/receipt-pdf.js
lib/companion/receipt-workbook.js
lib/companion/receipts-to-sheet.js
lib/companion/session-tools.js
lib/companion/task-model.js
lib/companion/task-routes.js
lib/companion/task-schema.js
lib/companion/usage.js
lib/vendor/receipt-sheet/LICENSE.fflate
lib/vendor/receipt-sheet/fflate.mjs
lib/vendor/receipt-sheet/manifest.json
PDF-DEPENDENCY.md
```

（上面按源码文件集合对比；`lib/companion/task-service.js` 还会动态导入 task-store/task-execution/notes-to-todos/find-draft/compare-drafts/receipts-to-sheet，不能只补一个文件。）

### 影响

APK 的 `etc/dsh-app/dsh-web.patch.yml` 第 19–21 行把 `/opt/dsh-go/dsh-go-bridge/lib/index.js` 作为插件加载，因此：

- bridge 插件在导入阶段失败；
- `/dsh-go/v1/inventory`、`/dsh-go/v1/capabilities`、native plugin 协议、account export、手机操控等桥接能力不可用；
- 如果 DSH 插件 loader 把导入错误视为启动错误，`dsh web` 也可能无法启动。

### 根因

不是“`lib/index.js` 写错了”，而是 APK 的 bridge 包是旧版文件集合加新版 `index.js` 的混合体。APK 的 `package.json` 不含 `lib/usage.js` 和 `lib/vendor/receipt-sheet`，说明 rootfs 里放的是旧包；`lib/index.js` 和 `account-export.js` 却是当前版本。正常从当前 `runtime/bridge/dsh-go-bridge` 完整复制不会出现这个组合。

### 修复方向

按 [修复方向文档 §1](../design/ds-pro-1.4.0-apk-remediation.md#1-r1重建完整的内置-bridge) 重建 rootfs，不要在 `runtime/out` 或 APK 的 rootfs 里手工只覆盖 `index.js`。构建后必须做一次 Node 导入测试，不能只看文件存在。

## APK-002（P0）`versionCode=112120501` 落在 2027 年

### 现象

`aapt2 dump badging`：

```text
package: name='com.dspro.app' versionCode='112120501' versionName='1.4.0'
```

`app/android/local.properties`：

```properties
flutter.versionName=1.4.0
flutter.versionCode=112120501
```

按 `tooling/build_number.py` 的规则解码：

```text
$ python3 tooling/build_number.py --decode 112120501
2027-12-12 05:01 UTC+8
```

APK 文件时间是 2026-12-12 20:38；同一时刻按规则应为 `12122038`。

### 影响

- 用户安装 `112120501` 后，下一版按 2026 正常规则构建的 versionCode 只有约 `12,12x,xxx`，比当前小，Android 会报 `INSTALL_FAILED_VERSION_DOWNGRADE`；
- App 内更新在安装前检查 versionCode（[update_state.dart:1095](../../app/lib/state/update_state.dart#L1095)）也会判为 `downgrade`，用户无法升级；
- 如果这个包已经发给测试者，后续所有 2026 版本都会受影响，除非统一改用大于 `112120501` 的人工版本号。

### 根因

构建时没有使用 `tooling/build-apk.sh` 的默认版本号规则，`app/android/local.properties` 遗留了 `112120501`；这个值不是 2026-12-12 的合法编码，比正常值多了约 1 亿（等价于年份偏移一年）。

### 修复方向

按 [修复方向文档 §2](../design/ds-pro-1.4.0-apk-remediation.md#2-r2修正-versioncode禁止发布-2027-编号) 重新出包；不要把 `112120501` 作为发布版本号。若测试机已安装，先卸载，或后续统一用大于它的编号。

## APK-003（P1）内置 runtime 缺 75 个 pinned 补丁

### 现象

APK 的 `assets/runtime/manifest.json`：

```text
dshPatches: 154
runtimeVersion: r15-dsh0.2.2-rc.1-node24.22.1-ubuntu24.04.5-7ded3ec22995
```

当前 `runtime/patches/pins.json` 的 `targetSets.android` 为 229 项；`rtbuild.select_dsh_patches(..., 'android')` 也返回 229 项。APK 的 rootfs 与 `runtime/out/arm64-v8a` 的 manifest 一致，说明 APK 复用了旧的 runtime 构建。

### 缺失补丁的代表影响

| 缺失补丁 | 影响 |
|---|---|
| `messages-usage-evidence.diff`、`piai-usage-evidence.diff` | `tokens/秒`、用量统计缺少 provider 上报字段 |
| `client-modules-combo-rebuild.diff`、`client-modules-manifest-read.diff`、`client-modules-combo-buffer.diff`、`client-chunk-empty-path.diff` | Web 模式客户端模块、插件页面加载 |
| `input-recovery.diff` | 中断/恢复后的输入处理 |
| `web-table-pipes.diff` | Markdown 表格 |
| `jsonl-*` | 会话 JSONL 读取、冷读一致性 |
| `tool-schema-*` | 工具参数 schema 校验 |
| `projection-current-state.diff` | 会话投影状态 |
| `brotli-packed-dictionary.diff` | 引擎层体积/性能 |

完整 75 项见修复文档附录 A。

### 根因

`runtime/out/arm64-v8a` 是 2026-11-25 03:41 左右的旧构建快照；`runtime/patches/pins.json` 在 03:54 及之后又加入了补丁，APK 直接复用了这个旧 `runtime/out`。`runtime/out` 是忽略提交的构建产物，不能跨提交复用。

### 修复方向

和 APK-001 使用同一次 runtime 重建；验证 `manifest.dshPatches` 数量等于 `pins.targetSets.android`（229）后再打 APK。不要只补 APK 里的单个 JS 文件。

## APK-004（P1）`SelfUpdatePolicy.PACKAGE` 仍用旧包名

### 位置

- [SelfUpdatePolicy.kt:30](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/update/privileged/SelfUpdatePolicy.kt#L30)：`const val PACKAGE = "io.github.ccch1mneyyy.dsh_app"`
- [SelfUpdateApks.kt:42](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/update/privileged/SelfUpdateApks.kt#L42)：`if (context.packageName != SelfUpdatePolicy.PACKAGE) throw SelfUpdateException("packageMismatch")`

### 影响

APK 的 applicationId 是 `com.dspro.app`，`context.packageName` 永远不等于旧值，`SelfUpdateApks.installedInfo()` 在读取已安装信息前就抛出 `packageMismatch`。使用 Shizuku/root 的特权自更新路径会失败；普通系统安装器路径不受这条常量影响。

### 修复方向

改为 `val PACKAGE = BuildConfig.APPLICATION_ID`，并补测试：用字面量 `com.dspro.app` 构造 identity 应通过，用旧包名应报 `packageMismatch`。当前 `SelfUpdatePolicyTest.kt:11` 使用常量本身，测试不会发现这个错误。

## APK-005（P1）`PrivilegedProtocol.APP_PACKAGE` 仍用旧包名

### 位置

- [PrivilegedProtocol.kt:137](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/background/PrivilegedProtocol.kt#L137)：`const val APP_PACKAGE = "io.github.ccch1mneyyy.dsh_app"`
- [PrivilegedDisplayCore.kt:178](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/background/PrivilegedDisplayCore.kt#L178)：`ComponentName(Proto.APP_PACKAGE, TargetContract.ACTIVITY_CLASS)`
- [PrivilegedDisplayCore.kt:2053-2056](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/background/PrivilegedDisplayCore.kt#L2053)：`grant.invoke(..., Proto.APP_PACKAGE, permission, ...)`

### 影响

- `ComponentName` 的 package 是 `io.github...`，实际安装包是 `com.dspro.app`，手机操控自检找不到 `PhoneSelfCheckTargetActivity`，自检失败；
- `WRITE_SECURE_SETTINGS` 的自动授权对旧包名执行，实际应用拿不到权限，无障碍自动恢复失败；
- `PrivilegedDisplayCore` 其他 `Proto.APP_PACKAGE` 比较（树节点 package、root task component）也会全部不匹配。

### 修复方向

改为 `val APP_PACKAGE = BuildConfig.APPLICATION_ID`。注意 `TargetContract.ACTIVITY_CLASS` 是 class 名，仍应保持旧 namespace，不能一并替换成 applicationId。

## APK-006（P1）`SafetyRules.OWN_PACKAGE` 仍用旧包名

### 位置

- [SafetyGate.kt:116](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/SafetyGate.kt#L116)：`const val OWN_PACKAGE = "io.github.ccch1mneyyy.dsh_app"`
- [PhoneCore.kt:427](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/PhoneCore.kt#L427)：`listed.filter { it.packageName != SafetyRules.OWN_PACKAGE }`
- [SafetyGate.kt:229](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/SafetyGate.kt#L229)、[SafetyGate.kt:408](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/SafetyGate.kt#L408)：`pkg == ownPackage` 的 own-app 判断

### 影响

- 应用列表不会过滤 DS Pro 自己，Agent 可以把 DS Pro 当成普通应用打开；
- `SafetyGate` 的 own-app 读/点/输入限制永远不命中（真实包名是 `com.dspro.app`），存在读取或操作自身聊天界面的安全缺口；
- 无障碍路径 `MainScreenDriver` 用的是 `service.packageName`，它本身是正确的，所以问题是“部分路径失效”，不是所有 own-app 防护都失效。

### 修复方向

改为 `val OWN_PACKAGE = BuildConfig.APPLICATION_ID`；补一条真机/集成测试，确认 Agent 无法读取 DS Pro 自身界面。

## APK-007（P2）`SystemImeEvidence.APP_PACKAGE` 仍用旧包名

### 位置

- [SystemImeEvidence.kt:18](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/diagnostics/SystemImeEvidence.kt#L18)：`const val APP_PACKAGE = "io.github.ccch1mneyyy.dsh_app"`
- [SystemImeEvidence.kt:41](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/diagnostics/SystemImeEvidence.kt#L41)：`Regex("^" + Regex.escape(APP_PACKAGE) + ":[A-Za-z0-9]+: onRequest...")`

### 影响

Android 的 ImeTracker 日志行使用实际进程/包名 `com.dspro.app`，旧值导致正则永远匹配不到，IME 诊断收集为空。用户反馈输入法问题时，诊断包缺少关键证据。

### 修复方向

改为 `val APP_PACKAGE = BuildConfig.APPLICATION_ID`，并调整 `tracker` 的初始化顺序；不要只改字符串字面量而保留旧的 `const`。

## APK-008（P2）`ProbeActivityContract.PACKAGE` 仍用旧包名

### 位置

- [BackgroundProbeActivity.kt:143-144](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/background/BackgroundProbeActivity.kt#L143)：`const val PACKAGE = "io.github.ccch1mneyyy.dsh_app"`，`const val ACTIVITY = "$PACKAGE.phone.background.BackgroundProbeActivity"`
- [BackgroundInputProbe.kt:81](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/background/BackgroundInputProbe.kt#L81)：`ComponentName(ProbeActivityContract.PACKAGE, ProbeActivityContract.ACTIVITY)`

### 影响

`ComponentName` 的 package 是未安装的 `io.github...`，后台输入探针无法启动目标 Activity；手机操控/后台输入自检会失败。

### 修复方向

拆开两个值：`PACKAGE = BuildConfig.APPLICATION_ID`，`ACTIVITY = "io.github.ccch1mneyyy.dsh_app.phone.background.BackgroundProbeActivity"`（class 名保持 namespace）；或使用 `BackgroundProbeActivity::class.java.name`。

## APK-009（P2）`AppInfo.version` 只有 `1.4.0+1`

### 现象

APK 的 `lib/arm64-v8a/libapp.so` 只包含 `1.4.0+1`，没有 `1.4.0+112120501`。`AppInfo.version` 的默认值在 [app_info.dart:9](../../app/lib/state/app_info.dart#L9)：

```dart
static const version = String.fromEnvironment(
  'DSH_APP_VERSION',
  defaultValue: '1.4.0+1',
);
```

### 影响

Android 正常会从 `PackageManager` 读真实 versionName/versionCode，但诊断包、崩溃报告、更新回退路径可能使用编译期默认值，显示 `1.4.0 (1)`，与用户实际安装的 versionCode 不一致，影响问题定位。

### 修复方向

正式包统一走 `tooling/build-apk.sh`，确认 `--dart-define=DSH_APP_VERSION=$name+$code` 生效；出包后校验 `libapp.so` 含实际 `版本名+versionCode`。

## APK-010（P2）发布脚本仍指向上游仓库/旧文件名

### 位置

- [release_assets.py:43](../../tooling/release_assets.py#L43)：`REPO = "ccch1mneyyy/dsh-go"`
- [release_assets.py:159](../../tooling/release_assets.py#L159)：`published_apk()` 拼 `dsh-go-<tag>-arm64.apk`
- [release_assets.py:265](../../tooling/release_assets.py#L265)：输出资产名 `dsh-go-<version>-<flavor>.apk`
- [release_assets.py:316](../../tooling/release_assets.py#L316)：Release 标题 `DSH Go <version>`

### 影响

DS Pro 的更新源是 `jeremy-lee-real/ds-pro`，但脚本会：

- 向上游 `ccch1mneyyy/dsh-go` 查询历史 release，delta 补丁来源错误；
- `update.json` 的 `page` 指向上游；
- 生成的上传命令/标题仍是 DSH Go。

如果只把 APK 上传到 DS Pro 仓库，但用这个脚本生成 `update.json`，App 内更新会看到错误的 page 和错误的 delta 来源。

### 修复方向

把仓库、产品名、资产前缀抽成常量；新资产统一 `DS-Pro-<version>-<flavor>.apk`，历史 `dsh-go-*` 兼容读取；同步 `docs/release.md`。

## APK-011（P3）发布文档和 README 版本信息过期

### 现象

- [README.md:14](../../README.md#L14) 的徽章仍写「最新版 v1.3.0」，但 `app/pubspec.yaml` 已经是 `1.4.0`；
- [README.en.md:14](../../README.en.md#L14) 的徽章仍写「Latest v1.3.0」；
- [docs/release.md:9](../release.md#L9) 仍写仓库 `ccch1mneyyy/dsh-go`；
- [docs/release.md:18](../release.md#L18) 的 APK 资产名示例仍是 `dsh-go-<版本名>-<flavor>.apk`；
- [docs/release.md:175](../release.md#L175) 的 GitHub 下载地址仍指向上游仓库。

### 影响

用户/发布人员按文档会下载或上传到错误仓库，或认为最新版仍是 1.3.0；与 APK 内 `update_config.dart` 的 `jeremy-lee-real/ds-pro` 不一致。

### 修复方向

更新 README 徽章、`docs/release.md` 的仓库/资产名/示例 URL，以及发布脚本，统一 DS Pro 信息。文档不是 APK 内代码问题，但会误导发布和用户。

## APK-012（P3）工作区遗留 debug APK 与当前包名不一致

### 现象

`app/build/app/outputs/flutter-apk/app-arm64-debug.apk`（2026-12-12 03:21 构建）：

```text
package: name='io.github.ccch1mneyyy.dsh_app'
versionCode='10400000'
versionName='1.4.0'
```

而 `tooling/dev-run.sh` 的 `PKG` 已改成 `com.dspro.app`。

### 影响

这是构建目录里的旧 debug 产物，不是发布 APK；但直接拿它做 `dev-run.sh` 启动/安装验证时，脚本会找不到 `com.dspro.app` 包。它也会让“当前包名”相关测试结论变得混乱。

### 修复方向

在切换包名后重新构建 debug APK，或清理旧构建产物再跑 dev-run；验收时以新构建的包为准。

## 已确认不是问题、不要误改的项

以下看起来像“旧包名/旧命名”，但实际不是 bug，修复时不要批量替换：

| 项 | 原因 |
|---|---|
| `LauncherIcons.PKG = "io.github.ccch1mneyyy.dsh_app"` | 它用于拼 `LauncherMist` 等 **class 名**；Kotlin namespace 仍是旧值，`ComponentName` 的 package 已经使用 `context.packageName` |
| Manifest 中的 `io.github.ccch1mneyyy.dsh_app.*` action 字符串 | 任意 action 名，不是包身份 |
| `TargetContract.ACTIVITY_CLASS` | class 名，保持旧 namespace 正确 |
| `targetSdk=28` | 仓库有意为之（Termux 兼容），不是本次 bug |
| APK 的 v1/v2/v3 签名 | 检查通过，证书 `CN=DS Pro`，不是 debug |
| `assets/sounds/*.wav`、`progressive_blur.frag` | 资源齐全，不是问题 |
| 旧 `dsh-go` 资产名在更新器中的解析 | App 更新器同时支持 `DS-Pro` 和 `dsh-go` 两种前缀，历史兼容需要保留 |

## 严重程度说明

- **P0**：阻塞发布/安装，或安装后核心引擎/bridge 不可用。
- **P1**：核心功能在特定路径必现失败，或存在安全问题。
- **P2**：非主路径功能失败/诊断失真，或发布链路错误。
- **P3**：文档、工作区遗留产物、发布前准备问题。

## 验证记录

| 检查 | 结果 |
|---|---|
| `aapt2 dump badging` | `com.dspro.app`, `versionCode=112120501`, `versionName=1.4.0` |
| `apksigner verify -v --min-sdk-version 21 --print-certs` | v1/v2/v3 通过，证书 `CN=DS Pro` |
| `ZipFile.testzip()` | None（zip 完整） |
| `check_apk_jni.py` | `APK JNI class definitions preserved` |
| APK 内 `assets/runtime/manifest.json` | `dshPatches=154` |
| `runtime/patches/pins.json` `targetSets.android` | 229 |
| `rtbuild.select_dsh_patches(..., 'android')` | 229 |
| APK bridge 运行文件数 | 36 |
| 源码 bridge 运行文件数 | 63（总 64，含 `package-lock.json`） |
| 从 APK 解包 bridge 后 Node 导入 | `ERR_MODULE_NOT_FOUND`（`task-service.js`） |
| `flutter analyze lib` | No issues found |
| `adb devices` | 空，未进行真机安装/启动 |
