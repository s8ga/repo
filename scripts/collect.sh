#!/usr/bin/env bash
# Collect .deb and .rpm assets from watched repositories' GitHub releases into
# parallel deb/ (APT) and rpm/ (DNF) pools, prune old versions, then regenerate
# the repository metadata indexes.
#
# Usage: collect.sh <path-to-gh-pages-checkout>
#   WATCHED       env var, one "owner/repo" per line
#   KEEP_VERSIONS env var, per-package versions to keep (default 3)
#
# Imports are tracked by release asset id in <pool>/manifest.json:
#   {"assets": {"<id>": "<filename>"}}
# so rebuilt releases re-import (new id) and pruned files drop their
# bookkeeping (reverse lookup by filename).
set -euo pipefail
shopt -s nullglob

KEEP_VERSIONS="${KEEP_VERSIONS:-3}"
POOL="${1:?usage: collect.sh <gh-pages-checkout>}"
cd "$POOL"

mkdir -p deb rpm
[ -f deb/manifest.json ] || echo '{"assets": {}}' > deb/manifest.json
[ -f rpm/manifest.json ] || echo '{"assets": {}}' > rpm/manifest.json

NEW_DEB=()
NEW_RPM=()
while IFS=$'\t' read -r ASSET_ID ASSET_NAME ASSET_URL REPO TAG; do
  case "$ASSET_NAME" in
    *.deb) KIND="deb" ;;
    *.rpm) KIND="rpm" ;;
    *) continue ;;
  esac
  MANIFEST="${KIND}/manifest.json"
  if jq -e --arg id "$ASSET_ID" '.assets | has($id)' "$MANIFEST" >/dev/null; then
    continue
  fi
  echo "importing ${REPO}@${TAG} (${KIND}): ${ASSET_NAME}"
  curl -fsSL -o "${KIND}/${ASSET_NAME}" "$ASSET_URL"
  if [ "$KIND" = "deb" ]; then
    NEW_DEB+=("${ASSET_NAME}")
  else
    NEW_RPM+=("${ASSET_NAME}")
  fi
  jq --arg id "$ASSET_ID" --arg name "$ASSET_NAME" \
    '.assets[$id] = $name' "$MANIFEST" > manifest.tmp
  mv manifest.tmp "$MANIFEST"
done < <(
  for R in $WATCHED; do
    gh api "repos/${R}/releases?per_page=30" \
      | jq -r --arg repo "$R" '
          .[]
          | .tag_name as $tag
          | .assets[]
          | select(.name | (endswith(".deb") or endswith(".rpm")))
          | [(.id | tostring), .name, .browser_download_url, $repo, $tag]
          | @tsv'
  done
)

drop_manifest_entries() {
  local manifest="$1"
  shift
  local fname id
  for fname in "$@"; do
    id="$(jq -r --arg n "$fname" '.assets | to_entries[] | select(.value == $n) | .key' "$manifest" | head -n1)"
    if [ -n "${id:-}" ] && [ "$id" != "null" ]; then
      jq --arg id "$id" 'del(.assets[$id])' "$manifest" > manifest.tmp
      mv manifest.tmp "$manifest"
    fi
  done
}

# Prune .deb: nfpm-style <name>_<version>_<arch>.deb
PRUNED_DEB=()
deb_files=(deb/*.deb)
if [ "${#deb_files[@]}" -gt 0 ]; then
  deb_names="$(printf '%s\n' "${deb_files[@]}" | xargs -n1 basename | cut -d_ -f1 | sort -u)"
  for name in $deb_names; do
    keep="$(
      for f in "deb/${name}_"*.deb; do
        basename "$f" .deb | sed "s|^${name}_||; s|_[^_]*$||"
      done | sort -uV | tail -n "${KEEP_VERSIONS}"
    )"
    for f in "deb/${name}_"*.deb; do
      ver="$(basename "$f" .deb | sed "s|^${name}_||; s|_[^_]*$||")"
      if ! grep -qx "$ver" <<< "$keep"; then
        echo "pruning old deb: $(basename "$f")"
        rm "$f"
        PRUNED_DEB+=("$(basename "$f")")
      fi
    done
  done
fi
if [ "${#PRUNED_DEB[@]}" -gt 0 ]; then
  drop_manifest_entries deb/manifest.json "${PRUNED_DEB[@]}"
fi

# Prune .rpm: nfpm-style <name>-<version>-<release>.<arch>.rpm
PRUNED_RPM=()
rpm_files=(rpm/*.rpm)
if [ "${#rpm_files[@]}" -gt 0 ]; then
  rpm_names="$(
    for f in "${rpm_files[@]}"; do
      base="${f##*/}"
      nv="${base%.*}"; nv="${nv%.*}"
      sed -E 's/-[0-9].*$//' <<< "$nv"
    done | sort -u
  )"
  for name in $rpm_names; do
    keep="$(
      for f in "rpm/${name}-"[0-9]*.rpm; do
        base="${f##*/}"
        nv="${base%.*}"; nv="${nv%.*}"
        echo "${nv#"${name}-"}"
      done | sort -uV | tail -n "${KEEP_VERSIONS}"
    )"
    for f in "rpm/${name}-"[0-9]*.rpm; do
      base="${f##*/}"
      nv="${base%.*}"; nv="${nv%.*}"
      ver="${nv#"${name}-"}"
      if ! grep -qx "$ver" <<< "$keep"; then
        echo "pruning old rpm: ${base}"
        rm "$f"
        PRUNED_RPM+=("${base}")
      fi
    done
  done
fi
if [ "${#PRUNED_RPM[@]}" -gt 0 ]; then
  drop_manifest_entries rpm/manifest.json "${PRUNED_RPM[@]}"
fi

DEB_CHANGED=$(( ${#NEW_DEB[@]} + ${#PRUNED_DEB[@]} ))
RPM_CHANGED=$(( ${#NEW_RPM[@]} + ${#PRUNED_RPM[@]} ))

if [ "$DEB_CHANGED" -eq 0 ] && [ "$RPM_CHANGED" -eq 0 ]; then
  echo "no changes"
  exit 0
fi

if [ "$DEB_CHANGED" -gt 0 ]; then
  ( # regenerate APT indexes for the flat pool
    cd deb
    dpkg-scanpackages --multiversion . > Packages
    gzip -k -f Packages
    apt-ftparchive \
      -o APT::FTPArchive::Release::Origin="s8ga-repo" \
      -o APT::FTPArchive::Release::Label="s8ga-repo" \
      -o APT::FTPArchive::Release::Suite="stable" \
      -o APT::FTPArchive::Release::Codename="stable" \
      -o APT::FTPArchive::Release::Architectures="amd64 arm64" \
      release . > Release
  )
fi

if [ "$RPM_CHANGED" -gt 0 ]; then
  ( # regenerate DNF/YUM repodata
    cd rpm
    createrepo_c .
  )
fi

SUMMARY="deb(+${#NEW_DEB[@]}/-${#PRUNED_DEB[@]}) rpm(+${#NEW_RPM[@]}/-${#PRUNED_RPM[@]})"
git add -A
git -c user.name="github-actions[bot]" \
    -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
    commit -m "Collect: ${SUMMARY}"
git push
echo "imported deb=${#NEW_DEB[@]} rpm=${#NEW_RPM[@]}, pruned deb=${#PRUNED_DEB[@]} rpm=${#PRUNED_RPM[@]}"
