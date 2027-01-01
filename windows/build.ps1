# Copyright 2026 Matt Harrison
# SPDX-License-Identifier: Apache-2.0

# build.ps1 — Spore OS Windows CI/CD build script
# Compiles native-architecture binaries and stages them in dist\.
# Does NOT require elevation.  Requires the DEV environment variable to be set.

param(
    [Parameter(Position=0)]
    [string]$Mode = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
function Step    ([string]$msg) { Write-Host ""; Write-Host ">> $msg" -ForegroundColor Cyan }
function Success ([string]$msg) { Write-Host "OK $msg" -ForegroundColor Green }
function Warn    ([string]$msg) { Write-Host "!! $msg" -ForegroundColor Yellow }
function Die     ([string]$msg) { Write-Host "ERROR: $msg" -ForegroundColor Red; exit 1 }

function Invoke-OptionalCppMake ([string]$Target) {
    # Handle native exit codes here even if PowerShell 7 treats them as errors.
    $PSNativeCommandUseErrorActionPreference = $false
    & make -C $SporeCppDir $Target | Out-Host
    return ($LASTEXITCODE -eq 0)
}

# ---------------------------------------------------------------------------
# Validate environment
# ---------------------------------------------------------------------------
if (-not $env:DEV) { Die "DEV environment variable is not set.  Aborting." }

$ScriptDir = $PSScriptRoot
$RepoRoot  = Split-Path -Parent $ScriptDir
$DistDir   = Join-Path $RepoRoot 'dist'
$PowerShellIntegration = Join-Path $env:DEV 'spore-core-nodes\spore\integrations\powershell.ps1'
if (-not (Test-Path -LiteralPath $PowerShellIntegration)) {
    Die "PowerShell integration not found: $PowerShellIntegration"
}

$Nodes = @('spore-shell', 'spore-witness', 'spore-log', 'spore')
$NativeArch = (& go env GOHOSTARCH).Trim()
if ($LASTEXITCODE -ne 0 -or $NativeArch -notin @('amd64', 'arm64')) {
    Die "Unsupported native Go architecture: $NativeArch"
}
$Archs = @($NativeArch)

# ---------------------------------------------------------------------------
# Prepare dist\ layout
# ---------------------------------------------------------------------------
Step "Preparing dist\ directory"
if (Test-Path $DistDir) { Remove-Item -Recurse -Force $DistDir }
foreach ($arch in $Archs) {
    New-Item -ItemType Directory -Force -Path "$DistDir\$arch\bin" | Out-Null
}
New-Item -ItemType Directory -Force -Path "$DistDir\nodes" | Out-Null
New-Item -ItemType Directory -Force -Path "$DistDir\integrations" | Out-Null
Success "dist\ created at $DistDir"

# ---------------------------------------------------------------------------
# Helper: build native Windows binaries with the C/C++ runtime linked in.
# Must be called from within the Go project directory.
# Usage: Build-WindowsBinaries <output-base-name> [linker-flags]
# ---------------------------------------------------------------------------
function Build-WindowsBinaries ([string]$BaseName, [string]$LinkerFlags = '') {
    $savedGoos   = $env:GOOS
    $savedGoarch = $env:GOARCH
    $savedCgoEnabled = $env:CGO_ENABLED

    foreach ($arch in $Archs) {
        Write-Host "    Building $arch..."
        $env:GOOS   = 'windows'
        $env:GOARCH = $arch
        $env:CGO_ENABLED = '1'
        $allLinkerFlags = "$LinkerFlags -extldflags=-static".Trim()
        & go build -ldflags $allLinkerFlags -o "${BaseName}_${arch}.exe" .
        if ($LASTEXITCODE -ne 0) {
            $env:GOOS   = $savedGoos
            $env:GOARCH = $savedGoarch
            $env:CGO_ENABLED = $savedCgoEnabled
            Die "Build failed for $BaseName ($arch)"
        }
    }

    $env:GOOS   = $savedGoos
    $env:GOARCH = $savedGoarch
    $env:CGO_ENABLED = $savedCgoEnabled
}

# ---------------------------------------------------------------------------
# 0. Build and test dependencies before checking dependent projects
# ---------------------------------------------------------------------------
$ClientLibsDir = Join-Path $env:DEV 'spore-client-libs'
$ParserDir = Join-Path $ClientLibsDir 'parser'
$SporeCDir = Join-Path $ClientLibsDir 'spore_c'
$SporeCppDir = Join-Path $ClientLibsDir 'spore_cpp'
if (-not (Test-Path -LiteralPath $ParserDir -PathType Container)) { Die "Parser source not found: $ParserDir" }
if (-not (Test-Path -LiteralPath $SporeCDir -PathType Container)) { Die "spore_c source not found: $SporeCDir" }

Step "Building and testing spore client libraries"
& make -C $ParserDir check
if ($LASTEXITCODE -ne 0) { Die "Parser checks failed - aborting build" }
& make -C $SporeCDir check
if ($LASTEXITCODE -ne 0) { Die "spore_c checks failed - aborting build" }

$BuildSporeCpp = $false
if (-not (Test-Path -LiteralPath $SporeCppDir -PathType Container)) {
    Warn "spore_cpp source not found - skipping C++ client"
} elseif (Invoke-OptionalCppMake 'check') {
    $BuildSporeCpp = $true
} else {
    Warn "spore_cpp checks failed - skipping C++ client release build"
}

Step "Running centralized quick checks"

$ReleasesDir = Join-Path $env:DEV 'spore-os-releases'
if (-not (Test-Path $ReleasesDir)) { Die "spore-os-releases not found at $ReleasesDir" }

& python "$ReleasesDir\automation\spore-quick\main.py"
if ($LASTEXITCODE -ne 0) {
    Warn 'Quick checks failed - continuing build'
}

Step "Building native spore client libraries"
& make -C $ParserDir release
if ($LASTEXITCODE -ne 0) { Die "Parser build failed - aborting build" }
& make -C $SporeCDir release
if ($LASTEXITCODE -ne 0) { Die "spore_c build failed - aborting build" }
Success "Native parser and spore_c libraries built"
if ($BuildSporeCpp) {
    if (Invoke-OptionalCppMake 'release') {
        Success "Native spore_cpp libraries built"
    } else {
        Warn "spore_cpp build failed - continuing build"
    }
}

# ---------------------------------------------------------------------------
# 1. Build spored daemon
# ---------------------------------------------------------------------------
Step "Building spored daemon"

$SporedDir = Join-Path $env:DEV 'spore-os\spored'
if (-not (Test-Path $SporedDir)) { Die "spored source not found at $SporedDir" }

Push-Location $SporedDir
try {
    Write-Host "  Running tests..."
    & go test ./... -count=1
    if ($LASTEXITCODE -ne 0) { Die "spored tests failed - aborting build" }

    Build-WindowsBinaries 'spored'

    foreach ($arch in $Archs) {
        Move-Item "spored_${arch}.exe" "$DistDir\$arch\spored.exe" -Force
    }
    Copy-Item 'spored.manifest.spore.yaml' "$DistDir\spored.manifest.spore.yaml"
} finally {
    Pop-Location
}
Success "spored -> dist\$NativeArch\spored.exe"

# ---------------------------------------------------------------------------
# 2. Build CLI nodes
# ---------------------------------------------------------------------------
Step "Building CLI nodes"

foreach ($node in $Nodes) {
    Write-Host "  > $node"
    $NodeDir = Join-Path $env:DEV "spore-core-nodes\$node"
    if (-not (Test-Path $NodeDir)) { Die "Node source not found at $NodeDir" }

    Push-Location $NodeDir
    try {
        & go test ./... -count=1
        if ($LASTEXITCODE -ne 0) { Die "$node tests failed - aborting build" }

        Build-WindowsBinaries $node

        foreach ($arch in $Archs) {
            Move-Item "${node}_${arch}.exe" "$DistDir\$arch\bin\${node}.exe" -Force
        }
        Copy-Item "${node}.manifest.spore.yaml" "$DistDir\nodes\${node}.manifest.spore.yaml"
    } finally {
        Pop-Location
    }
}
Success "nodes -> dist\$NativeArch\bin\"

# ---------------------------------------------------------------------------
# 2b. Build spore-dialog node
# ---------------------------------------------------------------------------
Step "Building spore-dialog node"

$DialogDir = Join-Path $env:DEV 'spore-dialog\spore-dialog'
if (-not (Test-Path $DialogDir)) { Die "spore-dialog source not found at $DialogDir" }

Push-Location $DialogDir
try {
    Write-Host "  Running tests..."
    & go test ./... -count=1
    if ($LASTEXITCODE -ne 0) { Die "spore-dialog tests failed - aborting build" }

    Build-WindowsBinaries 'spore-dialog' '-H=windowsgui'

    foreach ($arch in $Archs) {
        Move-Item "spore-dialog_${arch}.exe" "$DistDir\$arch\bin\spore-dialog.exe" -Force
    }
    Copy-Item 'spore-dialog.manifest.spore.yaml' "$DistDir\nodes\spore-dialog.manifest.spore.yaml"
} finally {
    Pop-Location
}
Success "spore-dialog -> dist\$NativeArch\bin\spore-dialog.exe"

# ---------------------------------------------------------------------------
# 2c. Build hyphae user agent
# ---------------------------------------------------------------------------
Step "Building hyphae user agent"

$HyphaeDir = Join-Path $env:DEV 'spore-hyphae\hyphae'
if (-not (Test-Path $HyphaeDir)) { Die "hyphae source not found at $HyphaeDir" }

Push-Location $HyphaeDir
try {
    Write-Host "  Running tests..."
    & go test ./... -count=1
    if ($LASTEXITCODE -ne 0) { Die "hyphae tests failed - aborting build" }

    Build-WindowsBinaries 'hyphae' '-H=windowsgui'

    foreach ($arch in $Archs) {
        Move-Item "hyphae_${arch}.exe" "$DistDir\$arch\bin\hyphae.exe" -Force
    }
    Copy-Item 'hyphae.manifest.spore.yaml' "$DistDir\nodes\hyphae.manifest.spore.yaml"
} finally {
    Pop-Location
}
Success "hyphae -> dist\$NativeArch\bin\hyphae.exe"

# ---------------------------------------------------------------------------
# 2d. Build store node
# ---------------------------------------------------------------------------
Step "Building store node"

$StoreNodeDir = Join-Path $env:DEV 'spore-store\store'
if (-not (Test-Path $StoreNodeDir)) { Die "store source not found at $StoreNodeDir" }

Push-Location $StoreNodeDir
try {
    Write-Host "  Running tests..."
    & go test ./... -count=1
    if ($LASTEXITCODE -ne 0) { Die "store tests failed - aborting build" }

    Build-WindowsBinaries 'store'

    foreach ($arch in $Archs) {
        Move-Item "store_${arch}.exe" "$DistDir\$arch\bin\store.exe" -Force
    }
    Copy-Item 'store.manifest.spore.yaml' "$DistDir\nodes\store.manifest.spore.yaml"
} finally {
    Pop-Location
}
Success "store -> dist\$NativeArch\bin\store.exe"

# ---------------------------------------------------------------------------
# 3. Stage installer scripts
# ---------------------------------------------------------------------------
Step "Staging installer scripts"
Copy-Item "$ScriptDir\install-machine.ps1" "$DistDir\install-machine.ps1"
Copy-Item "$ScriptDir\register-user.ps1" "$DistDir\register-user.ps1"
Copy-Item "$ScriptDir\unregister-user.ps1" "$DistDir\unregister-user.ps1"
Copy-Item "$ScriptDir\uninstall-machine.ps1" "$DistDir\uninstall-machine.ps1"
Copy-Item "$ScriptDir\remove-legacy-install.ps1" "$DistDir\remove-legacy-install.ps1"
Copy-Item "$ScriptDir\readme.md" "$DistDir\readme.md"
Copy-Item $PowerShellIntegration "$DistDir\integrations\powershell.ps1"
Success "Windows scripts -> dist\"

# ---------------------------------------------------------------------------
# 4. Write SHA-256 checksums for all binaries
# ---------------------------------------------------------------------------
Step "Computing SHA-256 checksums"
$checksumFile = Join-Path $DistDir 'checksums.sha256'
$lines = [System.Collections.Generic.List[string]]::new()

foreach ($arch in $Archs) {
    $hash = Get-FileHash "$DistDir\$arch\spored.exe" -Algorithm SHA256
    $lines.Add("$($hash.Hash.ToLower())  $arch/spored.exe")

    Get-ChildItem "$DistDir\$arch\bin\*.exe" | Sort-Object Name | ForEach-Object {
        $h   = Get-FileHash $_.FullName -Algorithm SHA256
        $rel = $_.FullName.Substring($DistDir.Length + 1).Replace('\', '/')
        $lines.Add("$($h.Hash.ToLower())  $rel")
    }
}

$sporeMani = Get-FileHash "$DistDir\spored.manifest.spore.yaml" -Algorithm SHA256
$lines.Add("$($sporeMani.Hash.ToLower())  spored.manifest.spore.yaml")

Get-ChildItem "$DistDir\nodes\*.manifest.spore.yaml" | Sort-Object Name | ForEach-Object {
    $h   = Get-FileHash $_.FullName -Algorithm SHA256
    $rel = $_.FullName.Substring($DistDir.Length + 1).Replace('\', '/')
    $lines.Add("$($h.Hash.ToLower())  $rel")
}

$lines | Set-Content $checksumFile -Encoding UTF8
Success "checksums.sha256 written"

# ---------------------------------------------------------------------------
# 5. Package release archive (if requested)
# ---------------------------------------------------------------------------
if ($Mode -eq "release") {
    Step "Packaging release archive"
    $archivePath = Join-Path $RepoRoot "spore-os-install-windows.zip"
    if (Test-Path $archivePath) { Remove-Item -Force $archivePath }
    Compress-Archive -Path "$DistDir" -DestinationPath "$archivePath" -Force
    Success "Release archive created: spore-os-install-windows.zip"
}

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
Write-Host ""
Write-Host ("=" * 60) -ForegroundColor Green
Write-Host "  Build complete!  dist\ contents:" -ForegroundColor Green
Write-Host ("=" * 60) -ForegroundColor Green
Get-ChildItem -Recurse -File $DistDir | Sort-Object FullName | ForEach-Object {
    $rel = $_.FullName.Substring($DistDir.Length + 1)
    Write-Host "  $rel" -ForegroundColor Green
}
Write-Host ""
