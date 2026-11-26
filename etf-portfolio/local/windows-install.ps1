# ETF Portfolio - Windows installer. Run it with "Install on Windows.bat".
# Copies the app to %LOCALAPPDATA%\ETF Portfolio (no admin rights needed),
# asks where to keep your data, and creates Desktop + Start menu shortcuts.
# Plain ASCII on purpose (Windows PowerShell 5.1).

$ErrorActionPreference = 'Stop'
$src = Split-Path -Parent $PSScriptRoot
$dest = Join-Path $env:LOCALAPPDATA 'ETF Portfolio'
$appDest = Join-Path $dest 'app'

Write-Host ''
Write-Host '  ETF Portfolio - installation' -ForegroundColor Cyan
Write-Host '  ----------------------------'
Write-Host ''

# Stop a running copy (so the new version is used next time)
for ($p = 8765; $p -lt 8775; $p++) {
  try {
    $req = [Net.WebRequest]::Create('http://localhost:' + $p + '/__app/quit')
    $req.Method = 'POST'; $req.Proxy = $null; $req.Timeout = 1000
    $req.Headers.Add('X-Sync-Key', 'local-app')
    $req.ContentLength = 0
    $req.GetResponse().Close()
  } catch { }
}

# Copy the app files
New-Item -ItemType Directory -Force -Path (Join-Path $appDest 'local') | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $appDest 'vendor') | Out-Null
foreach ($f in @('index.html', 'app.js', 'style.css', 'icon.png', 'icon.ico')) {
  Copy-Item -LiteralPath (Join-Path $src $f) -Destination $appDest -Force
}
Copy-Item -LiteralPath (Join-Path $src 'vendor\chart.umd.js') -Destination (Join-Path $appDest 'vendor') -Force
foreach ($f in @('local-server.ps1', 'launch.ps1', 'windows-uninstall.ps1')) {
  Copy-Item -LiteralPath (Join-Path $src ('local\' + $f)) -Destination (Join-Path $appDest 'local') -Force
}
Write-Host ('  App installed in: ' + $appDest)

# Where to keep the data
$cfg = Join-Path $appDest 'data-folder.txt'
$dataDir = Join-Path $env:USERPROFILE 'ETF Portfolio'
if (Test-Path -LiteralPath $cfg) {
  $prev = (Get-Content -LiteralPath $cfg -Raw)
  if ($prev -and $prev.Trim()) { $dataDir = $prev.Trim() }
}
Write-Host ''
Write-Host '  Your portfolio will be saved in this folder:'
Write-Host ('    ' + $dataDir) -ForegroundColor Yellow
Write-Host '  (Not inside Documents/OneDrive, so nothing is uploaded to the cloud.)'
Write-Host ''
$answer = Read-Host '  Press Enter to keep it, or type another folder (e.g. a NAS folder like \\NAS\Private\ETF Portfolio)'
if ($answer -and $answer.Trim()) { $dataDir = $answer.Trim().Trim('"') }
try {
  New-Item -ItemType Directory -Force -Path $dataDir | Out-Null
} catch {
  Write-Host ('  Could not create ' + $dataDir + '. Using ' + (Join-Path $env:USERPROFILE 'ETF Portfolio') + ' instead.') -ForegroundColor Red
  $dataDir = Join-Path $env:USERPROFILE 'ETF Portfolio'
  New-Item -ItemType Directory -Force -Path $dataDir | Out-Null
}
[IO.File]::WriteAllText($cfg, $dataDir, (New-Object Text.UTF8Encoding($false)))

# Shortcuts
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$ws = New-Object -ComObject WScript.Shell
function New-Shortcut([string]$path, [string]$script, [int]$style, [string]$desc) {
  $s = $ws.CreateShortcut($path)
  $s.TargetPath = $ps
  $s.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $script + '"'
  if ($style -eq 1) { $s.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $script + '"' }
  $s.WorkingDirectory = Join-Path $appDest 'local'
  $s.IconLocation = (Join-Path $appDest 'icon.ico') + ',0'
  $s.WindowStyle = $style
  $s.Description = $desc
  $s.Save()
}
$launch = Join-Path $appDest 'local\launch.ps1'
$uninstall = Join-Path $appDest 'local\windows-uninstall.ps1'
$programs = [Environment]::GetFolderPath('Programs')
New-Shortcut (Join-Path ([Environment]::GetFolderPath('Desktop')) 'ETF Portfolio.lnk') $launch 7 'ETF Portfolio'
New-Shortcut (Join-Path $programs 'ETF Portfolio.lnk') $launch 7 'ETF Portfolio'
New-Shortcut (Join-Path $programs 'Uninstall ETF Portfolio.lnk') $uninstall 1 'Remove ETF Portfolio (your data is kept)'

Write-Host ''
Write-Host '  Done! Open "ETF Portfolio" from your Desktop or Start menu.' -ForegroundColor Green
Write-Host ('  Data folder: ' + $dataDir)
Write-Host ''
$open = Read-Host '  Open it now? (Y/n)'
if (-not $open -or $open.Trim().ToLower() -ne 'n') {
  Start-Process -FilePath $ps -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + $launch + '"'))
}
