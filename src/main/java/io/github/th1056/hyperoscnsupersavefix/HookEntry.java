package io.github.th1056.hyperoscnsupersavefix;

import android.content.pm.PackageManager;
import android.util.Log;

import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.Set;

import de.robv.android.xposed.IXposedHookLoadPackage;
import de.robv.android.xposed.XC_MethodHook;
import de.robv.android.xposed.XposedBridge;
import de.robv.android.xposed.XposedHelpers;
import de.robv.android.xposed.callbacks.XC_LoadPackage;

/**
 * HyperosCN-SupersaveFix
 *
 * 阻止小米国行 HyperOS / MIUI 安全中心 (com.miui.securitycenter) 的超级省电策略
 * `disablepkg policy` 在进入超级省电模式时对 GMS 全家桶执行系统级停用
 * (`PackageManager.setApplicationEnabledSetting(pkg, COMPONENT_ENABLED_STATE_DISABLED, ...)`)
 * 与强杀 (`ActivityManager.forceStopPackage(pkg)`)，使其行为与国际版一致，
 * 从源头避免超级省电期间 GMS 报错弹窗以及退出后 GMS 残留停用态、设置页无启用按钮的问题。
 *
 * 双层防护设计：
 *  1) 结构校验直连层：启动时校验已知基线类（SecurityCenter 12.8.8 为 `W8.d`）的类签名，
 *     命中后直接清空其静态 GMS 集合并 Hook 进入与判定方法，连 `sp_superpower.xml` 都不写入 GMS 记录。
 *  2) 更新自适配兜底层：监听安全中心进程内的 `ApplicationPackageManager.setApplicationEnabledSetting`
 *     与 `ActivityManager.forceStopPackage`。即便未来安全中心更新导致混淆类名改变，
 *     只要调用栈命中 `disablepkg policy` 或 `SuperPowerLauncherActivity` 线程
 *     （同时显式放行设置页 `com.miui.googlebase` 的手动开关），依然会在现场拦截停用并动态清空对应类的 GMS 集合。
 */
public final class HookEntry implements IXposedHookLoadPackage {

    private static final String TAG = "HyperosCN-SupersaveFix";
    private static final String TARGET_PKG = "com.miui.securitycenter";
    private static final String KNOWN_POLICY_CLASS = "W8.d";
    private static final String SUPERPOWER_THREAD_NAME = "SuperPowerLauncherActivity";

    /**
     * 安全中心 `disablepkg policy` 硬编码的 11 个 Google 组件包名。
     */
    private static final Set<String> GMS_PACKAGES = Collections.unmodifiableSet(new HashSet<>(Arrays.asList(
            "com.android.vending",
            "com.google.android.gms",
            "com.google.android.gsf",
            "com.google.android.syncadapters.contacts",
            "com.google.android.backuptransport",
            "com.google.android.onetimeinitializer",
            "com.google.android.partnersetup",
            "com.google.android.configupdater",
            "com.google.android.ext.services",
            "com.google.android.ext.shared",
            "com.google.android.printservice.recommendation"
    )));

    private static final ThreadLocal<String> LAST_BLOCKED_PKG = new ThreadLocal<>();
    private static final ThreadLocal<Long> LAST_BLOCKED_TIME = new ThreadLocal<>();

    @Override
    public void handleLoadPackage(XC_LoadPackage.LoadPackageParam lpparam) {
        if (!TARGET_PKG.equals(lpparam.packageName)) {
            return;
        }

        logInfo("Loaded in process=" + lpparam.processName);

        boolean directHit = tryPatchKnownPolicyClass(lpparam.classLoader);
        installRuntimeFallbackHooks(lpparam.classLoader, directHit);
    }

    private boolean tryPatchKnownPolicyClass(ClassLoader cl) {
        try {
            Class<?> cls = XposedHelpers.findClassIfExists(KNOWN_POLICY_CLASS, cl);
            if (cls == null) {
                logInfo("Known class " + KNOWN_POLICY_CLASS + " not found; relying on runtime fallback.");
                return false;
            }
            if (!isDisablePkgPolicyClass(cls)) {
                logInfo("Class " + KNOWN_POLICY_CLASS + " signature mismatch; relying on runtime fallback.");
                return false;
            }

            int cleared = clearGmsSetField(cls);
            hookPolicyEnterMethods(cls);
            logInfo("Direct patch applied on " + cls.getName() + " (cleared " + cleared + " GMS packages from static set).");
            return true;
        } catch (Throwable t) {
            logError("Direct patch failed; fallback remains active.", t);
            return false;
        }
    }

    private boolean isDisablePkgPolicyClass(Class<?> cls) {
        boolean hasGmsSet = false;
        boolean hasMiuiSet = false;
        boolean hasPolicyNameMethod = false;

        try {
            for (Field f : cls.getDeclaredFields()) {
                if (!Modifier.isStatic(f.getModifiers()) || !Set.class.isAssignableFrom(f.getType())) {
                    continue;
                }
                f.setAccessible(true);
                Object val = f.get(null);
                if (val instanceof Set<?>) {
                    Set<?> set = (Set<?>) val;
                    if (set.contains("com.google.android.gms") && set.contains("com.android.vending")) {
                        hasGmsSet = true;
                    }
                    if (set.contains("com.miui.voiceassist") || set.contains("com.miui.systemAdSolution")) {
                        hasMiuiSet = true;
                    }
                }
            }
            for (Method m : cls.getDeclaredMethods()) {
                if ("name".equals(m.getName())
                        && m.getParameterTypes().length == 0
                        && String.class.equals(m.getReturnType())) {
                    hasPolicyNameMethod = true;
                    break;
                }
            }
        } catch (Throwable t) {
            logError("Signature check error for " + cls.getName(), t);
            return false;
        }

        return hasGmsSet && (hasMiuiSet || hasPolicyNameMethod);
    }

    private boolean looksLikeDisablePkgPolicy(Class<?> cls) {
        if (isDisablePkgPolicyClass(cls)) {
            return true;
        }
        try {
            boolean hasMiuiSet = false;
            boolean hasNameMethod = false;
            for (Field f : cls.getDeclaredFields()) {
                if (Modifier.isStatic(f.getModifiers()) && Set.class.isAssignableFrom(f.getType())) {
                    f.setAccessible(true);
                    Object val = f.get(null);
                    if (val instanceof Set<?>) {
                        Set<?> set = (Set<?>) val;
                        if (set.contains("com.miui.voiceassist") || set.contains("com.miui.systemAdSolution")) {
                            hasMiuiSet = true;
                        }
                    }
                }
            }
            for (Method m : cls.getDeclaredMethods()) {
                if ("name".equals(m.getName())
                        && m.getParameterTypes().length == 0
                        && String.class.equals(m.getReturnType())) {
                    hasNameMethod = true;
                    break;
                }
            }
            return hasMiuiSet && hasNameMethod;
        } catch (Throwable ignored) {
            return false;
        }
    }

    private int clearGmsSetField(Class<?> cls) {
        int removed = 0;
        try {
            for (Field f : cls.getDeclaredFields()) {
                if (!Modifier.isStatic(f.getModifiers()) || !Set.class.isAssignableFrom(f.getType())) {
                    continue;
                }
                f.setAccessible(true);
                Object val = f.get(null);
                if (val instanceof Set<?>) {
                    Set<?> set = (Set<?>) val;
                    if (set.contains("com.google.android.gms") || set.contains("com.android.vending")) {
                        removed = set.size();
                        set.clear();
                    }
                }
            }
        } catch (Throwable t) {
            logError("Failed to clear GMS set on " + cls.getName(), t);
        }
        return removed;
    }

    private void hookPolicyEnterMethods(final Class<?> cls) {
        for (Method m : cls.getDeclaredMethods()) {
            if (Modifier.isStatic(m.getModifiers())) {
                continue;
            }
            Class<?>[] params = m.getParameterTypes();
            if (Modifier.isPublic(m.getModifiers())
                    && params.length == 1
                    && params[0] == boolean.class
                    && m.getReturnType() == void.class) {
                XposedBridge.hookMethod(m, new XC_MethodHook() {
                    @Override
                    protected void beforeHookedMethod(MethodHookParam param) {
                        int extraCleared = clearGmsSetField(cls);
                        logInfo("SuperPower enter (" + cls.getName() + "." + m.getName()
                                + "): GMS packages skipped (extraCleared=" + extraCleared + ").");
                    }
                });
            } else if (Modifier.isPrivate(m.getModifiers())
                    && params.length == 0
                    && m.getReturnType() == boolean.class) {
                XposedBridge.hookMethod(m, new XC_MethodHook() {
                    @Override
                    protected void beforeHookedMethod(MethodHookParam param) {
                        param.setResult(Boolean.FALSE);
                    }
                });
            }
        }
    }

    private void installRuntimeFallbackHooks(final ClassLoader cl, boolean directHit) {
        try {
            Class<?> appPmClass = XposedHelpers.findClass("android.app.ApplicationPackageManager", cl);
            XposedBridge.hookAllMethods(appPmClass, "setApplicationEnabledSetting", new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    if (param.args == null || param.args.length < 2) {
                        return;
                    }
                    if (!(param.args[0] instanceof String) || !(param.args[1] instanceof Integer)) {
                        return;
                    }
                    String pkg = (String) param.args[0];
                    int newState = (Integer) param.args[1];
                    if (newState != PackageManager.COMPONENT_ENABLED_STATE_DISABLED) {
                        return;
                    }
                    if (!GMS_PACKAGES.contains(pkg)) {
                        return;
                    }

                    StackTraceElement[] stack = Thread.currentThread().getStackTrace();
                    String callerPolicyClass = findSuperPowerCaller(stack, cl);
                    if (callerPolicyClass == null) {
                        return;
                    }

                    param.setResult(null);
                    LAST_BLOCKED_PKG.set(pkg);
                    LAST_BLOCKED_TIME.set(System.currentTimeMillis());
                    logInfo("[Fallback] Blocked SuperPower (" + callerPolicyClass
                            + ") from disabling " + pkg);

                    try {
                        Class<?> policyCls = XposedHelpers.findClassIfExists(callerPolicyClass, cl);
                        if (policyCls != null) {
                            int cleared = clearGmsSetField(policyCls);
                            if (cleared > 0) {
                                logInfo("[Fallback] Dynamically cleared " + cleared
                                        + " GMS packages on " + callerPolicyClass);
                            }
                        }
                    } catch (Throwable ignored) {
                    }
                }
            });

            Class<?> amClass = XposedHelpers.findClass("android.app.ActivityManager", cl);
            XposedBridge.hookAllMethods(amClass, "forceStopPackage", new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    if (param.args == null || param.args.length < 1 || !(param.args[0] instanceof String)) {
                        return;
                    }
                    String pkg = (String) param.args[0];
                    if (!GMS_PACKAGES.contains(pkg)) {
                        return;
                    }
                    String lastPkg = LAST_BLOCKED_PKG.get();
                    Long lastTime = LAST_BLOCKED_TIME.get();
                    if (pkg.equals(lastPkg) && lastTime != null
                            && (System.currentTimeMillis() - lastTime) < 2000L) {
                        param.setResult(null);
                        logInfo("[Fallback] Skipped follow-up forceStopPackage for " + pkg);
                    }
                }
            });

            logInfo("Runtime fallback hooks installed (directHit=" + directHit + ").");
        } catch (Throwable t) {
            logError("Failed to install runtime fallback hooks.", t);
        }
    }

    private String findSuperPowerCaller(StackTraceElement[] stack, ClassLoader cl) {
        if (stack == null) {
            return null;
        }
        String matchedPolicyClass = null;
        boolean onSuperPowerThread = SUPERPOWER_THREAD_NAME.equals(Thread.currentThread().getName());
        boolean sawSuperPowerFrame = false;

        for (StackTraceElement el : stack) {
            String cn = el.getClassName();
            if (cn == null) {
                continue;
            }
            if (cn.startsWith("com.miui.googlebase.")) {
                return null;
            }
            if (cn.startsWith("com.miui.superpower.")) {
                sawSuperPowerFrame = true;
            }
            if (cn.startsWith("android.")
                    || cn.startsWith("java.")
                    || cn.startsWith("dalvik.")
                    || cn.startsWith("de.robv.")
                    || cn.startsWith("io.github.th1056.")) {
                continue;
            }
            if (matchedPolicyClass == null) {
                Class<?> candidate = XposedHelpers.findClassIfExists(cn, cl);
                if (candidate != null && looksLikeDisablePkgPolicy(candidate)) {
                    matchedPolicyClass = cn;
                }
            }
        }

        if (matchedPolicyClass != null) {
            return matchedPolicyClass;
        }
        if (onSuperPowerThread || sawSuperPowerFrame) {
            return SUPERPOWER_THREAD_NAME;
        }
        return null;
    }

    private static void logInfo(String msg) {
        Log.i(TAG, msg);
        XposedBridge.log("[" + TAG + "] " + msg);
    }

    private static void logError(String msg, Throwable t) {
        Log.e(TAG, msg, t);
        XposedBridge.log("[" + TAG + "] ERROR: " + msg + " -> " + t);
    }
}
