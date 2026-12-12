$ErrorActionPreference = 'Stop'

$resolveRoot = Join-Path $env:ProgramFiles 'Blackmagic Design\DaVinci Resolve'
$python = Join-Path $resolveRoot 'ResolvePython\ResolvePython.exe'
$webServer = Join-Path $PSScriptRoot 'resolve_studio_web.py'

if (-not (Test-Path -LiteralPath $python -PathType Leaf)) {
    throw "DaVinci Resolve's bundled Python runtime was not found: $python"
}
if (-not (Test-Path -LiteralPath $webServer -PathType Leaf)) {
    throw "The local web server was not found: $webServer"
}

& $python $webServer
