#!/usr/bin/env bash
# Copyright 2026 Matt Harrison
# SPDX-License-Identifier: Apache-2.0

# build.sh — Spore OS Linux CI/CD build script
# Compiles all binaries for the native Linux architecture and stages them in dist/.
# Does NOT require sudo. Requires the DEV environment variable to be set.

set -euo pipefail

# ---------------------------------------------------------------------------
# Color helpers
# ---------------------------------------------------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

step()    { echo -e "\n${CYAN}${BOLD}▶ $*${NC}"; }
success() { echo -e "${GREEN}✓ $*${NC}"; }
warn()    { echo -e "${YELLOW}⚠ $*${NC}"; }
die()     { echo -e "${RED}✗ $*${NC}" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Validate environment
# ---------------------------------------------------------------------------
[[ -n "${DEV:-}" ]] || die "DEV environment variable is not set. Aborting."

# ---------------------------------------------------------------------------
# Parse arguments
# ---------------------------------------------------------------------------
RELEASE_MODE=false
for arg in "$@"; do
    if [[ "$arg" == "release" ]]; then
        RELEASE_MODE=true
    fi
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$REPO_ROOT/dist"

NODES=(spore-shell spore-witness spore-log spore)

case "$(uname -m)" in
    x86_64)        ARCHS=(amd64) ;;
    aarch64|arm64) ARCHS=(arm64) ;;
    *)             die "Unsupported Linux architecture: $(uname -m)" ;;
esac

# ---------------------------------------------------------------------------
# Prepare dist/ layout
# ---------------------------------------------------------------------------
step "Preparing dist/ directory"
rm -rf "$DIST_DIR"
for arch in "${ARCHS[@]}"; do
    mkdir -p "$DIST_DIR/$arch/bin"
done
mkdir -p "$DIST_DIR/nodes"
success "dist/ created at $DIST_DIR"

# ---------------------------------------------------------------------------
# Helper: build a Linux binary for the current architecture.
# spored links the native C++ parser library, so a release must be built on a
# matching amd64 or arm64 Linux host. CI produces one architecture per runner.
# Must be called from within the Go project directory.
# Usage: build_linux <output-base-name>
# ---------------------------------------------------------------------------
build_linux() {
    local base_name="$1"
    for arch in "${ARCHS[@]}"; do
        echo "    Building $arch..."
        CGO_ENABLED=1 GOOS=linux GOARCH="$arch" go build -o "${base_name}_${arch}" .
    done
}

# ---------------------------------------------------------------------------
# 0. Build and test dependencies before checking dependent projects
# ---------------------------------------------------------------------------
CLIENT_LIBS_DIR="$DEV/spore-client-libs"
[[ -d "$CLIENT_LIBS_DIR/parser" ]] || die "spore-client-libs parser not found at $CLIENT_LIBS_DIR/parser"
[[ -d "$CLIENT_LIBS_DIR/spore_c" ]] || die "spore-client-libs C interface not found at $CLIENT_LIBS_DIR/spore_c"

step "Building and testing spore client libraries"
make -C "$CLIENT_LIBS_DIR/parser" check || die "Parser checks failed — aborting build"
make -C "$CLIENT_LIBS_DIR/spore_c" check || die "spore_c checks failed — aborting build"

BUILD_SPORE_CPP=false
if [[ ! -d "$CLIENT_LIBS_DIR/spore_cpp" ]]; then
    warn "spore_cpp source not found — skipping C++ client"
elif make -C "$CLIENT_LIBS_DIR/spore_cpp" check; then
    BUILD_SPORE_CPP=true
else
    warn "spore_cpp checks failed — skipping C++ client release build"
fi

step "Running centralized quick checks"

RELEASES_DIR="$DEV/spore-os-releases"
[[ -d "$RELEASES_DIR" ]] || die "spore-os-releases not found at $RELEASES_DIR"

if ! python3 "$RELEASES_DIR/automation/spore-quick/main.py"; then
    warn "Quick checks failed — continuing build"
fi

step "Building native spore client libraries"
make -C "$CLIENT_LIBS_DIR/parser" release
make -C "$CLIENT_LIBS_DIR/spore_c" release
success "Native parser and spore_c libraries built"
if [[ "$BUILD_SPORE_CPP" == true ]]; then
    if make -C "$CLIENT_LIBS_DIR/spore_cpp" release; then
        success "Native spore_cpp libraries built"
    else
        warn "spore_cpp build failed — continuing build"
    fi
fi

# ---------------------------------------------------------------------------
# 1. Build spored daemon
# ---------------------------------------------------------------------------
step "Building spored daemon"

SPORED_DIR="$DEV/spore-os/spored"
[[ -d "$SPORED_DIR" ]] || die "spored source not found at $SPORED_DIR"

(
    cd "$SPORED_DIR"
    echo "  Running tests..."
    go test ./... -count=1 || die "spored tests failed — aborting build"
    build_linux spored
    for arch in "${ARCHS[@]}"; do
        mv "spored_${arch}" "$DIST_DIR/$arch/spored"
    done
    cp spored.manifest.spore.yaml    "$DIST_DIR/spored.manifest.spore.yaml"
)
success "spored → dist/${ARCHS[0]}/spored"

# ---------------------------------------------------------------------------
# 2. Build CLI nodes
# ---------------------------------------------------------------------------
step "Building CLI nodes"

for node in "${NODES[@]}"; do
    echo "  ▸ $node"
    NODE_DIR="$DEV/spore-core-nodes/$node"
    [[ -d "$NODE_DIR" ]] || die "Node source not found at $NODE_DIR"

    (
        cd "$NODE_DIR"
        go test ./... -count=1 || die "$node tests failed — aborting build"
        build_linux "$node"
        for arch in "${ARCHS[@]}"; do
            mv "${node}_${arch}" "$DIST_DIR/$arch/bin/$node"
        done
        cp "${node}.manifest.spore.yaml"    "$DIST_DIR/nodes/${node}.manifest.spore.yaml"
    )
    success "$node → dist/${ARCHS[0]}/bin/$node"
done

# ---------------------------------------------------------------------------
# 2b. Build spore-dialog node
# ---------------------------------------------------------------------------
step "Building spore-dialog node"

DIALOG_DIR="$DEV/spore-dialog/spore-dialog"
[[ -d "$DIALOG_DIR" ]] || die "spore-dialog source not found at $DIALOG_DIR"

(
    cd "$DIALOG_DIR"
    echo "  Running tests..."
    go test ./... -count=1 || die "spore-dialog tests failed — aborting build"
    build_linux spore-dialog
    for arch in "${ARCHS[@]}"; do
        mv "spore-dialog_${arch}" "$DIST_DIR/$arch/bin/spore-dialog"
    done
    cp spore-dialog.manifest.spore.yaml   "$DIST_DIR/nodes/spore-dialog.manifest.spore.yaml"
)
success "spore-dialog → dist/${ARCHS[0]}/bin/spore-dialog"

# ---------------------------------------------------------------------------
# 2c. Build hyphae user agent
# ---------------------------------------------------------------------------
step "Building hyphae user agent"

HYPHAE_DIR="$DEV/spore-hyphae/hyphae"
[[ -d "$HYPHAE_DIR" ]] || die "hyphae source not found at $HYPHAE_DIR"

(
    cd "$HYPHAE_DIR"
    echo "  Running tests..."
    go test ./... -count=1 || die "hyphae tests failed — aborting build"
    build_linux hyphae
    for arch in "${ARCHS[@]}"; do
        mv "hyphae_${arch}" "$DIST_DIR/$arch/bin/hyphae"
    done
    cp hyphae.manifest.spore.yaml   "$DIST_DIR/nodes/hyphae.manifest.spore.yaml"
    cp "$HYPHAE_DIR/linux/dev.sporeos.hyphae.policy" "$DIST_DIR/dev.sporeos.hyphae.policy"
)
success "hyphae → dist/${ARCHS[0]}/bin/hyphae"

# ---------------------------------------------------------------------------
# 2d. Build store node
# ---------------------------------------------------------------------------
step "Building store node"

STORE_DIR="$DEV/spore-store/store"
[[ -d "$STORE_DIR" ]] || die "store source not found at $STORE_DIR"

(
    cd "$STORE_DIR"
    echo "  Running tests..."
    go test ./... -count=1 || die "store tests failed — aborting build"
    build_linux store
    for arch in "${ARCHS[@]}"; do
        mv "store_${arch}" "$DIST_DIR/$arch/bin/store"
    done
    cp store.manifest.spore.yaml "$DIST_DIR/nodes/store.manifest.spore.yaml"
)
success "store → dist/${ARCHS[0]}/bin/store"

# ---------------------------------------------------------------------------
# 3. Stage installer scripts
# ---------------------------------------------------------------------------
step "Staging installer scripts"
cp "$SCRIPT_DIR/install.sh" "$DIST_DIR/install.sh"
cp "$SCRIPT_DIR/uninstall.sh" "$DIST_DIR/uninstall.sh"
cp "$SCRIPT_DIR/readme.md" "$DIST_DIR/readme.md"
success "Staged install.sh, uninstall.sh and readme.md to dist/"

# ---------------------------------------------------------------------------
# 4. Generate SHA-256 checksums
# ---------------------------------------------------------------------------
step "Generating SHA-256 checksums"
(
    cd "$DIST_DIR"
    find . -type f ! -name "checksums.sha256" ! -name "install.sh" ! -name "uninstall.sh" ! -name "readme.md" | sort | while read -r file; do
        sha256sum "$file" | sed 's/  \.\//  /'
    done > checksums.sha256
)
success "SHA-256 checksums written to dist/checksums.sha256"

# ---------------------------------------------------------------------------
# 5. Package release archive (if requested)
# ---------------------------------------------------------------------------
if [[ "$RELEASE_MODE" == "true" ]]; then
    step "Packaging release archive"
    tar -czf "$REPO_ROOT/spore-os-install-linux.tar.gz" -C "$REPO_ROOT" dist
    success "Release archive created: spore-os-install-linux.tar.gz"
fi

# ---------------------------------------------------------------------------
# Done
# ---------------------------------------------------------------------------
echo -e "\n${GREEN}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${GREEN}${BOLD}  Linux build complete!${NC}"
echo -e "${GREEN}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo ""
