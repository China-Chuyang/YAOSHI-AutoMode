[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$installDir = Join-Path $env:LOCALAPPDATA 'YAOSHI-AutoMode'
$logDir = Join-Path $installDir 'logs'
$taskName = 'YAOSHI Auto Mode'
$trayName = 'YAOSHI-Tray-GameScan'
$trayExe = Join-Path $installDir ($trayName + '.exe')
$tempExe = Join-Path $installDir ($trayName + '.new.exe')
$daemonPidPath = Join-Path $installDir 'daemon.pid'
$statePath = Join-Path $installDir 'runtime-state.json'
New-Item -ItemType Directory -Path $installDir -Force | Out-Null
New-Item -ItemType Directory -Path $logDir -Force | Out-Null

if (Test-Path -LiteralPath $statePath) {
    throw 'runtime-state.json exists. Exit all managed games and wait for the original mode to be restored before updating.'
}
$gamesPath = Join-Path $installDir 'games.json'
if (Test-Path -LiteralPath $gamesPath) {
    try {
        $cfg = Get-Content -LiteralPath $gamesPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
        foreach ($g in @($cfg.Games)) {
            if ($g.Enabled -eq $true -and -not [string]::IsNullOrWhiteSpace([string]$g.ProcessName)) {
                $name = [IO.Path]::GetFileNameWithoutExtension([string]$g.ProcessName)
                if (Get-Process -Name $name -ErrorAction SilentlyContinue) {
                    throw "Managed game is running ($($g.Name)). Exit games before installing/updating."
                }
            }
        }
    } catch {
        if ($_.Exception.Message -like 'Managed game is running (*') { throw }
        throw ('Could not validate games.json safely: ' + $_.Exception.Message)
    }
}

$required = @(
    (Join-Path $repoRoot 'src\YAOSHI-AutoMode.ps1'),
    (Join-Path $repoRoot 'src\YAOSHI-AutoMode-Auto.ps1'),
    (Join-Path $repoRoot 'src\Scan-Games.ps1'),
    (Join-Path $repoRoot 'src\YAOSHI-Tray.cs'),
    (Join-Path $repoRoot 'config\games.example.json'),
    (Join-Path $repoRoot 'docs\MQTT-AUTH-PROVIDER.md'),
    (Join-Path $repoRoot 'docs\Get-MqttIdentity.ps1.example')
)
foreach ($f in $required) { if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { throw "Required package file missing: $f" } }

# Compile before stopping or modifying the current scheduled task.
& (Join-Path $repoRoot 'tools\Build-Tray.ps1') -OutputPath $tempExe
if (-not (Test-Path -LiteralPath $tempExe -PathType Leaf)) { throw 'Tray build did not produce an executable; existing task was not changed.' }

$existingTask = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
if ($null -ne $existingTask) {
    try {
        $oldXml = Export-ScheduledTask -TaskName $taskName -ErrorAction Stop
        Set-Content -LiteralPath (Join-Path $logDir 'scheduled-task-before-update.xml') -Value $oldXml -Encoding UTF8
    } catch { }
    Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 800
}
Get-Process -Name $trayName -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 250
if (Test-Path -LiteralPath $daemonPidPath) {
    try {
        $oldPid = [int](Get-Content -LiteralPath $daemonPidPath -Raw)
        $oldProc = Get-Process -Id $oldPid -ErrorAction SilentlyContinue
        if ($oldProc -and $oldProc.ProcessName -ieq 'powershell') { Stop-Process -Id $oldPid -Force -ErrorAction SilentlyContinue }
    } catch { }
    Remove-Item -LiteralPath $daemonPidPath -Force -ErrorAction SilentlyContinue
}

Copy-Item -LiteralPath (Join-Path $repoRoot 'src\YAOSHI-AutoMode.ps1') -Destination (Join-Path $installDir 'YAOSHI-AutoMode.ps1') -Force
Copy-Item -LiteralPath (Join-Path $repoRoot 'src\YAOSHI-AutoMode-Auto.ps1') -Destination (Join-Path $installDir 'YAOSHI-AutoMode-Auto.ps1') -Force
Copy-Item -LiteralPath (Join-Path $repoRoot 'src\Scan-Games.ps1') -Destination (Join-Path $installDir 'Scan-Games.ps1') -Force
if (Test-Path -LiteralPath (Join-Path $repoRoot 'assets\YAOSHI.ico')) {
    Copy-Item -LiteralPath (Join-Path $repoRoot 'assets\YAOSHI.ico') -Destination (Join-Path $installDir 'YAOSHI.ico') -Force
}
New-Item -ItemType Directory -Path (Join-Path $installDir 'docs') -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $repoRoot 'docs\MQTT-AUTH-PROVIDER.md') -Destination (Join-Path $installDir 'docs\MQTT-AUTH-PROVIDER.md') -Force
Copy-Item -LiteralPath (Join-Path $repoRoot 'docs\Get-MqttIdentity.ps1.example') -Destination (Join-Path $installDir 'docs\Get-MqttIdentity.ps1.example') -Force
if (-not (Test-Path -LiteralPath $gamesPath)) {
    Copy-Item -LiteralPath (Join-Path $repoRoot 'config\games.example.json') -Destination $gamesPath
}
Move-Item -LiteralPath $tempExe -Destination $trayExe -Force

$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$action = New-ScheduledTaskAction -Execute $trayExe -WorkingDirectory $installDir
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'YAOSHI Auto Mode native system-tray and game-mode manager.' -Force | Out-Null

$vbs = @'
Option Explicit
Dim shell
Set shell = CreateObject("WScript.Shell")
shell.Run "schtasks.exe /run /tn ""YAOSHI Auto Mode""", 0, False
Set shell = Nothing
'@
Set-Content -LiteralPath (Join-Path $installDir 'Start-Background.vbs') -Value $vbs -Encoding ASCII
Start-ScheduledTask -TaskName $taskName
Start-Sleep -Seconds 3
$tray = Get-Process -Name $trayName -ErrorAction SilentlyContinue | Select-Object -First 1
Write-Host 'Installation completed.' -ForegroundColor Green
Write-Host ('Install directory: ' + $installDir)
Write-Host ('Scheduled task: ' + $taskName)
if ($tray) { Write-Host ('Tray PID: ' + $tray.Id) } else { Write-Warning 'Tray process not detected yet; inspect logs\tray.log.' }
Write-Host 'The tray host is a Windows GUI executable; PowerShell monitor is launched hidden.'
