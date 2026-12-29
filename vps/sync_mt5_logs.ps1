# Imports real MT5 TradeLogger CSV logs into dashboard/data/results.json and results.js
param(
    [double]$InitialBalance = 10000.0,
    [string]$Symbol = "XAUUSD",
    [string]$Timeframe = "M15"
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$LogCsv = Join-Path $env:APPDATA "MetaQuotes\Terminal\Common\Files\GoldBot\trades_log.csv"

if (-not (Test-Path $LogCsv)) {
    throw "MT5 trade log not found at: $LogCsv. Make sure GoldBot_EA has closed at least one trade."
}

Push-Location $RepoRoot
try {
    python -m engine.mt5_report_importer --csv "$LogCsv" --balance $InitialBalance --symbol $Symbol --timeframe $Timeframe --out-dir dashboard/data
    if ($LASTEXITCODE -ne 0) { throw "mt5_report_importer failed" }
    Write-Host "Dashboard updated from real MT5 trade log!" -ForegroundColor Green
} finally {
    Pop-Location
}
