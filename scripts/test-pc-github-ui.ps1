#requires -Version 7.2
param([switch]$SkipBuild, [string]$CaptureDirectory)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
if (!$SkipBuild) { & "$PSScriptRoot/build-pc.ps1" -OfflineTest }
. "$PSScriptRoot/pc-ui-test-helpers.ps1"

$build = Get-Item -LiteralPath (Join-Path $repo 'build/pc')
if (!$build.PSIsContainer -or ($build.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
    throw 'The test requires a local build/pc directory.'
}
$exe = Join-Path $build.FullName 'Conversation-offline.exe'
$console = Join-Path $build.FullName 'conversationd-offline.exe'
foreach ($binary in @($exe, $console)) {
    if (!(Test-Path -LiteralPath $binary -PathType Leaf) -or
        ![Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($binary)).Contains('--test-github-fixture')) {
        throw 'Build the PC offline executables with GitHub fixture support before using -SkipBuild.'
    }
}

$githubButton = 133
$personCombo = 301
$tokenEdit = 302
$saveToken = 304
$backupNow = 305
$closeGithub = 307
$repositoryLabel = 308
$backupStatus = 309
$feedbackLabel = 311
$githubClass = 'Conversation.Daemon.GitHub'
$firstId = '38aba190-9397-440a-89df-46d24c050002'
$secondId = '38aba190-9397-440a-89df-46d24c050003'
$firstName = '同期テスト一郎'
$secondName = '同期テスト二郎'
$validToken = 'github_pat_OFFLINE_CONVERSATION_VALID'
$deniedToken = 'github_pat_OFFLINE_CONVERSATION_DENIED'

$reservation = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
try {
    $reservation.Start()
    $endpoint = $reservation.LocalEndpoint.ToString()
} finally { $reservation.Stop() }

$work = (New-Item -ItemType Directory -Path (Join-Path $build.FullName "github-ui-test-$([guid]::NewGuid().ToString('N'))")).FullName
$data = Join-Path $work 'data'
$appData = Join-Path $work 'appdata'
$app = $null

function Start-FixtureProcess([string]$Path, [string[]]$Arguments) {
    $info = [Diagnostics.ProcessStartInfo]::new($Path)
    $info.CreateNoWindow = $true
    $info.UseShellExecute = $false
    $info.WorkingDirectory = $work
    foreach ($name in @('LOCALAPPDATA', 'APPDATA', 'TEMP', 'TMP')) { $info.Environment[$name] = $appData }
    $null = $info.Environment.Remove('CONVERSATION_PC_UPDATE_FIXTURE')
    foreach ($argument in $Arguments) { $info.ArgumentList.Add($argument) }
    return [Diagnostics.Process]::Start($info)
}

function Open-GitHubWindow([Diagnostics.Process]$Process, [IntPtr]$MainWindow) {
    Wait-WindowState $Process 'enabled GitHub button' {
        $ui::GetDlgItem($MainWindow, $githubButton) -ne [IntPtr]::Zero -and (Test-Enabled $MainWindow $githubButton)
    }
    Click-Button $MainWindow $githubButton
    Wait-WindowState $Process 'GitHub backup window with two fixture people' {
        $owned = $ui::FindWindowForProcess($Process.Id, $githubClass)
        if ($owned -eq [IntPtr]::Zero -or !$ui::IsWindowVisible($owned)) { return $false }
        $combo = $ui::GetDlgItem($owned, $personCombo)
        return $combo -ne [IntPtr]::Zero -and $ui::Send($combo, 0x0146, 0, 0) -eq 2 -and $ui::IsWindowEnabled($combo)
    }
    $owned = $ui::FindWindowForProcess($Process.Id, $githubClass)
    Assert-Equal ($ui::GetWindow($owned, 4)) $MainWindow 'GitHub window owner'
    Assert-Equal ($ui::ReadText($owned)) 'GitHub バックアップ' 'GitHub window title'
    return $owned
}

function Close-GitHubWindow([Diagnostics.Process]$Process, [IntPtr]$Window) {
    Wait-WindowState $Process 'GitHub close button enabled' { Test-Enabled $Window $closeGithub }
    Click-Button $Window $closeGithub
    Wait-WindowState $Process 'closed GitHub backup window' {
        $owned = $ui::FindWindowForProcess($Process.Id, $githubClass)
        $owned -eq [IntPtr]::Zero -or !$ui::IsWindowVisible($owned)
    }
}

function Select-FixturePerson([IntPtr]$Window, [string]$DisplayName, [string]$Repository) {
    $combo = Get-Control $Window $personCombo
    $count = $ui::Send($combo, 0x0146, 0, 0)
    for ($index = 0; $index -lt $count; $index++) {
        if ($ui::ReadComboItem($combo, $index).Contains($DisplayName)) {
            Select-Combo $Window $personCombo $index
            Assert-Equal (Read-ControlText $Window $repositoryLabel).Contains($Repository) $true 'Selected repository label'
            return
        }
    }
    throw 'The GitHub backup window did not list the expected fixture person.'
}

function Get-MaskedInputLength([IntPtr]$Window) {
    $edit = Get-Control $Window $tokenEdit
    if ($ui::Send($edit, 0x00D2, 0, 0) -eq 0) { throw 'The GitHub token edit is not masked.' }
    # Select all and read the end position without retrieving the text.
    $null = $ui::Send($edit, 0x00B1, 0, -1)
    return ($ui::Send($edit, 0x00B0, 0, 0) -shr 16) -band 0xffff
}

function Enter-FixtureToken([IntPtr]$Window, [string]$SyntheticToken) {
    Assert-Equal (Get-MaskedInputLength $Window) 0 'Empty masked input before typing'
    Assert-Equal (Test-Enabled $Window $saveToken) $false 'Save disabled with empty input'
    Assert-Equal (Test-Enabled $Window $tokenEdit) $true 'Masked input is enabled'
    $edit = Get-Control $Window $tokenEdit
    foreach ($character in $SyntheticToken.ToCharArray()) {
        $null = $ui::Send($edit, 0x0102, [int]$character, 1)
    }
    Assert-Equal (Get-MaskedInputLength $Window) $SyntheticToken.Length 'Masked input length after typing'
    Click-Button $Window $saveToken
}

function Assert-DpapiToken([string]$Path) {
    Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
    $clear = [Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($Path), $null,
        [Security.Cryptography.DataProtectionScope]::CurrentUser)
    try {
        if ([Text.Encoding]::UTF8.GetString($clear) -cne $validToken) { throw 'The saved DPAPI data did not contain the expected synthetic token.' }
    } finally { [Array]::Clear($clear, 0, $clear.Length) }
}

function Assert-NoPlaintextToken {
    foreach ($file in (Get-ChildItem -LiteralPath $work -Recurse -Force -File)) {
        $contents = [IO.File]::ReadAllBytes($file.FullName)
        $raw = [Text.Encoding]::Latin1.GetString($contents)
        foreach ($synthetic in @($validToken, $deniedToken)) {
            $wide = [Text.Encoding]::Latin1.GetString([Text.Encoding]::Unicode.GetBytes($synthetic))
            if ($raw.Contains($synthetic) -or $raw.Contains($wide)) { throw 'The synthetic GitHub token appeared in plaintext in the fixture.' }
        }
    }
}

function Save-GitHubWindowCapture([IntPtr]$Window) {
    if (!$CaptureDirectory) { return }
    Assert-Equal (Get-MaskedInputLength $Window) 0 'Empty masked input before capture'
    $directory = (New-Item -ItemType Directory -Path $CaptureDirectory -Force).FullName
    $file = Join-Path $directory "github-backup-$([guid]::NewGuid().ToString('N')).png"
    Add-Type -AssemblyName System.Drawing.Common
    $size = $ui::WindowSize($Window)
    $bitmap = [Drawing.Bitmap]::new($size[0], $size[1])
    try {
        $drawing = [Drawing.Graphics]::FromImage($bitmap)
        try {
            $dc = $drawing.GetHdc()
            try {
                if (!$ui::PrintWindow($Window, $dc, 2)) { throw 'Could not render the isolated GitHub test window.' }
            } finally { $drawing.ReleaseHdc($dc) }
        } finally { $drawing.Dispose() }
        $stream = [IO.File]::Open($file, [IO.FileMode]::CreateNew)
        try { $bitmap.Save($stream, [Drawing.Imaging.ImageFormat]::Png) } finally { $stream.Dispose() }
    } finally { $bitmap.Dispose() }
    Write-Host "GitHub test window capture: $file"
}

try {
    $null = New-Item -ItemType Directory -Path $data, $appData
    $fixture = Start-FixtureProcess $console @('--test-github-fixture', '--data', $data)
    try {
        if (!$fixture.WaitForExit(15000) -or $fixture.ExitCode -ne 0) { throw 'Could not seed the offline GitHub fixture.' }
    } finally {
        if (!$fixture.HasExited) { $fixture.Kill(); $null = $fixture.WaitForExit(5000) }
        $fixture.Dispose()
    }
    $firstPath = Join-Path $data "people/$firstId/github-token.dpapi"
    $secondPath = Join-Path $data "people/$secondId/github-token.dpapi"
    Assert-Equal @(Get-ChildItem -LiteralPath $data -Filter 'github-token.dpapi' -Recurse -File).Count 0 'Initial token files'

    $arguments = @('--gui', '--data', $data, '--listen', $endpoint)
    $app = Start-FixtureProcess $exe $arguments
    Wait-WindowState $app 'desktop window' { $ui::FindWindowForProcess($app.Id) -ne [IntPtr]::Zero }
    $window = $ui::FindWindowForProcess($app.Id)
    $github = Open-GitHubWindow $app $window
    Select-FixturePerson $github $firstName 'owner/private'
    Assert-Equal (Read-ControlText $github $backupStatus).Contains('トークン未登録') $true 'First person is unregistered'
    Select-FixturePerson $github $secondName 'owner/secondary'
    Assert-Equal (Read-ControlText $github $backupStatus).Contains('トークン未登録') $true 'Second person is unregistered'
    Assert-Equal (Test-Enabled $github $backupNow) $false 'Backup disabled before token registration'

    Enter-FixtureToken $github $validToken
    Wait-WindowState $app 'verified token confirmation' {
        (Read-ControlText $github $feedbackLabel).Contains('トークンを確認して保存しました') -and
            (Read-ControlText $github $backupStatus).Contains('トークン登録済み') -and (Test-Enabled $github $tokenEdit)
    }
    Assert-Equal (Get-MaskedInputLength $github) 0 'Input cleared after saving'
    Assert-Equal (Test-Enabled $github $saveToken) $false 'Save disabled after clearing the input'
    Assert-Equal @(Get-ChildItem -LiteralPath $data -Filter 'github-token.dpapi' -Recurse -File).Count 1 'Token file count after saving'
    Assert-Equal (Test-Path -LiteralPath $firstPath) $false 'No token for the first person'
    Assert-DpapiToken $secondPath
    $savedHash = (Get-FileHash -LiteralPath $secondPath -Algorithm SHA256).Hash

    Enter-FixtureToken $github $deniedToken
    Wait-WindowState $app 'token replacement rejection' {
        (Read-ControlText $github $feedbackLabel).Contains('GitHub がトークンを受け付けませんでした') -and
            (Read-ControlText $github $backupStatus).Contains('トークン登録済み')
    }
    Assert-Equal (Get-MaskedInputLength $github) 0 'Input cleared after rejection'
    Assert-Equal (Get-FileHash -LiteralPath $secondPath -Algorithm SHA256).Hash $savedHash 'Original DPAPI file after rejection'
    Assert-DpapiToken $secondPath
    Close-GitHubWindow $app $github

    Wait-WindowState $app 'model defaults available for host startup' {
        $ui::GetDlgItem($window, $saveId) -ne [IntPtr]::Zero -and ((Test-Enabled $window $saveId) -or (Test-Enabled $window $startId))
    }
    if (Test-Enabled $window $saveId) { Click-Button $window $saveId }
    Wait-WindowState $app 'host start enabled' { Test-Enabled $window $startId }
    Click-Button $window $startId
    Wait-WindowState $app 'local offline host running' { Test-Enabled $window $tokenId }
    Assert-Equal (Get-Content -LiteralPath (Join-Path $data 'listen-address.txt') -Raw).Trim() $endpoint 'Saved loopback address'
    $github = Open-GitHubWindow $app $window
    Select-FixturePerson $github $secondName 'owner/secondary'
    Click-Button $github $backupNow
    Wait-WindowState $app 'manual backup result from the offline transport' {
        (Read-ControlText $github $feedbackLabel).Contains('バックアップを開始しました') -and
            (Read-ControlText $github $backupStatus).Contains('オフライン')
    }
    Save-GitHubWindowCapture $github
    Close-GitHubWindow $app $github
    Exit-TestWindow $app $window
    $app.Dispose()
    $app = $null

    $app = Start-FixtureProcess $exe $arguments
    Wait-WindowState $app 'reopened desktop window' { $ui::FindWindowForProcess($app.Id) -ne [IntPtr]::Zero }
    $window = $ui::FindWindowForProcess($app.Id)
    $github = Open-GitHubWindow $app $window
    Select-FixturePerson $github $firstName 'owner/private'
    Assert-Equal (Read-ControlText $github $backupStatus).Contains('トークン未登録') $true 'First person after reopening'
    Select-FixturePerson $github $secondName 'owner/secondary'
    Assert-Equal (Read-ControlText $github $backupStatus).Contains('トークン登録済み') $true 'Second person after reopening'
    Assert-Equal (Get-MaskedInputLength $github) 0 'Empty masked input after reopening'
    Close-GitHubWindow $app $github
    Exit-TestWindow $app $window
    Assert-Equal (Test-Path -LiteralPath $firstPath) $false 'First person still has no token file'
    Assert-Equal (Get-FileHash -LiteralPath $secondPath -Algorithm SHA256).Hash $savedHash 'Unchanged token file after app restart'
    Assert-Equal (Test-Path -LiteralPath (Join-Path $appData 'Conversation/Daemon')) $false 'No fallback to another data directory'
    Assert-NoPlaintextToken
    Write-Host 'PASS: per-person GitHub setup, masked input, DPAPI persistence, rejected replacement, offline manual backup, restart and exit.'
} finally {
    if ($app) {
        if (!$app.HasExited) {
            $owned = $ui::FindWindowForProcess($app.Id)
            if ($owned -ne [IntPtr]::Zero) { [void]$ui::PostMessageW($owned, $commandMessage, $exitCommand, 0) }
            if (!$app.WaitForExit(5000)) { $app.Kill(); $null = $app.WaitForExit(5000) }
        }
        $app.Dispose()
    }
    $probe = Get-Item -LiteralPath $work -Force
    if ($probe.Parent.FullName -ine $build.FullName -or $probe.Name -cnotmatch '^github-ui-test-[0-9a-f]{32}$' -or
        ($probe.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unexpected GitHub test directory.' }
    Remove-Item -LiteralPath $probe.FullName -Recurse -Force
}
