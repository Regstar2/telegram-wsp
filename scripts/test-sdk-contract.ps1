[CmdletBinding()]
param(
    [string]$TelegramPath = '.work/telegram'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$path = Join-Path $root (Join-Path $TelegramPath 'TMessagesProj/build.gradle')
if (-not (Test-Path $path)) {
    throw "Prepared Telegram Gradle file was not found: $path"
}

$original = Get-Content $path -Raw
$pattern = '(?m)^        (minSdkVersion|minSdk) (21|23)$'
$matches = [regex]::Matches($original, $pattern)
if ($matches.Count -ne 1) {
    throw "SDK fixture minSdk anchor count is $($matches.Count); expected 1."
}

$modified = [regex]::Replace($original, $pattern, '        $1 42')
try {
    Set-Content -Path $path -Value $modified -NoNewline

    $rejected = $false
    try {
        & (Join-Path $PSScriptRoot 'apply-integration.ps1') -TelegramPath $TelegramPath
    }
    catch {
        if ($_.Exception.Message -notmatch 'minSdk/targetSdk contract is unsupported') {
            throw "Unexpected rejection: $($_.Exception.Message)"
        }
        $rejected = $true
    }

    if (-not $rejected) {
        throw 'Unsupported API 42 integration was accepted.'
    }
}
finally {
    Set-Content -Path $path -Value $original -NoNewline
}

Write-Host 'Unsupported SDK contract rejected as expected.'
