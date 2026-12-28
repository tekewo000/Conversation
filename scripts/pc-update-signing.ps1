function Open-PcUpdateSigningKey([switch]$Initialize) {
    $name = 'tekewo000.ConversationDesktop.Release.v1'
    $provider = [Security.Cryptography.CngProvider]::MicrosoftSoftwareKeyStorageProvider
    if ([Security.Cryptography.CngKey]::Exists($name, $provider)) {
        $key = [Security.Cryptography.CngKey]::Open($name, $provider)
    } elseif ($Initialize) {
        $parameters = [Security.Cryptography.CngKeyCreationParameters]::new()
        $parameters.Provider = $provider
        $parameters.ExportPolicy = [Security.Cryptography.CngExportPolicies]::None
        $parameters.KeyUsage = [Security.Cryptography.CngKeyUsages]::Signing
        $key = [Security.Cryptography.CngKey]::Create([Security.Cryptography.CngAlgorithm]::ECDsaP256, $name, $parameters)
    } else {
        throw 'The PC update signing key is unavailable in this Windows user account.'
    }
    try {
        if ($key.Algorithm -ne [Security.Cryptography.CngAlgorithm]::ECDsaP256 -or
            $key.ExportPolicy -ne [Security.Cryptography.CngExportPolicies]::None -or $key.IsMachineKey) {
            throw 'The PC update signing key must be a non-exportable P-256 key owned by the current Windows user.'
        }
        return [Security.Cryptography.ECDsaCng]::new($key)
    } finally { $key.Dispose() }
}

function Get-PcUpdatePublicKey([Security.Cryptography.ECDsa]$Key) {
    $point = $Key.ExportParameters($false).Q
    if ($point.X.Length -ne 32 -or $point.Y.Length -ne 32) { throw 'Expected a P-256 public key.' }
    return [Convert]::ToHexString([byte[]]($point.X + $point.Y)).ToLowerInvariant()
}

function Write-PcUpdateManifest([string]$Directory, [string]$Version, [Security.Cryptography.ECDsa]$Key) {
    $fileName = "ConversationDesktop-$Version-full.nupkg"
    $package = Get-Item -LiteralPath (Join-Path $Directory $fileName)
    $manifest = [ordered]@{
        schema = 1
        version = $Version
        channel = 'win'
        package_id = 'ConversationDesktop'
        file_name = $fileName
        size = $package.Length
        sha256 = (Get-FileHash -LiteralPath $package.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes(($manifest | ConvertTo-Json -Compress))
    $signature = $Key.SignData($bytes, [Security.Cryptography.HashAlgorithmName]::SHA256,
        [Security.Cryptography.DSASignatureFormat]::IeeeP1363FixedFieldConcatenation)
    if ($signature.Length -ne 64) { throw 'Expected a detached P-256 update signature.' }
    [IO.File]::WriteAllBytes((Join-Path $Directory 'conversation-pc-update.json'), $bytes)
    [IO.File]::WriteAllBytes((Join-Path $Directory 'conversation-pc-update.sig'), $signature)
}

function Test-PcUpdateManifest([string]$Directory, [string]$Version, [string]$PublicKey) {
    if ($PublicKey -cnotmatch '^[0-9a-f]{128}$') { throw 'Invalid pinned update public key.' }
    $point = [Convert]::FromHexString($PublicKey)
    $parameters = [Security.Cryptography.ECParameters]::new()
    $parameters.Curve = [Security.Cryptography.ECCurve+NamedCurves]::nistP256
    $parameters.Q = [Security.Cryptography.ECPoint]@{ X = [byte[]]$point[0..31]; Y = [byte[]]$point[32..63] }
    $key = [Security.Cryptography.ECDsa]::Create($parameters)
    try {
        $bytes = [IO.File]::ReadAllBytes((Join-Path $Directory 'conversation-pc-update.json'))
        $signature = [IO.File]::ReadAllBytes((Join-Path $Directory 'conversation-pc-update.sig'))
        if ($bytes.Length -gt 4096 -or $signature.Length -ne 64 -or
            -not $key.VerifyData($bytes, $signature, [Security.Cryptography.HashAlgorithmName]::SHA256,
                [Security.Cryptography.DSASignatureFormat]::IeeeP1363FixedFieldConcatenation)) {
            throw 'Could not verify the PC update manifest signature.'
        }
    } finally { $key.Dispose() }
    $manifest = [Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json
    $name = "ConversationDesktop-$Version-full.nupkg"
    if ($manifest.schema -ne 1 -or $manifest.version -cne $Version -or $manifest.channel -cne 'win' -or
        $manifest.package_id -cne 'ConversationDesktop' -or $manifest.file_name -cne $name -or
        $manifest.sha256 -cnotmatch '^[0-9a-f]{64}$') { throw 'The signed PC update manifest has unexpected fields.' }
    $package = Get-Item -LiteralPath (Join-Path $Directory $name)
    if ($package.Length -le 0 -or $package.Length -ne $manifest.size -or
        (Get-FileHash -LiteralPath $package.FullName -Algorithm SHA256).Hash -ine $manifest.sha256) {
        throw 'The package size or SHA-256 differs from its signed PC update manifest.'
    }
    return $manifest
}
