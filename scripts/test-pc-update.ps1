#requires -Version 7.2
param(
    [Parameter(Mandatory)][string]$BaseExecutable,
    [Parameter(Mandatory)][string]$OfflineExecutable,
    [string]$FromVersion = '0.12.0',
    [string]$ToVersion = '0.12.1',
    [switch]$StageOnly
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/pc-update-signing.ps1"
. "$PSScriptRoot/pc-update-packaging.ps1"
$repo = Split-Path -Parent $PSScriptRoot
Assert-PcUpdateVersion $FromVersion
Assert-PcUpdateVersion $ToVersion
if ([version]$FromVersion -ge [version]$ToVersion) { throw 'The fixture must update to a higher version.' }
$source = (Get-Item -LiteralPath $BaseExecutable).FullName
$target = (Get-Item -LiteralPath $OfflineExecutable).FullName
$sourceHash = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
$targetHash = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash
if ($sourceHash -eq $targetHash) { throw 'Provide distinct base and target offline executables built for their fixture versions.' }

$vpk = Get-PcUpdateVpk $repo
$work = Join-Path $repo "build/pc-update/test-$([Guid]::NewGuid().ToString('N'))"
$install = Join-Path $work 'installed'
$packages = Join-Path $install 'packages'
$data = Join-Path $work 'data'
$baseApp = Join-Path $work 'base-app'
$basePack = Join-Path $work 'base-pack'
$targetApp = Join-Path $work 'target-app'
$feed = Join-Path $work 'feed'
$null = New-Item -ItemType Directory -Path $work, $data, $baseApp, $basePack, $targetApp, $feed
$icon = Join-Path $repo 'assets/icon/Conversation.ico'
foreach ($name in @('Conversation.exe', 'conversationd.exe')) {
    Copy-Item -LiteralPath $source -Destination (Join-Path $baseApp $name)
    Copy-Item -LiteralPath $target -Destination (Join-Path $targetApp $name)
}
$marker = Join-Path $data 'test-data.txt'
[IO.File]::WriteAllText($marker, 'A PC update preserves data outside the installation directory.')
$markerHash = (Get-FileHash -LiteralPath $marker -Algorithm SHA256).Hash

Invoke-PcUpdatePack $vpk $baseApp $basePack $FromVersion $icon -Portable -NoShortcuts
Invoke-PcUpdatePack $vpk $targetApp $feed $ToVersion $icon -NoShortcuts
$key = [Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
try {
    $public = Get-PcUpdatePublicKey $key
    [IO.File]::WriteAllText((Join-Path $feed 'public_key.hex'), "$public`n", [Text.Encoding]::ASCII)
    Write-PcUpdateManifest $feed $ToVersion $key
    Assert-PcUpdatePackage $feed $ToVersion $public $targetApp
} finally { $key.Dispose() }

[IO.Compression.ZipFile]::ExtractToDirectory((Join-Path $basePack 'ConversationDesktop-win-Portable.zip'), $install)
$null = New-Item -ItemType Directory -Force -Path $packages
$portable = Join-Path $install '.portable'
$updater = Join-Path $install 'Update.exe'
$current = Join-Path $install 'current/Conversation.exe'
$versionFile = Join-Path $install 'current/sq.version'
if (-not (Test-Path -LiteralPath $portable) -or -not (Test-Path -LiteralPath $updater -PathType Leaf)) {
    throw 'The test requires an isolated Velopack Portable layout with its own Update.exe.'
}

function Assert-InstalledFixture([string]$Version, [string]$Hash) {
    $versionDocument = [xml](Get-Content -LiteralPath $versionFile -Raw)
    $installedVersion = $versionDocument.SelectSingleNode("//*[local-name()='metadata']/*[local-name()='version']").InnerText
    if ($installedVersion -cne $Version -or (Get-FileHash -LiteralPath $current -Algorithm SHA256).Hash -ne $Hash) {
        throw "The isolated install does not match the expected PC package $Version."
    }
    if ((Get-FileHash -LiteralPath $marker -Algorithm SHA256).Hash -ne $markerHash) { throw 'The isolated user data marker changed.' }
}

Assert-InstalledFixture $FromVersion $sourceHash
$log = Join-Path $work 'apply.log'
$package = Join-Path $feed "ConversationDesktop-$ToVersion-full.nupkg"
if (-not $StageOnly) {
    $info = [Diagnostics.ProcessStartInfo]::new($updater)
    $info.CreateNoWindow = $true
    $info.UseShellExecute = $false
    $info.WorkingDirectory = $install
    $info.Environment['CONVERSATION_PC_UPDATE_FIXTURE'] = $feed
    foreach ($argument in @('--silent', '--rootDir', $install, '--packageDir', $packages, '--log', $log,
        'apply', '--norestart', '--package', $package)) { $info.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::Start($info)
    try {
        if (-not $process.WaitForExit(120000)) {
            $process.Kill()
            throw "The isolated Velopack update timed out. Log: $log"
        }
        if ($process.ExitCode -ne 0) { throw "The isolated Velopack update failed ($($process.ExitCode)). Log: $log" }
    } finally { $process.Dispose() }
    Assert-InstalledFixture $ToVersion $targetHash
    Write-Host "PASS: real Update.exe advanced the isolated installation from $FromVersion to $ToVersion and preserved test data."
}

[PSCustomObject]@{
    WorkDirectory = $work
    InstallRoot = $install
    PackageDirectory = $packages
    DataDirectory = $data
    FeedDirectory = $feed
    PublicKeyFile = Join-Path $feed 'public_key.hex'
    Executable = $current
    Updater = $updater
    Package = $package
    UpdateLog = $log
    InstalledVersion = if ($StageOnly) { $FromVersion } else { $ToVersion }
    UpdateVersion = $ToVersion
}
