# 打包《小熊酱登录器》（仓库根目录入口，转发到 ElectronHost\build.ps1）
# 用法:
#   .\build.ps1                         # 产物 -> ElectronHost\build\（默认混淆+asar）
#   .\build.ps1 -BuildFolder build-2    # 换个输出目录（不覆盖 build\）
#   .\build.ps1 -KeepOpen               # 结束停在窗口（双击 build.bat 看日志用）
#   .\build.ps1 -SkipHook               # 跳过 Hook.as 编译，复用已有 hook.swf
#   .\build.ps1 -NoEncrypt              # 跳过 JS 混淆（开发调试用）
# 产物:
#   ElectronHost\build\小熊酱登录器-win32-ia32\小熊酱登录器.exe
#   ElectronHost\build\小熊酱登录器-V<版本>-Chromium87-Windows.zip（含内置知识库）
param(
  [ValidatePattern('^build(?:-[a-zA-Z0-9_-]+)?$')]
  [string]$BuildFolder = 'build',

  [switch]$SkipHook,
  [switch]$NoEncrypt,
  [switch]$KeepOpen
)

$ErrorActionPreference = 'Stop'

$RootDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$AppDir   = Join-Path $RootDir 'ElectronHost'
$Build    = Join-Path $AppDir 'build.ps1'
$AppName  = '小熊酱登录器'
$Version  = (Get-Content (Join-Path $AppDir 'package.json') -Raw -Encoding UTF8 | ConvertFrom-Json).version
$ZipName  = "$AppName-V$Version-Chromium87-Windows.zip"
$Stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

function Step($msg) { Write-Host ('==> ' + $msg) }
function Fail($msg) {
  if ($Stopwatch.IsRunning) { $Stopwatch.Stop() }
  Write-Host ''
  Write-Host ('[FAIL] ' + $msg) -ForegroundColor Red
  Write-Host ('耗时 {0:n1} 秒' -f $Stopwatch.Elapsed.TotalSeconds)
  if ($KeepOpen) { Read-Host '按回车退出' }
  exit 1
}

# --- 前置检查 ---------------------------------------------------------------

if (-not (Test-Path -LiteralPath $Build)) {
  Fail "未找到打包脚本: $Build"
}
if (-not (Get-Command node.exe -ErrorAction SilentlyContinue)) {
  Fail '未找到 node.exe，请先安装 Node.js 16+（本仓库用 Node 20 验证）'
}
Step ("Node " + (& node.exe --version) + " / npm " + (& npm --version) + " / " + $PSVersionTable.PSVersion)

$electronDist = Join-Path $AppDir 'node_modules\electron\dist\electron.exe'
if (-not (Test-Path -LiteralPath $electronDist)) {
  Step 'node_modules 缺失 electron，先执行 npm install（.npmrc 已固定 arch=ia32，勿改）'
  Push-Location $AppDir
  & npm install
  if ($LASTEXITCODE -ne 0) { Pop-Location; Fail 'npm install 失败' }
  Pop-Location
}

$flashDll = Join-Path $AppDir 'resources\flash\pepflashplayer.dll'
if (-not (Test-Path -LiteralPath $flashDll)) {
  Write-Warning '未找到 Flash 插件 resources\flash\pepflashplayer.dll —— 仍能打包，但游戏画面无法显示'
} else {
  Step ('Flash 插件就绪: ' + $flashDll)
}

# 托盘图标缺失会让「缩到托盘 / 右键选号登录」整个失效，打包前先拦下来。
foreach ($TrayIcon in @('resources\tray-16.png', 'resources\tray-32.png')) {
  if (-not (Test-Path -LiteralPath (Join-Path $AppDir $TrayIcon))) {
    Write-Warning ("未找到托盘图标 {0} —— 打包后托盘功能不可用" -f $TrayIcon)
  }
}

# --- 打包（重编译 Hook.as + electron-packager + 校验 + 打 zip） -------------

Step ("打包到 ElectronHost\$BuildFolder （转发 ElectronHost\build.ps1）")
$InnerArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Build,
                '-BuildFolder', $BuildFolder)
if ($SkipHook) { $InnerArgs += '-SkipHook' }
if ($NoEncrypt) { $InnerArgs += '-NoEncrypt' }
& powershell.exe @InnerArgs
if ($LASTEXITCODE -ne 0) { Fail "打包失败（ElectronHost\build.ps1 退出码 $LASTEXITCODE）" }

# --- 产物校验 ---------------------------------------------------------------

$OutDir = Join-Path $AppDir $BuildFolder
$AppRoot = Get-ChildItem -Path $OutDir -Directory -Filter "$AppName-win32-*" -ErrorAction SilentlyContinue |
           Select-Object -First 1
if (-not $AppRoot) { Fail "产物缺失: 未找到 $OutDir\$AppName-win32-*" }
$Exe = Join-Path $AppRoot.FullName "$AppName.exe"
if (-not (Test-Path -LiteralPath $Exe)) { Fail "产物缺失: $Exe" }

# 运行时必需文件是否真进了包（asar 打包后源码在 resources\app.asar 内）
$AsarFile = Join-Path $AppRoot.FullName 'resources\app.asar'
if (-not (Test-Path -LiteralPath $AsarFile)) { Fail "包内缺失: resources\app.asar" }
$AsarKB = [Math]::Round((Get-Item -LiteralPath $AsarFile).Length / 1KB, 1)
Step ("asar 打包就绪: app.asar ($AsarKB KB)")

foreach ($Rel in @('resources\flash\pepflashplayer.dll',
                   'resources\flash\manifest.json')) {
  $p = Join-Path $AppRoot.FullName $Rel
  if (-not (Test-Path -LiteralPath $p)) { Fail "包内缺失必需文件: $Rel" }
}
Step '包内必需文件校验通过'

$Zip = Join-Path $OutDir $ZipName
if (Test-Path -LiteralPath $Zip) {
  Write-Host ("    zip: {0} ({1} MB)" -f $Zip, [Math]::Round((Get-Item -LiteralPath $Zip).Length / 1MB, 1))
} else {
  Fail ('未生成唯一发布压缩包: ' + $Zip)
}

$Stopwatch.Stop()
Write-Host ''
Write-Host ("完成 ({0:n1} 秒)" -f $Stopwatch.Elapsed.TotalSeconds)
Write-Host ("Run:    `"$Exe`"")
Write-Host 'Verify: $env:MAIYATANG_SMOKE=1 启动打包版，或跑 .\auto_test'
if ($KeepOpen) { Read-Host '按回车退出' }
