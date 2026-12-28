param([switch]$SkipBuild, [switch]$SkipUnit)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$build = Join-Path $root 'build/pc'
$odin = Join-Path $root '.tools/odin/dist/odin.exe'
if (!(Test-Path $odin)) { $odin = (Get-Command odin -ErrorAction Stop).Source }
if (!$SkipBuild) {
    & "$PSScriptRoot/build-pc.ps1"
    & "$PSScriptRoot/build-pc.ps1" -OfflineTest
}
if (!$SkipUnit) {
    Push-Location $root
    $previousAssets = $env:CONVERSATION_RAG_TEST_ASSETS
    try {
        $env:CONVERSATION_RAG_TEST_ASSETS = "$build/assets"
        & "$PSScriptRoot/setup-sqlite.ps1"
        foreach ($package in @('daemon/provider','daemon/session','daemon/rag','daemon/gitbackup','daemon/updater','daemon')) {
            $name = Split-Path $package -Leaf
            $flags = @('-define:ODIN_TEST_THREADS=1','-o:speed','-vet','-strict-style')
            if ($package -eq 'daemon') { $flags += @('-define:CONVERSATION_PC_CIPHER=true','-define:CONVERSATION_ENCRYPTION_REQUIRED=true') }
            & $odin test $package @flags "-out:$build/$name-tests.exe"
            if ($LASTEXITCODE) { throw "$package tests failed" }
        }
    } finally { $env:CONVERSATION_RAG_TEST_ASSETS = $previousAssets; Pop-Location }
}

$dir = (New-Item -ItemType Directory -Path "$build/test-$([guid]::NewGuid().ToString('N'))").FullName
$exe = Join-Path $build 'conversationd-offline.exe'
$token = & $exe --pair --data $dir
if ($LASTEXITCODE -or $token.Length -ne 36) { throw 'Device token creation failed.' }
function Open-ProbeSocket([int]$Port, [string]$Secret) {
    $socket = [Net.WebSockets.ClientWebSocket]::new()
    $socket.Options.SetRequestHeader('Authorization', "Bearer $Secret")
    $timeout = [Threading.CancellationTokenSource]::new(8000)
    try { $socket.ConnectAsync([uri]"ws://127.0.0.1:$Port/v1",$timeout.Token).GetAwaiter().GetResult() | Out-Null }
    catch { $socket.Dispose(); throw }
    finally { $timeout.Dispose() }
    return $socket
}
function Send-ProbeCommand($Socket,[string]$Op,[int]$After=0,[string]$Text='') {
    $json = @{ op=$Op; after=$After; text=$Text } | ConvertTo-Json -Compress
    $buffer = [ArraySegment[byte]]::new([Text.Encoding]::UTF8.GetBytes($json))
    $Socket.SendAsync($buffer,[Net.WebSockets.WebSocketMessageType]::Text,$true,[Threading.CancellationToken]::None).GetAwaiter().GetResult() | Out-Null
}
function Read-ProbeReply($Socket) {
    $buffer = [ArraySegment[byte]]::new([byte[]]::new(8192))
    $stream = [IO.MemoryStream]::new()
    $timeout = [Threading.CancellationTokenSource]::new(10000)
    try {
        do {
            $part = $Socket.ReceiveAsync($buffer,$timeout.Token).GetAwaiter().GetResult()
            if ($part.MessageType -ne 'Text' -or $stream.Length -gt 2000000) { throw 'Unexpected WebSocket response.' }
            $stream.Write($buffer.Array,0,$part.Count)
        } until ($part.EndOfMessage)
        return ([Text.Encoding]::UTF8.GetString($stream.ToArray()) | ConvertFrom-Json)
    } finally { $stream.Dispose(); $timeout.Dispose() }
}
function Assert-ProbeEvent($Socket,[string]$Expected) {
    $result = Read-ProbeReply $Socket
    if ($result.event -ne $Expected) { throw "Expected $Expected. Received $($result.event) $($result.text)" }
    return $result
}
function Wait-ProbeIndex($Socket,[int]$Count) {
    for ($i=0; $i -lt 120; $i++) {
        Send-ProbeCommand $Socket 'recall' 0 '土砂降りのときはどうする？'
        $result = Read-ProbeReply $Socket
        if ($result.memory_progress.processed_messages -eq $Count -and $result.memories[0].key -eq 'weather-preference') { return }
        Start-Sleep -Milliseconds 100
    }
    throw 'Background extraction or semantic retrieval failed.'
}
foreach ($pass in 1,2) {
    $stdout = "$dir/out-$pass.log"
    $stderr = "$dir/err-$pass.log"
    $server = Start-Process -FilePath $exe -WindowStyle Hidden -WorkingDirectory $dir -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr -ArgumentList @('--serve','--model','offline-test','--listen','127.0.0.1:0','--data','.')
    $socket = $null
    $other = $null
    try {
        for ($i=0; $i -lt 300 -and !$server.HasExited; $i++) {
            $ready = Get-Content $stdout | Select-String 'ready port=(\d+) semantic=true'
            if ($ready) { break }
            Start-Sleep -Milliseconds 100
        }
        if (!$ready -or $server.HasExited) { throw 'Offline host did not start with RAG.' }
        $port = [int]$ready.Matches[0].Groups[1].Value
        $socket = Open-ProbeSocket $port $token
        if ($pass -eq 1) {
            $other = Open-ProbeSocket $port $token
            Send-ProbeCommand $socket 'send' 0 '雨が強い日は外出を控えて家で過ごすのが好きです。'
            $saved = Assert-ProbeEvent $socket 'saved'
            if ($saved.id -ne 1) { throw 'Wrong saved ID' }
            Send-ProbeCommand $other 'status'
            if (!(Read-ProbeReply $other).replying) { throw 'Second client blocked during reply' }
            $reply = ''
            do {
                $part = Read-ProbeReply $socket
                if ($part.event -eq 'delta') { $reply += $part.text }
                elseif ($part.event -ne 'done') { throw "Reply failed $($part.text)" }
            } until ($part.event -eq 'done')
            if ($reply -ne 'そうだね。覚えておくよ。' -or $part.id -ne 2) { throw 'State marker leaked or stream lost' }
            Send-ProbeCommand $other 'history'
            if ((Read-ProbeReply $other).messages.Count -ne 2) { throw 'Could not read history during extraction.' }
            Wait-ProbeIndex $socket 2
            Send-ProbeCommand $socket 'send' 2 '土砂降りのときはどうする？'
            $null = Assert-ProbeEvent $socket 'saved'
            $socket.Abort()
            $socket.Dispose()
            $socket = $other
            $other = $null
            Wait-ProbeIndex $socket 4
        } else { Wait-ProbeIndex $socket 4 }
        Send-ProbeCommand $socket 'send' 2 '同じ入力を再送'
        $null = Assert-ProbeEvent $socket 'resync'
        Send-ProbeCommand $socket 'history' 2
        $last = Read-ProbeReply $socket
        if ($last.total -ne 4 -or $last.messages.Count -ne 2 -or $last.pending -or $last.messages[1].content -ne 'そうだね。覚えておくよ。') { throw 'Incorrect delta history' }
        $samples = foreach ($iteration in 1..110) {
            $timer = [Diagnostics.Stopwatch]::StartNew()
            Send-ProbeCommand $socket 'recall' 0 '土砂降りのときはどうする？'
            $snapshot = Read-ProbeReply $socket
            $timer.Stop()
            if ($snapshot.memories[0].key -ne 'weather-preference') { throw 'Unexpected recall' }
            if ($iteration -gt 10) { $timer.Elapsed.TotalMilliseconds }
        }
        $sorted = $samples | Sort-Object
        $server.Refresh()
        Write-Host ('PASS {0} · 100 semantic WebSocket round trips p50 {1:F2} ms p95 {2:F2} ms · working set {3:F1} MiB' -f $pass,$sorted[49],$sorted[94],($server.WorkingSet64 / 1MB))
        if ($pass -eq 2) {
            Send-ProbeCommand $socket 'send' 4 ('X' * 65537)
            $null = Assert-ProbeEvent $socket 'error'
            Send-ProbeCommand $socket 'send' 4 'offline-interrupt'
            $null = Assert-ProbeEvent $socket 'saved'
            $null = Assert-ProbeEvent $socket 'error'
            Send-ProbeCommand $socket 'send' 5 'must not append'
            $null = Assert-ProbeEvent $socket 'retry_required'
            Send-ProbeCommand $socket 'retry' 5
            $retry = Assert-ProbeEvent $socket 'saved'
            if ($retry.id -ne 5) { throw 'Duplicated pending prompt' }
            do { $reply = Read-ProbeReply $socket } while ($reply.event -eq 'delta')
            if ($reply.event -ne 'done' -or $reply.id -ne 6) { throw 'Failed to retry the pending reply' }
            Write-Host 'PASS oversized command and interrupted turn recovery'
        }
    } finally {
        if ($null -ne $socket) { $socket.Dispose() }
        if ($null -ne $other) { $other.Dispose() }
        if (!$server.HasExited) { $server.Kill(); $server.WaitForExit() }
        Get-Content $stderr
    }
}
