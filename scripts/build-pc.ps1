param([switch]$OfflineTest)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$odin = Join-Path $root '.tools/odin/dist/odin.exe'
if (!(Test-Path $odin)) { $odin = (Get-Command odin -ErrorAction Stop).Source }
& "$PSScriptRoot/setup-pc-storage.ps1"
& "$PSScriptRoot/setup-pc-rag.ps1"
$out = Join-Path $root 'build/pc'
New-Item -ItemType Directory -Force -Path "$out/assets" | Out-Null
foreach ($name in @('ruri-q8.onnx', 'tokenizer.model', 'onnxruntime.dll')) {
    $source = "$root/.tools/rag/$name"
    $dest = "$out/assets/$name"
    if (!(Test-Path $dest) -or (Get-FileHash $source).Hash -ne (Get-FileHash $dest).Hash) {
        Copy-Item -LiteralPath $source -Destination $dest -Force
    }
}
$flags = @('-define:CONVERSATION_PC_CIPHER=true','-define:CONVERSATION_ENCRYPTION_REQUIRED=true')
$name = 'conversationd.exe'
$desktop = 'Conversation.exe'
if ($OfflineTest) {
    $flags += '-define:CONVERSATION_OFFLINE_TEST=true'
    $name = 'conversationd-offline.exe'
    $desktop = 'Conversation-offline.exe'
}
$resource = Join-Path $out "$name.res"
Push-Location "$root/daemon/desktop"
try {
    & llvm-rc /FO $resource app.rc
    if ($LASTEXITCODE) { throw 'Windows icon and manifest build failed.' }
} finally { Pop-Location }
& $odin build "$root/daemon" -o:speed -vet -strict-style @flags "-resource:$resource" '-extra-linker-flags:/MANIFEST:NO' "-out:$out/$name"
if ($LASTEXITCODE) { throw 'PC host build failed.' }
# Keep the console entry point for scripts and the same code without a
# console for double-clicks. No launcher process or runtime is required.
& llvm-objcopy --subsystem=windows "$out/$name" "$out/$desktop"
if ($LASTEXITCODE) { throw 'Windows GUI executable build failed.' }
Write-Host "Built $out/$name and $out/$desktop"
