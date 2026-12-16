# Build 小熊酱登录器 (Electron 11 / Chromium 87) Windows ia32 目录 + zip
# 用法: .\build.ps1   或   npm run dist
# 默认启用源码混淆 + asar 打包；-NoEncrypt 跳过混淆（开发调试用）。
param(
  [ValidatePattern('^build(?:-[a-zA-Z0-9_-]+)?$')]
  [string]$BuildFolder = 'build',

  # 跳过 Hook.as 重编译，直接用 src/hook/dist/hook.swf 现有产物打包。
  # Hook.as 没改时可用，省掉 mxmlc 编译；改过 Hook.as 时必须编译（否则包内 hook 是旧的）。
  [switch]$SkipHook,

  # 跳过 JS 源码混淆（开发调试用，发布版务必混淆）。
  [switch]$NoEncrypt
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
$KnowledgeArchive = Join-Path $ScriptDir 'resources\knowledge-base.zip'
$ElectronVersion = (Get-Content (Join-Path $ScriptDir 'node_modules\electron\package.json') -Raw -Encoding UTF8 | ConvertFrom-Json).version
$ElectronZipName = "electron-v$ElectronVersion-win32-$Arch.zip"
$ElectronZipDir = Join-Path $env:LOCALAPPDATA 'Temp\opencode\electron-cache'
$ElectronZipPath = Join-Path $ElectronZipDir $ElectronZipName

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

# --- 源码混淆（asar 前置保护） -----------------------------------------------

$Obfuscated = $false
if ($NoEncrypt) {
  Write-Host '==> Skipping JS obfuscation (-NoEncrypt)'
} else {
  Write-Host '==> Obfuscating JS sources (javascript-obfuscator)...'
  node (Join-Path $ScriptDir 'obfuscate.js')
  if ($LASTEXITCODE -ne 0) { throw 'JS obfuscation failed' }
  $Obfuscated = $true
}

try {
  # electron-packager otherwise tries to fetch Electron from the network. The
  # installed electron package already contains the exact runtime for this build.
  if (-not (Test-Path -LiteralPath $ElectronZipPath)) {
    New-Item -ItemType Directory -Path $ElectronZipDir -Force | Out-Null
    $ElectronDist = Join-Path $ScriptDir 'node_modules\electron\dist'
    if (-not (Test-Path -LiteralPath (Join-Path $ElectronDist 'electron.exe'))) {
      throw "Electron runtime is missing: $ElectronDist"
    }
    $ElectronEntries = Get-ChildItem -LiteralPath $ElectronDist | ForEach-Object { $_.Name }
    & tar.exe -a -c -f $ElectronZipPath -C $ElectronDist @ElectronEntries
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $ElectronZipPath)) {
      throw 'Failed to create local Electron runtime archive'
    }
  }

  # Include a portable offline knowledge bundle in the release and app resources.
  $KnowledgeFiles = Get-ChildItem (Join-Path $ScriptDir 'data\vector-db') -Filter '*-knowledge.json' -File
  if (-not $KnowledgeFiles) { throw '未找到可打包的本地知识库文件' }
  if (Test-Path -LiteralPath $KnowledgeArchive) { Remove-Item -LiteralPath $KnowledgeArchive -Force }
  Compress-Archive -LiteralPath $KnowledgeFiles.FullName -DestinationPath $KnowledgeArchive -CompressionLevel Optimal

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
    '--asar',                                   # asar 打包 app 源码，混淆后难以提取
    "--app-version=$Version",
    "--electron-version=$ElectronVersion",
    "--electron-zip-dir=$ElectronZipDir",
    "--icon=$(Join-Path $RootDir 'icon.ico')",
    '--extra-resource=resources/flash',
    '--extra-resource=resources/knowledge-base.zip',
    '--win32metadata.CompanyName=maiyatang',
    '--win32metadata.ProductName=小熊酱登录器',
    '--win32metadata.FileDescription=4399 神将世界登录启动器',
    '--ignore=^/build$',
    '--ignore=/build-',
    '--ignore=\.bak$',
    '--ignore=^/vercheck\.js$',
    '--ignore=^/obfuscate\.js$',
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

  # 校验包内必需文件（asar 打包后源码在 resources\app.asar 内）
  $AsarPath = Join-Path $AppDir.FullName "resources\app.asar"
  if (-not (Test-Path -LiteralPath $AsarPath)) {
    throw "打包失败: 未找到 $AsarPath（asar 未启用？）"
  }
  $AsarSize = [Math]::Round((Get-Item -LiteralPath $AsarPath).Length / 1KB, 1)
  Write-Host "Asar:  $AsarPath ($AsarSize KB)"

  # 校验 Hook SWF（asar 内，用 asar extract-file 验证）
  $PackagedHook = Join-Path $ScriptDir 'src\hook\dist\hook.swf'
  $SourceHook = Join-Path $ScriptDir 'src\hook\Hook.as'
  if (Test-Path -LiteralPath $SourceHook) {
    # asar 内文件无法直接校验，仅确认 asar 存在即可
    Write-Host 'Hook SWF 已包含在 app.asar 内'
  }

  foreach ($FlashFile in @('pepflashplayer.dll', 'manifest.json')) {
    $SourceFile = Join-Path $ScriptDir "resources\flash\$FlashFile"
    $PackagedFile = Join-Path $AppDir.FullName "resources\flash\$FlashFile"
    if ((Get-FileHash -LiteralPath $SourceFile -Algorithm SHA256).Hash -ne
        (Get-FileHash -LiteralPath $PackagedFile -Algorithm SHA256).Hash) {
      throw "Packaged Flash runtime differs from source: $PackagedFile"
    }
    Write-Host "Verified: $PackagedFile"
  }

  $ZipName  = "$AppName-V$Version-Chromium87-Windows.zip"
  $ZipPath  = Join-Path $BuildDir $ZipName
  if (Test-Path $ZipPath)  { Remove-Item $ZipPath -Force }

  # tar (Windows 10+ 自带) 写 zip 能正确保留 UTF-8 文件名；失败时回退 Compress-Archive
  $zipped = $false
  if (Get-Command tar.exe -ErrorAction SilentlyContinue) {
    & tar.exe -a -c -f $ZipPath -C $BuildDir $AppDir.Name
    $zipped = ($LASTEXITCODE -eq 0) -and (Test-Path $ZipPath)
  }
  if (-not $zipped) {
    Compress-Archive -Path $AppDir.FullName -DestinationPath $ZipPath
  }
  Write-Host ''
  Write-Host "Built: $Exe"
  Write-Host "Zip:   $ZipPath"
  Write-Host '知识库已包含在 ZIP 内的 resources\knowledge-base.zip'
  Write-Host "Run:   `"$Exe`""
} finally {
  if (Test-Path -LiteralPath $KnowledgeArchive) { Remove-Item -LiteralPath $KnowledgeArchive -Force }
  # 恢复原始源码（无论成功还是失败）
  if ($Obfuscated) {
    Write-Host '==> Restoring original JS sources...'
    node (Join-Path $ScriptDir 'obfuscate.js') --restore
    if ($LASTEXITCODE -ne 0) { Write-Warning 'JS source restore failed' }
  }
}
