
<!-- PREAMBLE BEGIN -->
> For project overview, contributing guidelines, code of conduct, security policy,
> and licensing information, see the
> [sporeos-dev organization README](https://github.com/sporeos-dev/.github).

> [!WARNING]
> **Alpha Software: Use at Your Own Risk.**
> Spore OS is currently in an alpha state.
> It is under active development, breaking changes are expected frequently.
> Do not use in production environments.
<!-- PREAMBLE FIN -->

# spore-install

Build, packaging, and installation scripts for Spore OS.

This is the release repo — it produces the distributable artifacts as users install.

**Status:** Active development. No releases yet.

---

## Platforms

| Platform | Status |
| :--- | :--- |
| macOS (arm64 + amd64 universal) | In development |
| Linux | In development |
| Windows (amd64 + arm64) | In development |

On all platforms, the build requires the parser and C client library. It also
checks and builds `spore_cpp` when available; missing sources or failures warn
without stopping the rest of the build.

On macOS, the build also resolves dependencies, analyzes `spore_dart`, and
runs its tests with the Dart SDK on `PATH` (Dart 3.14.4 or newer within 3.x).
The tests build and exercise the native wrapper for the host architecture.
Missing Dart tooling or sources and Dart check failures warn without stopping
the build. The wrapper is not staged in the installer; Dart checks do not yet
run on Linux or Windows.

---

## Install (macOS)

No packaged release yet. To install from a local build:

```sh
cd macos
make release       # builds dist/ with all binaries
sudo ./install.sh  # installs to system paths, creates _spore user, registers launchd service
```

To uninstall:

```sh
sudo macos/uninstall.sh
```

For a development reinstall, set `DEV` to the directory containing the sibling
repositories and run `macos/reinstall.sh` as your regular user.

---

## Install (Linux)

No packaged release yet. To install from a local build:

> [!NOTE]
> The Linux installer requires a running systemd system manager. It supports
> systemd-based Ubuntu, Debian, Fedora, and openSUSE hosts; it does not support
> non-systemd distributions or containers without systemd.

```sh
# Setup build dependencies (Go, Python 3, make, and a C++ compiler are also required)
make setup

# Build the native host architecture into dist/amd64 or dist/arm64.
# Build releases separately on amd64 and arm64 Linux CI runners.
make release

# Install to system paths (detects host architecture automatically),
# creates spore system user, registers and starts spored systemd service
sudo dist/install.sh
```

To uninstall:

```sh
sudo dist/uninstall.sh
```

For a development reinstall that removes the current installation, rebuilds the
native client libraries, and installs the fresh `dist/` output:

```sh
linux/reinstall.sh
```

---

## Install (Windows)

No packaged release yet. To install from a local build:

```powershell
cd windows
.\build.ps1        # builds dist\ for the native architecture
```

If migrating from the earlier user-level layout, remove that user's legacy
state from a non-elevated PowerShell:

```powershell
.\dist\remove-legacy-install.ps1
```

Install machine-owned components from an elevated PowerShell:

```powershell
Start-Process powershell -Verb RunAs -ArgumentList '-ExecutionPolicy Bypass -File .\dist\install-machine.ps1'
```

Then register the current signed-in user from a non-elevated PowerShell:

```powershell
.\dist\register-user.ps1
```

To remove the current user's integrations:

```powershell
.\dist\unregister-user.ps1
```

To remove the machine service and binaries:

```powershell
Start-Process powershell -Verb RunAs -ArgumentList '-ExecutionPolicy Bypass -File .\dist\uninstall-machine.ps1'
```

For development, run this from a regular (non-elevated) PowerShell in
`windows`:

```powershell
.\reinstall.ps1
```

It builds first, then asks for administrator approval once to reinstall the
machine components, and finally registers the current user. Machine data is
preserved. If a step fails, fix the reported error and rerun the command.

> [!NOTE]
> `build.ps1` requires the `DEV` environment variable to be set, pointing to
> the directory that contains the `spore-os` and `spore-core-nodes` sibling repos.
> `install-machine.ps1` and `uninstall-machine.ps1` require elevation.
> `register-user.ps1`, `unregister-user.ps1`, and
> `remove-legacy-install.ps1` must run from the signed-in user's
> non-elevated session. The machine installer clears Windows download blocks
> from the distribution; see `dist\readme.md` for a bootstrap command if
> Windows blocks the installer itself. The machine installer runs SporeD as the
> low-privilege `LocalService` account. User registration creates Hyphae's
> per-user scheduled task. Restart terminal sessions after registration to
> refresh `PATH` and load PowerShell Tab hints for commands beginning with
> `spore`. Standard `cmd.exe` remains PATH-only.

---

## What gets installed

- `spored` — the hub daemon
  - macOS: runs as `_spore` via launchd
  - Windows: runs as `LocalService` via the Service Control Manager
- `spore`, `spore-shell`, `spore-log`, `spore-witness` — core nodes
- `store` — store node
- Platform-specific paths defined in [PATHS_UNIX.md](PATHS_UNIX.md) and [PATHS_WINDOWS.md](PATHS_WINDOWS.md)

---

## License

Apache-2.0 — see [LICENSE](LICENSE).
