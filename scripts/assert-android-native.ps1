[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Path,
    [Parameter(Mandatory = $true)]
    [ValidateSet('Core','CoreArm64','Prototype','Standalone')][string]$Kind
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$isCore = $Kind -in @('Core', 'CoreArm64')
$prefix = if ($isCore) { 'jni' } else { 'lib' }
$abis = @('arm64-v8a')
if ($Kind -in @('Core', 'Standalone')) { $abis += 'armeabi-v7a' }
$libraries = @('libtgwsproxy.so')
if (-not $isCore) { $libraries += 'libjnidispatch.so' }

$archive = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $Path).Path)
try {
    foreach ($abi in $abis) {
        # ELF32/EM_ARM or ELF64/EM_AARCH64, respectively.
        $expectedClass = if ($abi -eq 'armeabi-v7a') { 1 } else { 2 }
        $expectedMachine = if ($abi -eq 'armeabi-v7a') { 40 } else { 183 }

        foreach ($library in $libraries) {
            $entryPath = "$prefix/$abi/$library"
            $entries = @($archive.Entries | Where-Object { $_.FullName -ceq $entryPath })
            if ($entries.Count -ne 1) {
                throw "Expected exactly one $entryPath in $($Path); found $($entries.Count)."
            }

            $header = New-Object byte[] 20
            $stream = $entries[0].Open()
            try {
                $read = 0
                while ($read -lt $header.Length) {
                    $count = $stream.Read($header, $read, $header.Length - $read)
                    if ($count -eq 0) { break }
                    $read += $count
                }
            }
            finally { $stream.Dispose() }

            if ($read -ne $header.Length -or
                $header[0] -ne 0x7f -or $header[1] -ne 0x45 -or $header[2] -ne 0x4c -or $header[3] -ne 0x46 -or
                $header[4] -ne $expectedClass -or $header[5] -ne 1 -or $header[6] -ne 1 -or
                $header[16] -ne 3 -or $header[17] -ne 0 -or
                $header[18] -ne $expectedMachine -or $header[19] -ne 0) {
                throw "Unexpected ELF header for $entryPath in $Path."
            }
        }
    }
}
finally { $archive.Dispose() }
