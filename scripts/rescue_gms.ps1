#requires -Version 5.1
<#
.SYNOPSIS
  纯 ADB/Root 急救脚本：一键恢复退出超级省电后卡在 DISABLED(2) 状态的 GMS 全家桶
#>
param(
    [string]$Serial = ""
)

$ErrorActionPreference = "Stop"

function Invoke-Adb {
    param([string[]]$AdbArgs)
    if ($Serial) { & adb -s $Serial @AdbArgs } else { & adb @AdbArgs }
}

$devOut = Invoke-Adb @("get-state") 2>&1
if ($LASTEXITCODE -ne 0 -or ($devOut -notmatch "device")) {
    throw "ADB 设备未就绪：$devOut"
}

$rescueSh = @'
mode=$(settings get system power_supersave_mode_open 2>/dev/null)
echo "当前 power_supersave_mode_open = ${mode:-0}"
if [ "$mode" = "1" ]; then
  echo "[警告] 当前仍处于超级省电模式，建议先退出超级省电再执行恢复。"
fi

PKGS="
com.android.vending
com.google.android.gms
com.google.android.gsf
com.google.android.syncadapters.contacts
com.google.android.backuptransport
com.google.android.onetimeinitializer
com.google.android.partnersetup
com.google.android.configupdater
com.google.android.ext.services
com.google.android.ext.shared
com.google.android.printservice.recommendation
"

fixed=0
for pkg in $PKGS; do
  if pm list packages -d --user 0 | grep -qx "package:$pkg"; then
    echo "[修复] $pkg 处于停用态 -> pm default-state --user 0"
    pm default-state --user 0 "$pkg"
    fixed=$((fixed + 1))
  elif pm list packages -e --user 0 | grep -qx "package:$pkg"; then
    echo "[正常] $pkg (ENABLED)"
  else
    echo "[跳过] $pkg (未安装)"
  fi
done

echo "=== 汇总 ==="
echo "共修复包数量：$fixed"
exit
'@ -replace "`r", ""

if ($Serial) {
    $rescueSh | & adb -s $Serial shell su
} else {
    $rescueSh | & adb shell su
}
