# Deploys GoldBot_EA.mq5 and its Include modules to the Windows VPS MT5 Data Folder and compiles it.
param(
    [string]$Mt5DataFolder = "",
    [string]$MetaEditorPath = ""
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$SourceMql5 = Join-Path $RepoRoot "mql5\MQL5"

if (-not $Mt5DataFolder) {
    $TerminalsRoot = Join-Path $env:APPDATA "MetaQuotes\Terminal"
    if (Test-Path $TerminalsRoot) {
        $Candidates = Get-ChildItem $TerminalsRoot -Directory | Where-Object { Test-Path (Join-Path $_.FullName "MQL5") }
        if ($Candidates.Count -gt 0) {
            $Mt5DataFolder = $Candidates[0].FullName
        }
    }
}

if (-not $Mt5DataFolder -or -not (Test-Path $Mt5DataFolder)) {
    throw "Could not find MT5 Data Folder automatically. Pass -Mt5DataFolder 'C:\Users\...\MetaQuotes\Terminal\<ID>'."
}

$TargetInclude = Join-Path $Mt5DataFolder "MQL5\Include\GoldBot"
$TargetExpert  = Join-Path $Mt5DataFolder "MQL5\Experts\GoldBot"

New-Item -ItemType Directory -Force -Path $TargetInclude | Out-Null
New-Item -ItemType Directory -Force -Path $TargetExpert  | Out-Null

Copy-Item (Join-Path $SourceMql5 "Include\GoldBot\*") $TargetInclude -Force
Copy-Item (Join-Path $SourceMql5 "Experts\GoldBot\*") $TargetExpert  -Force

Write-Host "Copied GoldBot MQL5 files to: $Mt5DataFolder" -ForegroundColor Green

if (-not $MetaEditorPath) {
    $CommonPaths = @(
        "C:\Program Files\MetaTrader 5\metaeditor64.exe",
        "C:\Program Files (x86)\MetaTrader 5\metaeditor64.exe"
    )
    foreach ($p in $CommonPaths) {
        if (Test-Path $p) { $MetaEditorPath = $p; break }
    }
}

if ($MetaEditorPath -and (Test-Path $MetaEditorPath)) {
    $EaPath = Join-Path $TargetExpert "GoldBot_EA.mq5"
    $LogPath = Join-Path $env:TEMP "goldbot_compile.log"
    Write-Host "Compiling GoldBot_EA.mq5 with $MetaEditorPath ..." -ForegroundColor Cyan
    $proc = Start-Process -FilePath $MetaEditorPath -ArgumentList "/compile:`"$EaPath`"", "/log:`"$LogPath`"" -Wait -PassThru
    if (Test-Path $LogPath) {
        Get-Content $LogPath | Select-Object -Last 15
    }
    Write-Host "Compile exit code: $($proc.ExitCode)" -ForegroundColor Yellow
} else {
    Write-Warning "metaeditor64.exe not found automatically. Open MetaEditor in MT5 and press F7 on GoldBot_EA.mq5."
}
