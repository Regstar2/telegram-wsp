[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$CorePath,
    [Parameter(Mandatory = $true)][string]$Aar,
    [Parameter(Mandatory = $true)][ValidateRange(21, 100)][int]$ApiLevel,
    [switch]$Offline
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$Aar = (Resolve-Path -LiteralPath $Aar).Path
$verify = Join-Path $PSScriptRoot 'assert-android-native.ps1'
& $verify -Path $Aar -Kind CoreArm64

$entryPath = 'jni/armeabi-v7a/libtgwsproxy.so'
$existing = [IO.Compression.ZipFile]::OpenRead($Aar)
try { $hasArmv7 = $null -ne $existing.GetEntry($entryPath) }
finally { $existing.Dispose() }
if ($hasArmv7) {
    # A future pinned core may supply ARMv7 itself. Do not duplicate its entry.
    & $verify -Path $Aar -Kind Core
    return
}

$ndkRoot = $null
foreach ($candidate in @($env:ANDROID_NDK_ROOT, $env:ANDROID_NDK_HOME)) {
    if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Container)) {
        $ndkRoot = $candidate
        break
    }
}
if (-not $ndkRoot) {
    $sdk = if ($env:ANDROID_SDK_ROOT) { $env:ANDROID_SDK_ROOT } else { $env:ANDROID_HOME }
    if (-not $sdk) { throw 'Set ANDROID_NDK_ROOT or ANDROID_SDK_ROOT for the ARMv7 build.' }
    $ndk = Get-ChildItem -LiteralPath (Join-Path $sdk 'ndk') -Directory |
        Sort-Object Name -Descending | Select-Object -First 1
    if (-not $ndk) { throw "Android NDK not found under $sdk." }
    $ndkRoot = $ndk.FullName
}

$onWindows = $env:OS -eq 'Windows_NT'
$hostTag = if ($onWindows) {
    'windows-x86_64'
} else {
    switch ((& uname -s).Trim()) {
        'Linux' { 'linux-x86_64' }
        'Darwin' { 'darwin-x86_64' }
        default { throw 'Unsupported NDK host.' }
    }
}
$clangName = "armv7a-linux-androideabi$ApiLevel-clang"
if ($onWindows) { $clangName += '.cmd' }
$clang = Join-Path $ndkRoot "toolchains/llvm/prebuilt/$hostTag/bin/$clangName"
if (-not (Test-Path -LiteralPath $clang -PathType Leaf)) { throw "ARMv7 Android compiler not found: $clang" }

$source = Join-Path $CorePath 'native/tgwsproxy'
if (-not (Test-Path -LiteralPath (Join-Path $source 'go.mod') -PathType Leaf)) {
    throw "Pinned core Go module not found: $source"
}
$go = Get-Command go -ErrorAction Stop
$stage = Join-Path (Split-Path -Parent $Aar) ('.armv7-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $stage | Out-Null
$outLibrary = Join-Path $stage 'libtgwsproxy.so'
$stagedAar = Join-Path $stage 'core-release.aar'

$environment = @{
    GOOS = 'android'
    GOARCH = 'arm'
    GOARM = '7'
    CGO_ENABLED = '1'
    CC = $clang
}
if ($Offline) { $environment['GOPROXY'] = 'off' }
$saved = @{}
try {
    foreach ($name in $environment.Keys) {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
        [Environment]::SetEnvironmentVariable($name, $environment[$name], 'Process')
    }

    Push-Location $source
    try {
        Write-Host "Building pinned tgwsproxy-core for armeabi-v7a (API $ApiLevel)"
        & $go.Source build -mod=readonly -p 2 -buildmode=c-shared -trimpath -o $outLibrary .
        if ($LASTEXITCODE -ne 0) { throw "ARMv7 tgwsproxy-core build failed with exit code $LASTEXITCODE." }
    }
    finally { Pop-Location }

    Copy-Item -LiteralPath $Aar -Destination $stagedAar
    $archive = [IO.Compression.ZipFile]::Open($stagedAar, [IO.Compression.ZipArchiveMode]::Update)
    try {
        $entry = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
            $archive, $outLibrary, $entryPath, [IO.Compression.CompressionLevel]::Optimal
        )
        $entry.LastWriteTime = [DateTimeOffset]::Parse('1980-01-01T00:00:00+00:00')
    }
    finally { $archive.Dispose() }

    & $verify -Path $stagedAar -Kind Core
    Move-Item -LiteralPath $stagedAar -Destination $Aar -Force
}
finally {
    foreach ($name in $saved.Keys) {
        [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process')
    }
    Remove-Item -LiteralPath $stage -Recurse -Force
}
