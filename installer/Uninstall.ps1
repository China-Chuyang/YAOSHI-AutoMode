[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$installDir = Join-Path $env:LOCALAPPDATA 'YAOSHI-AutoMode'
$taskName = 'YAOSHI Auto Mode'
$trayName = 'YAOSHI-Tray-GameScan'
$gamesPath = Join-Path $installDir 'games.json'
$statePath = Join-Path $installDir 'runtime-state.json'
if (Test-Path -LiteralPath $statePath) {
    throw 'A restore state is pending. Exit all managed games and wait for original mode restoration before uninstalling.'
}
if (Test-Path -LiteralPath $gamesPath) {
    $cfg = Get-Content -LiteralPath $gamesPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    foreach ($g in @($cfg.Games)) {
        if ($g.Enabled -eq $true -and -not [string]::IsNullOrWhiteSpace([string]$g.ProcessName)) {
            $name = [IO.Path]::GetFileNameWithoutExtension([string]$g.ProcessName)
            if (Get-Process -Name $name -ErrorAction SilentlyContinue) { throw "Managed game is running ($($g.Name)); exit it before uninstalling." }
        }
    }
}
Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
Get-Process -Name $trayName -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
$pidPath = Join-Path $installDir 'daemon.pid'
if (Test-Path -LiteralPath $pidPath) {
    try { $id = [int](Get-Content -LiteralPath $pidPath -Raw); $p = Get-Process -Id $id -ErrorAction SilentlyContinue; if ($p -and $p.ProcessName -ieq 'powershell') { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue } } catch { }
    Remove-Item -LiteralPath $pidPath -Force -ErrorAction SilentlyContinue
}
Write-Host 'Scheduled task and running application stopped.'
Write-Host ('User configuration and logs were kept at: ' + $installDir)
Write-Host 'Uninstall does not change the current laptop performance mode.'
