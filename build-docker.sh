#!/usr/bin/env bash
set -eu

DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
DOCKER_BUILD_DIR="${DIR}/docker-build"
WORKSPACE_HOST_DIR="$(dirname "${DIR}")"
CONTAINER_WORKSPACE_DIR="/workspace"
CONTAINER_KERNEL_DIR="${CONTAINER_WORKSPACE_DIR}/$(basename "${DIR}")"

# Allow user to override docker command
DOCKER=${DOCKER:-docker}

# Ensure that default docker command is not set up in rootless mode
if \
  ! ${DOCKER} ps    >/dev/null 2>&1 || \
    ${DOCKER} info 2>/dev/null | grep -q rootless \
; then
    DOCKER="sudo ${DOCKER}"
fi
if ! ${DOCKER} ps >/dev/null; then
    echo "error connecting to docker:"
    ${DOCKER} ps
    exit 1
fi

# Container configuration
CONTAINER_NAME=${CONTAINER_NAME:-linux_kernel_build}
IMAGE_NAME="linux-kernel-builder"
IMAGE_CONTEXT_LABEL="raspi.linux.docker-build.context-sha"
PRESERVE_CONTAINER=${PRESERVE_CONTAINER:-0}
HOST_UID="$(id -u)"
HOST_GID="$(id -g)"
HOST_USER="$(id -un)"
HOST_NAME="$(hostname)"

calculate_docker_context_hash() {
    (
        cd "${DOCKER_BUILD_DIR}"
        find . -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum | awk '{print $1}'
    )
}

# Parse arguments
INTERACTIVE_CMD=""
BUILD_ARGS=""
INTERACTIVE_MODE=0
REBUILD=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --cmd)
            INTERACTIVE_MODE=1
            shift
            # Collect all remaining arguments as the command
            INTERACTIVE_CMD="$*"
            break
            ;;
        --rebuild)
            REBUILD=1
            shift
            ;;
        *)
            BUILD_ARGS="${BUILD_ARGS} $1"
            shift
            ;;
    esac
done

if [ -z "${KERNEL_USE_EXISTING_CONFIG:-}" ]; then
    if [ -n "${KERNEL_CONFIG_FEATURES:-}" ] || [ -n "${KERNEL_CONFIG_FRAGMENTS:-}" ]; then
        # Feature/fragment-driven builds should start from defconfig unless the
        # caller explicitly opts back into the current .config.
        KERNEL_USE_EXISTING_CONFIG=0
    elif [ -f "${DIR}/.config" ]; then
        KERNEL_USE_EXISTING_CONFIG=1
    fi
fi

# Build the Docker image when the build context changed or a rebuild was requested.
DOCKER_CONTEXT_HASH="$(calculate_docker_context_hash)"
DOCKER_BUILD_ARGS=()
for proxy_var in http_proxy https_proxy no_proxy HTTP_PROXY HTTPS_PROXY NO_PROXY; do
    if [ -n "${!proxy_var:-}" ]; then
        DOCKER_BUILD_ARGS+=(--build-arg "${proxy_var}=${!proxy_var}")
    fi
done
DOCKER_BUILD_ARGS+=(--label "${IMAGE_CONTEXT_LABEL}=${DOCKER_CONTEXT_HASH}")

IMAGE_EXISTS=0
IMAGE_CONTEXT_HASH=""
if ${DOCKER} image inspect "${IMAGE_NAME}" >/dev/null 2>&1; then
    IMAGE_EXISTS=1
    IMAGE_CONTEXT_HASH="$(${DOCKER} image inspect "${IMAGE_NAME}" --format "{{ index .Config.Labels \"${IMAGE_CONTEXT_LABEL}\" }}" 2>/dev/null || true)"
fi

if [ "${REBUILD}" = "1" ]; then
    echo "Rebuilding image without cache..."
    ${DOCKER} build --no-cache "${DOCKER_BUILD_ARGS[@]}" -t "${IMAGE_NAME}" "${DOCKER_BUILD_DIR}"
elif [ "${IMAGE_EXISTS}" = "0" ]; then
    echo "Building Docker image: ${IMAGE_NAME}"
    ${DOCKER} build "${DOCKER_BUILD_ARGS[@]}" -t "${IMAGE_NAME}" "${DOCKER_BUILD_DIR}"
elif [ -z "${IMAGE_CONTEXT_HASH}" ]; then
    echo "Using existing Docker image without context label: ${IMAGE_NAME}"
    echo "Run with --rebuild after changing ${DOCKER_BUILD_DIR}."
elif [ "${IMAGE_CONTEXT_HASH}" != "${DOCKER_CONTEXT_HASH}" ]; then
    echo "Docker build context changed. Rebuilding image: ${IMAGE_NAME}"
    ${DOCKER} build "${DOCKER_BUILD_ARGS[@]}" -t "${IMAGE_NAME}" "${DOCKER_BUILD_DIR}"
else
    echo "Using existing Docker image: ${IMAGE_NAME}"
fi

# Check if container is already running
CONTAINER_RUNNING=$(${DOCKER} ps --filter name="^${CONTAINER_NAME}$" -q)
if [ "${CONTAINER_RUNNING}" != "" ]; then
    echo "Container ${CONTAINER_NAME} is already running. Stopping it..."
    ${DOCKER} stop "${CONTAINER_NAME}" || true
fi

# Remove existing container if present
CONTAINER_EXISTS=$(${DOCKER} ps -a --filter name="^${CONTAINER_NAME}$" -q)
if [ "${CONTAINER_EXISTS}" != "" ]; then
    echo "Removing existing container: ${CONTAINER_NAME}"
    ${DOCKER} rm -v "${CONTAINER_NAME}" || true
fi

# Create output directory for deb packages
OUTPUT_DIR="${DIR}/out"
mkdir -p "${OUTPUT_DIR}"

# Prepare docker run options as an array so config fragment paths survive quoting.
DOCKER_RUN_OPTS=(
    --rm
    --name "${CONTAINER_NAME}"
    --user "${HOST_UID}:${HOST_GID}"
    --workdir "${CONTAINER_KERNEL_DIR}"
    --volume "${WORKSPACE_HOST_DIR}:${CONTAINER_WORKSPACE_DIR}"
    --volume "${OUTPUT_DIR}:/out"
)

# Pass environment variables if set
DOCKER_RUN_OPTS+=(-e "HOME=/tmp")
DOCKER_RUN_OPTS+=(-e "KERNEL_SRC_DIR=${CONTAINER_KERNEL_DIR}")
DOCKER_RUN_OPTS+=(-e "KBUILD_BUILD_USER=${HOST_USER}")
DOCKER_RUN_OPTS+=(-e "KBUILD_BUILD_HOST=${HOST_NAME}")
if [ -n "${ARCH:-}" ]; then
    DOCKER_RUN_OPTS+=(-e "ARCH=${ARCH}")
fi
if [ -n "${CROSS_COMPILE:-}" ]; then
    DOCKER_RUN_OPTS+=(-e "CROSS_COMPILE=${CROSS_COMPILE}")
fi
if [ -n "${KERNEL_DEFCONFIG:-}" ]; then
    DOCKER_RUN_OPTS+=(-e "KERNEL_DEFCONFIG=${KERNEL_DEFCONFIG}")
fi
if [ -n "${KERNEL_LLVM:-}" ]; then
    DOCKER_RUN_OPTS+=(-e "KERNEL_LLVM=${KERNEL_LLVM}")
fi
if [ -n "${KERNEL_CONFIG_FEATURES:-}" ]; then
    DOCKER_RUN_OPTS+=(-e "KERNEL_CONFIG_FEATURES=${KERNEL_CONFIG_FEATURES}")
fi
if [ -n "${KERNEL_CONFIG_FRAGMENTS:-}" ]; then
    DOCKER_RUN_OPTS+=(-e "KERNEL_CONFIG_FRAGMENTS=${KERNEL_CONFIG_FRAGMENTS}")
fi
if [ -n "${KERNEL_USE_EXISTING_CONFIG:-}" ]; then
    DOCKER_RUN_OPTS+=(-e "KERNEL_USE_EXISTING_CONFIG=${KERNEL_USE_EXISTING_CONFIG}")
fi
for proxy_var in http_proxy https_proxy no_proxy HTTP_PROXY HTTPS_PROXY NO_PROXY; do
    if [ -n "${!proxy_var:-}" ]; then
        DOCKER_RUN_OPTS+=(-e "${proxy_var}=${!proxy_var}")
    fi
done

trap 'echo "got CTRL+C... please wait 5s" && ${DOCKER} stop -t 5 ${CONTAINER_NAME}' SIGINT SIGTERM

if [ "${INTERACTIVE_MODE}" = "1" ]; then
    # Interactive mode with --cmd
    if [ -z "${INTERACTIVE_CMD}" ]; then
        # No command specified after --cmd, start interactive shell
        echo "Starting interactive shell in container..."
        ${DOCKER} run \
            "${DOCKER_RUN_OPTS[@]}" \
            -it \
            "${IMAGE_NAME}" \
            /bin/bash
    else
        # Execute the specified command
        echo "Executing command in container: ${INTERACTIVE_CMD}"
        ${DOCKER} run \
            "${DOCKER_RUN_OPTS[@]}" \
            -it \
            "${IMAGE_NAME}" \
            /bin/bash -c "${INTERACTIVE_CMD}"
    fi
else
    # Normal build mode
    if [ -n "${BUILD_ARGS}" ]; then
        # Pass arguments to build.sh
        echo "Running build.sh with arguments:${BUILD_ARGS}"
        time ${DOCKER} run \
            "${DOCKER_RUN_OPTS[@]}" \
            "${IMAGE_NAME}" \
            ./build.sh ${BUILD_ARGS}
    else
        # Run build.sh without arguments
        echo "Running build.sh"
        time ${DOCKER} run \
            "${DOCKER_RUN_OPTS[@]}" \
            "${IMAGE_NAME}"
    fi
fi

# Show output files
if [ "${INTERACTIVE_MODE}" = "0" ] && [ -d "${OUTPUT_DIR}" ]; then
    echo ""
    echo "=== Build outputs ==="
    echo "Kernel image: ${DIR}/arch/arm64/boot/Image.gz"
    echo "Device trees: ${DIR}/arch/arm64/boot/dts/broadcom/*.dtb"
    if compgen -G "${OUTPUT_DIR}/*.deb" >/dev/null 2>&1; then
        echo "Deb packages:"
        ls -lh "${OUTPUT_DIR}"/*.deb 2>/dev/null || true
    fi
fi

echo "Done!"
