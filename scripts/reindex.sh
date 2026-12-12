#!/usr/bin/env bash
# Rebuild APT (deb/) and DNF (rpm/) indexes over the gh-pages pool (no imports).
# Use after manual pool edits, e.g. purging old package versions.
set -euo pipefail

POOL="${1:?usage: reindex.sh <gh-pages-checkout>}"
POOL="$(cd "$POOL" && pwd)" # normalize to absolute so later cds work

if [ -d "$POOL/deb" ]; then
  (
    cd "$POOL/deb"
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

if [ -d "$POOL/rpm" ]; then
  (
    cd "$POOL/rpm"
    createrepo_c .
  )
fi

cd "$POOL"
if [ -z "$(git status --porcelain)" ]; then
  echo "indexes already up to date"
  exit 0
fi
git add -A
git -c user.name="github-actions[bot]" \
    -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
    commit -m "Reindex APT and RPM pools"
git push
