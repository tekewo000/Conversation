param([switch]$SkipBuild)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (!$SkipBuild) { & "$PSScriptRoot/build-pc.ps1" -OfflineTest }
$build = (Resolve-Path -LiteralPath (Join-Path $root 'build/pc')).ProviderPath
$exe = Join-Path $build 'Conversation-offline.exe'
if (!(Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'Build the offline PC executable before using -SkipBuild.' }

. "$PSScriptRoot/pc-ui-test-helpers.ps1"

function Start-TestWindow([string]$Mode, [string]$Endpoint = '') {
    $arguments = @($Mode, '--data', ('"{0}"' -f $dir))
    if ($Endpoint) { $arguments += @('--listen', $Endpoint) }
    return Start-Process -FilePath $exe -ArgumentList $arguments -WorkingDirectory $dir -WindowStyle Hidden -PassThru
}

# Reserve an ephemeral loopback port long enough to find its assigned number.
$reservation = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
try {
    $reservation.Start()
    $endpoint = $reservation.LocalEndpoint.ToString()
} finally { $reservation.Stop() }

$dir = (New-Item -ItemType Directory -Path (Join-Path $build "ui-test-$([guid]::NewGuid().ToString('N'))")).FullName
$app = $null
try {
    $app = Start-TestWindow '--gui' $endpoint
    Wait-WindowState $app 'desktop window' { $ui::FindWindowForProcess($app.Id) -ne [IntPtr]::Zero }
    $window = $ui::FindWindowForProcess($app.Id)
    Wait-WindowState $app 'initial model catalog' {
        $ui::GetDlgItem($window, $saveId) -ne [IntPtr]::Zero -and
            (Read-Combo $window $replyModelId) -ge 0 -and (Test-Enabled $window $saveId)
    }
    foreach ($id in @($replyModelId, $replyEffortId, $memoryModelId, $memoryEffortId)) {
        Assert-Equal (Read-Combo $window $id) 0 "Initial combo $id"
    }
    foreach ($id in @($replyFastId, $memoryFastId)) {
        Assert-Equal (Read-Check $window $id) 0 "Initial Fast option $id"
    }
    foreach ($id in @($startId, $loginId, $tokenId)) {
        Assert-Equal (Test-Enabled $window $id) $false "Initial button $id is disabled"
    }

    Select-Combo $window $replyEffortId 3
    Click-Button $window $replyFastId
    Select-Combo $window $memoryEffortId 1
    Assert-Equal (Read-Combo $window $replyModelId) (Read-Combo $window $memoryModelId) 'Both roles use the same model'
    Assert-Equal (Read-Combo $window $replyEffortId) 3 'Reply effort after changing memory'
    Assert-Equal (Read-Check $window $replyFastId) 1 'Reply Fast after changing memory'
    Assert-Equal (Read-Check $window $memoryFastId) 0 'Memory Fast remains independent'

    Select-Combo $window $memoryModelId 2
    Assert-Equal (Test-Enabled $window $memoryEffortId) $false 'Unsupported memory effort is disabled'
    Assert-Equal (Test-Enabled $window $memoryFastId) $false 'Unsupported memory Fast is disabled'
    Assert-Equal (Test-Enabled $window $replyFastId) $true 'Reply Fast remains enabled'
    Select-Combo $window $memoryModelId 0
    Select-Combo $window $memoryEffortId 1
    Click-Button $window $saveId
    Wait-WindowState $app 'saved settings and enabled Start' { Test-Enabled $window $startId }

    $saved = Get-Content -LiteralPath (Join-Path $dir 'model-settings.json') -Raw | ConvertFrom-Json
    Assert-Equal $saved.reply_model 'offline-test' 'Saved reply model'
    Assert-Equal $saved.memory_model 'offline-test' 'Saved memory model'
    Assert-Equal $saved.reply_effort 'high' 'Saved reply effort'
    Assert-Equal $saved.memory_effort 'low' 'Saved memory effort'
    Assert-Equal $saved.reply_fast $true 'Saved reply Fast'
    Assert-Equal $saved.memory_fast $false 'Saved memory Fast'
    Click-Button $window $startId
    Wait-WindowState $app 'running host' { Test-Enabled $window $tokenId }
    $savedEndpoint = Get-Content -LiteralPath (Join-Path $dir 'listen-address.txt') -Raw
    Assert-Equal $savedEndpoint $endpoint 'Saved host endpoint'
    Assert-Equal (Test-Enabled $window $startId) $false 'Start is disabled while running'
    Write-Host 'Initial defaults, role-specific controls, settings save and host start passed.'

    Post-WindowMessage $window $trayMessage 0 $trayDoubleClick
    Wait-WindowState $app 'visible window after tray activation' { $ui::IsWindowVisible($window) }
    Post-WindowMessage $window $systemCommandMessage 0xF020
    Wait-WindowState $app 'hidden window after minimize' { !$ui::IsWindowVisible($window) }
    Post-WindowMessage $window $trayMessage 0 $trayDoubleClick
    Wait-WindowState $app 'visible window after tray restore' { $ui::IsWindowVisible($window) }
    Post-WindowMessage $window $closeMessage
    Wait-WindowState $app 'hidden window after close' { !$ui::IsWindowVisible($window) }
    Assert-Equal (Test-Enabled $window $tokenId) $true 'Host remains running while hidden'
    Exit-TestWindow $app $window
    Write-Host 'Minimize, close to tray, restore and clean exit passed.'

    $app = Start-TestWindow '--tray'
    Wait-WindowState $app 'tray-only window' { $ui::FindWindowForProcess($app.Id) -ne [IntPtr]::Zero }
    $window = $ui::FindWindowForProcess($app.Id)
    Wait-WindowState $app 'automatic host startup and saved role settings' {
        $ui::GetDlgItem($window, $saveId) -ne [IntPtr]::Zero -and
            (Test-Enabled $window $tokenId) -and (Read-Combo $window $replyEffortId) -eq 3
    }
    Assert-Equal ($ui::IsWindowVisible($window)) $false 'Tray-only launch is hidden'
    Post-WindowMessage $window $trayMessage 0 $trayDoubleClick
    Wait-WindowState $app 'restored tray-only window' { $ui::IsWindowVisible($window) }
    Assert-Equal (Read-Combo $window $replyModelId) 0 'Restored reply model'
    Assert-Equal (Read-Combo $window $replyEffortId) 3 'Restored reply effort'
    Assert-Equal (Read-Check $window $replyFastId) 1 'Restored reply Fast'
    Assert-Equal (Read-Combo $window $memoryModelId) 0 'Restored memory model'
    Assert-Equal (Read-Combo $window $memoryEffortId) 1 'Restored memory effort'
    Assert-Equal (Read-Check $window $memoryFastId) 0 'Restored memory Fast'
    Assert-Equal (Test-Enabled $window $saveId) $false 'Unchanged settings are already saved'
    Exit-TestWindow $app $window
    Write-Host 'Tray-only auto-start and independent role persistence passed.'
} finally {
    if ($app -and !$app.HasExited) {
        $ownedWindow = $ui::FindWindowForProcess($app.Id)
        if ($ownedWindow -ne [IntPtr]::Zero) { [void]$ui::PostMessageW($ownedWindow, $commandMessage, $exitCommand, 0) }
        if (!$app.WaitForExit(5000)) {
            $app.Kill()
            [void]$app.WaitForExit(5000)
        }
    }
    $probePath = (Resolve-Path -LiteralPath $dir).ProviderPath
    if ((Split-Path -Parent $probePath) -ne $build -or (Split-Path -Leaf $probePath) -notmatch '^ui-test-[0-9a-f]{32}$') {
        throw "Unexpected test directory: $probePath"
    }
    Remove-Item -LiteralPath $probePath -Recurse -Force
}
