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
		cases := []string{"pass", "parser", "spore_c", "spore_cpp", "cpp-missing", "cpp-release"}
		if platform == "macos" {
			cases = append(cases, "dart-missing", "dart-test")
		}
		for _, scenario := range cases {
			t.Run(platform+"/"+scenario, func(t *testing.T) {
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
				for _, lib := range []string{"parser", "spore_c", "spore_cpp"} {
					if lib != "spore_cpp" || scenario != "cpp-missing" {
						writeFile(t, filepath.Join(dev, "spore-client-libs", lib, "source", "test.cpp"), "", 0644)
					}
				}
				writeFile(t, filepath.Join(dev, "spore-client-libs", "spore_dart", "pubspec.yaml"), "", 0644)
				if scenario != "dart-missing" {
					writeFile(t, filepath.Join(bin, "dart"), `#!/bin/bash
[[ "$PWD" == "$DEV/spore-client-libs/spore_dart" ]] || exit 1
echo "dart $*" >> "$TRACE"
if [[ "$1" == "test" && "$SCENARIO" == "dart-test" ]]; then exit 1; fi
`, 0755)
				}
				for _, path := range []string{"spore-os-releases", "spore-os/spored"} {
					if err := os.MkdirAll(filepath.Join(dev, path), 0755); err != nil {
						t.Fatal(err)
					}
				}
				writeFile(t, filepath.Join(bin, "make"), `#!/bin/bash
lib="$(basename "$2")"
echo "make $lib $3" >> "$TRACE"
if [[ "$3" == "check" && "$lib" == "$SCENARIO" ]]; then exit 1; fi
if [[ "$3" == "release" && "$lib" == "spore_cpp" && "$SCENARIO" == "cpp-release" ]]; then exit 1; fi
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
    if [[ "$1" == "-output" ]]; then
        case "$2" in
            */libspore_cpp.a)
                echo "lipo spore_cpp archive" >> "$TRACE"
                if [[ "$SCENARIO" == "cpp-release" ]]; then exit 1; fi
                ;;
            */libspore_cpp.dylib)
                echo "lipo spore_cpp dylib" >> "$TRACE"
                ;;
        esac
        touch "$2"
        exit
    fi
    shift
done
exit 1
`, 0755)
				writeFile(t, filepath.Join(bin, "go"), "#!/bin/bash\necho 'go test' >> \"$TRACE\"\nexit 1\n", 0755)
				cmd := exec.Command("bash", build)
				cmd.Env = append(os.Environ(),
					"DEV="+dev, "PATH="+bin+string(os.PathListSeparator)+"/usr/bin:/bin",
					"TRACE="+trace, "SCENARIO="+scenario, "REMOVE_DIST="+map[bool]string{true: "1", false: "0"}[platform == "macos"],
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
				if scenario != "parser" {
					want += "make spore_c check\n"
				}
				if scenario == "parser" || scenario == "spore_c" {
					if !strings.Contains(string(output), "checks failed") {
						t.Fatalf("missing dependency failure message:\n%s", output)
					}
				} else {
					if scenario != "cpp-missing" {
						want += "make spore_cpp check\n"
					}
					if platform == "macos" && scenario != "dart-missing" {
						want += "dart pub get\ndart analyze\ndart test\n"
					}
					want += "quick\n"
					if platform == "linux" {
						want += "make parser release\nmake spore_c release\n"
					}
					if scenario != "spore_cpp" && scenario != "cpp-missing" {
						if platform == "linux" {
							want += "make spore_cpp release\n"
						} else {
							want += "lipo spore_cpp archive\n"
							if scenario != "cpp-release" {
								want += "lipo spore_cpp dylib\n"
							}
						}
					}
					want += "go test\n"
					if !strings.Contains(string(output), "spored tests failed") {
						t.Fatalf("build did not reach dependent tests:\n%s", output)
					}
					warning := map[string]string{
						"cpp-missing":  "spore_cpp source not found",
						"spore_cpp":    "spore_cpp checks failed",
						"cpp-release":  "spore_cpp build failed",
						"dart-missing": "Dart SDK not on PATH",
						"dart-test":    "spore_dart checks failed",
					}[scenario]
					if warning != "" && !strings.Contains(string(output), warning) {
						t.Fatalf("missing optional dependency warning %q:\n%s", warning, output)
					}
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
