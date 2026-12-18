<#
YAOSHI-AutoMode.ps1
Experimental mode switcher for MECHREVO YAOSHI / M6RP55xx.
Version 3 validates SUBACK and requests a fresh read-only status snapshot.
Compatible with Windows PowerShell 5.1.

Examples:
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\YAOSHI-AutoMode.ps1 -Mode status
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\YAOSHI-AutoMode.ps1 -Mode office
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\YAOSHI-AutoMode.ps1 -Mode balanced
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\YAOSHI-AutoMode.ps1 -Mode turbo

The script connects only to 127.0.0.1:13688. It does not write EC registers,
BIOS variables, or Control Center configuration files.
#>
[CmdletBinding()]
param(
    [ValidateSet('status', 'office', 'balanced', 'turbo')]
    [string]$Mode = 'status'
)

$ErrorActionPreference = 'Stop'

$BrokerHost = '127.0.0.1'
$BrokerPort = 13688
$BridgePath = 'C:\Program Files\OEM\机械革命控制中心\AiStoneService\GCUBridge.exe'

$script:TcpClient = $null
$script:Stream = $null
$script:LastStatus = @{}
$script:NextPacketId = 20

function New-ByteStream {
    return (New-Object System.IO.MemoryStream)
}

function Add-MqttString {
    param(
        [System.IO.MemoryStream]$Target,
        [string]$Value
    )

    [byte[]]$bytes = [System.Text.Encoding]::UTF8.GetBytes($Value)
    if ($bytes.Length -gt 65535) {
        throw 'MQTT 字符串过长。'
    }

    $Target.WriteByte([byte](($bytes.Length -shr 8) -band 255))
    $Target.WriteByte([byte]($bytes.Length -band 255))
    if ($bytes.Length -gt 0) {
        $Target.Write($bytes, 0, $bytes.Length)
    }
}

function Get-MqttRemainingLengthBytes {
    param([int]$Length)

    $result = New-ByteStream
    do {
        $digit = $Length % 128
        $Length = [math]::Floor($Length / 128)
        if ($Length -gt 0) {
            $digit = $digit -bor 128
        }
        $result.WriteByte([byte]$digit)
    } while ($Length -gt 0)

    [byte[]]$bytes = $result.ToArray()
    $result.Dispose()
    return ,$bytes
}

function New-MqttPacket {
    param(
        [byte]$Header,
        [byte[]]$Body
    )

    if ($null -eq $Body) {
        $Body = [byte[]]@()
    }

    [byte[]]$remaining = Get-MqttRemainingLengthBytes -Length $Body.Length
    $packetStream = New-ByteStream
    $packetStream.WriteByte($Header)
    if ($remaining.Length -gt 0) {
        $packetStream.Write($remaining, 0, $remaining.Length)
    }
    if ($Body.Length -gt 0) {
        $packetStream.Write($Body, 0, $Body.Length)
    }

    [byte[]]$packet = $packetStream.ToArray()
    $packetStream.Dispose()
    return ,$packet
}

function Send-MqttPacket {
    param([byte[]]$Packet)

    if ($null -eq $script:Stream -or -not $script:Stream.CanWrite) {
        throw 'MQTT 连接尚未建立。'
    }

    $script:Stream.Write($Packet, 0, $Packet.Length)
    $script:Stream.Flush()
}

function Read-ExactBytes {
    param([int]$Count)

    [byte[]]$buffer = New-Object byte[] $Count
    $offset = 0

    while ($offset -lt $Count) {
        $read = $script:Stream.Read($buffer, $offset, $Count - $offset)
        if ($read -le 0) {
            throw 'MQTT 服务端提前关闭连接。'
        }
        $offset += $read
    }

    return ,$buffer
}

function Read-MqttPacket {
    param([int]$TimeoutMs = 1200)

    $script:Stream.ReadTimeout = $TimeoutMs
    [byte[]]$first = New-Object byte[] 1

    try {
        $n = $script:Stream.Read($first, 0, 1)
    }
    catch [System.IO.IOException] {
        return $null
    }

    if ($n -eq 0) {
        throw 'MQTT 服务端已断开连接。'
    }

    $remaining = 0
    $multiplier = 1
    $count = 0
    do {
        [byte[]]$one = Read-ExactBytes -Count 1
        $digit = [int]$one[0]
        $remaining += ($digit -band 127) * $multiplier
        $multiplier *= 128
        $count++
        if ($count -gt 4) {
            throw '收到无效的 MQTT Remaining Length。'
        }
    } while (($digit -band 128) -ne 0)

    if ($remaining -gt 1048576) {
        throw 'MQTT 数据包超过安全读取上限。'
    }

    [byte[]]$body = [byte[]]@()
    if ($remaining -gt 0) {
        [byte[]]$body = Read-ExactBytes -Count $remaining
    }

    return [pscustomobject]@{
        Header = [int]$first[0]
        Type = ([int]$first[0] -shr 4)
        Body = $body
    }
}

function Get-MqttIdentity {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "GCUBridge.exe not found: $Path"
    }

    # Public source deliberately excludes device-specific MQTT credential
    # extraction. Keep the provider on the user's machine under private\.
    $providerPath = Join-Path $PSScriptRoot 'private\Get-MqttIdentity.ps1'
    if (-not (Test-Path -LiteralPath $providerPath -PathType Leaf)) {
        throw 'Missing device-local MQTT identity provider. See docs/MQTT-AUTH-PROVIDER.md; no MQTT packet was sent.'
    }

    $identity = & $providerPath -BridgePath $Path
    if ($null -eq $identity -or
        [string]::IsNullOrWhiteSpace([string]$identity.ClientId) -or
        [string]::IsNullOrWhiteSpace([string]$identity.Username) -or
        [string]::IsNullOrWhiteSpace([string]$identity.Password)) {
        throw 'The local MQTT identity provider returned an invalid identity; no MQTT packet was sent.'
    }

    return @{
        ClientId = [string]$identity.ClientId
        Username = [string]$identity.Username
        Password = [string]$identity.Password
    }
}

function Handle-IncomingPublish {
    param($Packet)

    [byte[]]$body = $Packet.Body
    if ($body.Length -lt 2) {
        return
    }

    $topicLength = ([int]$body[0] -shl 8) -bor [int]$body[1]
    if ($body.Length -lt (2 + $topicLength)) {
        return
    }

    $topic = [System.Text.Encoding]::UTF8.GetString($body, 2, $topicLength)
    $position = 2 + $topicLength
    $qos = ($Packet.Header -shr 1) -band 3

    if ($qos -gt 0) {
        if ($body.Length -lt ($position + 2)) {
            return
        }
        $position += 2
    }

    if ($position -gt $body.Length) {
        return
    }

    $payloadText = [System.Text.Encoding]::UTF8.GetString($body, $position, $body.Length - $position)
    try {
        $obj = $payloadText | ConvertFrom-Json -ErrorAction Stop
        $script:LastStatus[$topic] = $obj
    }
    catch {
        # Ignore non-JSON status payloads. Never print broker payloads or credentials.
    }
}

function Wait-MqttPacketType {
    param(
        [int]$ExpectedType,
        [int]$TimeoutSeconds = 6
    )

    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        $packet = Read-MqttPacket -TimeoutMs 1000
        if ($null -eq $packet) {
            continue
        }

        if ($packet.Type -eq 3) {
            Handle-IncomingPublish -Packet $packet
            continue
        }

        if ($packet.Type -eq $ExpectedType) {
            return $packet
        }
    }

    throw "等待 MQTT 数据包类型 $ExpectedType 超时。"
}

function Connect-GcuBroker {
    $identity = Get-MqttIdentity -Path $BridgePath
    $username = $identity.Username
    $password = $identity.Password
    $clientId = $identity.ClientId

    $script:TcpClient = New-Object System.Net.Sockets.TcpClient
    $script:TcpClient.NoDelay = $true
    $script:TcpClient.ReceiveTimeout = 5000
    $script:TcpClient.SendTimeout = 5000
    $script:TcpClient.Connect($BrokerHost, $BrokerPort)
    $script:Stream = $script:TcpClient.GetStream()
    $script:Stream.ReadTimeout = 5000
    $script:Stream.WriteTimeout = 5000

    # MQTT 3.1.1 CONNECT: clean session + username + password.
    $bodyStream = New-ByteStream
    Add-MqttString -Target $bodyStream -Value 'MQTT'
    $bodyStream.WriteByte([byte]4)
    $bodyStream.WriteByte([byte]0xC2)
    $bodyStream.WriteByte([byte]0)
    $bodyStream.WriteByte([byte]60)
    Add-MqttString -Target $bodyStream -Value $clientId
    Add-MqttString -Target $bodyStream -Value $username
    Add-MqttString -Target $bodyStream -Value $password

    [byte[]]$connectBody = $bodyStream.ToArray()
    $bodyStream.Dispose()

    [byte[]]$connectPacket = New-MqttPacket -Header 0x10 -Body $connectBody
    Send-MqttPacket -Packet $connectPacket

    $reply = Read-MqttPacket -TimeoutMs 5000
    if ($null -eq $reply -or $reply.Type -ne 2 -or $reply.Body.Length -lt 2) {
        throw '没有收到有效的 MQTT CONNACK。'
    }

    if ([int]$reply.Body[1] -ne 0) {
        throw "GCUBridge 拒绝 MQTT 连接，返回码：$([int]$reply.Body[1])。未发送模式命令。"
    }
}

function Subscribe-Status {
    $bodyStream = New-ByteStream
    $bodyStream.WriteByte([byte]0)
    $bodyStream.WriteByte([byte]1)
    Add-MqttString -Target $bodyStream -Value 'Tray/Status'
    $bodyStream.WriteByte([byte]0)
    Add-MqttString -Target $bodyStream -Value 'Fan/Status'
    $bodyStream.WriteByte([byte]0)

    [byte[]]$body = $bodyStream.ToArray()
    $bodyStream.Dispose()

    [byte[]]$packet = New-MqttPacket -Header 0x82 -Body $body
    Send-MqttPacket -Packet $packet
    $suback = Wait-MqttPacketType -ExpectedType 9 -TimeoutSeconds 5

    # SUBACK = Packet Identifier (2 bytes) + one return code per topic.
    if ($suback.Body.Length -lt 4) {
        throw '收到的 MQTT SUBACK 不完整，无法确认状态主题订阅结果。'
    }
    $returnCodes = @($suback.Body[2..($suback.Body.Length - 1)])
    if ($returnCodes -contains [byte]0x80) {
        throw 'GCUBridge 已接受 MQTT 连接，但拒绝订阅一个或多个状态主题。未发送状态查询或模式命令。'
    }
    if ($returnCodes.Count -lt 2) {
        throw 'GCUBridge 返回的状态主题订阅数量不足。未发送状态查询或模式命令。'
    }
    Write-Host ("状态主题订阅成功，返回码：{0}" -f (($returnCodes | ForEach-Object { '0x{0:X2}' -f $_ }) -join ', ')) -ForegroundColor Green
}

function Publish-Qos0 {
    param(
        [string]$Topic,
        [string]$Json
    )

    $bodyStream = New-ByteStream
    Add-MqttString -Target $bodyStream -Value $Topic
    [byte[]]$payload = [System.Text.Encoding]::UTF8.GetBytes($Json)
    if ($payload.Length -gt 0) {
        $bodyStream.Write($payload, 0, $payload.Length)
    }
    [byte[]]$body = $bodyStream.ToArray()
    $bodyStream.Dispose()

    # QoS 0 is used for the read-only GETSTATUS request observed in the
    # vendor Control Center traffic. This does not request a performance change.
    [byte[]]$packet = New-MqttPacket -Header 0x30 -Body $body
    Send-MqttPacket -Packet $packet
}

function Publish-Qos2 {
    param(
        [string]$Topic,
        [string]$Json
    )

    $packetId = $script:NextPacketId
    $script:NextPacketId++
    if ($script:NextPacketId -gt 65000) {
        $script:NextPacketId = 20
    }

    $bodyStream = New-ByteStream
    Add-MqttString -Target $bodyStream -Value $Topic
    $bodyStream.WriteByte([byte](($packetId -shr 8) -band 255))
    $bodyStream.WriteByte([byte]($packetId -band 255))

    [byte[]]$payload = [System.Text.Encoding]::UTF8.GetBytes($Json)
    if ($payload.Length -gt 0) {
        $bodyStream.Write($payload, 0, $payload.Length)
    }

    [byte[]]$body = $bodyStream.ToArray()
    $bodyStream.Dispose()

    [byte[]]$publish = New-MqttPacket -Header 0x34 -Body $body
    Send-MqttPacket -Packet $publish

    $pubrec = Wait-MqttPacketType -ExpectedType 5 -TimeoutSeconds 8
    if ($pubrec.Body.Length -lt 2) {
        throw '收到无效 PUBREC。'
    }
    $receivedId = ([int]$pubrec.Body[0] -shl 8) -bor [int]$pubrec.Body[1]
    if ($receivedId -ne $packetId) {
        throw 'PUBREC Packet Identifier 不匹配。'
    }

    [byte[]]$relBody = @(
        [byte](($packetId -shr 8) -band 255),
        [byte]($packetId -band 255)
    )
    [byte[]]$relPacket = New-MqttPacket -Header 0x62 -Body $relBody
    Send-MqttPacket -Packet $relPacket

    $pubcomp = Wait-MqttPacketType -ExpectedType 7 -TimeoutSeconds 8
    if ($pubcomp.Body.Length -lt 2) {
        throw '收到无效 PUBCOMP。'
    }
    $completedId = ([int]$pubcomp.Body[0] -shl 8) -bor [int]$pubcomp.Body[1]
    if ($completedId -ne $packetId) {
        throw 'PUBCOMP Packet Identifier 不匹配。'
    }
}

function Get-CurrentMode {
    # No control message is sent for a status-only query. Read the broker's status topics.
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt 6) {
        if ($script:LastStatus.ContainsKey('Tray/Status')) {
            $tray = $script:LastStatus['Tray/Status']
            if ($null -ne $tray.OperatingMode -and "$($tray.OperatingMode)" -ne '') {
                return [string]$tray.OperatingMode
            }
        }

        if ($script:LastStatus.ContainsKey('Fan/Status')) {
            $fan = $script:LastStatus['Fan/Status']
            if ($null -ne $fan.OperatingMode -and "$($fan.OperatingMode)" -ne '') {
                return [string]$fan.OperatingMode
            }
            if ($null -ne $fan.ProfileName) {
                switch -Regex ([string]$fan.ProfileName) {
                    '^Mode2_' { return '0' }
                    '^Mode1_' { return '1' }
                    '^Mode3_' { return '2' }
                }
            }
        }

        $packet = Read-MqttPacket -TimeoutMs 1000
        if ($null -ne $packet -and $packet.Type -eq 3) {
            Handle-IncomingPublish -Packet $packet
        }
    }

    return $null
}

function Wait-ForExpectedMode {
    param([string]$ExpectedMode)

    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt 8) {
        if ($script:LastStatus.ContainsKey('Tray/Status')) {
            $value = $script:LastStatus['Tray/Status'].OperatingMode
            if ($null -ne $value -and "$value" -eq $ExpectedMode) {
                return $true
            }
        }

        if ($script:LastStatus.ContainsKey('Fan/Status')) {
            $fan = $script:LastStatus['Fan/Status']
            if ($null -ne $fan.OperatingMode -and "$($fan.OperatingMode)" -eq $ExpectedMode) {
                return $true
            }
            if ($null -ne $fan.ProfileName) {
                $expectedProfile = switch ($ExpectedMode) {
                    '0' { 'Mode2_' }
                    '1' { 'Mode1_' }
                    '2' { 'Mode3_' }
                }
                if ($expectedProfile -and ([string]$fan.ProfileName).StartsWith($expectedProfile)) {
                    return $true
                }
            }
        }

        $packet = Read-MqttPacket -TimeoutMs 1000
        if ($null -ne $packet -and $packet.Type -eq 3) {
            Handle-IncomingPublish -Packet $packet
        }
    }

    return $false
}

try {
    $service = Get-Service -Name 'GCUBridge' -ErrorAction SilentlyContinue
    if ($null -eq $service -or $service.Status -ne 'Running') {
        throw 'GCUBridge 服务没有运行。请先正常打开机械革命控制中心。'
    }

    Connect-GcuBroker
    Subscribe-Status

    # Status topics are not guaranteed to be retained. Ask GCUService for a
    # fresh status snapshot using the read-only request seen in the user's
    # Control Center capture. This is NOT a mode-switch command.
    Publish-Qos0 -Topic 'Fan/Control' -Json '{"Action":"GETSTATUS"}'
    Write-Host '已发送只读 GETSTATUS 请求，正在等待 Fan/Status / Tray/Status ...'

    if ($Mode -eq 'status') {
        $current = Get-CurrentMode
        if ($null -eq $current) {
            $seen = @($script:LastStatus.Keys)
            if ($seen.Count -gt 0) {
                Write-Host ('已收到主题，但未识别到模式字段。收到主题：' + ($seen -join ', ')) -ForegroundColor Yellow
            }
            else {
                Write-Host '已连接并订阅，但 GETSTATUS 后仍未收到状态消息。没有发送模式切换命令。' -ForegroundColor Yellow
            }
        }
        else {
            $label = switch ($current) {
                '0' { '办公模式' }
                '1' { '均衡模式' }
                '2' { '狂暴模式' }
                default { "未知模式 ($current)" }
            }
            Write-Host "当前模式：$label（OperatingMode=$current）" -ForegroundColor Green
        }
    }
    else {
        $mapping = @{
            office   = @{ Action = 'OPERATING_OFFICE_MODE'; Expected = '0'; Label = '办公模式' }
            balanced = @{ Action = 'OPERATING_GAMING_MODE'; Expected = '1'; Label = '均衡模式' }
            turbo    = @{ Action = 'OPERATING_TURBO_MODE'; Expected = '2'; Label = '狂暴模式' }
        }

        $selected = $mapping[$Mode]
        $json = '{"Action":"' + $selected.Action + '","ProfileIndex":0}'
        Write-Host "正在请求切换到：$($selected.Label) ..."
        Publish-Qos2 -Topic 'Fan/Control' -Json $json

        if (Wait-ForExpectedMode -ExpectedMode $selected.Expected) {
            Write-Host "切换确认成功：$($selected.Label)" -ForegroundColor Green
        }
        else {
            Write-Host 'MQTT 已确认消息交付，但 8 秒内没有收到匹配的模式状态。请查看控制中心界面，不要连续重复发送。' -ForegroundColor Yellow
        }
    }
}
catch {
    Write-Host "失败：$($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
finally {
    try {
        if ($null -ne $script:Stream -and $script:Stream.CanWrite) {
            Send-MqttPacket -Packet ([byte[]]@(0xE0, 0x00))
        }
    }
    catch { }

    if ($null -ne $script:Stream) {
        $script:Stream.Dispose()
    }
    if ($null -ne $script:TcpClient) {
        $script:TcpClient.Close()
    }
}
