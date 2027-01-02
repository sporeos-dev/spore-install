//go:build windows

// Copyright 2026 Matt Harrison
// SPDX-License-Identifier: Apache-2.0

package tests

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func TestWindowsReinstallWorkflow(t *testing.T) {
	powershell, err := exec.LookPath("powershell.exe")
	if err != nil {
		t.Fatal(err)
	}
	admin := exec.Command(powershell, "-NoProfile", "-Command", `$p = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()); if ($p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { exit 1 }`)
	if err := admin.Run(); err != nil {
		t.Skip("reinstall must be tested from a non-elevated session")
	}

	_, file, _, _ := runtime.Caller(0)
	source, err := os.ReadFile(filepath.Join(filepath.Dir(file), "..", "windows", "reinstall.ps1"))
	if err != nil {
		t.Fatal(err)
	}

	cases := []struct {
		name, trace, message string
		success              bool
	}{
		{"pass", "build\nunregister\nelevate\nuninstall\ninstall\nregister\n", "machine output: install", true},
		{"build", "build\n", "existing installation was not changed", false},
		{"missing", "build\n", "Build did not produce the required script", false},
		{"unregister", "build\nunregister\n", "machine installation was not changed", false},
		{"cancel", "build\nunregister\nelevate\n", "Could not start the elevated reinstall", false},
		{"uninstall", "build\nunregister\nelevate\nuninstall\n", "machine output: uninstall", false},
		{"install", "build\nunregister\nelevate\nuninstall\ninstall\n", "machine output: install", false},
		{"install-error", "build\nunregister\nelevate\nuninstall\ninstall\n", "simulated installer error", false},
		{"register", "build\nunregister\nelevate\nuninstall\ninstall\nregister\n", "User registration failed", false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			root := filepath.Join(t.TempDir(), "workspace ' with spaces")
			windows := filepath.Join(root, "windows")
			fixtures := filepath.Join(root, "fixtures")
			dist := filepath.Join(root, "dist")
			trace := filepath.Join(root, "trace.txt")
			for _, dir := range []string{windows, fixtures} {
				if err := os.MkdirAll(dir, 0755); err != nil {
					t.Fatal(err)
				}
			}
			write := func(path, contents string) {
				t.Helper()
				if err := os.WriteFile(path, []byte(contents), 0644); err != nil {
					t.Fatal(err)
				}
			}
			script := filepath.Join(windows, "reinstall.ps1")
			write(script, string(source))
			write(filepath.Join(windows, "build.ps1"), `
Add-Content -LiteralPath $env:TRACE_PATH -Value 'build'
if ($env:SCENARIO -eq 'build') { exit 7 }
New-Item -ItemType Directory -Force -Path $env:DIST_PATH | Out-Null
Copy-Item -Path (Join-Path $env:FIXTURES_PATH '*.ps1') -Destination $env:DIST_PATH
if ($env:SCENARIO -eq 'missing') { Remove-Item -LiteralPath (Join-Path $env:DIST_PATH 'register-user.ps1') }
`)
			for name, step := range map[string]string{
				"unregister-user.ps1":   "unregister",
				"uninstall-machine.ps1": "uninstall",
				"install-machine.ps1":   "install",
				"register-user.ps1":     "register",
			} {
				write(filepath.Join(fixtures, name), `
param([switch]$Force)
Add-Content -LiteralPath $env:TRACE_PATH -Value '`+step+`'
Write-Host 'machine output: `+step+`'
if ($env:SCENARIO -eq 'install-error' -and '`+step+`' -eq 'install') { Write-Error 'simulated installer error'; exit 9 }
if ($env:SCENARIO -eq '`+step+`') { exit 9 }
`)
			}
			harness := filepath.Join(root, "harness.ps1")
			write(harness, `
function global:Start-Process {
    param($FilePath, $Verb, [switch]$Wait, [switch]$PassThru, $ArgumentList)
    if ($Verb -ne 'RunAs') { throw 'Expected an elevation request' }
    Add-Content -LiteralPath $env:TRACE_PATH -Value 'elevate'
    if ($env:SCENARIO -eq 'cancel') { throw 'UAC cancelled' }
    Microsoft.PowerShell.Management\Start-Process -FilePath $FilePath -Wait -PassThru -ArgumentList $ArgumentList
}
& $env:REINSTALL_PATH
exit $LASTEXITCODE
`)
			cmd := exec.Command(powershell, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", harness)
			cmd.Env = append(os.Environ(),
				"SCENARIO="+tc.name, "TRACE_PATH="+trace,
				"FIXTURES_PATH="+fixtures, "DIST_PATH="+dist, "REINSTALL_PATH="+script,
				"TEMP="+root, "TMP="+root)
			output, err := cmd.CombinedOutput()
			if (err == nil) != tc.success {
				t.Fatalf("success = %t, want %t; error: %v\n%s", err == nil, tc.success, err, output)
			}
			got, err := os.ReadFile(trace)
			if err != nil {
				t.Fatal(err)
			}
			if normalized := strings.ReplaceAll(string(got), "\r\n", "\n"); normalized != tc.trace {
				t.Errorf("trace = %q, want %q\n%s", normalized, tc.trace, output)
			}
			if !strings.Contains(string(output), tc.message) {
				t.Errorf("output missing %q:\n%s", tc.message, output)
			}
			logs, err := filepath.Glob(filepath.Join(root, "spore-elevated-*.log"))
			if err != nil || len(logs) != 0 {
				t.Errorf("temporary logs not cleaned up: %v, %v", logs, err)
			}
		})
	}
}
