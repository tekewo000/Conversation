param([Parameter(Mandatory)][ValidatePattern('^emulator-\d+$')][string]$Serial, [switch]$SkipBuild)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot/../..").Path
$t = Get-Content "$root/.tools/android-toolchain.json" -Raw | ConvertFrom-Json
$id = [guid]::NewGuid().ToString('N')
$dir = (New-Item -ItemType Directory -Path "$root/build/pc-host-probe/$id").FullName
$remote = "/data/local/tmp/phone-$id.zip"
$exe = "$root/build/pc/conversationd-offline.exe"
function Invoke-ProbeAdb {
    & $t.Adb -s $Serial @args
    if ($LASTEXITCODE) { throw 'ADB failed' }
}
function Invoke-ProbePass([int]$PassNumber) {
    $log = "$dir/out-$PassNumber.log"
    $errors = "$dir/errors-$PassNumber.log"
    $server = Start-Process -FilePath $exe -WindowStyle Hidden -WorkingDirectory $dir -PassThru -RedirectStandardOutput $log -RedirectStandardError $errors -ArgumentList '--serve --data . --listen 127.0.0.1:0 --model offline-test'
    $port = $null
    try {
        for ($i=0; $i -lt 300 -and !$server.HasExited; $i++) {
            $ready = Get-Content $log | Select-String 'ready port=(\d+) semantic=true'
            if ($ready) { break }
            Start-Sleep -Milliseconds 100
        }
        if (!$ready) { throw 'PC host startup failed' }
        $pcPort = $ready.Matches[0].Groups[1].Value
        $port = (Invoke-ProbeAdb reverse tcp:0 "tcp:$pcPort").Trim()
        if ($port -notmatch '^\d+$') { throw 'Missing reverse port' }
        $client = @('shell',"CLASSPATH=$remote",'app_process','/system/bin','PhoneProbe',$port,$token)
        Invoke-ProbeAdb @client $PassNumber
        $server.Refresh()
        Write-Output "Host private bytes $($server.PrivateMemorySize64), working set $($server.WorkingSet64)"
    } finally {
        if (!$server.HasExited) { $server.Kill(); $server.WaitForExit() }
        Get-Content $errors
        Remove-Item -LiteralPath $log
        if ($port -match '^\d+$') { Invoke-ProbeAdb reverse --remove "tcp:$port" }
    }
}
$previousJava = $env:JAVA_HOME
try {
    $env:JAVA_HOME = $t.JavaHome
    if (!$SkipBuild) { & "$root/scripts/build-pc.ps1" -OfflineTest }
    $token = & $exe --pair --data $dir
    if ($LASTEXITCODE -or $token.Length -ne 36) { throw 'Device token creation failed.' }
    & "$($t.JavaHome)/bin/javac.exe" --release 8 -Xlint:-options -encoding UTF-8 -cp $t.PlatformJar -d $dir "$PSScriptRoot/PhoneProbe.java"
    if ($LASTEXITCODE) { throw 'Client compile failed' }
    & "$($t.BuildTools)/d8.bat" --min-api 26 --lib $t.PlatformJar --output "$dir/phone.zip" "$dir/PhoneProbe.class"
    if ($LASTEXITCODE) { throw 'DEX build failed' }
    Invoke-ProbeAdb push "$dir/phone.zip" $remote
    try {
        Invoke-ProbeAdb shell chmod 444 $remote
        Invoke-ProbePass 1
        Invoke-ProbePass 2
    } finally { Invoke-ProbeAdb shell rm -f $remote }
} finally { $env:JAVA_HOME = $previousJava }
