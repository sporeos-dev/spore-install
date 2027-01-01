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

func writeFile(t *testing.T, path, content string, mode os.FileMode) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), mode); err != nil {
		t.Fatal(err)
	}
}

func TestNativeLibrariesAreCheckedBeforeDependentProjects(t *testing.T) {
	_, file, _, _ := runtime.Caller(0)
	root := filepath.Dir(filepath.Dir(file))

	for _, platform := range []string{"macos", "linux"} {
		for _, fail := range []string{"", "parser", "spore_c"} {
			t.Run(platform+"/"+fail, func(t *testing.T) {
				dir := t.TempDir()
				dev := filepath.Join(dir, "dev")
				repo := filepath.Join(dir, "spore-install")
				bin := filepath.Join(dir, "bin")
				trace := filepath.Join(dir, "trace")
				script, err := os.ReadFile(filepath.Join(root, platform, "build.sh"))
				if err != nil {
					t.Fatal(err)
				}
				build := filepath.Join(repo, platform, "build.sh")
				writeFile(t, build, string(script), 0755)
				for _, lib := range []string{"parser", "spore_c"} {
					writeFile(t, filepath.Join(dev, "spore-client-libs", lib, "source", "test.cpp"), "", 0644)
				}
				for _, path := range []string{"spore-os-releases", "spore-os/spored"} {
					if err := os.MkdirAll(filepath.Join(dev, path), 0755); err != nil {
						t.Fatal(err)
					}
				}
				writeFile(t, filepath.Join(bin, "make"), `#!/bin/bash
lib="$(basename "$2")"
echo "make $lib $3" >> "$TRACE"
if [[ "$3" == "check" && "$lib" == "$FAIL_CHECK" ]]; then exit 1; fi
mkdir -p "$DEV/spore-client-libs/dist"
`, 0755)
				writeFile(t, filepath.Join(bin, "python3"), `#!/bin/bash
echo quick >> "$TRACE"
if [[ "$REMOVE_DIST" == 1 ]]; then rmdir "$DEV/spore-client-libs/dist"; fi
`, 0755)
				writeFile(t, filepath.Join(bin, "clang++"), `#!/bin/bash
while [[ $# -gt 0 ]]; do
    if [[ "$1" == "-o" ]]; then touch "$2"; exit; fi
    shift
done
exit 1
`, 0755)
				writeFile(t, filepath.Join(bin, "ar"), "#!/bin/bash\ntouch \"$2\"\n", 0755)
				writeFile(t, filepath.Join(bin, "lipo"), `#!/bin/bash
while [[ $# -gt 0 ]]; do
    if [[ "$1" == "-output" ]]; then touch "$2"; exit; fi
    shift
done
exit 1
`, 0755)
				writeFile(t, filepath.Join(bin, "go"), "#!/bin/bash\necho 'go test' >> \"$TRACE\"\nexit 1\n", 0755)
				cmd := exec.Command("bash", build)
				cmd.Env = append(os.Environ(),
					"DEV="+dev, "PATH="+bin+string(os.PathListSeparator)+os.Getenv("PATH"),
					"TRACE="+trace, "FAIL_CHECK="+fail, "REMOVE_DIST="+map[bool]string{true: "1", false: "0"}[platform == "macos"],
				)
				output, err := cmd.CombinedOutput()
				if err == nil {
					t.Fatalf("build unexpectedly succeeded:\n%s", output)
				}
				log, err := os.ReadFile(trace)
				if err != nil {
					t.Fatal(err)
				}
				want := "make parser check\n"
				if fail != "parser" {
					want += "make spore_c check\n"
				}
				if fail == "" {
					want += "quick\n"
					if platform == "linux" {
						want += "make parser release\nmake spore_c release\n"
					}
					want += "go test\n"
					if !strings.Contains(string(output), "spored tests failed") {
						t.Fatalf("build did not reach dependent tests:\n%s", output)
					}
				} else if !strings.Contains(string(output), "checks failed") {
					t.Fatalf("missing dependency failure message:\n%s", output)
				}
				if string(log) != want {
					t.Fatalf("commands:\n%s\nwant:\n%s\noutput:\n%s", log, want, output)
				}
			})
		}
	}
}

func TestMacOSReinstallCleansLibrariesFromDEV(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("reinstall intentionally refuses to run as root")
	}
	_, file, _, _ := runtime.Caller(0)
	root := filepath.Dir(filepath.Dir(file))
	dir := t.TempDir()
	repo := filepath.Join(dir, "workspace", "spore-install")
	dev := filepath.Join(dir, "other-dev")
	bin := filepath.Join(dir, "bin")
	script, err := os.ReadFile(filepath.Join(root, "macos", "reinstall.sh"))
	if err != nil {
		t.Fatal(err)
	}
	reinstall := filepath.Join(repo, "macos", "reinstall.sh")
	writeFile(t, reinstall, string(script), 0755)
	writeFile(t, filepath.Join(repo, "macos", "uninstall.sh"), "", 0755)
	writeFile(t, filepath.Join(repo, "macos", "build.sh"), `#!/bin/bash
[[ ! -e "$DEV/spore-client-libs/dist" && -e "$SIBLING_DIST" ]]
`, 0755)
	writeFile(t, filepath.Join(bin, "sudo"), "#!/bin/bash\nexit 0\n", 0755)
	devDist := filepath.Join(dev, "spore-client-libs", "dist")
	siblingDist := filepath.Join(dir, "workspace", "spore-client-libs", "dist")
	for _, path := range []string{devDist, siblingDist} {
		writeFile(t, filepath.Join(path, "artifact"), "", 0644)
	}
	cmd := exec.Command("bash", reinstall)
	cmd.Env = append(os.Environ(), "DEV="+dev, "SIBLING_DIST="+siblingDist,
		"PATH="+bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	if output, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("reinstall failed: %v\n%s", err, output)
	}
	if _, err := os.Stat(siblingDist); err != nil {
		t.Fatalf("sibling dist was removed: %v", err)
	}
}
