#requires -Version 7.2
param([Parameter(Mandatory)][string]$ReleaseNotesFile)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/pc-update-signing.ps1"
. "$PSScriptRoot/pc-update-packaging.ps1"
$repo = Split-Path -Parent $PSScriptRoot
$repository = 'tekewo000/Conversation'
$version = (Get-Content -LiteralPath "$repo/daemon/VERSION" -Raw).Trim()
Assert-PcUpdateVersion $version
$tag = "pc-v$version"
$notes = (Get-Item -LiteralPath $ReleaseNotesFile).FullName
$status = & git -C $repo status --porcelain --untracked-files=all -- daemon core scripts assets/icon
if ($LASTEXITCODE -ne 0 -or $status) { throw 'Commit all PC release source and packaging inputs before publishing.' }
$head = & git -C $repo rev-parse --verify HEAD
if ($LASTEXITCODE -ne 0 -or $head -cnotmatch '^[0-9a-f]{40}$') { throw 'Could not resolve the release source commit.' }

function Assert-ReleaseTag {
    $refs = & git ls-remote --tags "https://github.com/$repository.git" "refs/tags/$tag" "refs/tags/$tag^{}"
    if ($LASTEXITCODE -ne 0) { throw "Could not check the remote $tag tag." }
    $targets = @{}
    foreach ($line in $refs) {
        $parts = $line -split "`t", 2
        $targets[$parts[1]] = $parts[0]
    }
    $tagCommit = $targets["refs/tags/$tag^{}"] ?? $targets["refs/tags/$tag"]
    if ($tagCommit -cne $head) { throw "Remote tag $tag must already point to checked-out commit $head." }
}

function Get-PcRelease {
    $releases = @(& gh api --paginate "repos/$repository/releases" --jq ".[] | select(.tag_name == `"$tag`")")
    if ($LASTEXITCODE -ne 0) { throw "Could not read GitHub releases for $repository." }
    if ($releases.Count -gt 1) { throw "Multiple releases use $tag. Review them before publishing." }
    if ($releases.Count -eq 1) { return ($releases[0] | ConvertFrom-Json) }
}

function Assert-RemoteAssets($Release, $LocalAssets, [switch]$AllowMissing) {
    if ($Release.tag_name -cne $tag -or $Release.prerelease) { throw "Unexpected release state for $tag." }
    $seen = @{}
    foreach ($asset in $Release.assets) {
        $name = $asset.name
        if (-not $LocalAssets.ContainsKey($name) -or $seen.ContainsKey($name)) { throw "Unexpected release asset: $name" }
        $local = $LocalAssets[$name]
        if ($asset.state -cne 'uploaded' -or $asset.size -ne $local.Size) { throw "GitHub asset state or size differs: $name" }
        if ($asset.digest) {
            if ($asset.digest -ine "sha256:$($local.Sha256)") { throw "GitHub asset SHA-256 differs: $name" }
        } else {
            $verification = Join-Path $repo "build/pc-update/verify-$([Guid]::NewGuid().ToString('N'))"
            & gh release download $tag --repo $repository --pattern $name --dir $verification | Out-Host
            if ($LASTEXITCODE -ne 0 -or (Get-FileHash -LiteralPath (Join-Path $verification $name) -Algorithm SHA256).Hash -ine $local.Sha256) {
                throw "Could not verify GitHub asset SHA-256: $name"
            }
        }
        $seen[$name] = $true
    }
    $missing = @($LocalAssets.Keys | Where-Object { -not $seen.ContainsKey($_) })
    if ($missing.Count -ne 0 -and -not $AllowMissing) { throw "GitHub assets are missing: $($missing -join ', ')" }
    return $missing
}

Assert-ReleaseTag
$release = Get-PcRelease
$stage = Join-Path $repo "build/pc-update/publish-$version-$head"
$provenance = "$stage.provenance.json"
if (-not (Test-Path -LiteralPath $stage)) {
    if ($null -ne $release) { throw "Release $tag already exists and its original local staging directory is unavailable." }
    $null = & "$PSScriptRoot/package-pc-update.ps1" -OutputDirectory $stage
    $snapshot = [ordered]@{ commit = $head; assets = [ordered]@{} }
    foreach ($asset in (Get-PcUpdateAssets $stage $version)) {
        $snapshot.assets[$asset.Name] = (Get-FileHash -LiteralPath $asset.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    [IO.File]::WriteAllText($provenance, ($snapshot | ConvertTo-Json -Compress))
}

$built = Get-Content -LiteralPath $provenance -Raw | ConvertFrom-Json -AsHashtable
if ($built.commit -cne $head) { throw 'The local PC update staging directory belongs to a different source commit.' }
$public = (Get-Content -LiteralPath "$repo/daemon/updater/public_key.hex" -Raw).Trim()
$null = Test-PcUpdateManifest $stage $version $public
$assets = @{}
foreach ($asset in (Get-PcUpdateAssets $stage $version)) {
    $hash = (Get-FileHash -LiteralPath $asset.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -cne $built.assets[$asset.Name]) { throw "A staged artifact changed: $($asset.Name)" }
    $assets[$asset.Name] = @{ Path = $asset.FullName; Size = $asset.Length; Sha256 = $hash }
}
if ($null -eq $release) {
    & gh release create $tag --repo $repository --verify-tag --draft --title "Conversation PC $version" --notes-file $notes | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Could not create GitHub draft $tag." }
    $release = Get-PcRelease
}
if ($null -eq $release) { throw "GitHub release $tag could not be verified." }
if ($release.draft) {
    $missing = @(Assert-RemoteAssets $release $assets -AllowMissing)
    if ($missing.Count -ne 0) {
        $upload = @($missing | ForEach-Object { $assets[$_].Path })
        & gh release upload $tag @upload --repo $repository | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "GitHub asset upload failed for $tag. Run this command again to continue the draft." }
    }
    $release = Get-PcRelease
    if ($null -eq $release -or -not $release.draft) { throw "Expected a GitHub draft for $tag." }
    $null = Assert-RemoteAssets $release $assets
    Assert-ReleaseTag
    & gh release edit $tag --repo $repository --draft=false --latest=false | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Could not publish GitHub draft $tag." }
    $release = Get-PcRelease
}
if ($null -eq $release -or $release.draft) { throw "GitHub release $tag is still a draft." }
$null = Assert-RemoteAssets $release $assets
Assert-ReleaseTag
$latest = & gh api "repos/$repository/releases/latest" --jq '.tag_name'
if ($LASTEXITCODE -ne 0 -or $latest -eq $tag) { throw 'Could not verify that the PC release leaves the latest release slot available for Android.' }
[PSCustomObject]@{ Version = $version; Commit = $head; Url = $release.html_url; Assets = $assets }
