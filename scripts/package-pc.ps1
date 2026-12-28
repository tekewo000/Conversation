param(
    [switch]$SkipBuild,
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$build = Join-Path $root 'build/pc'
if (-not $OutputPath) {
    $OutputPath = Join-Path $build "Conversation-PC-win-x64-$(Get-Date -Format 'yyyyMMdd-HHmmss-fff').zip"
}
$OutputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
if ([IO.Path]::GetExtension($OutputPath) -ine '.zip') { throw 'Choose a ZIP output path.' }
if (Test-Path -LiteralPath $OutputPath) { throw "The ZIP output path already exists: $OutputPath" }

if (-not $SkipBuild) { & "$PSScriptRoot/build-pc.ps1" }

$sourceFiles = [ordered]@{
    'Conversation.exe' = Join-Path $build 'Conversation.exe'
    'conversationd.exe' = Join-Path $build 'conversationd.exe'
    'START.md' = Join-Path $root 'daemon/START.md'
    'Set-GitHubToken.ps1' = Join-Path $PSScriptRoot 'Set-GitHubToken.ps1'
    'assets/ruri-q8.onnx' = Join-Path $build 'assets/ruri-q8.onnx'
    'assets/tokenizer.model' = Join-Path $build 'assets/tokenizer.model'
    'assets/onnxruntime.dll' = Join-Path $build 'assets/onnxruntime.dll'
}
$assetHashes = @{
    'assets/ruri-q8.onnx' = 'bd07545fa4eb8e7765939536944da1138a7e61441d81633adfa1faf218df6bb1'
    'assets/tokenizer.model' = '008293028e1a9d9a1038d9b63d989a2319797dfeaa03f171093a57b33a3a8277'
    'assets/onnxruntime.dll' = 'dec964ab1ee36cc9b0ae247d13b376627992fc57dec0454354017ab8fd84f1ea'
}
foreach ($name in $sourceFiles.Keys) {
    $path = $sourceFiles[$name]
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Package input is missing: $path" }
    if ($assetHashes.ContainsKey($name) -and (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $assetHashes[$name]) {
        throw "Package asset checksum mismatch: $name"
    }
}

$runtime = 'onnxruntime-win-x64-1.23.2'
$runtimeRoot = Join-Path $root ".tools/rag/$runtime"
$notices = [ordered]@{
    'LICENSE' = 'c250d6278f0b47a6439fb7592b08b58a55eb9f535aa49a1db63211c3f982b674'
    'ThirdPartyNotices.txt' = 'e00f828e0a33de591a355ae6606d2625f5758da7d2c844db7821c9dd3e3647b6'
}
$missingNotices = @()
foreach ($name in $notices.Keys) {
    $path = Join-Path $runtimeRoot $name
    if ((Test-Path -LiteralPath $path -PathType Leaf) -and (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -eq $notices[$name]) {
        $sourceFiles["notices/onnxruntime/$name"] = $path
    } else {
        $missingNotices += $name
    }
}

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$runtimeZip = $null
$package = $null
$temporary = "$OutputPath.pending-$([Guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $OutputPath) | Out-Null
try {
    if ($missingNotices.Count -gt 0) {
        $runtimeArchivePath = "$runtimeRoot.zip"
        $runtimeArchiveHash = '0b38df9af21834e41e73d602d90db5cb06dbd1ca618948b8f1d66d607ac9f3cd'
        if (-not (Test-Path -LiteralPath $runtimeArchivePath -PathType Leaf) -or
            (Get-FileHash -LiteralPath $runtimeArchivePath -Algorithm SHA256).Hash -ne $runtimeArchiveHash) {
            throw 'The pinned ONNX Runtime notices and verified cached ZIP are missing.'
        }
        $runtimeZip = [IO.Compression.ZipFile]::OpenRead($runtimeArchivePath)
    }
    $package = [IO.Compression.ZipFile]::Open($temporary, [IO.Compression.ZipArchiveMode]::Create)
    foreach ($name in $sourceFiles.Keys) {
        [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($package, $sourceFiles[$name], $name) | Out-Null
    }
    foreach ($name in $missingNotices) {
        $notice = $runtimeZip.GetEntry("$runtime/$name")
        if ($null -eq $notice) { throw "ONNX Runtime notice missing from the verified ZIP: $name" }
        $target = $package.CreateEntry("notices/onnxruntime/$name")
        $inputStream = $notice.Open()
        try {
            $outputStream = $target.Open()
            try { $inputStream.CopyTo($outputStream) } finally { $outputStream.Dispose() }
        } finally { $inputStream.Dispose() }
    }
    $package.Dispose()
    $package = $null
    [IO.File]::Move($temporary, $OutputPath)
} finally {
    if ($null -ne $package) { $package.Dispose() }
    if ($null -ne $runtimeZip) { $runtimeZip.Dispose() }
    if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary }
}

[PSCustomObject]@{
    Path = $OutputPath
    Bytes = (Get-Item -LiteralPath $OutputPath).Length
    SHA256 = (Get-FileHash -LiteralPath $OutputPath -Algorithm SHA256).Hash.ToLowerInvariant()
}
