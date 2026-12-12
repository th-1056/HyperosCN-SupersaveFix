# HyperosCN-SupersaveFix

[English](#english) | [技术逆向细节](docs/diagnosis.md)

一个极轻量的 **LSPosed / Xposed** 模块（约 17 KB），用于修复**小米国行 HyperOS / MIUI 超级省电模式与 Google Play 服务（GMS）的兼容性故障**。

---

## 为什么会出问题？

在国行 HyperOS（以及移植国行安全中心的第三方 ROM）中，手机管家（`com.miui.securitycenter`）的超级省电策略 `disablepkg policy` 在进入超级省电时，会对 **11 个 Google 核心包**（含 `com.google.android.gms`、`com.google.android.gsf`、`com.android.vending`、`com.google.android.ext.shared` 等）直接调用系统特权级停用：

```java
PackageManager.setApplicationEnabledSetting(pkg, COMPONENT_ENABLED_STATE_DISABLED /* 2 */, DONT_KILL_APP);
ActivityManager.forceStopPackage(pkg);
```

实际逆向（基于 HyperOS 3 / `SecurityCenter 12.8.8`）发现了三处直接引发社区高频问题的缺陷：

1. **系统级停用（状态码 `2`）导致弹窗且设置页无法手动启用**：超级省电期间任意组件调用 GMS 都会反复弹出“Google Play 服务已停用”；一旦退出未恢复，系统应用详情页因为权限级别限制，不会显示可点击的「启用」按钮。
2. **退出兜底恢复循环漏掉整个 GMS 集合**：安全中心在退出超级省电末尾写了一段防恢复失败的兜底扫描，但该循环只遍历了小爱同学与系统广告，遗漏了整个 11 包 GMS 集合。
3. **异常退出后再次进入会覆盖旧备份**：如果上次在超级省电中关机或进程崩溃，再次进入时会用新的空集合覆盖 `sp_superpower.xml` 中原有的 GMS 恢复名单，此后即使正常退出也无法自动恢复。

完整 Smali 逆向分析见 [docs/diagnosis.md](docs/diagnosis.md)。

---

## 模块原理（双层防护）

本模块作用域仅需勾选 **手机管家（`com.miui.securitycenter`）**，通过两层机制使国行超级省电跳过停用 GMS（行为与国际版 HyperOS 对齐）：

1. **结构校验直连层**：在安全中心各进程加载时，对 `disablepkg policy` 做严格的类签名校验（静态 GMS 集合 + MIUI 集合 / `name()` 方法），确认匹配后清空其静态 GMS 集合并 Hook 进入与判定方法，连 `sp_superpower.xml` 都不写入 GMS 备份键。
2. **更新自适配兜底层**：同步拦截安全中心进程内的 `ApplicationPackageManager.setApplicationEnabledSetting` 与 `ActivityManager.forceStopPackage`。即便未来安全中心升级后混淆类名变化，只要调用栈命中 `disablepkg policy` 或 `SuperPowerLauncherActivity` 线程，依然会在现场拦截并动态清空新版类的 GMS 静态集合。同时显式放行设置页 `com.miui.googlebase`，**不影响你在系统设置里手动开关「谷歌基础服务」**。

---

## 安装与使用

### 1. 直接安装（推荐）
1. 从 **Releases** 页面下载 `HyperosCN-SupersaveFix-vX.Y.Z.apk` 并直接安装；
2. 打开 **LSPosed / Vector** 管理器，启用 `HyperosCN-SupersaveFix`；
3. 确认作用域已勾选 **手机管家（`com.miui.securitycenter`）**（默认已通过 `xposedscope` 推荐）；
4. 强行停止一次「手机管家」（或重启手机）使其注入生效。

### 2. 验证是否生效
开启一次超级省电再退出，可用 `adb logcat -d -s HyperosCN-SupersaveFix:*` 查看日志：

```text
Loaded in process=com.miui.securitycenter.remote
Direct patch applied on W8.d (cleared 11 GMS packages from static set).
Runtime fallback hooks installed (directHit=true).
SuperPower enter (W8.d.b): GMS packages skipped (extraCleared=0).
```

### 3. 配套急救与回滚脚本（可选）
- **如果安装模块前 GMS 已经卡死在“已停用”且设置页没有启用按钮**：连接 ADB（需 Root）运行一键急救脚本即可无损拉回全部 Google 包：
  - Windows：`pwsh -File scripts/rescue_gms.ps1`
  - Linux / macOS：`bash scripts/rescue_gms.sh`
- **命令行自动安装（适配 Vector CLI）**：`pwsh -File scripts/install.ps1 -ApkPath <APK路径>`
- **一键回滚卸载**：`pwsh -File scripts/rollback.ps1`

---

## 自行编译（零 Android Studio 工程依赖）

项目内置了编译期 Xposed API stub，仅需 JDK 11+ 与 Android SDK（`platform-35` + `build-tools`）即可直接构建：

- **Linux / macOS**：
  ```bash
  export ANDROID_HOME=/path/to/android-sdk
  bash scripts/build.sh
  ```
- **Windows**：
  ```powershell
  pwsh -File scripts/build.ps1
  ```

编译产物位于 `build/HyperosCN-SupersaveFix.apk`。

---

## 已验证环境

- 小米 15（`dada`）— HyperOS 3（`OS3.0.7.0.WOCCNXM` / Android 16），`SecurityCenter 12.8.8`，SukiSU Ultra + Zygisk Next + Vector (LSPosed)
- 完整进出超级省电实测：`com.google.android.gms` 主进程全程存活未被停用/强杀，退出后全部 7 个已安装 GMS 包保持 `ENABLED`，`sp_superpower.xml` 无残留，`dropbox` 零崩溃。

---

## English

**HyperosCN-SupersaveFix** is a lightweight (~17 KB) LSPosed / Xposed module that fixes the compatibility issue between **Xiaomi HyperOS CN (China ROM) Ultra Battery Saver** and **Google Play Services (GMS)**.

### What It Fixes
On China ROM HyperOS (and ROMs porting China SecurityCenter), entering Ultra Battery Saver triggers `disablepkg policy` in `com.miui.securitycenter`, which calls `PackageManager.setApplicationEnabledSetting(pkg, DISABLED, DONT_KILL_APP)` and `forceStopPackage(pkg)` on 11 Google core packages (`com.google.android.gms`, `com.google.android.gsf`, `com.android.vending`, etc.). Because of state-restore bugs in SecurityCenter (missing GMS fallback restore loop and backup-set overwrite on abnormal re-entry), exiting Ultra Battery Saver frequently leaves GMS permanently disabled with no "Enable" button in Settings.

### How It Works
- **Scope**: `com.miui.securitycenter` only.
- **Direct Structural Patch**: Validates the obfuscated `disablepkg policy` class by static field & method signatures and clears its static GMS package set (matching Global HyperOS behavior).
- **Update-Resilient Runtime Fallback**: Hooks `ApplicationPackageManager.setApplicationEnabledSetting` and `ActivityManager.forceStopPackage` inside `com.miui.securitycenter` to catch renamed classes across future SecurityCenter updates, while explicitly allowing manual toggles from `com.miui.googlebase` (Settings → Google Basic Services).
- **Rescue Scripts**: Includes standalone ADB+root rescue scripts (`scripts/rescue_gms.ps1` / `scripts/rescue_gms.sh`) to recover already-stuck GMS packages without needing LSPosed.

### License
[MIT License](LICENSE) © 2026 th-1056
