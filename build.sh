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
export KERNEL_CONFIG_FRAGMENTS="${KERNEL_CONFIG_FRAGMENTS:-}"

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
	rm -f "${STAMP_FILE}"
}
trap cleanup EXIT

cd "${DIR}"

echo "Generating base config from ${KERNEL_DEFCONFIG}"
make "${MAKE_ARGS[@]}" "${KERNEL_DEFCONFIG}"

if [ -n "${KERNEL_CONFIG_FRAGMENTS}" ]; then
	for fragment in ${KERNEL_CONFIG_FRAGMENTS}; do
		if [ ! -f "${fragment}" ]; then
			echo "ERROR: config fragment not found: ${fragment}" >&2
			exit 1
		fi
	done

	# Rebuild the config from defconfig + fragments each time so Docker and stage builds stay deterministic.
	# shellcheck disable=SC2086
	"${DIR}/scripts/kconfig/merge_config.sh" -m .config ${KERNEL_CONFIG_FRAGMENTS}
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
