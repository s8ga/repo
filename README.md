# s8ga/repo

Package repository serving infrastructure (APT + DNF/YUM). This repository
hosts nothing on `main` except the collector; the actual package pools live on
the `gh-pages` branch and are served at <https://s8ga.github.io/repo/>:

- `deb/` �?flat APT pool (`dpkg-scanpackages --multiversion` + `apt-ftparchive`)
- `rpm/` �?DNF/YUM pool (`createrepo_c`)

## Automation

- `scripts/pool.py` (stdlib-only Python) manages the pool; indexes are still
  produced by the standard tools (`dpkg-scanpackages`, `apt-ftparchive`,
  `createrepo_c`):
  - `collect`: import `.deb`/`.rpm` assets from `WATCHED` repositories'
    releases and mirror third-party runtime RPMs listed in `MIRRORED_RPMS`
    (e.g. ZeroC's `libice3.7-c++`).
  - `publish`: add locally built packages.
  - `reindex`: regenerate indexes after a manual pool edit.
  - All three prune to the newest `KEEP_VERSIONS` (default 3) versions per package.
- `.github/workflows/collect.yml`: daily `collect`.
- `.github/workflows/reindex.yml`: manual `reindex`.
- `.github/workflows/pkg-<name>.yml`: builds `packages/<name>/` (triggered by
  changes under that directory), creates a GitHub Release, then `publish`es.
- Every workflow that writes `gh-pages` shares the `gh-pages-pool` concurrency group.

## Adding a package

- Custom build: create `packages/<name>/` (nfpm config, build script, service
  files) and a `pkg-<name>.yml` modeled on `pkg-mumble-server.yml`.
- Standalone source repo with its own releases: add `owner/repo` to a `WATCHED`
  env var in `collect.yml` (currently none; `derp-guard` and `mumble-server` build here).
- Third-party runtime dependency not in the distro: add it to `MIRRORED_RPMS`.

## Client usage

APT (Debian / Ubuntu):

```bash
echo "deb [trusted=yes] https://s8ga.github.io/repo/deb/ ./" \
  | sudo tee /etc/apt/sources.list.d/s8ga.list
sudo apt update
```

DNF (Fedora / RHEL / Rocky / Alma):

```bash
sudo tee /etc/yum.repos.d/s8ga.repo <<'EOF'
[s8ga]
name=s8ga
baseurl=https://s8ga.github.io/repo/rpm/
enabled=1
gpgcheck=0
EOF
```
