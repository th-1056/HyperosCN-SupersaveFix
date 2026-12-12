# HyperOS 超级省电模式与 GMS 冲突逆向分析

本文记录对小米国行 HyperOS 3（`OS3.0.7.0.WOCCNXM` / Android 16）内置的 `com.miui.securitycenter`（v12.8.8-261028.0.1）与 `com.miui.powerkeeper`（v4.2.00）的静态反汇编分析结论。

---

## 一、 核心调用链

超级省电模式的策略调度器位于 `com.miui.securitycenter` 的 `SuperPowerSaveManager`（12.8.8 混淆类名 `LV8/m`），共注册 10 个策略，其中负责停用系统包的策略为 **`disablepkg policy`（混淆类名 `LW8/d`）**。

### 1. 静态包集合与触发判定（`LW8/d`）
- 集合 `c`（MIUI 系统组件）：
  - `com.miui.voiceassist`（版本号大于 `0x122e3878` 时跳过）
  - `com.miui.systemAdSolution`
- 集合 `d`（11 个 Google 组件）：
  - `com.android.vending`
  - `com.google.android.gms`
  - `com.google.android.gsf`
  - `com.google.android.syncadapters.contacts`
  - `com.google.android.backuptransport`
  - `com.google.android.onetimeinitializer`
  - `com.google.android.partnersetup`
  - `com.google.android.configupdater`
  - `com.google.android.ext.services`
  - `com.google.android.ext.shared`
  - `com.google.android.printservice.recommendation`
- 静态初始化末尾调用 `LV8/a.r(d)`：国行版为空实现（保留给国际版构建清空 `d` 集合的钩子）。
- 判定函数 `LW8/d.f()`：
  - 若 `!Build.IS_INTERNATIONAL_BUILD && "1".equals(SystemProperties.get("ro.miui.has_gmscore"))`，直接返回 `true`；
  - 若检测到 Play 商店或 Google 应用已安装（`Lc5/a.e()`），也返回 `true`。

---

## 二、 三处直接导致故障的代码缺陷

### 缺陷 1：写入系统级状态码 `COMPONENT_ENABLED_STATE_DISABLED (2)`
进入超级省电时，`LW8/d.g(String, ActivityManager)` 对每个目标包执行：
```java
pm.setApplicationEnabledSetting(pkg, 2 /* COMPONENT_ENABLED_STATE_DISABLED */, 1 /* DONT_KILL_APP */);
am.forceStopPackage(pkg);
```
Android 区分系统特权停用（`2`）与用户停用（`3`）。一旦退出超级省电时恢复失败，普通用户进入系统「应用详情」页将看不到可用的「启用」按钮。

### 缺陷 2：退出兜底恢复循环遗漏了 `d` 集合（`LW8/d.e()`）
`e()` 在从 `sp_superpower.xml` 读取备份并恢复之后，附带了一段防止 `SharedPreferences` 异常的兜底检查（输出日志 `"disable(" + pkg + ") not restore state"`），强制将仍被停用的包恢复为 `DEFAULT (0)`。但该循环只遍历 `LW8/d.c`，完全遗漏了 `LW8/d.d`。

### 缺陷 3：异常重入覆盖既有 GMS 备份列表（`LW8/d.b(boolean)`）
若上次超级省电因电量耗尽关机或安全中心崩溃未正常退出，`pref_key_superpower_disabled_state` 保持 `true`。再次进入 `b()` 时：
1. 新建两个空的 `HashSet`（`v0`、`v1`）准备收集本次备份；
2. 检测到 `pref_key_superpower_disabled_state == true` 时，从待处理集合 `v2` 中剔除了上次已备份的包，却没有把旧备份载入 `v0`/`v1`；
3. 只要 `v2` 中仍有任意其他包进入停用循环，`editor.putStringSet(..., v0/v1).commit()` 就会直接覆盖掉 `sp_superpower.xml` 中原有的 GMS 备份列表，导致 GMS 永久失去自动恢复记录。

---

## 三、 周边排查说明

- **`com.miui.powerkeeper`（`GmsObserver`）**：在日常模式下根据 Google 服务器可达性控制 GMS 及关联应用的唤醒锁（`wakelock block`），不负责在超级省电模式中停用 GMS 安装包。
- **`com.miui.securitycenter`（`GmsModelUtils` / `Lz8/g`）**：存在“开启 `ro.miui.has_gmscore` 超过 7 天且未安装任何 Google 应用时自动关闭谷歌基础服务”的规则；只要安装了 Play 商店或任一 Google 应用即不会触发。

---

## 四、 `HyperosCN-SupersaveFix` 双层修复设计

1. **直接结构匹配层**：校验 `W8.d` 是否同时具备含 `com.google.android.gms` + `com.android.vending` 的静态 `Set` 与含 `com.miui.voiceassist` / `com.miui.systemAdSolution` 的静态 `Set`（或 `name()` 方法），校验通过后直接清空 GMS 静态 `Set` 并 Hook `b(boolean)` 与 `f()`，避免向 `sp_superpower.xml` 写入任何 GMS 备份项。
2. **运行时更新自适配兜底层**：Hook `ApplicationPackageManager.setApplicationEnabledSetting` 与 `ActivityManager.forceStopPackage`。仅当包名属于上述 11 个 GMS 组件、目标状态为 `DISABLED (2)` 且调用栈命中 `disablepkg policy` 类特征或 `SuperPowerLauncherActivity` 线程时拦截，并显式放行 `com.miui.googlebase.*` 以保留用户在系统设置里手动开关「谷歌基础服务」的能力。
