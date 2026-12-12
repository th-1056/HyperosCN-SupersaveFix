#requires -Version 5.1
<#
.SYNOPSIS
  安装 HyperosCN-SupersaveFix.apk；如设备装有 Vector (LSPosed) CLI 则自动启用并绑定作用域
#>
param(
    [string]$Serial = "",
    [string]$ApkPath = "",
    [switch]$SkipBuild
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
if (-not $ApkPath) {
    $ApkPath = Join-Path $repoRoot "build\HyperosCN-SupersaveFix.apk"
}
$modPkg      = "io.github.th1056.hyperoscnsupersavefix"
$targetScope = "com.miui.securitycenter/0"

function Invoke-Adb {
    param([string[]]$AdbArgs)
    if ($Serial) { & adb -s $Serial @AdbArgs } else { & adb @AdbArgs }
}

function Invoke-AdbSu {
    param([string]$Script)
    $clean = ($Script -replace "`r", "") + "`nexit`n"
    if ($Serial) { $clean | & adb -s $Serial shell su } else { $clean | & adb shell su }
}

if (-not $SkipBuild -and -not (Test-Path $ApkPath)) {
    & (Join-Path $PSScriptRoot "build.ps1")
}
if (-not (Test-Path $ApkPath)) {
    throw "未找到 APK：$ApkPath（请先运行 scripts/build.ps1 或从 Release 下载后用 -ApkPath 指定）"
}

Write-Host "[1/3] 校验 ADB 连接..." -ForegroundColor Cyan
$devOut = Invoke-Adb @("get-state") 2>&1
if ($LASTEXITCODE -ne 0 -or ($devOut -notmatch "device")) {
    throw "ADB 设备未就绪：$devOut（多台设备请传 -Serial）"
}

Write-Host "[2/3] 安装 APK..." -ForegroundColor Cyan
Invoke-Adb @("install", "-r", $ApkPath)
if ($LASTEXITCODE -ne 0) { throw "APK 安装失败" }

Write-Host "[3/3] 配置 LSPosed / Vector 作用域并重启安全中心..." -ForegroundColor Cyan
$setupSh = @"
if [ -x /data/adb/lspd/cli ]; then
  /data/adb/lspd/cli modules enable $modPkg
  /data/adb/lspd/cli scope set $modPkg $targetScope
  /data/adb/lspd/cli modules ls | grep -E "$modPkg|Name" || true
  /data/adb/lspd/cli scope ls $modPkg || true
  am force-stop com.miui.securitycenter
  sleep 1
  echo "Vector CLI 自动启用完成，安全中心已重启。"
else
  echo "未检测到 /data/adb/lspd/cli，请在 LSPosed 管理器中手动启用 HyperosCN-SupersaveFix 并勾选「手机管家 (com.miui.securitycenter)」，然后重启手机管家。"
fi
"@
Invoke-AdbSu $setupSh
