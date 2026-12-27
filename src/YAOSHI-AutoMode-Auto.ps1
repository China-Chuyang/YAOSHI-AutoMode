<#
YAOSHI Auto Mode - automatic game mode controller
Designed for Windows PowerShell 5.1 and the user's verified GCUBridge v3 switcher.

Behavior:
 - Watches configured game process names (polling Win32_Process every N seconds).
 - On first configured game launch, reads and saves the current mode, then switches to Turbo.
 - Keeps Turbo while at least one configured game process is running.
 - When all configured games exit, restores the mode captured before the first game launched.
 - Saves state to disk so a daemon restart can recover the original mode.
 - Does not write EC registers, BIOS variables, or Control Center configuration files.

This is process-based detection, not direct scraping of NVIDIA's toast notification.
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 30)]
    [int]$PollSeconds = 2,
    [switch]$Once
)

$ErrorActionPreference = 'Stop'

$script:Root = $PSScriptRoot
$script:Switcher = Join-Path $script:Root 'YAOSHI-AutoMode.ps1'
$script:ConfigPath = Join-Path $script:Root 'games.json'
$script:StatePath = Join-Path $script:Root 'runtime-state.json'
$script:LogDir = Join-Path $script:Root 'logs'
$script:LogPath = Join-Path $script:LogDir 'auto-mode.log'
$script:PidPath = Join-Path $script:Root 'daemon.pid'
$script:PausePath = Join-Path $script:Root 'pause.flag'
$script:PauseLogged = $false
$script:PowerShellExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$script:LastNoStateAttempt = [datetime]::MinValue
$script:LastRestoreAttempt = [datetime]::MinValue
$script:FirstCycle = $true
$script:LastActiveKey = ''
$script:PollSecondsArg = $PollSeconds
$script:PollSecondsWasSpecified = $PSBoundParameters.ContainsKey('PollSeconds')
$script:ConfigLastWriteUtc = [datetime]::MinValue

New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null

function Write-Log {
    param(
        [Parameter(Mandatory=$true)][string]$Message,
        [ValidateSet('INFO','WARN','ERROR')][string]$Level = 'INFO'
    )

    try {
        if (Test-Path -LiteralPath $script:LogPath) {
            $item = Get-Item -LiteralPath $script:LogPath -ErrorAction SilentlyContinue
            if ($item -and $item.Length -gt 2MB) {
                $backup = Join-Path $script:LogDir 'auto-mode.previous.log'
                Move-Item -LiteralPath $script:LogPath -Destination $backup -Force
            }
        }
        $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
        Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8
        Write-Host $line
    }
    catch {
        Write-Host ('日志写入失败：' + $_.Exception.Message)
    }
}

function Read-Config {
    if (-not (Test-Path -LiteralPath $script:ConfigPath)) {
        throw "缺少配置文件：$($script:ConfigPath)"
    }

    $raw = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8
    $config = $raw | ConvertFrom-Json -ErrorAction Stop
    if ($null -eq $config.Games) {
        throw 'games.json 中缺少 Games 数组。'
    }

    $enabled = @($config.Games | Where-Object {
        $_.Enabled -eq $true -and -not [string]::IsNullOrWhiteSpace([string]$_.ProcessName)
    })
    if ($enabled.Count -eq 0) {
        Write-Log '游戏列表没有启用项；守护程序会运行，但不会触发模式切换。' 'WARN'
    }

    $script:Config = $config
    $script:EnabledGames = $enabled
    $script:ConfigLastWriteUtc = (Get-Item -LiteralPath $script:ConfigPath).LastWriteTimeUtc
    if ($script:PollSecondsWasSpecified) {
        $script:PollSeconds = $script:PollSecondsArg
    }
    elseif ($config.PollSeconds) {
        $script:PollSeconds = [Math]::Max(1, [Math]::Min(30, [int]$config.PollSeconds))
    }
    else {
        $script:PollSeconds = 2
    }
}

function Reload-ConfigIfChanged {
    $item = Get-Item -LiteralPath $script:ConfigPath -ErrorAction Stop
    if ($item.LastWriteTimeUtc -gt $script:ConfigLastWriteUtc) {
        $previousCount = @($script:EnabledGames).Count
        Read-Config
        Write-Log ("games.json 已更新，重新加载启用游戏数：{0}（之前：{1}）" -f @($script:EnabledGames).Count, $previousCount)
    }
}

function Get-ActiveGames {
    $nameMap = @{}
    foreach ($game in $script:EnabledGames) {
        $processName = [string]$game.ProcessName
        if (-not $processName.EndsWith('.exe', [StringComparison]::OrdinalIgnoreCase)) {
            $processName += '.exe'
        }
        $nameMap[$processName] = [string]$game.Name
    }

    if ($nameMap.Count -eq 0) {
        return
    }

    $found = @()
    $processes = Get-CimInstance -ClassName Win32_Process -ErrorAction Stop
    foreach ($process in $processes) {
        $processName = [string]$process.Name
        if ($nameMap.ContainsKey($processName)) {
            $found += [pscustomobject]@{
                Name = $nameMap[$processName]
                ProcessName = $processName
                ProcessId = [int]$process.ProcessId
            }
        }
    }
    return $found
}

function Invoke-Switcher {
    param([ValidateSet('status','office','balanced','turbo')][string]$Mode)

    if (-not (Test-Path -LiteralPath $script:Switcher)) {
        throw "找不到已验证的模式切换脚本：$($script:Switcher)"
    }

    $args = @(
        '-NoLogo',
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy', 'Bypass',
        '-File', $script:Switcher,
        '-Mode', $Mode
    )

    $outputLines = @(& $script:PowerShellExe @args 2>&1)
    $exitCode = $LASTEXITCODE
    $outputText = ($outputLines | ForEach-Object { [string]$_ }) -join [Environment]::NewLine

    if ($exitCode -ne 0) {
        throw "模式工具执行失败（退出码 $exitCode）：$outputText"
    }

    return [pscustomobject]@{
        ExitCode = $exitCode
        Text = $outputText
    }
}

function Get-CurrentMode {
    $result = Invoke-Switcher -Mode 'status'
    $match = [regex]::Match($result.Text, 'OperatingMode\s*=\s*([0-2])')
    if (-not $match.Success) {
        throw "状态查询没有返回可识别的 OperatingMode。输出：$($result.Text)"
    }
    return [string]$match.Groups[1].Value
}

function Convert-ModeCodeToName {
    param([string]$Code)
    switch ($Code) {
        '0' { return 'office' }
        '1' { return 'balanced' }
        '2' { return 'turbo' }
        default { throw "不支持的模式编号：$Code" }
    }
}

function Convert-ModeCodeToLabel {
    param([string]$Code)
    switch ($Code) {
        '0' { return '办公模式' }
        '1' { return '均衡模式' }
        '2' { return '狂暴模式' }
        default { return "未知模式($Code)" }
    }
}

function Set-ModeAndVerify {
    param([ValidateSet('office','balanced','turbo')][string]$Mode)

    $expectedCode = switch ($Mode) {
        'office' { '0' }
        'balanced' { '1' }
        'turbo' { '2' }
    }

    $result = Invoke-Switcher -Mode $Mode
    # Query the broker again and verify the numeric OperatingMode. This also works
    # when the console code page differs from the script's output encoding.
    for ($attempt = 1; $attempt -le 4; $attempt++) {
        try {
            $actualCode = Get-CurrentMode
            if ($actualCode -eq $expectedCode) {
                Write-Log ("模式切换确认成功：{0}（OperatingMode={1}）" -f $Mode, $actualCode)
                return
            }
        }
        catch {
            if ($attempt -eq 4) { throw }
        }
        if ($attempt -lt 4) { Start-Sleep -Seconds 2 }
    }
    throw "命令已发送，但状态查询未确认目标模式 $Mode（OperatingMode=$expectedCode）。原始输出：$($result.Text)"
}

function Save-State {
    param([Parameter(Mandatory=$true)]$State)
    $tempPath = $script:StatePath + '.tmp'
    $json = $State | ConvertTo-Json -Depth 8
    Set-Content -LiteralPath $tempPath -Value $json -Encoding UTF8
    Move-Item -LiteralPath $tempPath -Destination $script:StatePath -Force
}

function Read-State {
    if (-not (Test-Path -LiteralPath $script:StatePath)) {
        return $null
    }
    try {
        $raw = Get-Content -LiteralPath $script:StatePath -Raw -Encoding UTF8
        $state = $raw | ConvertFrom-Json -ErrorAction Stop
        if ([string]$state.RestoreMode -notin @('0','1','2')) {
            throw '恢复模式编号无效。'
        }
        return $state
    }
    catch {
        throw "自动化状态文件损坏或无效：$($_.Exception.Message)。请先备份后检查 runtime-state.json。"
    }
}

function Remove-State {
    if (Test-Path -LiteralPath $script:StatePath) {
        Remove-Item -LiteralPath $script:StatePath -Force
    }
}

function Get-ActiveKey {
    param([object[]]$Active)
    if ($Active.Count -eq 0) { return '' }
    return (($Active | ForEach-Object { '{0}:{1}' -f $_.ProcessName, $_.ProcessId } | Sort-Object) -join ';')
}

function Get-GameSummary {
    param([object[]]$Active)
    if ($Active.Count -eq 0) { return '无' }
    return (($Active | ForEach-Object { '{0} (PID {1})' -f $_.Name, $_.ProcessId } | Sort-Object -Unique) -join ', ')
}

function Invoke-AutomationCycle {
    $active = @(Get-ActiveGames)
    $activeKey = Get-ActiveKey -Active $active

    if ($activeKey -ne $script:LastActiveKey) {
        if ($active.Count -gt 0) {
            Write-Log ('检测到受管游戏：' + (Get-GameSummary -Active $active))
        }
        else {
            Write-Log '没有受管游戏进程运行。'
        }
        $script:LastActiveKey = $activeKey
    }

    $state = Read-State

    if ($active.Count -gt 0) {
        if ($null -eq $state) {
            if (((Get-Date) - $script:LastNoStateAttempt).TotalSeconds -lt 30) {
                return
            }
            $script:LastNoStateAttempt = Get-Date

            # Persist the original mode before sending the Turbo request. If the
            # daemon exits unexpectedly, the next run can still restore it.
            $currentMode = Get-CurrentMode
            $state = [pscustomobject]@{
                RestoreMode = [string]$currentMode
                StartedAt = (Get-Date).ToString('o')
                ActiveGames = @($active | ForEach-Object { $_.ProcessName })
                TurboApplied = ($currentMode -eq '2')
                LastTurboAttemptUtc = ''
            }
            Save-State -State $state
            Write-Log ('已保存游戏前模式：' + (Convert-ModeCodeToLabel -Code $currentMode))
        }
        else {
            $newNames = @($active | ForEach-Object { $_.ProcessName } | Sort-Object -Unique)
            $oldNames = @($state.ActiveGames | Sort-Object -Unique)
            $newJoined = $newNames -join ';'
            $oldJoined = $oldNames -join ';'
            if ($newJoined -ne $oldJoined) {
                $state.ActiveGames = $newNames
                Save-State -State $state
            }
        }

        if ($script:FirstCycle -and $null -ne $state) {
            try {
                $startupMode = Get-CurrentMode
                $state.TurboApplied = ($startupMode -eq '2')
                Save-State -State $state
            }
            catch {
                Write-Log ('启动时无法核实当前模式：' + $_.Exception.Message) 'WARN'
            }
        }

        if (-not [bool]$state.TurboApplied) {
            $elapsedSinceAttempt = 999999.0
            if (-not [string]::IsNullOrWhiteSpace([string]$state.LastTurboAttemptUtc)) {
                $parsedAttempt = [datetime]::MinValue
                if ([datetime]::TryParse([string]$state.LastTurboAttemptUtc, [ref]$parsedAttempt)) {
                    $elapsedSinceAttempt = ((Get-Date).ToUniversalTime() - $parsedAttempt.ToUniversalTime()).TotalSeconds
                }
            }
            if ($elapsedSinceAttempt -ge 30) {
                $state.LastTurboAttemptUtc = (Get-Date).ToUniversalTime().ToString('o')
                Save-State -State $state
                try {
                    Write-Log '正在切换到狂暴模式。'
                    Set-ModeAndVerify -Mode 'turbo'
                    $state.TurboApplied = $true
                    Save-State -State $state
                }
                catch {
                    Write-Log ('狂暴模式切换失败，将在稍后重试：' + $_.Exception.Message) 'ERROR'
                }
            }
        }
    }
    else {
        if ($null -ne $state) {
            if (((Get-Date) - $script:LastRestoreAttempt).TotalSeconds -lt 15) {
                return
            }
            $script:LastRestoreAttempt = Get-Date

            $restoreMode = [string]$state.RestoreMode
            $currentMode = Get-CurrentMode
            if ($currentMode -eq $restoreMode) {
                Write-Log ('游戏已退出，当前已经是原模式：' + (Convert-ModeCodeToLabel -Code $restoreMode) + '。清理恢复状态。')
                Remove-State
            }
            else {
                Write-Log ('所有受管游戏已退出，恢复游戏前模式：' + (Convert-ModeCodeToLabel -Code $restoreMode))
                $target = Convert-ModeCodeToName -Code $restoreMode
                Set-ModeAndVerify -Mode $target
                Remove-State
                Write-Log '原模式恢复成功，已清除临时状态。'
            }
        }
    }

    $script:FirstCycle = $false
}

function Invoke-PauseGuard {
    if (-not (Test-Path -LiteralPath $script:PausePath)) {
        if ($script:PauseLogged) {
            Write-Log '自动模式切换已恢复。'
            $script:PauseLogged = $false
        }
        return $false
    }

    if (-not $script:PauseLogged) {
        Write-Log '检测到托盘暂停请求；正在停止自动切换并安全恢复游戏前模式。'
        $script:PauseLogged = $true
    }

    $state = Read-State
    if ($null -ne $state) {
        $restoreMode = [string]$state.RestoreMode
        $currentMode = Get-CurrentMode
        if ($currentMode -ne $restoreMode) {
            $target = Convert-ModeCodeToName -Code $restoreMode
            Write-Log ('暂停前恢复游戏前模式：' + (Convert-ModeCodeToLabel -Code $restoreMode))
            Set-ModeAndVerify -Mode $target
        }
        Remove-State
        Write-Log '暂停状态已安全处理；自动切换保持暂停。'
    }
    return $true
}

# Prevent duplicate background instances.
$mutex = New-Object -TypeName System.Threading.Mutex -ArgumentList @($false, 'Local\YAOSHI_AutoMode_Daemon')
$ownsMutex = $false
try {
    $ownsMutex = $mutex.WaitOne(0)
    if (-not $ownsMutex) {
        Write-Host 'YAOSHI Auto Mode 已经在运行，不再启动第二个实例。'
        exit 0
    }

    if (-not (Test-Path -LiteralPath $script:Switcher)) {
        throw "缺少模式切换脚本：$($script:Switcher)"
    }
    Read-Config
    Set-Content -LiteralPath $script:PidPath -Value $PID -Encoding ASCII
    Write-Log ('守护程序已启动。轮询间隔：' + $script:PollSeconds + ' 秒；启用游戏数：' + $script:EnabledGames.Count)
    Write-Log '游戏触发采用进程名白名单；首次游戏启动时保存当前模式，最后一个受管游戏退出后恢复。'

    do {
        try {
            Reload-ConfigIfChanged
            if (-not (Invoke-PauseGuard)) { Invoke-AutomationCycle }
        }
        catch {
            Write-Log ('本轮检测发生错误：' + $_.Exception.Message) 'ERROR'
        }

        if (-not $Once) {
            Start-Sleep -Seconds $script:PollSeconds
        }
    } while (-not $Once)
}
catch {
    Write-Log ('守护程序无法启动：' + $_.Exception.Message) 'ERROR'
    exit 1
}
finally {
    if (Test-Path -LiteralPath $script:PidPath) {
        try {
            $storedPid = [int](Get-Content -LiteralPath $script:PidPath -Raw)
            if ($storedPid -eq $PID) {
                Remove-Item -LiteralPath $script:PidPath -Force
            }
        }
        catch { }
    }
    if ($ownsMutex) {
        try { $mutex.ReleaseMutex() } catch { }
    }
    if ($null -ne $mutex) {
        $mutex.Dispose()
    }
}
