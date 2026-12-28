param(
    [Parameter(Mandatory)][string]$PersonId,
    [string]$DataDirectory,
    [string]$Executable
)

$ErrorActionPreference = 'Stop'
$person = [Guid]::Empty
if (-not [Guid]::TryParseExact($PersonId, 'D', [ref]$person)) {
    throw 'Use the imported person UUID shown by Conversation.'
}

if (-not $Executable) {
    $Executable = Join-Path $PSScriptRoot 'conversationd.exe'
    if (-not (Test-Path -LiteralPath $Executable -PathType Leaf)) {
        $Executable = Join-Path (Split-Path -Parent $PSScriptRoot) 'build/pc/conversationd.exe'
    }
}
$exe = Get-Item -LiteralPath $Executable
if ($exe.PSIsContainer) { throw 'Specify conversationd.exe.' }

$start = [Diagnostics.ProcessStartInfo]::new()
$start.FileName = $exe.FullName
$start.Arguments = "--github-token $($person.ToString('D'))"
if ($DataDirectory) {
    $directory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($DataDirectory)
    if ($directory.Contains('"')) { throw 'The data directory path cannot contain a quotation mark.' }
    if ($directory.EndsWith('\')) { $directory += '.' }
    $start.Arguments += ' --data "' + $directory + '"'
}
$start.UseShellExecute = $false
$start.CreateNoWindow = $true
$start.RedirectStandardInput = $true

$secret = Read-Host 'GitHub personal access token' -AsSecureString
$characters = $null
$buffer = [IntPtr]::Zero
$process = $null
try {
    if ($secret.Length -lt 16 -or $secret.Length -gt 255) { throw 'Enter one GitHub personal access token.' }
    $characters = [char[]]::new($secret.Length)
    $buffer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secret)
    for ($index = 0; $index -lt $characters.Length; $index++) {
        $code = [Runtime.InteropServices.Marshal]::ReadInt16($buffer, 2 * $index)
        if (-not (($code -ge 48 -and $code -le 57) -or ($code -ge 65 -and $code -le 90) -or
                  ($code -ge 97 -and $code -le 122) -or $code -eq 95)) {
            throw 'Enter one GitHub personal access token.'
        }
        $characters[$index] = [char]$code
    }
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($buffer)
    $buffer = [IntPtr]::Zero

    $process = [Diagnostics.Process]::Start($start)
    try {
        $process.StandardInput.Write($characters, 0, $characters.Length)
        $process.StandardInput.WriteLine()
    } finally {
        [Array]::Clear($characters, 0, $characters.Length)
        $process.StandardInput.Close()
    }
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { throw 'Conversation could not save the GitHub credential.' }
} finally {
    if ($null -ne $characters) { [Array]::Clear($characters, 0, $characters.Length) }
    if ($buffer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($buffer) }
    if ($null -ne $secret) { $secret.Dispose() }
    if ($null -ne $process) { $process.Dispose() }
}
