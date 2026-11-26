# ETF Portfolio - Windows uninstaller (Start menu > "Uninstall ETF Portfolio").
# Removes the app and its shortcuts. Your data folder is NOT deleted.
# Plain ASCII on purpose (Windows PowerShell 5.1).

$ErrorActionPreference = 'Continue'
# Step out of the app folder first, or Windows refuses to delete it
Set-Location -LiteralPath $env:TEMP
[Environment]::CurrentDirectory = $env:TEMP
$dest = Join-Path $env:LOCALAPPDATA 'ETF Portfolio'
$cfg = Join-Path $dest 'app\data-folder.txt'
$dataDir = Join-Path $env:USERPROFILE 'ETF Portfolio'
if (Test-Path -LiteralPath $cfg) { $c = Get-Content -LiteralPath $cfg -Raw; if ($c -and $c.Trim()) { $dataDir = $c.Trim() } }

Write-Host ''
Write-Host '  Uninstall ETF Portfolio' -ForegroundColor Cyan
Write-Host ('  Your data stays in: ' + $dataDir)
$ok = Read-Host '  Remove the app? (y/N)'
if (-not $ok -or $ok.Trim().ToLower() -ne 'y') { Write-Host '  Cancelled.'; Start-Sleep 2; exit 0 }

for ($p = 8765; $p -lt 8775; $p++) {
  try {
    $req = [Net.WebRequest]::Create('http://localhost:' + $p + '/__app/quit')
    $req.Method = 'POST'; $req.Proxy = $null; $req.Timeout = 1000
    $req.Headers.Add('X-Sync-Key', 'local-app'); $req.ContentLength = 0
    $req.GetResponse().Close()
  } catch { }
}
Start-Sleep -Seconds 1

$programs = [Environment]::GetFolderPath('Programs')
foreach ($lnk in @((Join-Path ([Environment]::GetFolderPath('Desktop')) 'ETF Portfolio.lnk'),
                   (Join-Path $programs 'ETF Portfolio.lnk'),
                   (Join-Path $programs 'Uninstall ETF Portfolio.lnk'))) {
  if (Test-Path -LiteralPath $lnk) { Remove-Item -LiteralPath $lnk -Force }
}
if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }

Write-Host ''
Write-Host '  ETF Portfolio was removed.' -ForegroundColor Green
Write-Host ('  Your data is still in: ' + $dataDir + '  (delete that folder yourself if you no longer need it)')
Read-Host '  Press Enter to close'
