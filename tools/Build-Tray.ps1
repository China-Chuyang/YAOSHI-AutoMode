[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$OutputPath
)
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$source = Join-Path $repoRoot 'src\YAOSHI-Tray.cs'
$icon = Join-Path $repoRoot 'assets\YAOSHI.ico'
if (-not (Test-Path -LiteralPath $source)) { throw "Missing C# source: $source" }
$candidates = @(
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
)
$csc = $candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
if (-not $csc) { throw 'The .NET Framework C# compiler (csc.exe) was not found.' }
$referenceDir = Split-Path -Parent $csc
$references = @('System.dll','System.Core.dll','System.Windows.Forms.dll','System.Drawing.dll','System.Web.Extensions.dll')
$compilerArgs = @('/nologo','/noconfig','/target:winexe','/optimize+','/platform:anycpu',('/out:' + [IO.Path]::GetFullPath($OutputPath)))
if (Test-Path -LiteralPath $icon -PathType Leaf) {
    $compilerArgs += '/win32icon:' + $icon
} else {
    Write-Warning 'Custom YAOSHI.ico not found; the tray app will use the Windows default application icon.'
}
foreach ($name in $references) {
    $path = Join-Path $referenceDir $name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required reference not found beside compiler ($referenceDir): $name" }
    $compilerArgs += '/reference:' + $path
}
$compilerArgs += $source
Write-Host ('Compiler: ' + $csc)
Write-Host ('Reference directory: ' + $referenceDir)
& $csc @compilerArgs
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $OutputPath -PathType Leaf)) {
    throw 'C# tray host compilation failed.'
}
Write-Host ('Build succeeded: ' + $OutputPath)
