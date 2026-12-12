#requires -Version 5.1
<#
.SYNOPSIS
  一键回滚并卸载 HyperosCN-SupersaveFix，恢复安全中心原厂行为
#>
param(
    [string]$Serial = ""
)

$ErrorActionPreference = "Stop"
$modPkg = "io.github.th1056.hyperoscnsupersavefix"

function Invoke-Adb {
    param([string[]]$AdbArgs)
    if ($Serial) { & adb -s $Serial @AdbArgs } else { & adb @AdbArgs }
}

function Invoke-AdbSu {
    param([string]$Script)
    $clean = ($Script -replace "`r", "") + "`nexit`n"
    if ($Serial) { $clean | & adb -s $Serial shell su } else { $clean | & adb shell su }
}

$devOut = Invoke-Adb @("get-state") 2>&1
if ($LASTEXITCODE -ne 0 -or ($devOut -notmatch "device")) {
    throw "ADB 设备未就绪：$devOut"
}

$disableSh = @"
if [ -x /data/adb/lspd/cli ]; then
  /data/adb/lspd/cli modules disable $modPkg 2>/dev/null || true
  /data/adb/lspd/cli scope rm $modPkg com.miui.securitycenter/0 2>/dev/null || true
fi
"@
Invoke-AdbSu $disableSh

Invoke-Adb @("uninstall", $modPkg) | Out-Null

$restartSh = @'
am force-stop com.miui.securitycenter
sleep 1
pm list packages | grep hyperoscnsupersavefix || echo "APK 已卸载，安全中心已恢复原厂逻辑。"
'@
Invoke-AdbSu $restartSh
