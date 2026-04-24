#!/bin/bash
set -euo pipefail

DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
OUT_DIR="${KERNEL_OUTPUT_DIR:-${DIR}/out}"
STAMP_FILE="$(mktemp "${DIR}/.kernel-build.XXXXXX")"
JOBS="${JOBS:-$(nproc)}"

export ARCH="${ARCH:-arm64}"
export CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
export KERNEL_DEFCONFIG="${KERNEL_DEFCONFIG:-bcm2712_defconfig}"
export KERNEL_LLVM="${KERNEL_LLVM:-1}"
export KERNEL_USE_EXISTING_CONFIG="${KERNEL_USE_EXISTING_CONFIG:-0}"

# ── Config feature list ──────────────────────────────────────────────
# Default feature fragments shipped with the tree.  Override by setting
# KERNEL_CONFIG_FEATURES to a space-separated list of fragment paths
# (absolute, or relative to DIR) before invoking this script.
# Set KERNEL_CONFIG_FEATURES="" to explicitly disable all features.
DEFAULT_CONFIG_FEATURES=(
	"${DIR}/configs/feature-ebpf.config"
	"${DIR}/configs/feature-hid-monitor.config"
)

if [ -z "${KERNEL_CONFIG_FEATURES+set}" ]; then
	KERNEL_CONFIG_FEATURES="${DEFAULT_CONFIG_FEATURES[*]}"
fi
export KERNEL_CONFIG_FEATURES

# Legacy KERNEL_CONFIG_FRAGMENTS takes precedence when explicitly set;
# otherwise fall back to the feature list.
if [ -z "${KERNEL_CONFIG_FRAGMENTS+set}" ]; then
	KERNEL_CONFIG_FRAGMENTS="${KERNEL_CONFIG_FEATURES}"
fi
export KERNEL_CONFIG_FRAGMENTS

BUILD_CONFIG="${DIR}/.config"
TEMP_CONFIG=""

MAKE_ARGS=()
if [ "${KERNEL_LLVM}" != "0" ]; then
	MAKE_ARGS+=(LLVM=1)
fi

if [ -z "${RUST_LIB_SRC:-}" ] && command -v rustc >/dev/null 2>&1; then
	RUST_VERSION="$(rustc --version 2>/dev/null | sed -E 's/rustc ([0-9]+\.[0-9]+\.[0-9]+).*/\1/' || true)"
	if [ -n "${RUST_VERSION}" ] && [ -d "/usr/src/rustc-${RUST_VERSION}/library" ]; then
		export RUST_LIB_SRC="/usr/src/rustc-${RUST_VERSION}/library"
	fi
fi

cleanup() {
	if [ -n "${TEMP_CONFIG}" ] && [ -f "${TEMP_CONFIG}" ]; then
		rm -f "${TEMP_CONFIG}"
	fi
	rm -f "${STAMP_FILE}"
}
trap cleanup EXIT

cd "${DIR}"

if [ "${KERNEL_USE_EXISTING_CONFIG}" = "1" ] && [ -f "${DIR}/.config" ]; then
	TEMP_CONFIG="$(mktemp "${DIR}/.config.build.XXXXXX")"
	cp "${DIR}/.config" "${TEMP_CONFIG}"
	export KCONFIG_CONFIG="${TEMP_CONFIG}"
	BUILD_CONFIG="${TEMP_CONFIG}"
	echo "Using existing config via temporary copy: ${TEMP_CONFIG}"
else
	echo "Generating base config from ${KERNEL_DEFCONFIG}"
	make "${MAKE_ARGS[@]}" "${KERNEL_DEFCONFIG}"
fi

if [ -n "${KERNEL_CONFIG_FRAGMENTS}" ]; then
	echo "Config fragments to merge:"
	for fragment in ${KERNEL_CONFIG_FRAGMENTS}; do
		if [ ! -f "${fragment}" ]; then
			echo "ERROR: config fragment not found: ${fragment}" >&2
			exit 1
		fi
		echo "  ${fragment}"
	done

	# Rebuild the config from defconfig + fragments each time so Docker and stage builds stay deterministic.
	# shellcheck disable=SC2086
	"${DIR}/scripts/kconfig/merge_config.sh" -m "${BUILD_CONFIG}" ${KERNEL_CONFIG_FRAGMENTS}
fi

make "${MAKE_ARGS[@]}" olddefconfig

KERNEL_RELEASE="$(make "${MAKE_ARGS[@]}" -s kernelrelease)"
PARENT_DIR="$(dirname "${DIR}")"

echo "build start"
date

make "${MAKE_ARGS[@]}" -j"${JOBS}" Image.gz modules dtbs
make "${MAKE_ARGS[@]}" -j"${JOBS}" DPKG_FLAGS="-d" bindeb-pkg

mkdir -p "${OUT_DIR}"
rm -f "${OUT_DIR}"/*.deb "${OUT_DIR}"/*.sha256

mapfile -t DEBS < <(find "${PARENT_DIR}" -maxdepth 1 -type f -name '*.deb' -newer "${STAMP_FILE}" | sort)
if [ "${#DEBS[@]}" -eq 0 ]; then
	echo "ERROR: no deb packages were produced by bindeb-pkg" >&2
	exit 1
fi

for deb in "${DEBS[@]}"; do
	cp -a "${deb}" "${OUT_DIR}/"
done

(
	cd "${OUT_DIR}"
	sha256sum *.deb > kernel-debs.sha256
)

echo "Kernel release: ${KERNEL_RELEASE}"
echo "Artifacts copied to: ${OUT_DIR}"
echo "build end"
date
