[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)

$script:ServerVersion = '0.1.0'
$script:DefaultOutputDirectory = Join-Path $env:USERPROFILE 'Videos\ResolveStudio'
$script:ResolveRoot = Join-Path $env:ProgramFiles 'Blackmagic Design\DaVinci Resolve'
$script:ResolvePython = Join-Path $script:ResolveRoot 'ResolvePython\ResolvePython.exe'
$script:ResolveBridge = Join-Path $PSScriptRoot 'resolve_bridge.py'

function Send-JsonLine {
    param([Parameter(Mandatory = $true)]$Value)

    $json = ConvertTo-Json -InputObject $Value -Depth 50 -Compress
    [Console]::Out.WriteLine($json)
    [Console]::Out.Flush()
}

function Send-RpcError {
    param($Id, [int]$Code, [string]$Message)

    Send-JsonLine @{
        jsonrpc = '2.0'
        id = $Id
        error = @{ code = $Code; message = $Message }
    }
}

function Get-ArgumentValue {
    param($Arguments, [string]$Name, $Default = $null)

    if ($null -ne $Arguments -and $Arguments.PSObject.Properties.Name -contains $Name) {
        return $Arguments.$Name
    }

    return $Default
}

function Get-OutputDirectory {
    param($RequestedPath)

    $path = $script:DefaultOutputDirectory
    if (-not [string]::IsNullOrWhiteSpace([string]$RequestedPath)) {
        $path = [string]$RequestedPath
    }
    if (-not [System.IO.Path]::IsPathRooted($path)) {
        throw 'The output folder must be an absolute path.'
    }

    $fullPath = [System.IO.Path]::GetFullPath($path)
    [System.IO.Directory]::CreateDirectory($fullPath) | Out-Null
    return $fullPath
}

function Get-FileStem {
    param([string]$Name, [string]$DefaultName)

    if ([string]::IsNullOrWhiteSpace($Name)) {
        $Name = $DefaultName
    }

    $invalidCharacters = [System.IO.Path]::GetInvalidFileNameChars()
    $safeName = ([string]$Name).Trim()
    foreach ($character in $invalidCharacters) {
        $safeName = $safeName.Replace([string]$character, '_')
    }
    $safeName = $safeName.Trim(' ', '.')
    if ([string]::IsNullOrWhiteSpace($safeName)) {
        throw 'The output name does not contain any valid filename characters.'
    }
    return $safeName
}

function Write-NewFile {
    param(
        [string]$Path,
        [byte[]]$Bytes
    )

    $stream = $null
    try {
        $stream = [System.IO.File]::Open(
            $Path,
            [System.IO.FileMode]::CreateNew,
            [System.IO.FileAccess]::Write,
            [System.IO.FileShare]::None
        )
        $stream.Write($Bytes, 0, $Bytes.Length)
    }
    finally {
        if ($null -ne $stream) {
            $stream.Dispose()
        }
    }
}

function ConvertTo-SrtTimestamp {
    param([double]$Seconds)

    $totalMilliseconds = [long][math]::Round(
        $Seconds * 1000,
        [MidpointRounding]::AwayFromZero
    )
    $hours = [math]::Floor($totalMilliseconds / 3600000)
    $minutes = [math]::Floor(($totalMilliseconds % 3600000) / 60000)
    $remainingMilliseconds = $totalMilliseconds % 60000
    $wholeSeconds = [math]::Floor($remainingMilliseconds / 1000)
    $milliseconds = $remainingMilliseconds % 1000
    return ('{0:00}:{1:00}:{2:00},{3:000}' -f $hours, $minutes, $wholeSeconds, $milliseconds)
}

function New-SrtFile {
    param($Arguments)

    $captions = @(Get-ArgumentValue $Arguments 'captions')
    if ($captions.Count -eq 0) {
        throw 'Provide at least one caption with numeric start and end times in seconds and non-empty text.'
    }

    $lines = [System.Collections.Generic.List[string]]::new()
    $previousStart = -1.0
    for ($index = 0; $index -lt $captions.Count; $index++) {
        $caption = $captions[$index]
        $startValue = Get-ArgumentValue $caption 'start'
        $endValue = Get-ArgumentValue $caption 'end'
        $text = [string](Get-ArgumentValue $caption 'text')
        $start = 0.0
        $end = 0.0
        $numberStyle = [System.Globalization.NumberStyles]::Float
        $culture = [System.Globalization.CultureInfo]::InvariantCulture

        if (-not [double]::TryParse([string]$startValue, $numberStyle, $culture, [ref]$start) -or
            -not [double]::TryParse([string]$endValue, $numberStyle, $culture, [ref]$end)) {
            throw "Caption $($index + 1) must have numeric start and end times in seconds."
        }
        if ([double]::IsNaN($start) -or [double]::IsInfinity($start) -or
            [double]::IsNaN($end) -or [double]::IsInfinity($end) -or
            $start -lt 0 -or $end -le $start) {
            throw "Caption $($index + 1) has invalid timing; end must be greater than start and both must be finite non-negative seconds."
        }
        if ($start -lt $previousStart) {
            throw "Caption $($index + 1) starts before the previous caption. Provide captions in chronological order."
        }
        if ([string]::IsNullOrWhiteSpace($text)) {
            throw "Caption $($index + 1) has empty text."
        }

        $lines.Add([string]($index + 1))
        $lines.Add((ConvertTo-SrtTimestamp $start) + ' --> ' + (ConvertTo-SrtTimestamp $end))
        $lines.Add($text.Replace("`r`n", "`n").Replace("`r", "`n").Replace("`n", "`r`n"))
        $lines.Add('')
        $previousStart = $start
    }

    $directory = Get-OutputDirectory (Get-ArgumentValue $Arguments 'folder')
    $stem = Get-FileStem (Get-ArgumentValue $Arguments 'output_name') 'captions'
    $path = Join-Path $directory ($stem + '.srt')
    $encoding = New-Object System.Text.UTF8Encoding($true)
    $bytes = $encoding.GetBytes(($lines -join "`r`n"))
    Write-NewFile $path $bytes
    return "Created SRT file: $path ($($captions.Count) captions)."
}

function ConvertTo-FusionString {
    param([string]$Value)

    $escaped = $Value.Replace('\', '\\').Replace('"', '\"')
    $escaped = $escaped.Replace("`r`n", '\n').Replace("`r", '\n').Replace("`n", '\n')
    return '"' + $escaped + '"'
}

function New-FusionTitle {
    param($Arguments)

    $title = [string](Get-ArgumentValue $Arguments 'text')
    if ([string]::IsNullOrWhiteSpace($title)) {
        throw 'Provide the title text for the Fusion composition.'
    }
    if ($title.Length -gt 300) {
        throw 'Title text is limited to 300 characters.'
    }

    $fpsValue = Get-ArgumentValue $Arguments 'fps' 24
    $fps = 0
    if (-not [int]::TryParse([string]$fpsValue, [ref]$fps) -or $fps -lt 1 -or $fps -gt 120) {
        throw 'fps must be a whole number between 1 and 120.'
    }

    $subtitle = [string](Get-ArgumentValue $Arguments 'subtitle' '')
    if ($subtitle.Length -gt 300) {
        throw 'Subtitle text is limited to 300 characters.'
    }

    $directory = Get-OutputDirectory (Get-ArgumentValue $Arguments 'folder')
    $stem = Get-FileStem (Get-ArgumentValue $Arguments 'output_name') 'animated_title'
    $path = Join-Path $directory ($stem + '.setting')
    $safeTitle = ConvertTo-FusionString $title
    $safeSubtitle = ConvertTo-FusionString $subtitle
    $fadeInEnd = $fps
    $holdEnd = $fps * 4
    $fadeOutEnd = $fps * 5
    $fadeInTangentX = [math]::Round($fps / 4.0, 3)
    $fadeOutTangentX = [math]::Round($fps / 4.0, 3)
    $template = @"
{
    Tools = ordered() {
        Title = TextPlus {
            Inputs = {
                StyledText = Input { Value = $safeTitle, },
                Font = Input { Value = "Arial", },
                Style = Input { Value = "Bold", },
                Size = Input { Value = 0.085, },
                Center = Input { Value = { 0.5, 0.22 }, },
                Blend = Input { SourceOp = "Fade", Source = "Value", },
            },
            ViewInfo = OperatorInfo { Pos = { 0, 0 } },
        },
        Fade = BezierSpline {
            SplineColor = { Red = 255, Green = 128, Blue = 0 },
            CtrlWZoom = false,
            KeyFrames = {
                [0] = { 0, RH = { $fadeInTangentX, 0.333333 } },
                [$fadeInEnd] = { 1, LH = { $([math]::Round($fadeInEnd - $fadeInTangentX, 3)), 0.666667 }, RH = { $([math]::Round($fadeInEnd + $fadeOutTangentX, 3)), 1 } },
                [$holdEnd] = { 1, LH = { $([math]::Round($holdEnd - $fadeOutTangentX, 3)), 1 }, RH = { $([math]::Round($holdEnd + $fadeOutTangentX, 3)), 0.666667 } },
                [$fadeOutEnd] = { 0, LH = { $([math]::Round($fadeOutEnd - $fadeOutTangentX, 3)), 0.333333 } },
            }
        },
        Subtitle = TextPlus {
            Inputs = {
                StyledText = Input { Value = $safeSubtitle, },
                Font = Input { Value = "Arial", },
                Size = Input { Value = 0.045, },
                Center = Input { Value = { 0.5, 0.12 }, },
                Blend = Input { SourceOp = "Fade", Source = "Value", },
            },
            ViewInfo = OperatorInfo { Pos = { 1, 0 } },
        },
    },
    ActiveTool = "Title"
}
"@
    $encoding = New-Object System.Text.UTF8Encoding($true)
    Write-NewFile $path ($encoding.GetBytes($template))
    return "Created animated Fusion title composition: $path. In Resolve, use File > Import > Fusion Composition, then place the composition on the timeline."
}

function New-Voiceover {
    param($Arguments)

    $text = [string](Get-ArgumentValue $Arguments 'text')
    if ([string]::IsNullOrWhiteSpace($text)) {
        throw 'Provide narration text for the voiceover.'
    }
    if ($text.Length -gt 8000) {
        throw 'Narration is limited to 8,000 characters per request.'
    }
    $apiKey = [Environment]::GetEnvironmentVariable('GEMINI_API_KEY')
    if ([string]::IsNullOrWhiteSpace($apiKey)) {
        throw 'GEMINI_API_KEY is not set. Add a Gemini API key to your environment to generate voiceovers.'
    }

    $voice = [string](Get-ArgumentValue $Arguments 'voice' 'Kore')
    $style = [string](Get-ArgumentValue $Arguments 'style' 'Clear, warm narration at a natural pace')
    if ($voice.Length -gt 80 -or $style.Length -gt 300) {
        throw 'Voice name is limited to 80 characters and style to 300 characters.'
    }
    $requestBody = @{
        model = 'gemini-3.8-flash-tts'
        input = @(
            @{
                type = 'user_input'
                content = @(
                    @{
                        type = 'text'
                        text = $text
                        annotations = @(@{ type = 'speech_metadata'; style = $style })
                    }
                )
            }
        )
        response_format = @{ type = 'audio' }
        generation_config = @{ speech_config = @(@{ voice = $voice }) }
    } | ConvertTo-Json -Depth 20 -Compress

    $headers = @{ 'x-goog-api-key' = $apiKey }
    $response = Invoke-RestMethod `
        -Uri 'https://generativelanguage.googleapis.com/v1beta/interactions' `
        -Method Post `
        -Headers $headers `
        -ContentType 'application/json; charset=utf-8' `
        -Body ([System.Text.Encoding]::UTF8.GetBytes($requestBody))

    $audioData = $null
    foreach ($step in @($response.steps)) {
        if ($step.type -ne 'model_output') {
            continue
        }
        foreach ($part in @($step.content)) {
            if ($part.type -eq 'audio' -and -not [string]::IsNullOrWhiteSpace([string]$part.data)) {
                $audioData = [string]$part.data
            }
        }
    }
    if ([string]::IsNullOrWhiteSpace($audioData)) {
        throw 'Gemini returned no audio data. Check the API response and try again.'
    }

    try {
        $audioBytes = [Convert]::FromBase64String($audioData)
    }
    catch {
        throw 'Gemini returned audio in an unrecognized format.'
    }
    $directory = Get-OutputDirectory (Get-ArgumentValue $Arguments 'folder')
    $stem = Get-FileStem (Get-ArgumentValue $Arguments 'output_name') 'voiceover'
    $path = Join-Path $directory ($stem + '.wav')
    Write-NewFile $path $audioBytes
    return "Created voiceover audio: $path (voice: $voice)."
}

function Get-ResolveStatus {
    $resolveProcess = Get-Process -Name 'Resolve' -ErrorAction SilentlyContinue
    $bridgeResult = $null
    if (Test-Path -LiteralPath $script:ResolvePython) {
        try {
            $bridgeResult = Invoke-ResolveBridge @{ action = 'status' }
        }
        catch {
            $bridgeResult = @{ connected = $false; error = $_.Exception.Message }
        }
    }
    return [ordered]@{
        running = ($null -ne $resolveProcess)
        executableFound = (Test-Path -LiteralPath (Join-Path $script:ResolveRoot 'Resolve.exe'))
        connected = ($null -ne $bridgeResult -and $bridgeResult.ok)
        project = if ($bridgeResult -and $bridgeResult.project) { $bridgeResult.project } else { $null }
        timeline = if ($bridgeResult -and $bridgeResult.timeline) { $bridgeResult.timeline } else { $null }
        connectionError = if ($bridgeResult -and -not $bridgeResult.ok) { $bridgeResult.error } else { $null }
        outputFolder = $script:DefaultOutputDirectory
    }
}

function Invoke-ResolveBridge {
    param($Request)

    if (-not (Test-Path -LiteralPath $script:ResolvePython)) {
        throw "DaVinci Resolve's bundled Python runtime was not found at $script:ResolvePython."
    }
    if (-not (Test-Path -LiteralPath $script:ResolveBridge)) {
        throw "The Resolve bridge script was not found at $script:ResolveBridge."
    }

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $script:ResolvePython
    $startInfo.Arguments = '"' + $script:ResolveBridge.Replace('"', '\"') + '"'
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.EnvironmentVariables['RESOLVE_SCRIPT_LIB'] = Join-Path $script:ResolveRoot 'fusionscript.dll'

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        if (-not $process.Start()) {
            throw 'Could not start DaVinci Resolve Python.'
        }
        $requestJson = ConvertTo-Json -InputObject $Request -Depth 20 -Compress
        $process.StandardInput.WriteLine($requestJson)
        $process.StandardInput.Close()
        $output = $process.StandardOutput.ReadToEnd()
        $errorOutput = $process.StandardError.ReadToEnd()
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) {
            throw "Resolve Python exited with code $($process.ExitCode): $errorOutput"
        }
        if ([string]::IsNullOrWhiteSpace($output)) {
            throw 'Resolve Python returned no response.'
        }
        $response = ConvertFrom-Json -InputObject $output -ErrorAction Stop
        if (-not $response.ok) {
            throw [string]$response.error
        }
        return $response
    }
    finally {
        $process.Dispose()
    }
}

function Import-MediaIntoResolve {
    param($Arguments)

    $paths = @(Get-ArgumentValue $Arguments 'paths')
    if ($paths.Count -eq 0) {
        throw 'Provide one or more absolute media file paths to import.'
    }
    foreach ($path in $paths) {
        if (-not [System.IO.Path]::IsPathRooted([string]$path) -or
            -not (Test-Path -LiteralPath ([string]$path) -PathType Leaf)) {
            throw "Media files must be existing files with absolute paths: $path"
        }
    }
    $result = Invoke-ResolveBridge @{ action = 'import_media'; paths = $paths }
    return "Imported $($result.importedCount) file(s) into the Media Pool of project '$($result.project)'."
}

function New-ResolveTimeline {
    param($Arguments)

    $name = [string](Get-ArgumentValue $Arguments 'name')
    $paths = @(Get-ArgumentValue $Arguments 'video_files')
    if ([string]::IsNullOrWhiteSpace($name)) {
        throw 'Provide a name for the new timeline.'
    }
    if ($name.Length -gt 100) {
        throw 'Timeline names are limited to 100 characters.'
    }
    if ($paths.Count -eq 0) {
        throw 'Provide one or more existing video or image files as video_files.'
    }
    foreach ($path in $paths) {
        if (-not [System.IO.Path]::IsPathRooted([string]$path) -or
            -not (Test-Path -LiteralPath ([string]$path) -PathType Leaf)) {
            throw "Source media must be existing files with absolute paths: $path"
        }
    }
    $result = Invoke-ResolveBridge @{ action = 'create_timeline'; name = $name; video_files = $paths }
    return "Created and saved timeline '$($result.timeline)' in project '$($result.project)' with $($result.sourceCount) source clip(s)."
}

function Add-FusionTitleToResolve {
    param($Arguments)

    $titlePath = [string](Get-ArgumentValue $Arguments 'title_file')
    if (-not [System.IO.Path]::IsPathRooted($titlePath) -or
        -not (Test-Path -LiteralPath $titlePath -PathType Leaf)) {
        throw 'title_file must be an existing Fusion .setting file path.'
    }
    if ([System.IO.Path]::GetExtension($titlePath) -ne '.setting') {
        throw 'title_file must use the .setting extension.'
    }
    $clipIndex = [int](Get-ArgumentValue $Arguments 'clip_index' 0)
    if ($clipIndex -lt 0) {
        throw 'clip_index must be zero or greater.'
    }
    $result = Invoke-ResolveBridge @{
        action = 'attach_fusion_title'
        title_file = $titlePath
        clip_index = $clipIndex
    }
    return "Attached the Fusion title to '$($result.clip)' on timeline '$($result.timeline)' in project '$($result.project)'."
}

function Get-ToolDefinitions {
    return @(
        @{
            name = 'get_resolve_status'
            description = 'Connect to DaVinci Resolve and report its open project and timeline. If scripting is disabled, return setup instructions.'
            inputSchema = @{
                type = 'object'
                properties = @{}
                additionalProperties = $false
            }
        },
        @{
            name = 'create_srt'
            description = 'Create a UTF-8 SubRip subtitle file from chronologically ordered captions. Times are numeric seconds.'
            inputSchema = @{
                type = 'object'
                properties = @{
                    captions = @{
                        type = 'array'
                        description = 'Ordered captions with start and end times in seconds and subtitle text.'
                        items = @{
                            type = 'object'
                            properties = @{
                                start = @{ type = 'number' }
                                end = @{ type = 'number' }
                                text = @{ type = 'string' }
                            }
                            required = @('start', 'end', 'text')
                            additionalProperties = $false
                        }
                    }
                    output_name = @{ type = 'string'; description = 'Filename without the .srt extension.' }
                    folder = @{ type = 'string'; description = 'Optional absolute output folder; defaults to the ResolveStudio folder in Videos.' }
                }
                required = @('captions')
                additionalProperties = $false
            }
        },
        @{
            name = 'create_fusion_title'
            description = 'Create a five-second animated Fusion Text+ title composition that can be imported into DaVinci Resolve.'
            inputSchema = @{
                type = 'object'
                properties = @{
                    text = @{ type = 'string'; description = 'Main title text.' }
                    subtitle = @{ type = 'string'; description = 'Optional secondary line.' }
                    fps = @{ type = 'integer'; description = 'Composition frame rate, from 1 to 120; defaults to 24.' }
                    output_name = @{ type = 'string'; description = 'Filename without the .setting extension.' }
                    folder = @{ type = 'string'; description = 'Optional absolute output folder; defaults to the ResolveStudio folder in Videos.' }
                }
                required = @('text')
                additionalProperties = $false
            }
        },
        @{
            name = 'generate_voiceover'
            description = 'Generate a narrated WAV voiceover from supplied text using the Gemini text-to-speech API. Requires GEMINI_API_KEY.'
            inputSchema = @{
                type = 'object'
                properties = @{
                    text = @{ type = 'string'; description = 'Narration text to speak.' }
                    voice = @{ type = 'string'; description = 'Gemini voice name; defaults to Kore.' }
                    style = @{ type = 'string'; description = 'Delivery style and pacing; defaults to clear, warm narration.' }
                    output_name = @{ type = 'string'; description = 'Filename without the .wav extension.' }
                    folder = @{ type = 'string'; description = 'Optional absolute output folder; defaults to the ResolveStudio folder in Videos.' }
                }
                required = @('text')
                additionalProperties = $false
            }
        },
        @{
            name = 'resolve_import_media'
            description = 'Import existing media files into the currently open Resolve project Media Pool.'
            inputSchema = @{
                type = 'object'
                properties = @{
                    paths = @{
                        type = 'array'
                        description = 'Absolute paths to existing media files.'
                        items = @{ type = 'string' }
                    }
                }
                required = @('paths')
                additionalProperties = $false
            }
        },
        @{
            name = 'resolve_create_timeline'
            description = 'Create and save a new DaVinci Resolve timeline from ordered video or image files in the currently open project.'
            inputSchema = @{
                type = 'object'
                properties = @{
                    name = @{ type = 'string'; description = 'Unique name for the new timeline.' }
                    video_files = @{
                        type = 'array'
                        description = 'Ordered absolute paths to existing video or image files.'
                        items = @{ type = 'string' }
                    }
                }
                required = @('name', 'video_files')
                additionalProperties = $false
            }
        },
        @{
            name = 'resolve_attach_fusion_title'
            description = 'Attach a generated Fusion .setting composition to a clip on the first video track of the current timeline and save the project.'
            inputSchema = @{
                type = 'object'
                properties = @{
                    title_file = @{ type = 'string'; description = 'Absolute path to an existing .setting Fusion composition.' }
                    clip_index = @{ type = 'integer'; description = 'Zero-based clip index on video track 1; defaults to the first clip.' }
                }
                required = @('title_file')
                additionalProperties = $false
            }
        }
    )
}

function Invoke-Tool {
    param([string]$Name, $Arguments)

    switch ($Name) {
        'get_resolve_status' {
            $status = Get-ResolveStatus
            return (ConvertTo-Json -InputObject $status -Depth 10 -Compress)
        }
        'create_srt' {
            return (New-SrtFile $Arguments)
        }
        'create_fusion_title' {
            return (New-FusionTitle $Arguments)
        }
        'generate_voiceover' {
            return (New-Voiceover $Arguments)
        }
        'resolve_import_media' {
            return (Import-MediaIntoResolve $Arguments)
        }
        'resolve_create_timeline' {
            return (New-ResolveTimeline $Arguments)
        }
        'resolve_attach_fusion_title' {
            return (Add-FusionTitleToResolve $Arguments)
        }
        default {
            throw "Unknown tool: $Name"
        }
    }
}

function Invoke-RpcRequest {
    param($Request)

    $id = Get-ArgumentValue $Request 'id'
    $method = [string](Get-ArgumentValue $Request 'method')
    $parameters = Get-ArgumentValue $Request 'params'

    switch ($method) {
        'initialize' {
            $protocolVersion = [string](Get-ArgumentValue $parameters 'protocolVersion' '2024-11-05')
            Send-JsonLine @{
                jsonrpc = '2.0'
                id = $id
                result = @{
                    protocolVersion = $protocolVersion
                    capabilities = @{ tools = @{} }
                    serverInfo = @{ name = 'resolve-studio'; version = $script:ServerVersion }
                    instructions = 'Create Resolve-importable motion-graphics titles and subtitles, and optionally generate voiceovers. Files are saved under the Videos\ResolveStudio folder by default. Import generated files in DaVinci Resolve.'
                }
            }
            return
        }
        'notifications/initialized' { return }
        'notifications/cancelled' { return }
        'ping' {
            Send-JsonLine @{ jsonrpc = '2.0'; id = $id; result = @{} }
            return
        }
        'tools/list' {
            Send-JsonLine @{ jsonrpc = '2.0'; id = $id; result = @{ tools = @(Get-ToolDefinitions) } }
            return
        }
        'tools/call' {
            $name = [string](Get-ArgumentValue $parameters 'name')
            $arguments = Get-ArgumentValue $parameters 'arguments'
            try {
                $resultText = Invoke-Tool $name $arguments
                Send-JsonLine @{
                    jsonrpc = '2.0'
                    id = $id
                    result = @{ content = @(@{ type = 'text'; text = [string]$resultText }) }
                }
            }
            catch {
                Send-JsonLine @{
                    jsonrpc = '2.0'
                    id = $id
                    result = @{
                        isError = $true
                        content = @(@{ type = 'text'; text = $_.Exception.Message })
                    }
                }
            }
            return
        }
        default {
            if ($null -ne $id) {
                Send-RpcError $id -32601 "Method not found: $method"
            }
        }
    }
}

while ($null -ne ($line = [Console]::In.ReadLine())) {
    if ([string]::IsNullOrWhiteSpace($line)) {
        continue
    }

    try {
        $request = ConvertFrom-Json -InputObject $line -ErrorAction Stop
        if ((Get-ArgumentValue $request 'jsonrpc') -ne '2.0') {
            $requestId = Get-ArgumentValue $request 'id'
            if ($null -ne $requestId) {
                Send-RpcError $requestId -32600 'Invalid JSON-RPC version.'
            }
            continue
        }
        Invoke-RpcRequest $request
    }
    catch {
        [Console]::Error.WriteLine($_.Exception.Message)
        $requestId = $null
        if ($null -ne $request) {
            $requestId = Get-ArgumentValue $request 'id'
        }
        if ($null -ne $requestId) {
            Send-RpcError $requestId -32603 'Request could not be processed.'
        }
    }
}
