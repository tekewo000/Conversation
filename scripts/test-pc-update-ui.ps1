#requires -Version 7.2
param([Parameter(Mandatory)][string]$WorkDirectory)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/pc-ui-test-helpers.ps1"
. "$PSScriptRoot/pc-update-signing.ps1"
. "$PSScriptRoot/pc-update-packaging.ps1"

function Get-FixtureItem([string]$Path, [switch]$Directory) {
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.PSIsContainer -ne $Directory.IsPresent -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Fixture path has the wrong type or redirects outside the test: $Path"
    }
    return $item
}

function Get-InstalledVersion([string]$VersionFile) {
    $document = [xml](Get-Content -LiteralPath $VersionFile -Raw)
    $metadata = $document.SelectSingleNode("//*[local-name()='metadata']")
    if (!$metadata -or $metadata.SelectSingleNode("*[local-name()='id']").InnerText -cne 'ConversationDesktop') {
        throw "The installer metadata does not identify ConversationDesktop: $VersionFile"
    }
    return $metadata.SelectSingleNode("*[local-name()='version']").InnerText
}

function Get-FixtureProcesses([string]$Executable) {
    $name = [IO.Path]::GetFileNameWithoutExtension($Executable)
    foreach ($process in (Get-Process -Name $name -ErrorAction SilentlyContinue)) {
        if ($process.Path -ieq $Executable) { $process }
    }
}

function Get-RestartedApp([string]$Executable, [int]$OriginalPid) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt 90) {
        foreach ($process in (Get-FixtureProcesses $Executable)) {
            if ($process.Id -ne $OriginalPid -and $ui::FindWindowForProcess($process.Id) -ne [IntPtr]::Zero) {
                # We found this child by PID. Retain a process handle before
                # requesting exit so Windows can still report the exit code.
                $null = $process.Handle
                return $process
            }
        }
        Start-Sleep -Milliseconds 150
    }
    throw 'The installed update did not reopen the isolated dashboard.'
}

$repo = Split-Path -Parent $PSScriptRoot
$build = Get-FixtureItem (Join-Path $repo 'build') -Directory
$fixtures = Get-FixtureItem (Join-Path $build.FullName 'pc-update') -Directory
$work = Get-FixtureItem $WorkDirectory -Directory
if ($work.Parent.FullName -ine $fixtures.FullName -or $work.Name -cnotmatch '^test-[0-9a-f]{32}$') {
    throw 'Use the WorkDirectory returned by scripts/test-pc-update.ps1 -StageOnly.'
}

$install = (Get-FixtureItem (Join-Path $work.FullName 'installed') -Directory).FullName
$current = (Get-FixtureItem (Join-Path $install 'current') -Directory).FullName
$packages = (Get-FixtureItem (Join-Path $install 'packages') -Directory).FullName
$feed = (Get-FixtureItem (Join-Path $work.FullName 'feed') -Directory).FullName
$data = (Get-FixtureItem (Join-Path $work.FullName 'data') -Directory).FullName
$baseInput = (Get-FixtureItem (Join-Path $work.FullName 'base-app') -Directory).FullName
$targetInput = (Get-FixtureItem (Join-Path $work.FullName 'target-app') -Directory).FullName
$portable = (Get-FixtureItem (Join-Path $install '.portable')).FullName
$versionFile = (Get-FixtureItem (Join-Path $current 'sq.version')).FullName
$exe = (Get-FixtureItem (Join-Path $current 'Conversation.exe')).FullName
$updater = (Get-FixtureItem (Join-Path $install 'Update.exe')).FullName
$base = (Get-FixtureItem (Join-Path $baseInput 'Conversation.exe')).FullName
$target = (Get-FixtureItem (Join-Path $targetInput 'Conversation.exe')).FullName
$marker = (Get-FixtureItem (Join-Path $data 'test-data.txt')).FullName
$manifestFile = (Get-FixtureItem (Join-Path $feed 'conversation-pc-update.json')).FullName
$publicKey = (Get-FixtureItem (Join-Path $feed 'public_key.hex')).FullName
$null = Get-FixtureItem (Join-Path $feed 'conversation-pc-update.sig')

$from = Get-InstalledVersion $versionFile
$to = (Get-Content -LiteralPath $manifestFile -Raw | ConvertFrom-Json).version
Assert-PcUpdateVersion $from
Assert-PcUpdateVersion $to
if ([version]$from -ge [version]$to) { throw 'The fixture must contain a newer signed release.' }
$source = (Get-FixtureItem (Join-Path $feed "ConversationDesktop-$to-full.nupkg")).FullName
$manifest = Test-PcUpdateManifest $feed $to (Get-Content -LiteralPath $publicKey -Raw).Trim()
$staged = Join-Path $packages $manifest.file_name
if (Test-Path -LiteralPath $staged) { throw 'Use a fresh StageOnly fixture without a previously downloaded update.' }

$baseHash = (Get-FileHash -LiteralPath $base).Hash
$targetHash = (Get-FileHash -LiteralPath $target).Hash
Assert-Equal (Get-FileHash -LiteralPath $exe).Hash $baseHash 'Installed base binary'
if ($baseHash -eq $targetHash) { throw 'The update fixture contains identical base and target executables.' }
foreach ($binary in @($base, $target)) {
    $buildBytes = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($binary))
    if (!$buildBytes.Contains('CONVERSATION_PC_UPDATE_FIXTURE')) { throw "The fixture must use offline executables: $binary" }
}
if (@(Get-ChildItem -LiteralPath $data -Force).Count -ne 1 -or (Get-FixtureProcesses $exe) -or (Get-FixtureProcesses $updater)) {
    throw 'Use a fresh StageOnly fixture with only its data marker and no running fixture processes.'
}

$appData = (New-Item -ItemType Directory -Path (Join-Path $work.FullName 'appdata')).FullName
$account = Join-Path $data 'chatgpt-session.dpapi'
$settings = Join-Path $data 'model-settings.json'
$device = Join-Path $data 'device.dpapi'
# The offline fixture never reads ChatGPT credentials. Use a synthetic file to check byte-for-byte preservation.
[IO.File]::WriteAllText($account, 'Synthetic offline ChatGPT credential fixture.')
$hashes = @{}
foreach ($path in @($portable, $marker, $account)) { $hashes[$path] = (Get-FileHash -LiteralPath $path).Hash }

$info = [Diagnostics.ProcessStartInfo]::new($exe)
$info.CreateNoWindow = $true
$info.UseShellExecute = $false
$info.WorkingDirectory = $install
foreach ($name in @('LOCALAPPDATA', 'APPDATA', 'TEMP', 'TMP')) { $info.Environment[$name] = $appData }
$info.Environment['CONVERSATION_PC_UPDATE_FIXTURE'] = $feed
foreach ($argument in @('--gui', '--data', $data)) { $info.ArgumentList.Add($argument) }
$updateCheckId = 141
$updateActionId = 142
$updateVersionId = 143

try {
    $original = [Diagnostics.Process]::Start($info)
    Wait-WindowState $original 'installed dashboard' { $ui::FindWindowForProcess($original.Id) -ne [IntPtr]::Zero }
    $window = $ui::FindWindowForProcess($original.Id)
    Wait-WindowState $original 'initial model settings and update controls' {
        $ui::GetDlgItem($window, $saveId) -ne [IntPtr]::Zero -and
            (Test-Enabled $window $saveId) -and (Read-Combo $window $replyModelId) -ge 0 -and
            (Test-Enabled $window $updateCheckId) -and (Read-ControlText $window $updateVersionId).EndsWith($from)
    }
    Select-Combo $window $replyEffortId 3
    Click-Button $window $replyFastId
    Select-Combo $window $memoryEffortId 1
    Click-Button $window $saveId
    Wait-WindowState $original 'saved role settings' {
        (Test-Path -LiteralPath $settings -PathType Leaf) -and (Test-Enabled $window $replyEffortId) -and
            !(Test-Enabled $window $saveId)
    }
    foreach ($path in @($settings, $device)) {
        $null = Get-FixtureItem $path
        $hashes[$path] = (Get-FileHash -LiteralPath $path).Hash
    }

    Click-Button $window $updateCheckId
    Wait-WindowState $original 'available update' {
        (Test-Enabled $window $updateActionId) -and (Read-ControlText $window $updateActionId) -ceq 'ダウンロード'
    }
    Click-Button $window $updateActionId
    Wait-WindowState $original 'staged update and enabled restart' {
        (Test-Enabled $window $updateActionId) -and (Read-ControlText $window $updateActionId) -ceq '更新して再起動'
    }
    $null = Get-FixtureItem $staged
    Assert-Equal (Get-FileHash -LiteralPath $staged).Hash (Get-FileHash -LiteralPath $source).Hash 'Staged package SHA-256'

    Click-Button $window $updateActionId
    if (!$original.WaitForExit(30000)) { throw 'The old dashboard did not exit for the update.' }
    Assert-Equal $original.ExitCode 0 'Original dashboard exit code'
    $updated = Get-RestartedApp $exe $original.Id
    $window = $ui::FindWindowForProcess($updated.Id)
    Wait-WindowState $updated 'new dashboard with data restored' {
        $ui::GetDlgItem($window, $saveId) -ne [IntPtr]::Zero -and
            $ui::IsWindowVisible($window) -and (Read-ControlText $window $updateVersionId).EndsWith($to) -and
            (Read-Combo $window $replyEffortId) -eq 3
    }
    Assert-Equal (Get-InstalledVersion $versionFile) $to 'Installed sq.version'
    Assert-Equal (Get-FileHash -LiteralPath $exe).Hash $targetHash 'Updated binary'
    Assert-Equal (Read-Check $window $replyFastId) 1 'Restored reply Fast'
    Assert-Equal (Read-Combo $window $memoryEffortId) 1 'Restored memory effort'
    Assert-Equal (Read-Check $window $memoryFastId) 0 'Restored memory Fast'
    foreach ($path in $hashes.Keys) { Assert-Equal (Get-FileHash -LiteralPath $path).Hash $hashes[$path] ("Preserved " + (Split-Path -Leaf $path)) }
    if (Test-Path -LiteralPath (Join-Path $appData 'Conversation/Daemon')) { throw 'The restarted app fell back to a different data directory.' }

    Exit-TestWindow $updated $window
    foreach ($installer in (Get-FixtureProcesses $updater)) {
        if (!$installer.WaitForExit(15000)) { throw 'The fixture updater is still running.' }
    }
    Assert-Equal @(Get-FixtureProcesses $exe).Count 0 'Remaining fixture app processes'
    Write-Host "PASS: GUI update advanced the isolated install from $from to $to, reopened the dashboard, and preserved settings and credentials."
} finally {
    foreach ($process in (Get-FixtureProcesses $exe)) {
        $owned = $ui::FindWindowForProcess($process.Id)
        if ($owned -ne [IntPtr]::Zero) { [void]$ui::PostMessageW($owned, $commandMessage, $exitCommand, 0) }
        if (!$process.WaitForExit(5000)) { $process.Kill() }
    }
    foreach ($process in (Get-FixtureProcesses $updater)) {
        if (!$process.WaitForExit(5000)) { $process.Kill() }
    }
}
