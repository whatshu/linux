#!/bin/bash
set -e

export KERNEL_SRC_DIR="${KERNEL_SRC_DIR:-/linux}"
cd "${KERNEL_SRC_DIR}"

# Set default environment variables for kernel build
export ARCH="${ARCH:-arm64}"
export CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
export KERNEL_DEFCONFIG="${KERNEL_DEFCONFIG:-bcm2712_defconfig}"
export KERNEL_LLVM="${KERNEL_LLVM:-1}"
export KERNEL_CONFIG_FEATURES="${KERNEL_CONFIG_FEATURES:-}"
export KERNEL_CONFIG_FRAGMENTS="${KERNEL_CONFIG_FRAGMENTS:-}"
export KERNEL_USE_EXISTING_CONFIG="${KERNEL_USE_EXISTING_CONFIG:-0}"

# Set RUST_LIB_SRC for Debian's rust-src package
# Debian installs rust-src to /usr/src/rustc-<version>/library
if [ -z "${RUST_LIB_SRC:-}" ]; then
    RUST_VERSION=$(rustc --version 2>/dev/null | sed -E 's/rustc ([0-9]+\.[0-9]+\.[0-9]+).*/\1/' || true)
    if [ -n "$RUST_VERSION" ] && [ -d "/usr/src/rustc-${RUST_VERSION}/library" ]; then
        export RUST_LIB_SRC="/usr/src/rustc-${RUST_VERSION}/library"
    fi
fi

# Function to copy deb packages to output directory for raw make invocations.
copy_debs() {
    if [ -d "/out" ]; then
        # Deb packages are generated in parent directory of source
        if compgen -G "/*.deb" >/dev/null 2>&1; then
            echo "Copying deb packages to /out..."
            rm -f /out/*.deb /out/*.sha256
            cp -v /*.deb /out/ 2>/dev/null || true
            (
                cd /out
                sha256sum *.deb > kernel-debs.sha256
            )
            echo "Deb packages copied to output directory"
        fi
    fi
}

if [ "$#" -eq 0 ]; then
    # No arguments: run build.sh
    ./build.sh
    copy_debs
else
    # Arguments provided: execute them directly
    "$@"
    # Copy debs if this looks like a build command
    if [[ "$*" == *"bindeb-pkg"* ]] || [[ "$*" == *"build.sh"* ]]; then
        copy_debs
    fi
fi
