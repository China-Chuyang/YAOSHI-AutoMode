[CmdletBinding()]
param(
    [switch]$Quiet,
    [switch]$Manual
)

# YAOSHI Auto Mode - local PC game discovery for Windows PowerShell 5.1.
# Supported discovery sources: Steam app manifests, Epic .item manifests,
# and known game-library folders on fixed drives.
# This script never launches discovered executables.

$ErrorActionPreference = 'Stop'
$script:Root = $PSScriptRoot
$script:ConfigPath = Join-Path $script:Root 'games.json'
$script:LogDir = Join-Path $script:Root 'logs'
$script:LogPath = Join-Path $script:LogDir 'auto-mode.log'
$script:DiscoveredCount = 0
$script:AddedCount = 0
$script:UpdatedCount = 0
$script:SkippedCount = 0

function Write-ScanMessage {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '{0} [{1}] [GameScan] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    try {
        New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null
        Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8
    } catch { }
    if (-not $Quiet) { Write-Host $line }
}

function Add-UniquePath {
    param([hashtable]$Map, [string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return }
    $expanded = [Environment]::ExpandEnvironmentVariables($Path.Trim().Trim('"'))
    if (-not [System.IO.Path]::IsPathRooted($expanded)) { return }
    try { $full = [System.IO.Path]::GetFullPath($expanded).TrimEnd('\') } catch { return }
    if (Test-Path -LiteralPath $full -PathType Container) {
        $key = $full.ToLowerInvariant()
        if (-not $Map.ContainsKey($key)) { $Map[$key] = $full }
    }
}

function Get-SteamRoots {
    $map = @{}
    $registrySpecs = @(
        @{ Path = 'HKCU:\Software\Valve\Steam'; Names = @('SteamPath','InstallPath') },
        @{ Path = 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam'; Names = @('InstallPath','SteamPath') },
        @{ Path = 'HKLM:\SOFTWARE\Valve\Steam'; Names = @('InstallPath','SteamPath') }
    )
    foreach ($spec in $registrySpecs) {
        try {
            $item = Get-ItemProperty -LiteralPath $spec.Path -ErrorAction Stop
            foreach ($name in $spec.Names) {
                $value = [string]$item.$name
                if (-not [string]::IsNullOrWhiteSpace($value)) {
                    $value = $value.Replace('/','\')
                    Add-UniquePath -Map $map -Path $value
                }
            }
        } catch { }
    }

    $script:FixedDrives = @()
    try {
        $script:FixedDrives = @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction Stop | ForEach-Object { [string]$_.DeviceID })
    } catch {
        $script:FixedDrives = @('C:')
    }
    foreach ($drive in $script:FixedDrives) {
        Add-UniquePath -Map $map -Path (Join-Path ($drive + '\') 'Steam')
        Add-UniquePath -Map $map -Path (Join-Path ($drive + '\') 'SteamLibrary')
        Add-UniquePath -Map $map -Path (Join-Path ($drive + '\') 'Program Files (x86)\Steam')
        Add-UniquePath -Map $map -Path (Join-Path ($drive + '\') 'Program Files\Steam')
    }

    # Discover additional libraries registered in each Steam libraryfolders.vdf.
    $initial = @($map.Values)
    foreach ($steamRoot in $initial) {
        $vdf = Join-Path $steamRoot 'steamapps\libraryfolders.vdf'
        if (Test-Path -LiteralPath $vdf -PathType Leaf) {
            try {
                $raw = Get-Content -LiteralPath $vdf -Raw -ErrorAction Stop
                foreach ($match in [regex]::Matches($raw, '"path"\s+"([^"]+)"')) {
                    $pathValue = $match.Groups[1].Value.Replace('\\','\')
                    Add-UniquePath -Map $map -Path $pathValue
                }
            } catch { }
        }
    }
    return @($map.Values)
}

function Get-ExeScore {
    param(
        [System.IO.FileInfo]$File,
        [string]$InstallRoot
    )
    $name = $File.Name
    $badName = '(?i)^(unins.*|setup.*|vc_redist.*|dxsetup.*|crashreportclient.*|unitycrashhandler.*|easyanticheat.*|beservice.*|battleye.*|werfault.*|steam.*|epicgameslauncher.*|ubisoftconnect.*|eadesktop.*|origin.*|riotclient.*|.*(uninstaller|installer|redistributable|redist|crashreport|crashhandler|anticheat|updater).*)\.exe$'
    if ($name -match $badName) { return $null }
    if ($File.Length -lt 300KB) { return $null }

    $relative = $File.FullName.Substring($InstallRoot.Length).TrimStart('\')
    $depth = @($relative -split '\\').Count - 1
    $sizeMb = [double]$File.Length / 1MB
    $score = [math]::Log([math]::Max(1.0, [math]::Min($sizeMb, 500.0)) + 1.0) * 8.0
    $score -= ($depth * 2.0)

    $version = [Diagnostics.FileVersionInfo]::GetVersionInfo($File.FullName)
    $description = [string]$version.FileDescription
    $product = [string]$version.ProductName
    if (-not [string]::IsNullOrWhiteSpace($description) -or -not [string]::IsNullOrWhiteSpace($product)) { $score += 7 }
    if ($relative -match '(?i)Binaries\\(Win64|Win32)\\') { $score += 22 }
    if ($name -match '(?i)-Win64-Shipping\.exe$') { $score += 35 }
    elseif ($name -match '(?i)-Shipping\.exe$') { $score += 25 }
    if ($name -match '(?i)(^|[-_])(game|client)([-_]|\.exe)') { $score += 5 }
    if ($name -match '(?i)launcher') { $score -= 18 }
    if ($relative -match '(?i)(^|\\)(launcher|support|redist|redistributables|easyanticheat|battleye|crashreportclient)(\\|$)') { $score -= 35 }
    if ($depth -le 1) { $score += 8 }

    return [pscustomobject]@{
        File = $File
        Score = [math]::Round($score, 2)
        Description = $description
        Product = $product
        RelativePath = $relative
    }
}

function Get-GameExecutable {
    param(
        [string]$InstallDir,
        [string]$ExplicitExecutable = ''
    )
    if (-not (Test-Path -LiteralPath $InstallDir -PathType Container)) { return $null }

    if (-not [string]::IsNullOrWhiteSpace($ExplicitExecutable)) {
        $candidatePath = [Environment]::ExpandEnvironmentVariables($ExplicitExecutable.Trim().Trim('"')).Replace('/','\')
        if (-not [System.IO.Path]::IsPathRooted($candidatePath)) {
            $candidatePath = Join-Path $InstallDir $candidatePath.TrimStart('\')
        }
        if ([System.IO.Path]::GetExtension($candidatePath) -ieq '.exe' -and (Test-Path -LiteralPath $candidatePath -PathType Leaf)) {
            $file = Get-Item -LiteralPath $candidatePath
            $scoreInfo = Get-ExeScore -File $file -InstallRoot $InstallDir
            if ($null -ne $scoreInfo) {
                return [pscustomobject]@{ File = $file; Score = [math]::Max(100.0, $scoreInfo.Score); Confidence = 'High'; Method = 'Launcher manifest executable' }
            }
        }
    }

    $skipDirs = @('redist','redistributables','_commonredist','easyanticheat','battleye','support','directx','dotnet','crashreportclient','__installer','installers','prerequisites')
    $queue = New-Object System.Collections.Queue
    $queue.Enqueue([pscustomobject]@{ Path = $InstallDir; Depth = 0 })
    $candidates = @()
    $visited = 0
    $maxDirectories = 1800
    $maxDepth = 6

    while ($queue.Count -gt 0 -and $visited -lt $maxDirectories) {
        $node = $queue.Dequeue()
        $visited++
        try {
            $files = Get-ChildItem -LiteralPath $node.Path -Filter '*.exe' -File -ErrorAction SilentlyContinue
            foreach ($file in $files) {
                $info = Get-ExeScore -File $file -InstallRoot $InstallDir
                if ($null -ne $info) { $candidates += $info }
            }
        } catch { }

        if ($node.Depth -lt $maxDepth) {
            try {
                $dirs = Get-ChildItem -LiteralPath $node.Path -Directory -Force -ErrorAction SilentlyContinue
                foreach ($dir in $dirs) {
                    if ($skipDirs -contains $dir.Name.ToLowerInvariant()) { continue }
                    if (($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                    $queue.Enqueue([pscustomobject]@{ Path = $dir.FullName; Depth = ($node.Depth + 1) })
                }
            } catch { }
        }
    }

    if ($candidates.Count -eq 0) { return $null }
    $best = $candidates | Sort-Object -Property Score -Descending | Select-Object -First 1
    $confidence = 'Medium'
    if ($candidates.Count -eq 1 -or $best.Score -ge 55) { $confidence = 'High' }
    return [pscustomobject]@{ File = $best.File; Score = $best.Score; Confidence = $confidence; Method = 'Executable ranking heuristic' }
}

function Add-DiscoveredGame {
    param(
        [string]$Name,
        [string]$InstallDir,
        [string]$Source,
        [string]$ExplicitExecutable = '',
        [bool]$AutoEnable = $false
    )
    if ([string]::IsNullOrWhiteSpace($Name) -or [string]::IsNullOrWhiteSpace($InstallDir)) { return }
    $gameExe = Get-GameExecutable -InstallDir $InstallDir -ExplicitExecutable $ExplicitExecutable
    if ($null -eq $gameExe -or $null -eq $gameExe.File) {
        $script:SkippedCount++
        return
    }

    $processName = $gameExe.File.Name
    $key = $processName.ToLowerInvariant()
    $script:DiscoveredCount++
    if ($script:GameMap.ContainsKey($key)) {
        $existing = $script:GameMap[$key]
        # A launcher manifest has stronger provenance than a generic folder scan.
        if ($Source -like 'Folder:*' -and [string]$existing.Source -notlike 'Folder:*' -and [bool]$existing.AutoDiscovered) { return }
        # Preserve the user's name, enabled state, and process identity.
        $metadata = @{
            Source = $Source
            InstallDir = $InstallDir
            DetectionConfidence = $gameExe.Confidence
            DetectionMethod = $gameExe.Method
            AutoDiscovered = $true
        }
        foreach ($metadataKey in $metadata.Keys) {
            if ($existing.PSObject.Properties.Name -contains $metadataKey) {
                $existing.($metadataKey) = $metadata[$metadataKey]
            } else {
                Add-Member -InputObject $existing -MemberType NoteProperty -Name $metadataKey -Value $metadata[$metadataKey] -Force
            }
        }
        $script:UpdatedCount++
        return
    }

    $newGame = [pscustomobject]@{
        Name = $Name
        ProcessName = $processName
        Enabled = [bool]$AutoEnable
        Source = $Source
        InstallDir = $InstallDir
        DetectionConfidence = $gameExe.Confidence
        DetectionMethod = $gameExe.Method
        AutoDiscovered = $true
    }
    [void]$script:Games.Add($newGame)
    $script:GameMap[$key] = $newGame
    $script:AddedCount++
}

function Get-ManifestValue {
    param([string]$Text, [string]$Key)
    $pattern = '"' + [regex]::Escape($Key) + '"\s+"((?:\\.|[^"])*)"'
    $match = [regex]::Match($Text, $pattern)
    if ($match.Success) { return $match.Groups[1].Value.Replace('\\','\') }
    return ''
}

# Prevent a scheduled background scan and a tray-menu manual scan from
# writing games.json at the same time.
$scanMutex = New-Object -TypeName System.Threading.Mutex -ArgumentList @($false, 'Local\YAOSHI_AutoMode_GameDiscovery')
$scanMutexOwned = $false
try {
    try { $scanMutexOwned = $scanMutex.WaitOne(0) }
    catch [System.Threading.AbandonedMutexException] { $scanMutexOwned = $true }
    if (-not $scanMutexOwned) {
        Write-ScanMessage 'A game library scan is already in progress; this request was skipped.' 'WARN'
        try { $scanMutex.Dispose() } catch { }
        exit 2
    }
} catch {
    try { $scanMutex.Dispose() } catch { }
    Write-ScanMessage ('Could not acquire the game scan lock: ' + $_.Exception.Message) 'ERROR'
    exit 1
}

try {
    if (-not (Test-Path -LiteralPath $script:ConfigPath -PathType Leaf)) {
        throw "games.json not found: $script:ConfigPath"
    }
    $rawConfig = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8
    $config = $rawConfig | ConvertFrom-Json -ErrorAction Stop
    if ($null -eq $config.Games) { $config | Add-Member -MemberType NoteProperty -Name Games -Value @() -Force }

    if ($null -eq $config.AutoDiscovery) {
        $defaultDiscovery = [pscustomobject]@{
            Enabled = $true
            ScanIntervalMinutes = 30
            AutoEnableFromLaunchers = $false
            AutoEnableFromCommonFolders = $false
            SearchRoots = @()
        }
        $config | Add-Member -MemberType NoteProperty -Name AutoDiscovery -Value $defaultDiscovery -Force
    }

    $scanConfig = $config.AutoDiscovery
    if ($scanConfig.Enabled -eq $false -and -not $Manual) {
        Write-ScanMessage 'Automatic discovery is disabled in games.json; no changes made. Use the manual tray scan to scan on demand.'
        exit 0
    }
    if ($Manual) {
        Write-ScanMessage 'Manual game library scan requested.'
    }
    $autoEnableLaunchers = $false
    if ($null -ne $scanConfig.AutoEnableFromLaunchers) { $autoEnableLaunchers = [bool]$scanConfig.AutoEnableFromLaunchers }
    $autoEnableFolders = $false
    if ($null -ne $scanConfig.AutoEnableFromCommonFolders) { $autoEnableFolders = [bool]$scanConfig.AutoEnableFromCommonFolders }

    $script:Games = New-Object System.Collections.ArrayList
    $script:GameMap = @{}
    foreach ($game in @($config.Games)) {
        if ($null -eq $game) { continue }
        [void]$script:Games.Add($game)
        $existingName = [string]$game.ProcessName
        if (-not [string]::IsNullOrWhiteSpace($existingName)) {
            if (-not $existingName.EndsWith('.exe', [StringComparison]::OrdinalIgnoreCase)) { $existingName += '.exe' }
            $script:GameMap[$existingName.ToLowerInvariant()] = $game
        }
    }

    # Steam: enumerate registered Steam roots and each library's app manifests.
    $steamRoots = @(Get-SteamRoots)
    foreach ($steamRoot in $steamRoots) {
        $appsDir = Join-Path $steamRoot 'steamapps'
        if (-not (Test-Path -LiteralPath $appsDir -PathType Container)) { continue }
        $manifests = Get-ChildItem -LiteralPath $appsDir -Filter 'appmanifest_*.acf' -File -ErrorAction SilentlyContinue
        foreach ($manifest in $manifests) {
            try {
                $text = Get-Content -LiteralPath $manifest.FullName -Raw -ErrorAction Stop
                $name = Get-ManifestValue -Text $text -Key 'name'
                $installFolder = Get-ManifestValue -Text $text -Key 'installdir'
                if ([string]::IsNullOrWhiteSpace($name) -or [string]::IsNullOrWhiteSpace($installFolder)) { continue }
                if ($name -match '(?i)steamworks common redistributables|steam linux runtime|proton|steamvr|dedicated server|sdk') { continue }
                $installDir = Join-Path (Join-Path $appsDir 'common') $installFolder
                Add-DiscoveredGame -Name $name -InstallDir $installDir -Source 'Steam' -AutoEnable $autoEnableLaunchers
            } catch { Write-ScanMessage ('Skipped Steam manifest ' + $manifest.Name + ': ' + $_.Exception.Message) 'WARN' }
        }
    }

    # Epic Games Launcher: .item manifests provide DisplayName, InstallLocation and LaunchExecutable.
    $epicManifestRoots = @(
        (Join-Path $env:ProgramData 'Epic\EpicGamesLauncher\Data\Manifests'),
        (Join-Path $env:LOCALAPPDATA 'EpicGamesLauncher\Saved\Manifests')
    )
    foreach ($manifestRoot in $epicManifestRoots) {
        if (-not (Test-Path -LiteralPath $manifestRoot -PathType Container)) { continue }
        $items = Get-ChildItem -LiteralPath $manifestRoot -Filter '*.item' -File -ErrorAction SilentlyContinue
        foreach ($item in $items) {
            try {
                $manifest = Get-Content -LiteralPath $item.FullName -Raw | ConvertFrom-Json -ErrorAction Stop
                $name = [string]$manifest.DisplayName
                $installDir = [string]$manifest.InstallLocation
                $launchExe = [string]$manifest.LaunchExecutable
                if (-not [string]::IsNullOrWhiteSpace($name) -and -not [string]::IsNullOrWhiteSpace($installDir)) {
                    Add-DiscoveredGame -Name $name -InstallDir $installDir -Source 'Epic' -ExplicitExecutable $launchExe -AutoEnable $autoEnableLaunchers
                }
            } catch { Write-ScanMessage ('Skipped Epic manifest ' + $item.Name + ': ' + $_.Exception.Message) 'WARN' }
        }
    }

    # Known game library roots on fixed drives. These are scanned only one folder level deep.
    $rootNames = @(
        'Games', 'Epic Games', 'XboxGames',
        'EA Games', 'Origin Games', 'GOG Games', 'Ubisoft Game Launcher\games',
        'Battle.net', 'Riot Games', 'Program Files\EA Games',
        'Program Files (x86)\EA Games', 'Program Files (x86)\Origin Games',
        'Program Files (x86)\Ubisoft\Ubisoft Game Launcher\games',
        'Program Files (x86)\GOG Galaxy\Games', 'Program Files\GOG Galaxy\Games'
    )
    $commonRootMap = @{}
    foreach ($drive in $script:FixedDrives) {
        foreach ($relativeRoot in $rootNames) {
            Add-UniquePath -Map $commonRootMap -Path (Join-Path ($drive + '\') $relativeRoot)
        }
    }
    foreach ($customRoot in @($scanConfig.SearchRoots)) {
        Add-UniquePath -Map $commonRootMap -Path ([string]$customRoot)
    }

    foreach ($commonRoot in @($commonRootMap.Values)) {
        try {
            $children = Get-ChildItem -LiteralPath $commonRoot -Directory -Force -ErrorAction SilentlyContinue
            foreach ($child in $children) {
                if ($child.Name -match '(?i)^(redist|redistributables|support|launcher|_commonredist|commonredist|riot client|ubisoft connect|epic online services|ea app|battle\.net agent)$') { continue }
                Add-DiscoveredGame -Name $child.Name -InstallDir $child.FullName -Source ('Folder:' + $commonRoot) -AutoEnable $autoEnableFolders
            }
            # Some roots contain a game directly rather than one directory per game.
            $topLevelExe = Get-ChildItem -LiteralPath $commonRoot -Filter '*.exe' -File -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($null -ne $topLevelExe) {
                Add-DiscoveredGame -Name (Split-Path $commonRoot -Leaf) -InstallDir $commonRoot -Source ('Folder:' + $commonRoot) -AutoEnable $autoEnableFolders
            }
        } catch { Write-ScanMessage ('Skipped folder root ' + $commonRoot + ': ' + $_.Exception.Message) 'WARN' }
    }

    $config.Games = @($script:Games.ToArray())
    $json = $config | ConvertTo-Json -Depth 12
    $tempPath = $script:ConfigPath + '.scan.tmp'
    $utf8Bom = New-Object System.Text.UTF8Encoding -ArgumentList $true
    [System.IO.File]::WriteAllText($tempPath, $json, $utf8Bom)
    Move-Item -LiteralPath $tempPath -Destination $script:ConfigPath -Force

    Write-ScanMessage ('Scan complete. Game executables found: {0}; added: {1}; existing entries enriched: {2}; folders/manifests skipped: {3}; total entries: {4}.' -f $script:DiscoveredCount, $script:AddedCount, $script:UpdatedCount, $script:SkippedCount, $script:Games.Count)
    if (-not $Quiet) {
        Write-Host ''
        Write-Host 'Newly discovered game entries are in games.json.'
        Write-Host 'Launcher-manifest games follow AutoEnableFromLaunchers; folder-only discoveries follow AutoEnableFromCommonFolders.'
    }
    exit 0
}
catch {
    Write-ScanMessage ('Scan failed: ' + $_.Exception.Message) 'ERROR'
    exit 1
}
finally {
    if ($scanMutexOwned) {
        try { $scanMutex.ReleaseMutex() } catch { }
    }
    if ($null -ne $scanMutex) {
        try { $scanMutex.Dispose() } catch { }
    }
}
