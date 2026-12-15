# Build 小熊酱登录器 (Electron 11 / Chromium 87) Windows ia32 目录 + zip
# 用法: .\build.ps1   或   npm run dist
# 源码不混淆不加密，以 resources/app 普通目录形式随包（轻量、可直接查看/修改）。
param(
  [ValidatePattern('^build(?:-[a-zA-Z0-9_-]+)?$')]
  [string]$BuildFolder = 'build',

  # 跳过 Hook.as 重编译，直接用 src/hook/dist/hook.swf 现有产物打包。
  # Hook.as 没改时可用，省掉 mxmlc 编译；改过 Hook.as 时必须编译（否则包内 hook 是旧的）。
  [switch]$SkipHook
)

$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir   = Split-Path -Parent $ScriptDir
$AppName   = '小熊酱登录器'
$BuildDir  = Join-Path $ScriptDir $BuildFolder
# 随包 resources/flash/pepflashplayer.dll 为 x86，因此保持 ia32 构建。
# 运行时优先使用随包测试通过的 PPAPI 插件。
$Arch      = 'ia32'
$Version   = (Get-Content (Join-Path $ScriptDir 'package.json') -Raw -Encoding UTF8 | ConvertFrom-Json).version

Set-Location $ScriptDir

Write-Host '==> Checking dependencies'
if (-not (Test-Path (Join-Path $ScriptDir 'node_modules\electron'))) {
  npm install
  if ($LASTEXITCODE -ne 0) { throw "npm install failed ($LASTEXITCODE)" }
}

# Seed accounts.json (same behavior as the old build.sh)
if ((Test-Path (Join-Path $RootDir 'output\accounts.json')) -and
    -not (Test-Path (Join-Path $ScriptDir 'resources\accounts.json'))) {
  Copy-Item (Join-Path $RootDir 'output\accounts.json') (Join-Path $ScriptDir 'resources\accounts.json')
}

if (-not (Test-Path (Join-Path $ScriptDir 'resources\flash\pepflashplayer.dll'))) {
  Write-Warning '未找到 Flash 插件 resources\flash\pepflashplayer.dll —— 应用仍会构建，但游戏画面无法显示'
}

# --- 打包（源码明文随包，不混淆、不 asar） -----------------------------------

try {
  # Compile the current ActionScript before packaging; the proxy loads
  # src/hook/dist/hook.swf at runtime, not Hook.as itself.
  # -SkipHook 复用已有 hook.swf（Hook.as 未改时省一次 mxmlc 编译）。
  if ($SkipHook) {
    $HookSwf = Join-Path $ScriptDir 'src\hook\dist\hook.swf'
    if (-not (Test-Path $HookSwf)) {
      throw "SkipHook 需要已有的 src\hook\dist\hook.swf"
    }
    # hook.swf 比 Hook.as 旧说明 ActionScript 改了但没重编译 —— 包里的 hook 会是旧逻辑。
    if ((Get-Item (Join-Path $ScriptDir 'src\hook\Hook.as')).LastWriteTime -gt (Get-Item $HookSwf).LastWriteTime) {
      Write-Warning 'src\hook\Hook.as 比 src\hook\dist\hook.swf 新 —— 包内 hook 是旧版本，建议去掉 -SkipHook 重新编译'
    }
    Write-Host '==> Skipping Hook.as build (reusing src\hook\dist\hook.swf)'
  } else {
    Write-Host '==> Building Hook.as -> hook.swf'
    & (Join-Path $ScriptDir 'src\hook\build.ps1')
    if (-not $?) { throw 'Hook build failed' }
  }

  Write-Host "==> Packaging (electron-packager, platform=win32, arch=$Arch, version=$Version)"
  if (Test-Path $BuildDir) { Remove-Item $BuildDir -Recurse -Force }

  $packagerArgs = @(
    'electron-packager', '.', $AppName,
    '--platform=win32', "--arch=$Arch", "--out=$BuildDir", '--overwrite',
    "--app-version=$Version",
    "--icon=$(Join-Path $RootDir 'icon.ico')",
    '--extra-resource=resources/flash',
    '--win32metadata.CompanyName=maiyatang',
    '--win32metadata.ProductName=小熊酱登录器',
    '--win32metadata.FileDescription=4399 神将世界登录启动器',
    '--ignore=^/build$',
    '--ignore=/build-',
    '--ignore=^/vercheck\.js$',
    '--ignore=^/tools$'
  )
  & npx @packagerArgs
  if ($LASTEXITCODE -ne 0) { throw "electron-packager failed ($LASTEXITCODE)" }

  # electron-packager 输出结构: <out>/<name>-win32-<arch>/<name>.exe
  $AppDir = Get-ChildItem -Path $BuildDir -Directory -Filter "$AppName-win32-*" |
            Select-Object -First 1
  if (-not $AppDir) { throw "打包失败: 未找到 $AppName-win32-$Arch" }
  $Exe = Join-Path $AppDir.FullName "$AppName.exe"
  if (-not (Test-Path $Exe)) { throw "打包失败: 未找到 $Exe" }

  # 校验包内必需文件（源码以 resources\app 普通目录随包）
  $AppSrc = Join-Path $AppDir.FullName "resources\app"
  if (-not (Test-Path -LiteralPath (Join-Path $AppSrc 'package.json'))) {
    throw "打包失败: 未找到 $AppSrc\package.json"
  }
  if (-not (Test-Path -LiteralPath (Join-Path $AppSrc 'src\main.js'))) {
    throw "打包失败: 未找到 $AppSrc\src\main.js"
  }
  Write-Host "App 源码目录: $AppSrc"

  # 校验 Hook SWF 已进包
  $PackagedHook = Join-Path $AppSrc 'src\hook\dist\hook.swf'
  if (-not (Test-Path -LiteralPath $PackagedHook)) {
    throw "打包失败: 未找到 $PackagedHook"
  }
  Write-Host "Verified: $PackagedHook"

  foreach ($FlashFile in @('pepflashplayer.dll', 'manifest.json')) {
    $SourceFile = Join-Path $ScriptDir "resources\flash\$FlashFile"
    $PackagedFile = Join-Path $AppDir.FullName "resources\flash\$FlashFile"
    if ((Get-FileHash -LiteralPath $SourceFile -Algorithm SHA256).Hash -ne
        (Get-FileHash -LiteralPath $PackagedFile -Algorithm SHA256).Hash) {
      throw "Packaged Flash runtime differs from source: $PackagedFile"
    }
    Write-Host "Verified: $PackagedFile"
  }

  $ZipName  = "$AppName-Chromium87-Windows.zip"
  $ZipPath  = Join-Path $BuildDir $ZipName
  $RootZip  = Join-Path $RootDir $ZipName
  if (Test-Path $ZipPath)  { Remove-Item $ZipPath -Force }
  if (Test-Path $RootZip)  { Remove-Item $RootZip -Force }

  # tar (Windows 10+ 自带) 写 zip 能正确保留 UTF-8 文件名；失败时回退 Compress-Archive
  $zipped = $false
  if (Get-Command tar.exe -ErrorAction SilentlyContinue) {
    & tar.exe -a -c -f $ZipPath -C $BuildDir $AppDir.Name
    $zipped = ($LASTEXITCODE -eq 0) -and (Test-Path $ZipPath)
  }
  if (-not $zipped) {
    Compress-Archive -Path $AppDir.FullName -DestinationPath $ZipPath
  }
  Copy-Item $ZipPath $RootZip -Force

  Write-Host ''
  Write-Host "Built: $Exe"
  Write-Host "Zip:   $ZipPath"
  Write-Host "Zip:   $RootZip"
  Write-Host "Run:   `"$Exe`""
} catch {
  # 打包失败原样抛出（无加密/恢复逻辑）
  throw
}
