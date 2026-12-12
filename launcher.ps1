# 启动《神将世界》登录器（auto_test / 手动共用入口）
# 优先用打包产物，其次用开发树直接跑 Electron。
param([int]$Port = 0)   # 参数保留以兼容 auto_test（本宿主不使用该端口）
$ErrorActionPreference = 'Continue'
$dir = Split-Path -Parent $MyInvocation.MyCommand.Path

$packaged = Get-ChildItem -Path (Join-Path $dir 'ElectronHost\build') -Directory `
             -Filter '*-win32-*' -ErrorAction SilentlyContinue | Select-Object -First 1
if ($packaged) {
  $exe = Join-Path $packaged.FullName '小熊酱登录器.exe'
  if (Test-Path $exe) {
    Write-Host "Launching packaged: $exe"
    Start-Process -FilePath $exe -WorkingDirectory $packaged.FullName
    exit 0
  }
}

$electronCli = Join-Path $dir 'ElectronHost\node_modules\electron\cli.js'
if (-not (Test-Path $electronCli)) {
  Write-Host "electron 未安装，请先在 ElectronHost 目录执行: npm install"
  exit 1
}
Write-Host 'Launching dev tree (npx electron .)'
Start-Process -FilePath 'node' -ArgumentList @($electronCli, '.') `
              -WorkingDirectory (Join-Path $dir 'ElectronHost')
