#requires -Version 5.1
<#
.SYNOPSIS
  在 Windows 上编译并签名 HyperosCN-SupersaveFix.apk（零 Gradle / 零 Android Studio 工程依赖）
.DESCRIPTION
  自动定位本机 JDK 与 Android SDK (ANDROID_HOME / ANDROID_SDK_ROOT / %LOCALAPPDATA%\Android\Sdk)，
  也支持通过 -ToolsDir 指向包含 android.jar / r8.jar / aapt2.exe / apksig.jar 的离线工具目录。
#>
param(
    [string]$ToolsDir = "",
    [string]$KeystorePath = "",
    [string]$KeyAlias = "hyperoscnsupersavefix",
    [string]$StorePass = "android",
    [string]$KeyPass = "android"
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$buildDir = Join-Path $repoRoot "build"

function Resolve-JdkBin {
    $fromPath = Get-Command javac.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue
    $candidates = @(
        $(if ($fromPath) { Split-Path -Parent $fromPath }),
        $(if ($env:JAVA_HOME) { Join-Path $env:JAVA_HOME "bin" })
    )
    foreach ($dir in $candidates) {
        if ($dir -and (Test-Path (Join-Path $dir "javac.exe")) -and (Test-Path (Join-Path $dir "java.exe"))) {
            return $dir
        }
    }
    throw "未找到 JDK (javac.exe / java.exe)，请安装 JDK 11+ 并配置 PATH 或 JAVA_HOME。"
}

function Resolve-AndroidTools {
    $candidates = @()
    if ($ToolsDir) { $candidates += $ToolsDir }
    $localTools = Join-Path $repoRoot ".tools"
    if (Test-Path $localTools) { $candidates += $localTools }

    foreach ($dir in $candidates) {
        $aj = Join-Path $dir "android.jar"
        $r8 = Join-Path $dir "r8.jar"
        $aa = Join-Path $dir "aapt2.exe"
        $as = Join-Path $dir "apksig.jar"
        if ((Test-Path $aj) -and (Test-Path $r8) -and (Test-Path $aa) -and (Test-Path $as)) {
            return @{
                Mode       = "ToolsDir"
                AndroidJar = $aj
                R8Jar      = $r8
                Aapt2      = $aa
                ApksigJar  = $as
                Dir        = $dir
            }
        }
    }

    $sdkCandidates = @(
        $env:ANDROID_HOME,
        $env:ANDROID_SDK_ROOT,
        (Join-Path $env:LOCALAPPDATA "Android\Sdk")
    ) | Where-Object { $_ -and (Test-Path $_) }

    foreach ($sdk in $sdkCandidates) {
        $aj = Get-ChildItem (Join-Path $sdk "platforms") -Filter "android.jar" -Recurse -Depth 2 -ErrorAction SilentlyContinue |
            Sort-Object FullName | Select-Object -Last 1 -ExpandProperty FullName
        $bt = Get-ChildItem (Join-Path $sdk "build-tools") -Directory -ErrorAction SilentlyContinue |
            Sort-Object Name | Select-Object -Last 1 -ExpandProperty FullName
        if ($aj -and $bt) {
            return @{
                Mode       = "AndroidSdk"
                AndroidJar = $aj
                Aapt2      = (Join-Path $bt "aapt2.exe")
                D8         = (Join-Path $bt "d8.bat")
                Zipalign   = (Join-Path $bt "zipalign.exe")
                Apksigner  = (Join-Path $bt "apksigner.bat")
                Dir        = $sdk
            }
        }
    }

    throw "未找到 Android SDK（ANDROID_HOME / %LOCALAPPDATA%\Android\Sdk）或离线工具目录（-ToolsDir）。"
}

$jdkBin  = Resolve-JdkBin
$javac   = Join-Path $jdkBin "javac.exe"
$java    = Join-Path $jdkBin "java.exe"
$keytool = Join-Path $jdkBin "keytool.exe"
$tools   = Resolve-AndroidTools

if (Test-Path $buildDir) { Remove-Item -Recurse -Force $buildDir }
$stubsClasses = Join-Path $buildDir "stubs_classes"
$appClasses   = Join-Path $buildDir "app_classes"
$dexDir       = Join-Path $buildDir "dex"
$genDir       = Join-Path $buildDir "gen"
New-Item -ItemType Directory -Force -Path $stubsClasses, $appClasses, $dexDir, $genDir | Out-Null

Write-Host "[1/6] 编译 compile-only Xposed API stubs..." -ForegroundColor Cyan
$stubFiles = Get-ChildItem (Join-Path $repoRoot "stubs") -Recurse -Filter "*.java" | Select-Object -ExpandProperty FullName
& $javac -encoding UTF-8 --release 11 -d $stubsClasses @stubFiles
if ($LASTEXITCODE -ne 0) { throw "Stub 编译失败" }

Write-Host "[2/6] 使用 aapt2 编译资源并打包基础 APK..." -ForegroundColor Cyan
$resFlatZip = Join-Path $buildDir "res_flat.zip"
& $tools.Aapt2 compile --dir (Join-Path $repoRoot "src\main\res") -o $resFlatZip
if ($LASTEXITCODE -ne 0) { throw "aapt2 compile 失败" }

$baseApk = Join-Path $buildDir "base_unaligned.apk"
& $tools.Aapt2 link `
    -I $tools.AndroidJar `
    --manifest (Join-Path $repoRoot "src\main\AndroidManifest.xml") `
    -A (Join-Path $repoRoot "src\main\assets") `
    --auto-add-overlay `
    --java $genDir `
    --min-sdk-version 29 `
    --target-sdk-version 35 `
    -o $baseApk `
    $resFlatZip
if ($LASTEXITCODE -ne 0) { throw "aapt2 link 失败" }

Write-Host "[3/6] 编译 HyperosCN-SupersaveFix Java 源码..." -ForegroundColor Cyan
$javaFiles = @(Get-ChildItem (Join-Path $repoRoot "src\main\java") -Recurse -Filter "*.java" | Select-Object -ExpandProperty FullName)
$genFiles  = @(Get-ChildItem $genDir -Recurse -Filter "*.java" | Select-Object -ExpandProperty FullName)
$allSrc    = $javaFiles + $genFiles
& $javac -encoding UTF-8 --release 11 -cp "$($tools.AndroidJar);$stubsClasses" -d $appClasses @allSrc
if ($LASTEXITCODE -ne 0) { throw "源码编译失败" }

Write-Host "[4/6] 使用 D8 生成 classes.dex..." -ForegroundColor Cyan
$classFiles = Get-ChildItem $appClasses -Recurse -Filter "*.class" | Select-Object -ExpandProperty FullName
if ($tools.Mode -eq "ToolsDir") {
    & $java -cp $tools.R8Jar com.android.tools.r8.D8 `
        --min-api 29 `
        --lib $tools.AndroidJar `
        --classpath $stubsClasses `
        --output $dexDir `
        @classFiles
} else {
    & $tools.D8 `
        --min-api 29 `
        --lib $tools.AndroidJar `
        --classpath $stubsClasses `
        --output $dexDir `
        @classFiles
}
if ($LASTEXITCODE -ne 0) { throw "D8 生成 dex 失败" }

Write-Host "[5/6] 将 classes.dex 写入 APK..." -ForegroundColor Cyan
$unsignedApk = Join-Path $buildDir "HyperosCN-SupersaveFix_unsigned.apk"
Copy-Item $baseApk $unsignedApk -Force
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::Open($unsignedApk, [System.IO.Compression.ZipArchiveMode]::Update)
try {
    $dexFile = Join-Path $dexDir "classes.dex"
    [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $dexFile, "classes.dex", [System.IO.Compression.CompressionLevel]::Optimal) | Out-Null
} finally { $zip.Dispose() }

Write-Host "[6/6] 执行 V1+V2+V3 签名..." -ForegroundColor Cyan
$keystore = if ($KeystorePath) { $KeystorePath } else { Join-Path $buildDir "release.keystore" }
if (-not (Test-Path $keystore)) {
    & $keytool -genkeypair -v -keystore $keystore -storepass $StorePass -alias $KeyAlias -keypass $KeyPass -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=HyperosCN-SupersaveFix,OU=OpenSource,O=th-1056,L=Local,S=Local,C=CN" 2>&1 | Out-Null
}

$finalApk = Join-Path $buildDir "HyperosCN-SupersaveFix.apk"
if ($tools.Mode -eq "ToolsDir") {
    $signerJava = Join-Path $buildDir "SignApk.java"
    $signerCode = @'
import com.android.apksig.ApkSigner;
import java.io.*;
import java.security.*;
import java.security.cert.X509Certificate;
import java.util.*;

public class SignApk {
    public static void main(String[] args) throws Exception {
        File inApk = new File(args[0]);
        File outApk = new File(args[1]);
        File ksFile = new File(args[2]);
        String alias = args[3];
        char[] storePass = args[4].toCharArray();
        char[] keyPass = args[5].toCharArray();
        KeyStore ks = KeyStore.getInstance("JKS");
        try (FileInputStream fis = new FileInputStream(ksFile)) {
            ks.load(fis, storePass);
        }
        PrivateKey key = (PrivateKey) ks.getKey(alias, keyPass);
        X509Certificate cert = (X509Certificate) ks.getCertificate(alias);
        ApkSigner.SignerConfig cfg = new ApkSigner.SignerConfig.Builder(alias, key, Collections.singletonList(cert)).build();
        new ApkSigner.Builder(Collections.singletonList(cfg))
                .setInputApk(inApk)
                .setOutputApk(outApk)
                .setV1SigningEnabled(true)
                .setV2SigningEnabled(true)
                .setV3SigningEnabled(true)
                .setMinSdkVersion(29)
                .build()
                .sign();
        System.out.println("SIGNED OK: " + outApk.getAbsolutePath());
    }
}
'@
    Set-Content -Path $signerJava -Value $signerCode -Encoding utf8
    & $javac -encoding UTF-8 -cp $tools.ApksigJar -d $buildDir $signerJava
    if ($LASTEXITCODE -ne 0) { throw "SignApk 编译失败" }
    & $java -cp "$buildDir;$($tools.ApksigJar)" SignApk $unsignedApk $finalApk $keystore $KeyAlias $StorePass $KeyPass
} else {
    $alignedApk = Join-Path $buildDir "HyperosCN-SupersaveFix_aligned.apk"
    & $tools.Zipalign -f 4 $unsignedApk $alignedApk
    if ($LASTEXITCODE -ne 0) { throw "zipalign 失败" }
    & $tools.Apksigner sign `
        --ks $keystore `
        --ks-key-alias $KeyAlias `
        --ks-pass "pass:$StorePass" `
        --key-pass "pass:$KeyPass" `
        --v1-signing-enabled true `
        --v2-signing-enabled true `
        --v3-signing-enabled true `
        --out $finalApk `
        $alignedApk
}
if ($LASTEXITCODE -ne 0) { throw "APK 签名失败" }

Get-Item $finalApk | Select-Object FullName, Length
