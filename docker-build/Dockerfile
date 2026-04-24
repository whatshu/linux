ARG BASE_IMAGE=debian:trixie
FROM ${BASE_IMAGE}

ARG http_proxy
ARG https_proxy
ARG HTTP_PROXY
ARG HTTPS_PROXY
ARG no_proxy
ARG NO_PROXY

ENV DEBIAN_FRONTEND=noninteractive

RUN if [ -n "${http_proxy:-${HTTP_PROXY:-}}" ]; then \
        printf 'Acquire::http::Proxy "%s";\n' "${http_proxy:-${HTTP_PROXY}}" > /etc/apt/apt.conf.d/99proxy; \
    fi && \
    if [ -n "${https_proxy:-${HTTPS_PROXY:-}}" ]; then \
        printf 'Acquire::https::Proxy "%s";\n' "${https_proxy:-${HTTPS_PROXY}}" >> /etc/apt/apt.conf.d/99proxy; \
    fi && \
    apt-get -y update && \
    apt-get -y install --no-install-recommends \
        # Basic tools
        git vim bc coreutils python3 \
        # Kernel build dependencies
        make gcc bison flex libssl-dev libelf-dev \
        crossbuild-essential-arm64 crossbuild-essential-armhf \
        dpkg-dev debhelper-compat dwarves \
        # Additional kernel build tools
        libncurses-dev kmod rsync \
        # For menuconfig
        libncurses5-dev \
        # LLVM/Clang toolchain (required for Rust support)
        clang llvm lld libclang-dev \
        # Rust toolchain for kernel Rust support
        rustc rust-src bindgen rustfmt rust-clippy \
    && rm -f /etc/apt/apt.conf.d/99proxy \
    && rm -rf /var/lib/apt/lists/*

# Create working directory
WORKDIR /linux

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
