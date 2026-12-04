[CmdletBinding()]
param(
    [string]$Destination = '.work/telegram',
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$configPath = Join-Path $root 'config/upstream.json'
if (-not (Test-Path $configPath)) {
    throw "Upstream config was not found: $configPath"
}

$config = Get-Content $configPath -Raw | ConvertFrom-Json
$repository = [string]$config.repository
$commit = [string]$config.pinnedCommit

if ([string]::IsNullOrWhiteSpace($repository)) {
    throw 'config/upstream.json: repository is empty.'
}

if ($commit -notmatch '^[0-9a-f]{40}$') {
    throw "config/upstream.json: invalid pinnedCommit '$commit'."
}

if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    throw 'Git was not found in PATH.'
}

$destinationPath = [System.IO.Path]::GetFullPath((Join-Path $root $Destination))
$gitDir = Join-Path $destinationPath '.git'
$existingRepo = Test-Path $gitDir

if (-not (Test-Path $destinationPath)) {
    New-Item -ItemType Directory -Path $destinationPath -Force | Out-Null
    & git -C $destinationPath init
    if ($LASTEXITCODE -ne 0) { throw 'git init failed.' }

    & git -C $destinationPath remote add origin $repository
    if ($LASTEXITCODE -ne 0) { throw 'git remote add origin failed.' }
} elseif (-not (Test-Path $gitDir)) {
    throw "Destination exists but is not a Git repository: $destinationPath"
} else {
    $status = (& git -C $destinationPath status --porcelain)
    if ($LASTEXITCODE -ne 0) { throw 'git status failed.' }

    if ($status -and -not $Force) {
        throw "Upstream worktree has local changes. Re-run with -Force only if those changes may be discarded: $destinationPath"
    }

    $origin = (& git -C $destinationPath remote get-url origin 2>$null)
    if ($LASTEXITCODE -ne 0) {
        & git -C $destinationPath remote add origin $repository
        if ($LASTEXITCODE -ne 0) { throw 'git remote add origin failed.' }
    } elseif ($origin.Trim() -ne $repository) {
        throw "Unexpected origin '$origin'. Expected '$repository'."
    }
}

if ($Force -and $existingRepo) {
    & git -C $destinationPath reset --hard
    if ($LASTEXITCODE -ne 0) { throw 'git reset --hard failed.' }
    & git -C $destinationPath clean -fd
    if ($LASTEXITCODE -ne 0) { throw 'git clean failed.' }
}

Write-Host "Fetching Telegram commit $commit..."
& git -C $destinationPath fetch --depth 1 origin $commit
if ($LASTEXITCODE -ne 0) { throw "Failed to fetch Telegram commit $commit." }

& git -C $destinationPath checkout --detach FETCH_HEAD
if ($LASTEXITCODE -ne 0) { throw 'Failed to checkout fetched Telegram commit.' }

$submoduleConfigLines = @(
    & git -C $destinationPath config -f .gitmodules --get-regexp '^submodule\..*\.path$'
)
if ($LASTEXITCODE -ne 0) {
    throw 'Failed to enumerate Telegram submodules from .gitmodules.'
}

$submodulePaths = @(
    $submoduleConfigLines |
        ForEach-Object {
            $parts = @($_ -split '\s+', 2)
            if ($parts.Count -ne 2 -or [string]::IsNullOrWhiteSpace($parts[1])) {
                throw "Unexpected Telegram submodule path metadata: $_"
            }
            $parts[1].Trim()
        }
)

if ($submodulePaths.Count -eq 0) {
    throw 'Pinned Telegram checkout declares no submodules.'
}

# Resolve the jlatexmath gitlink from the pinned upstream, not a version-specific path.
$supportedJlatexmathPaths = @('TMessagesProj/lib/jlatexmath', 'TMessagesProj_Modules/jlatexmath')
$jlatexmathPaths = @($submodulePaths | Where-Object { $_ -in $supportedJlatexmathPaths })
if ($jlatexmathPaths.Count -ne 1) {
    throw "Expected exactly one supported Telegram jlatexmath submodule; found $($jlatexmathPaths.Count)."
}

$jlatexmathBuildInput = "$($jlatexmathPaths[0])/jlatexmath/build.gradle"

foreach ($submodule in $submodulePaths) {
    Write-Host "Initializing Telegram submodule: $submodule"

    # Telegram's media submodule contains test-data paths that exceed the legacy
    # Windows MAX_PATH limit. Pass core.longpaths to the submodule command so
    # the setting is inherited by its clone/checkout subprocesses without
    # changing the developer's global Git configuration.
    & git -C $destinationPath -c core.longpaths=true submodule update --init --depth 1 -- $submodule
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to initialize Telegram submodule: $submodule"
    }
}

# widget-sandbox includes QuickJS as a nested submodule required by twidget.cmake.
$widgetSandbox = Join-Path $destinationPath 'TMessagesProj/jni/twidget/widget-sandbox'
if (Test-Path (Join-Path $widgetSandbox '.gitmodules')) {
    & git -C $widgetSandbox -c core.longpaths=true submodule update --init --depth 1 -- packages/ios/Sources/CQuickJS/quickjs
    if ($LASTEXITCODE -ne 0) {
        throw 'Failed to initialize widget-sandbox QuickJS submodule.'
    }

    $quickJsSource = Join-Path $widgetSandbox 'packages/ios/Sources/CQuickJS/quickjs/quickjs.c'
    if (-not (Test-Path $quickJsSource)) {
        throw "Telegram submodule build input is missing: $quickJsSource"
    }
}

$requiredBuildInputs = @(
    $jlatexmathBuildInput,
    'TMessagesProj/jni/third_party/libyuv/CMakeLists.txt',
    'TMessagesProj/jni/third_party/dav1d/include/dav1d/dav1d.h',
    'TMessagesProj/jni/third_party/openh264/codec/api/wels/codec_api.h',
    'TMessagesProj/jni/third_party/xiph/ogg/src/bitwise.c',
    'TMessagesProj/jni/third_party/xiph/opus/include/opus.h',
    'TMessagesProj/jni/third_party/xiph/opusfile/src/opusfile.c',
    'TMessagesProj/jni/tlottie/include/tlottie.h'
)
foreach ($relativePath in $requiredBuildInputs) {
    $requiredPath = Join-Path $destinationPath $relativePath
    if (-not (Test-Path $requiredPath)) {
        throw "Telegram submodule build input is missing: $requiredPath"
    }
}

$actual = (& git -C $destinationPath rev-parse HEAD).Trim()
if ($actual -ne $commit) {
    throw "Unexpected HEAD '$actual'. Expected '$commit'."
}

Write-Host "Telegram upstream ready: $destinationPath"
Write-Host "HEAD: $actual"
