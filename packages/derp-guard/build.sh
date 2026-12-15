#!/usr/bin/env bash
# Build derper (from the upstream Tailscale tag) and derp-guard for every target architecture.
# Expects env: TS_TAG, GUARD_SRC (checkout of s8ga/derp-guard).
# Output: build/<arch>/{derper,derp-guard}
set -euo pipefail

ARCHITECTURES=(amd64 arm64)
TAILSCALE_SRC=ts-src
GO_LDFLAGS="-s -w"

git clone --depth 1 --branch "${TS_TAG}" https://github.com/tailscale/tailscale.git "${TAILSCALE_SRC}"

(cd "${GUARD_SRC}" && go test ./...)

for arch in "${ARCHITECTURES[@]}"; do
  echo "==> building ${arch}"
  out="${PWD}/build/${arch}"
  mkdir -p "${out}"
  (cd "${TAILSCALE_SRC}" && GOARCH="${arch}" go build -ldflags="${GO_LDFLAGS}" -o "${out}/derper" ./cmd/derper)
  (cd "${GUARD_SRC}" && GOARCH="${arch}" go build -ldflags="${GO_LDFLAGS}" -o "${out}/derp-guard" .)
done
