param(
    [string]$Assets = (Join-Path (Split-Path -Parent $PSScriptRoot) '.tools/rag')
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64' -and $env:PROCESSOR_ARCHITEW6432 -ne 'AMD64') {
    throw 'The PC RAG runtime requires Windows x64.'
}

$Assets = [System.IO.Path]::GetFullPath($Assets)
New-Item -ItemType Directory -Force -Path $Assets | Out-Null

function Test-Asset([string]$Path, [long]$Size, [string]$Hash) {
    return (Test-Path -LiteralPath $Path -PathType Leaf) -and
        ((Get-Item -LiteralPath $Path).Length -eq $Size) -and
        ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -eq $Hash)
}

function Install-Asset([string]$Name, [string]$Url, [long]$Size, [string]$Hash) {
    $target = Join-Path $Assets $Name
    if (Test-Asset $target $Size $Hash) { return }
    $pending = "$target.pending-$([guid]::NewGuid())"
    try {
        Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $pending -TimeoutSec 300
        if (-not (Test-Asset $pending $Size $Hash)) { throw "Checksum or size mismatch for $Name." }
        Move-Item -LiteralPath $pending -Destination $target -Force
    } finally {
        if (Test-Path -LiteralPath $pending) { Remove-Item -LiteralPath $pending }
    }
}

Install-Asset 'tokenizer.model' `
    'https://huggingface.co/cl-nagoya/ruri-v3-30m/resolve/24899e5de370b56d179604a007c0d727bf144504/tokenizer.model' `
    1831879 '008293028e1a9d9a1038d9b63d989a2319797dfeaa03f171093a57b33a3a8277'
Install-Asset 'ruri-q8.onnx' `
    'https://huggingface.co/onnx-community/ruri-v3-30m-ONNX/resolve/1b41a27f31213fc55a9c4653c067770e39406408/onnx/model_quantized.onnx' `
    37048575 'bd07545fa4eb8e7765939536944da1138a7e61441d81633adfa1faf218df6bb1'

$runtime = 'onnxruntime-win-x64-1.23.2'
$librarySize = 14186016
$libraryHash = 'dec964ab1ee36cc9b0ae247d13b376627992fc57dec0454354017ab8fd84f1ea'
$library = Join-Path $Assets 'onnxruntime.dll'
if (-not (Test-Asset $library $librarySize $libraryHash)) {
    Install-Asset "$runtime.zip" `
        "https://github.com/microsoft/onnxruntime/releases/download/v1.23.2/$runtime.zip" `
        78127794 '0b38df9af21834e41e73d602d90db5cb06dbd1ca618948b8f1d66d607ac9f3cd'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::OpenRead((Join-Path $Assets "$runtime.zip"))
    $pending = "$library.pending-$([guid]::NewGuid())"
    try {
        $entry = $archive.GetEntry("$runtime/lib/onnxruntime.dll")
        if ($null -eq $entry -or $entry.Length -ne $librarySize) { throw 'Unexpected ONNX Runtime archive layout.' }
        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $pending)
        if (-not (Test-Asset $pending $librarySize $libraryHash)) { throw 'ONNX Runtime DLL checksum mismatch.' }
        Move-Item -LiteralPath $pending -Destination $library -Force
    } finally {
        $archive.Dispose()
        if (Test-Path -LiteralPath $pending) { Remove-Item -LiteralPath $pending }
    }
}
Write-Host "Verified the PC RAG model, tokenizer, and ONNX Runtime in $Assets."
