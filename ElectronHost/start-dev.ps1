# 本地启动（不打包）：直接跑 node_modules 里的 electron
$ErrorActionPreference = "Stop"
Set-Location -LiteralPath $PSScriptRoot

$electron = Join-Path $PSScriptRoot "node_modules\electron\dist\electron.exe"
if (-not (Test-Path -LiteralPath $electron)) {
    Write-Host "[!] 未找到 electron，先执行 npm install" -ForegroundColor Yellow
    npm install
}

Write-Host "[*] 启动: $electron ." -ForegroundColor Cyan
& $electron .
