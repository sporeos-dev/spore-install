# Copyright 2026 Matt Harrison
# SPDX-License-Identifier: Apache-2.0

# reinstall.ps1 -- Spore OS Windows development reinstall helper.
# Builds first, then reinstalls the machine and current-user components.

[Diagnostics.CodeAnalysis.SuppressMessageAttribute(
    'PSAvoidUsingWriteHost',
    '',
    Justification = 'Interactive installer status must remain visible with color.'
)]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Step ([string]$Message) { Write-Host ""; Write-Host ">> $Message" -ForegroundColor Cyan }
function Success ([string]$Message) { Write-Host "OK $Message" -ForegroundColor Green }
function Die ([string]$Message) { Write-Host "ERROR: $Message" -ForegroundColor Red; exit 1 }

function Test-IsAdministrator {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-ElevatedReinstall ([string]$UninstallScript, [string]$InstallScript) {
    $outputPath = Join-Path $env:TEMP "spore-elevated-$([guid]::NewGuid()).log"
    $exe = $PowerShellExe.Replace("'", "''")
    $uninstall = $UninstallScript.Replace("'", "''")
    $install = $InstallScript.Replace("'", "''")
    $output = $outputPath.Replace("'", "''")
    $command = @"
& '$exe' -NoProfile -ExecutionPolicy Bypass -File '$uninstall' -Force *> '$output'
if (`$LASTEXITCODE -ne 0) { exit `$LASTEXITCODE }
& '$exe' -NoProfile -ExecutionPolicy Bypass -File '$install' *>> '$output'
exit `$LASTEXITCODE
"@
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    try {
        try {
            $process = Start-Process -FilePath $PowerShellExe -Verb RunAs -Wait -PassThru `
                -ArgumentList "-NoProfile -ExecutionPolicy Bypass -EncodedCommand $encoded"
        } catch {
            Die "Could not start the elevated reinstall: $($_.Exception.Message). Rerun reinstall.ps1 to complete user registration."
        }
        if (Test-Path -LiteralPath $outputPath) {
            Get-Content -LiteralPath $outputPath | ForEach-Object { Write-Host $_ }
        }
        if ($process.ExitCode -ne 0) {
            Die "Machine reinstall failed (exit code $($process.ExitCode)). Fix the error above and rerun reinstall.ps1."
        }
    } finally {
        if (Test-Path -LiteralPath $outputPath) {
            Remove-Item -LiteralPath $outputPath -Force
        }
    }
}

if (Test-IsAdministrator) {
    Die 'reinstall.ps1 must be run from a non-elevated PowerShell session.'
}

$ScriptDir = $PSScriptRoot
$RepoRoot = Split-Path -Parent $ScriptDir
$DistDir = Join-Path $RepoRoot 'dist'
$PowerShellExe = (Get-Command powershell.exe -CommandType Application).Source
$UninstallScript = Join-Path $DistDir 'uninstall-machine.ps1'
$BuildScript = Join-Path $ScriptDir 'build.ps1'
$InstallScript = Join-Path $DistDir 'install-machine.ps1'
$RegisterUserScript = Join-Path $DistDir 'register-user.ps1'
$UnregisterUserScript = Join-Path $DistDir 'unregister-user.ps1'

if (-not (Test-Path -LiteralPath $BuildScript)) {
    Die "Required script is missing: $BuildScript"
}

Step 'Building a fresh distribution'
& $PowerShellExe -NoProfile -ExecutionPolicy Bypass -File $BuildScript
if ($LASTEXITCODE -ne 0) {
    Die "Build failed (exit code $LASTEXITCODE); the existing installation was not changed."
}

foreach ($required in @($UninstallScript, $InstallScript, $UnregisterUserScript, $RegisterUserScript)) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
        Die "Build did not produce the required script: $required"
    }
}

Step 'Stopping the current user and removing their registration'
& $PowerShellExe -NoProfile -ExecutionPolicy Bypass -File $UnregisterUserScript
if ($LASTEXITCODE -ne 0) {
    Die "User unregistration failed (exit code $LASTEXITCODE); machine installation was not changed."
}

Step 'Reinstalling machine components (approve the Windows administrator prompt)'
Write-Host 'Waiting for the machine reinstall; its output will appear here when it finishes.'
Invoke-ElevatedReinstall $UninstallScript $InstallScript

Step 'Registering the current user'
& $PowerShellExe -NoProfile -ExecutionPolicy Bypass -File $RegisterUserScript
if ($LASTEXITCODE -ne 0) {
    Die "User registration failed (exit code $LASTEXITCODE). Fix the error above and rerun reinstall.ps1."
}

Write-Host ""
Write-Host 'Spore OS reinstall complete.' -ForegroundColor Green
