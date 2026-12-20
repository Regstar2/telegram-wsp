[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$verify = Join-Path $PSScriptRoot 'assert-android-native.ps1'

function New-LibraryEntry([string]$Path, [int]$Machine, [int]$Class) {
    # Minimal ELF header fixture. A real shared library is checked after Gradle.
    $header = New-Object byte[] 64
    $header[0] = 0x7f
    $header[1] = 0x45
    $header[2] = 0x4c
    $header[3] = 0x46
    $header[4] = $Class
    $header[5] = 1
    $header[6] = 1
    $header[16] = 3
    $header[18] = $Machine
    [pscustomobject]@{ Path = $Path; Header = $header }
}

function New-Archive([string]$Path, [object[]]$Entries) {
    $archive = [IO.Compression.ZipFile]::Open($Path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($item in $Entries) {
            $stream = $archive.CreateEntry($item.Path).Open()
            try { $stream.Write($item.Header, 0, $item.Header.Length) }
            finally { $stream.Dispose() }
        }
    }
    finally { $archive.Dispose() }
}

function Assert-Rejected([string]$Path, [string]$Kind, [string]$Expected) {
    try {
        & $verify -Path $Path -Kind $Kind
    }
    catch {
        if (-not $_.Exception.Message.Contains($Expected)) { throw }
        return
    }
    throw "$Kind accepted $Path, but it should reject it: $Expected"
}

$fixtureDir = Join-Path ([IO.Path]::GetTempPath()) ('tgwsproxy-abi-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $fixtureDir | Out-Null
try {
    $arm64 = New-LibraryEntry 'lib/arm64-v8a/libtgwsproxy.so' 183 2
    $arm64Jna = New-LibraryEntry 'lib/arm64-v8a/libjnidispatch.so' 183 2
    $armv7 = New-LibraryEntry 'lib/armeabi-v7a/libtgwsproxy.so' 40 1
    $armv7Jna = New-LibraryEntry 'lib/armeabi-v7a/libjnidispatch.so' 40 1

    $path = Join-Path $fixtureDir 'arm64-prototype.apk'
    New-Archive $path @($arm64, $arm64Jna)
    & $verify -Path $path -Kind Prototype

    $path = Join-Path $fixtureDir 'missing-armv7.apk'
    New-Archive $path @($arm64, $arm64Jna, $armv7Jna)
    Assert-Rejected $path Standalone 'Expected exactly one lib/armeabi-v7a/libtgwsproxy.so'

    $path = Join-Path $fixtureDir 'wrong-armv7.apk'
    $wrongElf = New-LibraryEntry $armv7.Path 183 2
    New-Archive $path @($arm64, $arm64Jna, $wrongElf, $armv7Jna)
    Assert-Rejected $path Standalone 'Unexpected ELF header for lib/armeabi-v7a/libtgwsproxy.so'

    $path = Join-Path $fixtureDir 'missing-jna.apk'
    New-Archive $path @($arm64, $arm64Jna, $armv7)
    Assert-Rejected $path Standalone 'Expected exactly one lib/armeabi-v7a/libjnidispatch.so'

    $path = Join-Path $fixtureDir 'full.apk'
    New-Archive $path @($arm64, $arm64Jna, $armv7, $armv7Jna)
    & $verify -Path $path -Kind Standalone

    $coreArm64 = New-LibraryEntry 'jni/arm64-v8a/libtgwsproxy.so' 183 2
    $coreArmv7 = New-LibraryEntry 'jni/armeabi-v7a/libtgwsproxy.so' 40 1
    $path = Join-Path $fixtureDir 'core.aar'
    New-Archive $path @($coreArm64, $coreArmv7)
    & $verify -Path $path -Kind Core

    $path = Join-Path $fixtureDir 'duplicate.aar'
    New-Archive $path @($coreArm64, $coreArmv7, $coreArmv7)
    Assert-Rejected $path Core 'Expected exactly one jni/armeabi-v7a/libtgwsproxy.so'
}
finally {
    Remove-Item -LiteralPath $fixtureDir -Recurse -Force
}

Write-Host 'Native ABI fixture checks passed (7 cases).'
