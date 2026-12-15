#!/usr/bin/env bash
# Build mumble-server (server only, Ice enabled) inside an AlmaLinux 10 container.
# Expects: MUMBLE_TAG env var; repo checkout mounted at /work; output goes to /work/build/mumble-server.
set -euxo pipefail

ZEROC_ICE_REPO_RPM="https://download.zeroc.com/ice/3.7/el10/ice-repo-3.7.el10.noarch.rpm"
SOURCE_DIR=/tmp/mumble-src
BUILD_DIR=/tmp/mumble-build
CCACHE_MAX_SIZE=1G

# Persisted by the workflow's cache step.
export CCACHE_DIR=/work/.ccache
export CCACHE_MAXSIZE="${CCACHE_MAX_SIZE}"

dnf install -y epel-release dnf-plugins-core
dnf config-manager --set-enabled crb
dnf install -y "${ZEROC_ICE_REPO_RPM}"
dnf install -y \
  cmake ninja-build gcc-c++ git python3 ccache \
  qt5-qtbase-devel protobuf-devel boost-devel \
  openssl-devel libcap-devel avahi-compat-libdns_sd-devel \
  libice-c++-devel mcpp-devel

git clone --depth 1 --branch "${MUMBLE_TAG}" --recursive --shallow-submodules \
  https://github.com/mumble-voip/mumble.git "${SOURCE_DIR}"

cmake -S "${SOURCE_DIR}" -B "${BUILD_DIR}" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -Dclient=OFF \
  -Dserver=ON \
  -Dice=ON \
  -Dzeroconf=ON \
  -Dtests=OFF \
  -DCMAKE_C_COMPILER_LAUNCHER=ccache \
  -DCMAKE_CXX_COMPILER_LAUNCHER=ccache
cmake --build "${BUILD_DIR}" -j"$(nproc)"

mkdir -p /work/build
cp "${BUILD_DIR}/mumble-server" /work/build/mumble-server
strip /work/build/mumble-server

# The container runs as root; the cache step on the host must be able to read the cache.
chown -R "${HOST_UID}:${HOST_GID}" /work/.ccache
