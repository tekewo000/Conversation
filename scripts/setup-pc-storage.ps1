$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dir = Join-Path $root '.tools/daemon'
$version = '2.8.0'
$file = "sqlite3mc-$version-sqlite-3.54.1-amalgamation.zip"
$sha = '426D5F6C1800F6DA21BB2F6B8C1EC8F7CD219B48BC4D54319859E5C345444C0F'
$config = "$sha-fts5-temp3-v1"
New-Item -ItemType Directory -Path $dir -Force | Out-Null
if ((Test-Path "$dir/sqlite3mc.lib") -and (Test-Path "$dir/config.txt") -and (Get-Content "$dir/config.txt" -Raw).Trim() -eq $config) { return }
if (!(Test-Path "$dir/$file")) {
    Invoke-WebRequest "https://github.com/utelle/SQLite3MultipleCiphers/releases/download/v$version/$file" -OutFile "$dir/$file"
}
if ((Get-FileHash "$dir/$file").Hash -ne $sha) { throw 'SQLite3MC archive checksum mismatch' }
Expand-Archive "$dir/$file" "$dir/amalg" -Force
& clang -O2 -c "$dir/amalg/sqlite3mc_amalgamation.c" -DSQLITE_THREADSAFE=1 -DSQLITE_TEMP_STORE=3 -DSQLITE_ENABLE_FTS5=1 -DSQLITE_OMIT_LOAD_EXTENSION=1 -o "$dir/sqlite3mc.obj"
if ($LASTEXITCODE) { throw 'SQLite3MC compilation failed' }
& llvm-lib "/OUT:$dir/sqlite3mc.lib" "$dir/sqlite3mc.obj"
if ($LASTEXITCODE) { throw 'SQLite3MC library build failed' }
Set-Content "$dir/config.txt" $config -Encoding ascii
