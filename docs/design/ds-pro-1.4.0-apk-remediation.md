# DS Pro 1.4.0 APK 修复方向

- 日期：2026-12-12
- 对象：`dist/DS-Pro-1.4.0-arm64.apk`
- 依据：静态检查 APK/Manifest/签名/rootfs，以及 `runtime/bridge` 的 Node 实际导入
- 限制：检查时 `adb devices` 为空，未做真机安装、启动和交互验证

## 结论

**当前 APK 不发布。** 它不是从当前工作树完整构建出来的产物：

1. 内置 `dsh-go-bridge` 缺 27 个文件，`lib/index.js` 静态导入的 `usage.js`、`companion/task-service.js` 都不在 APK 里，Node 实际导入直接报 `ERR_MODULE_NOT_FOUND`。
2. APK 的 `versionCode=112120501` 按仓库规则解码为 **2027-12-12**，不是 2026-12-12；装过这个包的设备以后无法安装正常编号的 2026 年新版本。
3. 内置 runtime 的 `dshPatches` 只有 154 项，当前 `runtime/patches/pins.json` 为 Android 声明了 229 项，缺 75 项。
4. 包名已经改为 `com.dspro.app`，但 5 处生产代码还硬编码旧包名 `io.github.ccch1mneyyy.dsh_app`，会破坏特权自更新、手机操控自检、无障碍授权、IME 诊断和后台输入探针。

## 问题总览

| ID | 优先级 | 问题 | 直接后果 | 对应章节 |
|---|---|---|---|---|
| R1 | P0 | APK 内 `dsh-go-bridge` 缺 27 个文件 | bridge 插件加载失败，所有 `/dsh-go/v1/*` 能力不可用；loader 严格时引擎启动失败 | §1 |
| R2 | P0 | `versionCode=112120501` 落在 2027 年 | 后续正常 2026 构建版本号更低，Android 拒绝降级安装 | §2 |
| R3 | P1 | runtime 缺 75 个 pinned 补丁 | `tokens/秒`、Web 模式、输入恢复、JSONL、工具 schema 等修复缺失 | §3 |
| R4 | P1 | 5 处旧包名常量 | 特权更新报 `packageMismatch`；手机操控/安全规则失效；诊断静默失败 | §4 |
| R5 | P2 | `AppInfo.version` 未注入构建号 | 诊断和回退版本显示 `1.4.0+1`，不是实际安装版本 | §5 |
| R6 | P2 | 发布脚本仍指向上游仓库/旧文件名 | 用脚本发布会写错 `update.json` page、delta 来源和 Release 目标 | §6 |

## 1. R1：重建完整的内置 bridge

### 现象与证据

APK 的 `assets/runtime/rootfs-arm64-v8a.tar.xz` 中：

- `opt/dsh-go/dsh-go-bridge/` 只有 36 个运行文件；当前 [runtime/bridge/dsh-go-bridge](../../runtime/bridge/dsh-go-bridge) 共 64 个文件（其中 `package-lock.json` 只用于依赖安装，运行时文件 63 个）。
- APK 内的 `opt/dsh-go/dsh-go-bridge/lib/index.js` 与当前源码一致（SHA-256 都是 `da36577b...`），但它第 1 行导入 `./companion/task-service.js`、第 31 行导入 `./usage.js`，这两个文件不在 rootfs。
- 从 APK 解出 bridge 后执行：

```text
$ node --input-type=module -e "import('./lib/index.js').then(m => console.log(m.name))"

ERR_MODULE_NOT_FOUND
Cannot find module '.../lib/companion/task-service.js'
imported from '.../lib/index.js'
```

- APK 的 `etc/dsh-app/dsh-web.patch.yml` 第 19–21 行把 `/opt/dsh-go/dsh-go-bridge/lib/index.js` 作为插件加载，因此不是“可能被用到”，而是引擎启动路径上一定会导入。

缺失的关键文件包括：

- `lib/usage.js`
- `lib/companion/task-service.js`
- `lib/companion/task-store.js`
- `lib/companion/task-execution.js`
- `lib/companion/notes-to-todos.js`
- `lib/companion/find-draft.js`
- `lib/companion/compare-drafts.js`
- `lib/companion/receipts-to-sheet.js`
- `lib/vendor/receipt-sheet/*`

完整差异是 27 个文件，不能只补 `usage.js` 和 `task-service.js` 两个；`task-service.js` 还会继续动态导入 task/notes/receipt 相关文件。

### 根因判断

当前 APK 的 rootfs 是“旧版 bridge 包 + 新版 `lib/index.js`/`account-export.js`”的混合体：

- APK 的 `package.json` 仍是旧文件清单，不含 `lib/usage.js`、`lib/vendor/receipt-sheet`；
- `lib/index.js` 却是当前版本，已经会导入这些文件。

这不是 `runtime/build-runtime.sh` 正常从当前 `runtime/bridge/dsh-go-bridge` 复制全部文件会得到的结果。需要按下面的流程重新生成，不要在 `runtime/out` 或 APK 的 rootfs 里手工覆盖单个 JS 文件。

### 修复步骤

1. 备份当前 `runtime/out/arm64-v8a` 和旧 APK（按本机规则放 `D:\备份\dspro-runtime-<日期>\`，不要放桌面）。
2. 确认 bridge 源码完整：

   ```bash
   find runtime/bridge/dsh-go-bridge -type f | wc -l
   # 64 个文件（含 package-lock.json；不含 node_modules）
   ```

3. 在 Linux/WSL/CI 的当前工作树重建 runtime：

   ```bash
   cd runtime
   ./build-runtime.sh arm64-v8a
   ```

   必须使用当前 `runtime/bridge/dsh-go-bridge` 和当前 `runtime/patches`；不能用旧的 `runtime/out` 复制。

4. 构建后验证 rootfs 本身，而不是只看构建日志：

   ```bash
   python3 - <<'PY'
   import json, lzma, tarfile
   m = json.load(open('runtime/out/arm64-v8a/assets/runtime/manifest.json'))
   print('dshPatches:', len(m['dshPatches']))
   with lzma.open('runtime/out/arm64-v8a/assets/runtime/rootfs-arm64-v8a.tar.xz', 'rb') as raw:
       names = {x.name for x in tarfile.open(fileobj=raw, mode='r|') if x.isfile()}
   bridge = {n for n in names if n.startswith('opt/dsh-go/dsh-go-bridge/')}
   print('bridge files:', len(bridge))
   assert 'opt/dsh-go/dsh-go-bridge/lib/usage.js' in bridge
   assert 'opt/dsh-go/dsh-go-bridge/lib/companion/task-service.js' in bridge
   PY
   ```

5. 解出 bridge 并做真实导入测试：

   ```bash
   node --input-type=module -e "import('./lib/index.js').then(m => console.log('loaded', m.name))"
   ```

   必须输出 `loaded dsh-go-bridge`，不能出现 `ERR_MODULE_NOT_FOUND`。

6. 重新构建 APK：

   ```bash
   tooling/build-apk.sh
   ```

7. 发布前再执行一次 APK 内 rootfs 的检查，而不是只检查 `runtime/out`。

### 防回归建议

在 `runtime/build-runtime.sh` 或 `runtime/lib/bridge_dependencies.py` 的 `install_bridge` 之后加最小门禁：

- 用 Node 导入一次 `lib/index.js`，失败即终止构建；
- 用 `package.json` 的 `files` 清单或源码目录对比，确认 `lib/usage.js`、`lib/companion/task-service.js` 和 task 链路都在；
- 不要用 `npm pack --dry-run` 的输出代替真实导入测试，因为 `lib/index.js` 是静态 ESM，导入失败在运行前就能发现。

## 2. R2：修正 versionCode，禁止发布 2027 编号

### 现象与证据

`aapt2 dump badging` 结果：

```text
package: name='com.dspro.app' versionCode='112120501' versionName='1.4.0'
```

但：

```text
$ python3 tooling/build_number.py --decode 112120501
2027-12-12 05:01 UTC+8
```

APK 文件时间是 2026-12-12 20:38；按 [tooling/build_number.py](../../tooling/build_number.py) 的规则，2026-12-12 20:38 应为 `12122038`。`app/android/local.properties` 中也固定着：

```properties
flutter.versionCode=112120501
```

### 影响

安装 `112120501` 后，下一版按当前 2026 规则构建的 versionCode 只有约 `12,12x,xxx`，远小于 `112,120,501`：

- Android PackageInstaller 报 `INSTALL_FAILED_VERSION_DOWNGRADE`；
- App 内 `update_state.dart` 的安装前检查也会判为 `downgrade`，用户永远升不上去；
- 如果这个包已经发给测试者，后续所有更新都会受影响。

### 修复步骤

1. **不要发布当前 APK**；如果已经有测试机安装，先卸载，或者后续构建统一使用大于 `112120501` 的 versionCode（不推荐，正常版本号会失去时间顺序）。
2. 删除或重建 `app/android/local.properties` 中 `flutter.versionCode` 的旧值。它是 Flutter 构建生成文件，不应手工作为发布源；重新用 `tooling/build-apk.sh` 构建时会写入正确的 `--build-number`。
3. 统一通过下面命令出包：

   ```bash
   tooling/build-apk.sh
   ```

4. 出包后校验：

   ```bash
   python3 tooling/build_number.py --decode <APK 的 versionCode>
   ```

   结果必须与构建时间同一天/同一分钟，且不能出现年份偏差。

5. 发布前增加一条自动门禁：从 APK 的 `aapt2 dump badging` 读取 versionCode，用 `build_number.py --decode` 解析，要求：

   - 解码出的年份等于当前年份；
   - 构建号大于上一个已发布版本；
   - 构建号与本次构建时间相差不超过合理的构建窗口（例如 24 小时）。

   这条门禁比“只看 `local.properties`”可靠，因为 `local.properties` 可能是上一次构建的残留。

## 3. R3：重建 runtime，补齐 75 个 pinned 补丁

### 现象与证据

APK 的 `assets/runtime/manifest.json`：

```text
dshPatches: 154
runtimeVersion: r15-dsh0.2.2-rc.1-node24.22.1-ubuntu24.04.5-7ded3ec22995
```

当前 [runtime/patches/pins.json](../../runtime/patches/pins.json) 的 `targetSets.android` 为 229 项；调用 `rtbuild.select_dsh_patches(..., 'android')` 也返回 229 项。差 75 项，分布在整条 `series` 中，不是某几个可选补丁。

代表性和用户可感知的缺失：

| 缺失补丁 | 影响 |
|---|---|
| `messages-usage-evidence.diff`、`piai-usage-evidence.diff` | `tokens/秒`、用量统计拿不到 provider 上报字段 |
| `client-modules-combo-rebuild.diff`、`client-modules-manifest-read.diff`、`client-modules-combo-buffer.diff`、`client-chunk-empty-path.diff` | Web 模式的客户端模块加载、插件页面 |
| `input-recovery.diff` | 中断/恢复后的输入处理 |
| `web-table-pipes.diff` | Markdown 表格渲染 |
| `jsonl-*` | 会话 JSONL 读取、冷读一致性 |
| `tool-schema-*` | 工具参数 schema 校验 |
| `projection-current-state.diff` | 会话投影状态 |
| `brotli-packed-dictionary.diff` | 引擎层体积/性能（非功能阻塞，但说明构建缺失） |

完整 75 项见附录 A。

### 根因判断

`runtime/out/arm64-v8a` 里的 rootfs 是 2026-11-25 03:41 左右的旧构建快照；而 `runtime/patches/pins.json` 在 03:54 及之后又加入了补丁。随后 APK 直接复用了这个旧 `runtime/out`，所以 APK 的 manifest 只有 154 项。`runtime/out` 是构建产物（被 `.gitignore` 忽略），不能跨提交复用。

### 修复步骤

R3 与 R1 使用同一次 runtime 重建；不要分成两次出包。按 §1 的 `runtime/build-runtime.sh arm64-v8a` 重建后，额外验证：

```bash
python3 - <<'PY'
import json
m = json.load(open('runtime/out/arm64-v8a/assets/runtime/manifest.json'))
p = json.load(open('runtime/patches/pins.json'))
assert len(m['dshPatches']) == len(p['targetSets']['android'])
print('patches ok:', len(m['dshPatches']))
PY
```

如果重建后数量仍不是 229，先检查 `runtime/patches/series` 和 `pins.json` 是否在同一工作树/同一提交，不要继续打包。

### 防回归建议

把“manifest 的 `dshPatches` 必须等于 `pins.targetSets.android`”加入 runtime 构建的收尾检查，并在 APK 打包前的 `tooling/build-apk.sh` 做一次同样校验；这条检查能同时抓住“runtime/out 过期”和“pins 与 series 不同步”。

## 4. R4：修正 5 处旧包名常量

APK Manifest 的 applicationId 是 `com.dspro.app`，Kotlin namespace 仍是 `io.github.ccch1mneyyy.dsh_app`。因此：

- **类名/资源前缀**可以继续使用旧 namespace；
- **包身份比较、`PackageManager` 查询、`ComponentName` 的 package 参数、`pm grant` 参数**必须使用 `com.dspro.app`。

### 逐项修复

| 文件与行 | 当前值 | 建议 | 影响 |
|---|---|---|---|
| [SelfUpdatePolicy.kt:30](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/update/privileged/SelfUpdatePolicy.kt#L30) | `const val PACKAGE = "io.github.ccch1mneyyy.dsh_app"` | `val PACKAGE = BuildConfig.APPLICATION_ID`（或至少改为 `com.dspro.app`） | `SelfUpdateApks.kt:42` 永远 `packageMismatch`，Shizuku/root 自更新失败 |
| [PrivilegedProtocol.kt:137](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/background/PrivilegedProtocol.kt#L137) | `const val APP_PACKAGE = "io.github.ccch1mneyyy.dsh_app"` | `val APP_PACKAGE = BuildConfig.APPLICATION_ID` | `PrivilegedDisplayCore.kt:178` 的 `ComponentName` 找不到组件；`2053-2056` 的 `pm grant` 授权旧包名 |
| [SafetyGate.kt:116](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/SafetyGate.kt#L116) | `const val OWN_PACKAGE = "io.github.ccch1mneyyy.dsh_app"` | `val OWN_PACKAGE = BuildConfig.APPLICATION_ID` | `PhoneCore.kt:427` 不过滤自身；`SafetyGate` 的 own-app 规则永不命中，存在读取/操作自身界面的安全缺口 |
| [SystemImeEvidence.kt:18](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/diagnostics/SystemImeEvidence.kt#L18) | `const val APP_PACKAGE = "io.github.ccch1mneyyy.dsh_app"` | `val APP_PACKAGE = BuildConfig.APPLICATION_ID`，并调整第 41 行 regex 初始化 | logcat 的 IME tracker 永远匹配不到 `com.dspro.app`，诊断为空 |
| [BackgroundProbeActivity.kt:143](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/phone/background/BackgroundProbeActivity.kt#L143) | `const val PACKAGE = "io.github.ccch1mneyyy.dsh_app"`，`ACTIVITY` 由它拼出 | `val PACKAGE = BuildConfig.APPLICATION_ID`；`ACTIVITY` 保持 `io.github.ccch1mneyyy.dsh_app.phone.background.BackgroundProbeActivity` 这个 class 名 | `BackgroundInputProbe.kt:81` 的 `ComponentName` 非法，后台输入探针无法启动 |

实现时统一使用 `BuildConfig.APPLICATION_ID`，不要直接写死 `com.dspro.app`（side build 会带 `.test` 后缀）：

```kotlin
import io.github.ccch1mneyyy.dsh_app.BuildConfig

// 原来是 const val，改成 val；如果它被用于 const 拼接，把拼接项也改成 val。
val PACKAGE: String = BuildConfig.APPLICATION_ID
```

`ProbeActivityContract` 建议拆成两个值，避免把 applicationId 当成 class 名前缀：

```kotlin
val PACKAGE: String = BuildConfig.APPLICATION_ID
val ACTIVITY: String = "io.github.ccch1mneyyy.dsh_app.phone.background.BackgroundProbeActivity"
```

### 不要误改的地方

- [LauncherIcons.kt:38](../../app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/icons/LauncherIcons.kt#L38) 的 `PKG` 是给 `LauncherMist` 等 **class 名** 拼前缀，class 仍在旧 namespace，应该保留；`LauncherIconPlugin` 构造 `ComponentName` 时已经使用 `context.packageName`，不要把它改成 applicationId 拼 class 名。
- Manifest 里的 `io.github.ccch1mneyyy.dsh_app.*` action 名是任意 action 字符串，不是包身份，不需要批量替换。
- `TargetContract.ACTIVITY_CLASS` 也是 class 名，保持旧 namespace；只修它调用处的 package 参数。

### 测试补充

当前 [SelfUpdatePolicyTest.kt:11](../../app/android/app/src/test/kotlin/io/github/ccch1mneyyy/dsh_app/update/privileged/SelfUpdatePolicyTest.kt#L11) 用 `SelfUpdatePolicy.PACKAGE` 构造 identity，所以即使常量的值错了，测试仍然通过。修复时至少补：

- 用字面量 `com.dspro.app` 构造 installed/candidate identity，并验证 `validate` 通过；
- 用旧包名 `io.github.ccch1mneyyy.dsh_app` 构造 candidate，验证 `packageMismatch`；
- 对 `ProbeActivityContract` 断言 `ComponentName` 的 package 是 `com.dspro.app`、class 仍是旧 namespace；
- 真机上验证 `pm grant com.dspro.app android.permission.WRITE_SECURE_SETTINGS` 与特权更新流程。

## 5. R5：修复构建版本注入

### 现象

APK 的 `lib/arm64-v8a/libapp.so` 只包含 `1.4.0+1`，没有 `1.4.0+112120501`。这说明 `DSH_APP_VERSION` 没有按 `tooling/build-apk.sh` 的 `--dart-define=DSH_APP_VERSION=$name+$code` 生效，或 APK 不是从该脚本构建的。

### 影响

`AppInfo.version` 的默认值（[app_info.dart:7](../../app/lib/state/app_info.dart#L7)）会显示成 `1.4.0 (1)`。Android 正常会从 `PackageManager` 读到真实 versionName/versionCode，但诊断包、崩溃报告、更新回退路径可能使用错误值，难以定位用户实际安装的构建。

### 修复方向

1. 所有正式包统一走 `tooling/build-apk.sh`，不要用裸 `flutter build apk` 或 Gradle 直接出包。
2. 构建脚本已经传 `DSH_APP_VERSION`；在出包脚本末尾增加校验：
   - 从 APK 中解出 `libapp.so`，确认包含 `1.4.0+<实际 versionCode>`；
   - 或启动设置页读 `AppInfo.displayVersion`，与 `aapt2` 的 versionCode 对账。
3. `local.properties` 只作为 Flutter 构建中间文件，不允许手工保存发布版本号。

## 6. R6：发布脚本跟随 DS Pro 改名

这部分不在 APK 内，但如果用当前脚本发 1.4.0，会出现另一组问题：

- [tooling/release_assets.py:43](../../tooling/release_assets.py#L43) `REPO = "ccch1mneyyy/dsh-go"`：`gh release list`、delta 补丁下载、`update.json` 的 `page` 都会指向上游仓库，而不是 `jeremy-lee-real/ds-pro`。
- [tooling/release_assets.py:159](../../tooling/release_assets.py#L159) `published_apk()` 仍拼 `dsh-go-<tag>-arm64.apk`。
- [tooling/release_assets.py:265](../../tooling/release_assets.py#L265) 输出仍叫 `dsh-go-<version>-<flavor>.apk`。
- [tooling/release_assets.py:316](../../tooling/release_assets.py#L316) Release 标题仍是 `DSH Go <version>`。

### 修复方向

1. 把仓库、产品名、资产前缀抽成常量，例如：
   - `REPO = "jeremy-lee-real/ds-pro"`
   - `PRODUCT = "DS-Pro"`
   - `apk` 资产名 `DS-Pro-<version>-<flavor>.apk`
2. `published_apk` 对旧 `dsh-go-*` 做兼容读取（历史 release），新生成一律 `DS-Pro-*`。
3. `docs/release.md` 中的仓库、资产示例、公开下载桶说明同步更新为 DS Pro；不要继续把上游 `ccch1mneyyy/dsh-go` 当作发布仓库。
4. 生成 `update.json` 后检查 `page`、`assets.*.name` 是否为 DS Pro 仓库和 DS-Pro 命名。

## 7. 建议修复顺序与验收门禁

### 阶段 0：准备

- 备份旧 `runtime/out`、旧 APK 和构建日志到 `D:\备份\dspro-1.4.0-fix-<日期>\`。
- 确认当前工作树是待发布提交，且没有未说明的未提交改动。
- 准备 Linux/WSL/CI 环境用于 `runtime/build-runtime.sh`。

### 阶段 1：runtime + bridge

- 重建 runtime，确认：
  - `manifest.dshPatches` 数量 = `pins.targetSets.android` = 229；
  - rootfs 内 bridge 文件 = 63 个；
  - `node --input-type=module -e "import('./lib/index.js')"` 成功输出 `dsh-go-bridge`。
- 重新打 APK。

### 阶段 2：源码修正

- 修改 §4 的 5 处包名常量；
- 更新对应单元测试，新增旧包名拒绝测试；
- 用 `flutter analyze lib` 和 Kotlin 单元测试确认无回归。

### 阶段 3：版本与构建

- 用 `tooling/build-apk.sh` 出包；
- `aapt2 dump badging` 确认 `com.dspro.app`、`1.4.0`、versionCode 为当前 2026 时间编码；
- `apksigner verify -v --min-sdk-version 21 --print-certs` 确认 v1/v2/v3 全 true 且证书不是 debug；
- 解出 APK rootfs 再跑一遍 §1/§3 的检查。

### 阶段 4：真机验收（必须补）

至少在一台 arm64 Android 真机上执行：

1. 全新安装 APK，首次启动；引擎日志无 `ERR_MODULE_NOT_FOUND`，`/dsh-go/v1/capabilities` 可访问。
2. 打开一次插件页面/Web 模式，确认 `dsh-client-modules` 路由正常。
3. 进行一次模型对话，确认底部脚注显示 `tokens/秒`（如果版本说明承诺该功能）。
4. 用 Shizuku/root 走一次特权自更新，确认不再报 `packageMismatch`。
5. 手机操控自检一次，确认 `PrivilegedDisplayCore` 能找到 `com.dspro.app` 的 self-check Activity；`WRITE_SECURE_SETTINGS` 授权对象正确。
6. 让 Agent 尝试读取/操作 DS Pro 自身界面，确认 own-app 规则拦截。
7. 检查设置 → 关于中的版本号与 `aapt2` 的 versionCode 一致。
8. 安装下一个测试包，确认可以覆盖安装，无 downgrade。

### 阶段 5：发布链路

- 更新 `tooling/release_assets.py` 和 `docs/release.md`；
- 生成 `update.json` 后核对 `page`、资产名、SHA256；
- 按 `docs/release.md` 的正常发布流程上传，不要只跑 `gh release create`。

## 8. 风险与回滚

- **不要先发布再补 runtime**：bridge 缺失是启动路径问题，用户安装后可能直接无法使用；必须重新出包。
- 当前 APK 如果已经发给测试者：后续包必须使用大于 `112120501` 的 versionCode，或者要求测试者卸载；最稳妥是从未安装该包的干净设备开始验证。
- 重建 runtime 会改变 `runtimeVersion` 和 rootfs 哈希；更新路径要按 `RuntimeUpdater` 的兼容流程走，不要手工替换已安装设备上的 rootfs。
- `RuntimeOverlay.ensureChatPreset` 对已有 `id: preset-chat` 是幂等的；重建 rootfs 不需要额外改它，但要确认新 rootfs 的 `etc/dsh-app/dsh-web.patch.yml` 仍然存在。
- 包名常量修复不涉及数据迁移；但如果此前用户安装的是旧包名版本，新包是另一个应用，数据不会自动迁移，这属于既有的换包策略，不是本次修复引入。

## 附录 A：缺失的 75 个 Android 补丁

以下按 `runtime/patches/series` 顺序列出，均存在于当前 `pins.targetSets.android`，但不在 APK 的 `dshPatches` 中：

```text
cordis-effect-setup-retention.diff
cordis-inspect-catalog-on-query.diff
cordis-reflect-empty-notify.diff
piai-mistral-openai-store.diff
client-modules-combo-rebuild.diff
client-modules-manifest-read.diff
client-modules-combo-buffer.diff
client-chunk-empty-path.diff
file-reference-hidden-paths.diff
glob-card-source-retention.diff
file-reference-basename-match.diff
file-reference-ranked-page.diff
file-reference-score-upper-bound.diff
search-card-byte-budget.diff
job-release-producer-cancel.diff
otel-product-transport-lazy.diff
otel-log-transformer-imports.diff
otel-stable-attributes-imports.diff
skill-catalog-frontmatter-retention.diff
subprocess-latest-chunk.diff
plugin-manager-execa-lazy.diff
read-window-source-retention.diff
session-cold-unused-fingerprint.diff
sqlite-highlight-byte-count.diff
jsonl-decoder-stream-buffer.diff
tool-author-annotation-keys.diff
tool-schema-keyword-types.diff
tool-schema-intrinsic-source.diff
tool-schema-rule-pair-fields.diff
tool-schema-local-intrinsic-identity.diff
jsonl-header-first-read.diff
jsonl-frozen-live-event.diff
jsonl-identical-cold-read.diff
config-editor-empty-layer-copy.diff
schedule-task-schema-on-demand.diff
schedule-private-scope.diff
plugin-compatibility-exact-version.diff
profile-sibling-package-lookup.diff
profile-runtime-version-validation.diff
profile-runtime-version-preflight.diff
profile-telemetry-compose-on-opt-out.diff
messages-usage-evidence.diff
piai-usage-evidence.diff
piai-tool-call-id.diff
piai-bedrock-usage-evidence.diff
empty-tool-name-replay.diff
piai-dashscope-system-role.diff
companion-phone-memory-request.diff
companion-auxiliary-single-request.diff
companion-chat-usage-receipts.diff
companion-task-approval-turn.diff
companion-task-approval-cause.diff
companion-notes-files.diff
companion-task-storage.diff
companion-public-lookup-observer.diff
companion-lookup-answer-window.diff
ohos-api-gateway-idle.diff
companion-find-drafts-files.diff
companion-read-file-capacity.diff
companion-compare-output-window.diff
companion-screen-image.diff
companion-screen-piai-image.diff
companion-agent-model-call.diff
office-parent-font-import.diff
companion-receipt-file-bytes.diff
web-table-pipes.diff
ohos-web-converter-lazy.diff
office-converter-lazy.diff
office-data-buffer-scope.diff
input-recovery.diff
ohos-client-hmr-idle.diff
ohos-skill-root-events.diff
ohos-piai-empty-models.diff
projection-current-state.diff
brotli-packed-dictionary.diff
```

其中 companion/ohos/office 相关补丁对 DS Pro 可能不启用对应功能，但 `targetSets.android` 仍明确包含它们；构建应以 `pins.json` 为准，不应靠“功能没用到”跳过。若 DS Pro 确实要裁剪这些功能，应单独修改 `targetSets.android` 并重新记录 pin，而不是让 APK 的 manifest 与声明不一致。

## 附录 B：本次检查记录

| 检查 | 结果 |
|---|---|
| `aapt2 dump badging dist/DS-Pro-1.4.0-arm64.apk` | `com.dspro.app`, `versionCode=112120501`, `versionName=1.4.0`, minSdk 26, targetSdk 28 |
| `apksigner verify -v --min-sdk-version 21 --print-certs` | v1/v2/v3 通过，证书 `CN=DS Pro`，不是 debug |
| APK zip 完整性 | `ZipFile.testzip()` 返回 None |
| `python3 tooling/check_apk_jni.py` | `APK JNI class definitions preserved` |
| APK 内 `assets/runtime/manifest.json` | `dshPatches=154` |
| `runtime/patches/pins.json` `targetSets.android` | 229 |
| `rtbuild.select_dsh_patches(..., 'android')` | 229 |
| APK bridge 文件数 | 36 |
| 源码 bridge 文件数 | 63 个运行文件（总 64 含 `package-lock.json`） |
| 解包 bridge Node 导入 | `ERR_MODULE_NOT_FOUND`（`task-service.js`） |
| `flutter analyze lib` | No issues found |
| 真机安装/启动 | 未执行（`adb devices` 为空） |

## 附录 C：相关关键文件

- APK：`dist/DS-Pro-1.4.0-arm64.apk`
- 运行时 manifest：`runtime/out/arm64-v8a/assets/runtime/manifest.json`
- 补丁清单：`runtime/patches/pins.json`
- bridge 源码：`runtime/bridge/dsh-go-bridge/`
- APK 构建脚本：`tooling/build-apk.sh`
- 版本号规则：`tooling/build_number.py`
- APK 构建配置：`app/android/app/build.gradle.kts`
- 包名常量：`app/android/app/src/main/kotlin/io/github/ccch1mneyyy/dsh_app/`
- 发布脚本：`tooling/release_assets.py`
