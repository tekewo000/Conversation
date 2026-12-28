function Get-PcUpdateVpk([string]$RepoRoot) {
    $version = '1.2.161'
    $directory = Join-Path $RepoRoot ".tools/velopack-$version"
    $vpk = Join-Path $directory 'vpk.exe'
    if (-not (Test-Path -LiteralPath $vpk -PathType Leaf)) {
        & dotnet tool install vpk --version $version --tool-path $directory | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'Could not install the pinned Velopack tool.' }
    }
    $tools = & dotnet tool list --tool-path $directory
    if ($LASTEXITCODE -ne 0 -or -not ($tools -match "^vpk\s+$([regex]::Escape($version))\s")) {
        throw "Expected Velopack $version at $directory."
    }
    return $vpk
}

function Assert-PcUpdateVersion([string]$Version) {
    if ($Version -cnotmatch '^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$') {
        throw "Invalid stable PC version: $Version"
    }
}

function Invoke-PcUpdatePack([string]$Vpk, [string]$InputDirectory, [string]$OutputDirectory,
    [string]$Version, [string]$Icon, [switch]$Portable, [switch]$NoShortcuts) {
    Assert-PcUpdateVersion $Version
    $arguments = @('--skip-updates', 'pack', '--packId', 'ConversationDesktop', '--packTitle', 'Conversation',
        '--packAuthors', 'tekewo000', '--packVersion', $Version, '--packDir', $InputDirectory,
        '--outputDir', $OutputDirectory, '--runtime', 'win-x64', '--channel', 'win', '--mainExe', 'Conversation.exe',
        '--delta', 'None', '--icon', $Icon)
    if (-not $Portable) { $arguments += '--noPortable' }
    if ($NoShortcuts) { $arguments += @('--shortcuts', 'None') }
    & $Vpk @arguments | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Failed to build the Velopack Windows package for $Version." }
    $setup = Join-Path $OutputDirectory "Conversation-$Version-Windows-x64-Setup.exe"
    [IO.File]::Move((Join-Path $OutputDirectory 'ConversationDesktop-win-Setup.exe'), $setup)
}

function Get-PcUpdateAssets([string]$Directory, [string]$Version) {
    $names = @("Conversation-$Version-Windows-x64-Setup.exe", "ConversationDesktop-$Version-full.nupkg",
        'releases.win.json', 'conversation-pc-update.json', 'conversation-pc-update.sig')
    foreach ($name in $names) { Get-Item -LiteralPath (Join-Path $Directory $name) }
}

function Get-PcBuildDiagnostic([string]$Executable, [string]$Option, [string]$IsolatedData) {
    $info = [Diagnostics.ProcessStartInfo]::new($Executable)
    $info.WorkingDirectory = Split-Path -Parent $Executable
    $info.CreateNoWindow = $true
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.Environment['LOCALAPPDATA'] = $IsolatedData
    $info.Environment['APPDATA'] = $IsolatedData
    $null = $info.Environment.Remove('CONVERSATION_PC_UPDATE_FIXTURE')
    $info.ArgumentList.Add($Option)
    $process = [Diagnostics.Process]::Start($info)
    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        $errors = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(10000)) {
            $process.Kill($true)
            throw "The staged $([IO.Path]::GetFileName($Executable)) did not answer $Option. Rebuild the PC app."
        }
        $null = $errors.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) {
            throw "The staged $([IO.Path]::GetFileName($Executable)) could not answer $Option. Rebuild the PC app."
        }
        return $output.GetAwaiter().GetResult().Trim()
    } finally { $process.Dispose() }
}

function Assert-PcUpdatePackage([string]$Directory, [string]$Version, [string]$PublicKey, [string]$InputDirectory) {
    $manifest = Test-PcUpdateManifest $Directory $Version $PublicKey
    $feed = Get-Content -LiteralPath (Join-Path $Directory 'releases.win.json') -Raw | ConvertFrom-Json
    $full = @($feed.Assets)
    if ($full.Count -ne 1 -or $full[0].Type -cne 'Full' -or $full[0].PackageId -cne $manifest.package_id -or
        $full[0].Version -cne $Version -or $full[0].FileName -cne $manifest.file_name -or
        $full[0].Size -ne $manifest.size -or $full[0].SHA256 -ine $manifest.sha256) {
        throw 'The Velopack release feed differs from the signed PC update manifest.'
    }
    $zip = [IO.Compression.ZipFile]::OpenRead((Join-Path $Directory $manifest.file_name))
    try {
        foreach ($path in (Get-ChildItem -LiteralPath $InputDirectory -Recurse -File)) {
            $relative = [IO.Path]::GetRelativePath($InputDirectory, $path.FullName).Replace('\', '/')
            $entry = $zip.GetEntry("lib/app/$relative")
            if ($null -eq $entry) { throw "The PC update package is missing $relative." }
            $stream = $entry.Open()
            try { $actual = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash }
            finally { $stream.Dispose() }
            if ($actual -ne (Get-FileHash -LiteralPath $path.FullName -Algorithm SHA256).Hash) {
                throw "The packaged file differs from the PC build: $relative."
            }
        }
    } finally { $zip.Dispose() }
    $null = Get-PcUpdateAssets $Directory $Version
}
