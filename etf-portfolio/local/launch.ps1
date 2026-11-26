# ETF Portfolio - Windows desktop launcher (started by the Desktop / Start menu shortcut).
# Starts the local server if it isn't running yet, then opens the app in its own window
# (Microsoft Edge or Google Chrome "app" mode, without address bar or tabs).
# Plain ASCII on purpose (Windows PowerShell 5.1).

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot

function Find-Server {
  for ($p = 8765; $p -lt 8775; $p++) {
    try {
      $req = [Net.WebRequest]::Create('http://localhost:' + $p + '/__app/info')
      $req.Proxy = $null
      $req.Timeout = 1500
      $resp = $req.GetResponse()
      $reader = New-Object IO.StreamReader($resp.GetResponseStream())
      $text = $reader.ReadToEnd()
      $reader.Close(); $resp.Close()
      if ($text -match '"app"\s*:\s*"etf-portfolio"') { return $p }
    } catch { }
  }
  return 0
}

function Show-Error([string]$msg) {
  try {
    Add-Type -AssemblyName PresentationFramework
    [System.Windows.MessageBox]::Show($msg, 'ETF Portfolio') | Out-Null
  } catch { Write-Host $msg; Read-Host 'Press Enter to close' }
}

$port = Find-Server
if ($port -eq 0) {
  $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $server = Join-Path $here 'local-server.ps1'
  Start-Process -FilePath $ps -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + $server + '"'), '-App')
  for ($i = 0; $i -lt 60 -and $port -eq 0; $i++) {
    Start-Sleep -Milliseconds 250
    $port = Find-Server
  }
}
if ($port -eq 0) {
  Show-Error ('ETF Portfolio could not start. Details are in: ' + (Join-Path $env:TEMP 'etf-portfolio-server.log'))
  exit 1
}

$url = 'http://localhost:' + $port + '/'
$candidates = @()
if (${env:ProgramFiles(x86)}) { $candidates += (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe') }
if ($env:ProgramFiles) { $candidates += (Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe') }
if ($env:LOCALAPPDATA) { $candidates += (Join-Path $env:LOCALAPPDATA 'Google\Chrome\Application\chrome.exe') }
if ($env:ProgramFiles) { $candidates += (Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe') }
if (${env:ProgramFiles(x86)}) { $candidates += (Join-Path ${env:ProgramFiles(x86)} 'Google\Chrome\Application\chrome.exe') }

$browser = $candidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if ($browser) {
  Start-Process -FilePath $browser -ArgumentList @(('--app=' + $url), '--window-size=1400,900')
} else {
  Start-Process $url
}
