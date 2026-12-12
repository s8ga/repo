# s8ga/repo

Package repository serving infrastructure (APT + DNF/YUM). This repository
hosts nothing on `main` except the collector; the actual package pools live on
the `gh-pages` branch and are served at <https://s8ga.github.io/repo/>:

- `deb/` — flat APT pool (`dpkg-scanpackages --multiversion` + `apt-ftparchive`)
- `rpm/` — DNF/YUM pool (`createrepo_c`)

## Automation

- `scripts/collect.sh` + `.github/workflows/collect.yml`: daily (plus manual
  dispatch), pull `.deb` and `.rpm` assets from watched repositories' GitHub
  releases (listed in `WATCHED` inside the workflow), store them in `deb/` and
  `rpm/`, prune all but the newest `KEEP_VERSIONS` (default 3) versions per
  package, and regenerate the APT and RPM indexes.
- `scripts/reindex.sh` + `.github/workflows/reindex.yml`: manual; rebuild the
  indexes over both pools after any manual pool edit.
- Adding a new package: add `owner/repo` to `WATCHED` — the collector handles
  the rest.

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
