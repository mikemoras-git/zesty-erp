param([switch]$App)
# ETF Portfolio - local server for the Windows desktop app and the local test launcher.
# Nothing to install. It:
#   - serves the app on http://localhost:8765 (only reachable from this computer),
#   - fetches live prices from Yahoo Finance (like proxy.php does online),
#   - saves your portfolio to a file (default: C:\Users\<you>\ETF Portfolio\portfolio.json)
#     and keeps a daily backup of the last 30 days in the "backups" folder next to it.
# Data folder: the installer writes your choice to data-folder.txt next to the app files.
# -App: desktop-app mode (no browser, stops by itself a few minutes after the window closes).
# (Plain ASCII on purpose: Windows PowerShell 5.1 reads scripts without a BOM as ANSI.)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }

$AppId = 'etf-portfolio'
$Version = '1.2.0'
$AppDir = Split-Path -Parent $PSScriptRoot
$AppDirFull = [IO.Path]::GetFullPath($AppDir).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
$IdleSeconds = 300
$MaxBytes = 5MB
$KeepBackups = 30
$Ranges = @('1d', '5d', '1mo', '3mo', '6mo', '1y', '2y', '5y', '10y', 'max')
$Intervals = @('1m', '5m', '15m', '30m', '60m', '1d', '1wk', '1mo')
$UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36'
$Utf8NoBom = New-Object Text.UTF8Encoding($false)
$LogFile = Join-Path $env:TEMP 'etf-portfolio-server.log'
$Mime = @{
  '.html' = 'text/html; charset=utf-8'
  '.js'   = 'application/javascript; charset=utf-8'
  '.css'  = 'text/css; charset=utf-8'
  '.json' = 'application/json; charset=utf-8'
  '.md'   = 'text/plain; charset=utf-8'
  '.txt'  = 'text/plain; charset=utf-8'
  '.png'  = 'image/png'
  '.svg'  = 'image/svg+xml'
  '.ico'  = 'image/x-icon'
}
$Cache = @{}

function Write-Log([string]$msg) {
  try {
    if ((Test-Path -LiteralPath $LogFile) -and ((Get-Item -LiteralPath $LogFile).Length -gt 1MB)) { Remove-Item -LiteralPath $LogFile -Force }
    Add-Content -LiteralPath $LogFile -Value ((Get-Date -Format 's') + ' ' + $msg)
  } catch { }
}

# ---- data folder (home folder by default: Documents is often synced to OneDrive = online)
$DataDir = Join-Path $env:USERPROFILE 'ETF Portfolio'
$cfg = Join-Path $AppDir 'data-folder.txt'
if (Test-Path -LiteralPath $cfg) {
  $c = (Get-Content -LiteralPath $cfg -Raw)
  if ($c) { $c = $c.Trim().Trim('"'); if ($c) { $DataDir = [Environment]::ExpandEnvironmentVariables($c) } }
}
$DataFile = Join-Path $DataDir 'portfolio.json'
$BackupDir = Join-Path $DataDir 'backups'
try { if (-not (Test-Path -LiteralPath $DataDir)) { New-Item -ItemType Directory -Force -Path $DataDir | Out-Null } } catch { Write-Log ('Cannot create data folder: ' + $DataDir) }

function Send-Bytes($res, [int]$code, [string]$type, [byte[]]$bytes) {
  $res.StatusCode = $code
  $res.ContentType = $type
  $res.AddHeader('Cache-Control', 'no-store')
  $res.ContentLength64 = $bytes.Length
  $res.OutputStream.Write($bytes, 0, $bytes.Length)
}

function Send-Json($res, [int]$code, [string]$json) {
  Send-Bytes $res $code 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes($json))
}

function ConvertTo-JsonString([string]$s) {
  # minimal JSON string escaping (for paths and messages)
  return '"' + ($s -replace '\\', '\\' -replace '"', '\"') + '"'
}

function Get-UpdatedAt([string]$json) {
  $m = [regex]::Match($json, '"updatedAt"\s*:\s*"([^"]*)"')
  if ($m.Success) { return $m.Groups[1].Value }
  return ''
}

function Get-Chart([string]$sym, [string]$range, [string]$interval) {
  $key = "$sym|$range|$interval"
  $ttl = 21600
  if ($range -eq '1d' -or $range -eq '5d') { $ttl = 60 }
  $hit = $Cache[$key]
  if ($hit -and ((Get-Date) - $hit.At).TotalSeconds -lt $ttl) { return @{ Code = 200; Body = $hit.Body } }
  $last = 0
  foreach ($h in @('query1', 'query2')) {
    $url = 'https://' + $h + '.finance.yahoo.com/v8/finance/chart/' + [Uri]::EscapeDataString($sym) +
      '?range=' + $range + '&interval=' + $interval + '&events=div%7Csplit&includePrePost=false'
    try {
      $r = Invoke-WebRequest -Uri $url -UseBasicParsing -UserAgent $UA -TimeoutSec 12 -Headers @{ Accept = 'application/json' }
      $body = $r.Content
      if ($body -is [byte[]]) { $body = [Text.Encoding]::UTF8.GetString($body) }
      if ($body -and $body.TrimStart().StartsWith('{')) {
        $Cache[$key] = @{ At = (Get-Date); Body = $body }
        return @{ Code = 200; Body = $body }
      }
    } catch {
      if ($_.Exception.Response) { try { $last = [int]$_.Exception.Response.StatusCode } catch { } }
    }
  }
  if ($hit) { return @{ Code = 200; Body = $hit.Body } }
  return @{ Code = 502; Body = ('{"chart":{"result":null,"error":{"description":"Upstream error ' + $last + '"}}}') }
}

function Read-Data {
  if (-not (Test-Path -LiteralPath $DataDir -PathType Container)) {
    return @{ Code = 503; Body = ('{"error":' + (ConvertTo-JsonString ('Data folder not reachable: ' + $DataDir)) + '}') }
  }
  if (-not (Test-Path -LiteralPath $DataFile -PathType Leaf)) { return @{ Code = 200; Body = '{"empty":true}' } }
  return @{ Code = 200; Body = [IO.File]::ReadAllText($DataFile, [Text.Encoding]::UTF8) }
}

function Write-Data([string]$body, [bool]$force, [string]$base) {
  $t = $body.TrimStart()
  if (-not $t.StartsWith('{') -or ($body -notmatch '"transactions"\s*:\s*\[')) { return @{ Code = 400; Body = '{"error":"Invalid data"}' } }
  if (-not (Test-Path -LiteralPath $DataDir -PathType Container)) {
    return @{ Code = 503; Body = ('{"error":' + (ConvertTo-JsonString ('Data folder not reachable: ' + $DataDir)) + '}') }
  }
  if (Test-Path -LiteralPath $DataFile -PathType Leaf) {
    $current = [IO.File]::ReadAllText($DataFile, [Text.Encoding]::UTF8)
    # Never overwrite changes made elsewhere (e.g. your other laptop via a NAS folder):
    # the window says which version it last saw; if the file changed since, refuse.
    if (-not $force) {
      $stamp = Get-UpdatedAt $current
      $conflict = $false
      if ($base) { $conflict = ($stamp -cne $base) }
      else { $conflict = ([string]::CompareOrdinal($stamp, (Get-UpdatedAt $body)) -gt 0) }
      if ($conflict) { return @{ Code = 409; Body = '{"error":"The data file was changed elsewhere"}' } }
    }
    if (-not (Test-Path -LiteralPath $BackupDir)) { New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null }
    $backup = Join-Path $BackupDir ('portfolio-' + (Get-Date -Format 'yyyy-MM-dd') + '.json')
    if (-not (Test-Path -LiteralPath $backup)) {
      Copy-Item -LiteralPath $DataFile -Destination $backup -Force
      $old = @(Get-ChildItem -LiteralPath $BackupDir -Filter 'portfolio-*.json' | Sort-Object Name)
      if ($old.Count -gt $KeepBackups) { $old[0..($old.Count - $KeepBackups - 1)] | Remove-Item -Force }
    }
  }
  $tmp = $DataFile + '.tmp'
  [IO.File]::WriteAllText($tmp, $body, $Utf8NoBom)
  if (Test-Path -LiteralPath $DataFile) {
    try { [IO.File]::Replace($tmp, $DataFile, $null) }
    catch { Copy-Item -LiteralPath $tmp -Destination $DataFile -Force; Remove-Item -LiteralPath $tmp -Force }
  } else {
    [IO.File]::Move($tmp, $DataFile)
  }
  return @{ Code = 200; Body = ('{"ok":true,"savedAt":"' + (Get-Date -Format 's') + '"}') }
}

# ---- start on the first free port from 8765
$listener = $null
$port = 0
for ($p = 8765; $p -lt 8775; $p++) {
  $l = New-Object System.Net.HttpListener
  $l.Prefixes.Add('http://localhost:' + $p + '/')
  try { $l.Start(); $listener = $l; $port = $p; break } catch { $l.Close() }
}
if (-not $listener) {
  Write-Log 'Could not start: ports 8765-8774 are all busy.'
  if (-not $App) { Write-Host 'Could not start: ports 8765-8774 are all busy.'; Read-Host 'Press Enter to close' }
  exit 1
}
$url = 'http://localhost:' + $port + '/'
$OkHosts = @('localhost:' + $port, '127.0.0.1:' + $port, '[::1]:' + $port)
Write-Log ('Started on ' + $url + ' app=' + $App + ' data=' + $DataFile)

if (-not $App) {
  Write-Host ('=' * 64)
  Write-Host ' ETF Portfolio is running on this computer only'
  Write-Host (' Open:  ' + $url)
  Write-Host (' Data:  ' + $DataFile)
  Write-Host ' To stop: close this window.'
  Write-Host ('=' * 64)
  Start-Process $url
}

$lastSeen = Get-Date
$running = $true
try {
  while ($running -and $listener.IsListening) {
    $ar = $listener.BeginGetContext($null, $null)
    while (-not $ar.AsyncWaitHandle.WaitOne(5000)) {
      if ($App -and ((Get-Date) - $lastSeen).TotalSeconds -gt $IdleSeconds) {
        Write-Log 'Idle: stopping.'
        $running = $false
        break
      }
    }
    if (-not $running) { break }
    $ctx = $listener.EndGetContext($ar)
    $lastSeen = Get-Date
    $req = $ctx.Request
    $res = $ctx.Response
    try {
      $path = $req.Url.AbsolutePath
      $hostOk = $req.IsLocal -and ($OkHosts -contains ([string]$req.UserHostName).ToLower())
      $origin = [string]$req.Headers['Origin']
      if ($origin -and -not ($OkHosts | Where-Object { ('http://' + $_) -eq $origin.ToLower() })) { $hostOk = $false }
      $hasKey = [bool]([string]$req.Headers['X-Sync-Key'])
      $method = $req.HttpMethod

      if (-not $hostOk) {
        Send-Json $res 403 '{"error":"Forbidden"}'
      } elseif ($path -eq '/__app/info') {
        $appMode = 'false'; if ($App) { $appMode = 'true' }
        Send-Json $res 200 ('{"app":"' + $AppId + '","version":"' + $Version + '","dataFile":' + (ConvertTo-JsonString $DataFile) + ',"appMode":' + $appMode + '}')
      } elseif ($path -eq '/__app/ping') {
        Send-Json $res 200 '{"ok":true}'
      } elseif ($path -eq '/__app/quit' -and $method -eq 'POST' -and $hasKey) {
        Send-Json $res 200 '{"ok":true}'
        $running = $false
      } elseif ($path -like '*/proxy.php') {
        $sym = [string]$req.QueryString['symbol']
        if ($sym) { $sym = $sym.Trim() }
        $range = [string]$req.QueryString['range']
        if (-not $range) { $range = '1d' }
        $interval = [string]$req.QueryString['interval']
        if (-not $interval) { $interval = '15m' }
        if (($sym -cnotmatch '^[A-Za-z0-9.\-=^]{1,20}$') -or ($Ranges -cnotcontains $range) -or ($Intervals -cnotcontains $interval)) {
          Send-Json $res 400 '{"chart":{"result":null,"error":{"description":"Bad parameters"}}}'
        } else {
          $r = Get-Chart $sym $range $interval
          Send-Json $res $r.Code $r.Body
        }
      } elseif ($path -like '*/sync.php') {
        if (-not $hasKey) {
          Send-Json $res 403 '{"error":"Forbidden"}'
        } elseif ($method -eq 'POST') {
          if ($req.ContentLength64 -le 0 -or $req.ContentLength64 -gt $MaxBytes) {
            Send-Json $res 413 '{"error":"Too large"}'
          } else {
            $reader = New-Object IO.StreamReader($req.InputStream, [Text.Encoding]::UTF8)
            $body = $reader.ReadToEnd()
            $reader.Close()
            try { $r = Write-Data $body ([string]$req.Headers['X-Force'] -eq '1') ([string]$req.Headers['X-Base-Updated-At']) }
            catch { Write-Log ('Write failed: ' + $_.Exception.Message); $r = @{ Code = 500; Body = ('{"error":' + (ConvertTo-JsonString ('Could not write data file: ' + $_.Exception.Message)) + '}') } }
            Send-Json $res $r.Code $r.Body
          }
        } else {
          try { $r = Read-Data }
          catch { Write-Log ('Read failed: ' + $_.Exception.Message); $r = @{ Code = 500; Body = ('{"error":' + (ConvertTo-JsonString ('Could not read data file: ' + $_.Exception.Message)) + '}') } }
          Send-Json $res $r.Code $r.Body
        }
      } else {
        $rel = [Uri]::UnescapeDataString($path).TrimStart('/')
        if ($rel -eq '') { $rel = 'index.html' }
        $full = [IO.Path]::GetFullPath((Join-Path $AppDir $rel))
        $ext = [IO.Path]::GetExtension($full).ToLower()
        $inside = $full.StartsWith($AppDirFull, [StringComparison]::OrdinalIgnoreCase)
        $blocked = ($rel -like 'local/*') -or ($ext -eq '.php') -or ($rel -like '*data-folder.txt')
        if ((-not $inside) -or $blocked -or (-not (Test-Path -LiteralPath $full -PathType Leaf))) {
          Send-Json $res 404 '{"error":"Not found"}'
        } else {
          $type = $Mime[$ext]
          if (-not $type) { $type = 'application/octet-stream' }
          Send-Bytes $res 200 $type ([IO.File]::ReadAllBytes($full))
        }
      }
    } catch {
      Write-Log ('Request failed: ' + $_.Exception.Message)
      try { Send-Json $res 500 '{"error":"Server error"}' } catch { }
    } finally {
      try { $res.Close() } catch { }
    }
  }
} finally {
  try { $listener.Stop(); $listener.Close() } catch { }
  Write-Log 'Stopped.'
}
