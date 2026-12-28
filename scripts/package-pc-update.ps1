#requires -Version 7.2
[CmdletBinding(DefaultParameterSetName = 'Package')]
param(
    [Parameter(ParameterSetName = 'Initialize', Mandatory)][switch]$InitializeSigningKey,
    [Parameter(ParameterSetName = 'Package')][string]$OutputDirectory,
    [Parameter(ParameterSetName = 'Package')][switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/pc-update-signing.ps1"
. "$PSScriptRoot/pc-update-packaging.ps1"
$repo = Split-Path -Parent $PSScriptRoot
$pin = Join-Path $repo 'daemon/updater/public_key.hex'
if ($InitializeSigningKey) {
    $exists = Test-Path -LiteralPath $pin -PathType Leaf
    $key = Open-PcUpdateSigningKey -Initialize:(-not $exists)
    try {
        $public = Get-PcUpdatePublicKey $key
        if ($exists) {
            if (([IO.File]::ReadAllText($pin)).Trim() -cne $public) { throw 'The Windows signing key differs from the source public key pin.' }
        } else {
            $null = New-Item -ItemType Directory -Force -Path (Split-Path -Parent $pin)
            $stream = [IO.File]::Open($pin, [IO.FileMode]::CreateNew)
            try { $stream.Write([Text.Encoding]::ASCII.GetBytes("$public`n")) } finally { $stream.Dispose() }
        }
    } finally { $key.Dispose() }
    Write-Host 'The current Windows user owns the PC update signing key. The public key pin is ready.'
    return
}

$version = (Get-Content -LiteralPath "$repo/daemon/VERSION" -Raw).Trim()
Assert-PcUpdateVersion $version
if (-not $OutputDirectory) { $OutputDirectory = Join-Path $repo "build/pc-update/release-$version" }
$output = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
if (Test-Path -LiteralPath $output) { throw "The PC update output directory already exists: $output" }
$public = ([IO.File]::ReadAllText($pin)).Trim()
$key = Open-PcUpdateSigningKey
try {
    if ((Get-PcUpdatePublicKey $key) -cne $public) { throw 'The Windows signing key differs from the source public key pin.' }
    $vpk = Get-PcUpdateVpk $repo
    $stage = Join-Path $repo "build/pc-update/build-$version-$([Guid]::NewGuid().ToString('N'))"
    $app = Join-Path $stage 'app'
    $packageDirectory = "$output.pending-$([Guid]::NewGuid().ToString('N'))"
    $null = New-Item -ItemType Directory -Path $stage, $packageDirectory -Force
    $zip = Join-Path $stage 'pc.zip'
    $null = & "$PSScriptRoot/package-pc.ps1" -OutputPath $zip -SkipBuild:$SkipBuild
    [IO.Compression.ZipFile]::ExtractToDirectory($zip, $app)
    $diagnosticsData = Join-Path $stage 'diagnostics-data'
    $null = New-Item -ItemType Directory -Path $diagnosticsData
    $console = Join-Path $app 'conversationd.exe'
    if ((Get-PcBuildDiagnostic $console '--pc-version' $diagnosticsData) -cne $version -or
        (Get-PcBuildDiagnostic $console '--pc-update-key' $diagnosticsData) -cne $public) {
        throw "The staged PC app does not match version $version and the signing key pin. Rebuild the PC app."
    }
    $checkedGui = Join-Path $stage 'verified-gui.exe'
    & llvm-objcopy --subsystem=windows $console $checkedGui
    if ($LASTEXITCODE -ne 0 -or (Get-FileHash -LiteralPath $checkedGui -Algorithm SHA256).Hash -ne
        (Get-FileHash -LiteralPath (Join-Path $app 'Conversation.exe') -Algorithm SHA256).Hash) {
        throw 'The staged PC GUI is not derived from the verified console build. Rebuild the PC app.'
    }
    Invoke-PcUpdatePack $vpk $app $packageDirectory $version (Join-Path $repo 'assets/icon/Conversation.ico')
    Write-PcUpdateManifest $packageDirectory $version $key
    Assert-PcUpdatePackage $packageDirectory $version $public $app
    [IO.Directory]::Move($packageDirectory, $output)
    Get-PcUpdateAssets $output $version
} finally { $key.Dispose() }
