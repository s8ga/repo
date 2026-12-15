#!/usr/bin/env python3
"""Maintain the gh-pages package pool: deb/ (APT) and rpm/ (DNF).

    pool.py collect <pool>            import new release assets and mirrored RPMs
    pool.py publish <pool> <file>...  add locally built packages
    pool.py reindex <pool>            regenerate indexes only

Environment (collect only):
    GH_TOKEN       token for the GitHub API
    WATCHED        one "owner/repo" per line; their releases' .deb/.rpm assets are imported
    MIRRORED_RPMS  one "<upstream-repo-url> <package-name>..." per line
Environment (all):
    KEEP_VERSIONS  versions kept per package (default 3)
"""
import argparse
import gzip
import json
import os
import re
import shutil
import subprocess
import sys
import urllib.request
import xml.etree.ElementTree as ET
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path

DEFAULT_KEEP_VERSIONS = 3
APT_ARCHITECTURES = "amd64 arm64"
APT_ORIGIN = "s8ga-repo"
BOT_NAME = "github-actions[bot]"
BOT_EMAIL = "41898282+github-actions[bot]@users.noreply.github.com"
RELEASES_PER_PAGE = 30

DEB_FILENAME = re.compile(r"^(?P<name>[^_]+)_(?P<version>[^_]+)_(?P<arch>[^_]+)\.deb$")
RPM_FILENAME = re.compile(r"^(?P<name>.+)-(?P<version>[^-]+-[^-]+)\.(?P<arch>[^.]+)\.rpm$")
FILENAME_PATTERNS = {"deb": DEB_FILENAME, "rpm": RPM_FILENAME}

REPOMD_NS = {"repo": "http://linux.duke.edu/metadata/repo"}
COMMON_NS = {"c": "http://linux.duke.edu/metadata/common"}


def version_key(version: str) -> tuple:
    tokens = re.findall(r"\d+|[A-Za-z]+", version)
    return tuple((1, int(t)) if t.isdigit() else (0, t) for t in tokens)


def run(*command: str, cwd: Path | None = None, stdout=None) -> None:
    subprocess.run(command, cwd=cwd, check=True, stdout=stdout)


def http_get(url: str, token: str | None = None) -> bytes:
    request = urllib.request.Request(url)
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(request) as response:
        return response.read()


@dataclass(frozen=True)
class Package:
    path: Path
    name: str
    version: str


class Pool:
    def __init__(self, root: Path, keep_versions: int):
        self.root = root.resolve()
        self.keep_versions = keep_versions
        self.added = {"deb": 0, "rpm": 0}
        self.pruned = {"deb": 0, "rpm": 0}
        for kind in FILENAME_PATTERNS:
            (self.root / kind).mkdir(exist_ok=True)

    def manifest_path(self, kind: str) -> Path:
        return self.root / kind / "manifest.json"

    def load_manifest(self, kind: str) -> dict[str, str]:
        path = self.manifest_path(kind)
        if not path.exists():
            return {}
        return json.loads(path.read_text())["assets"]

    def save_manifest(self, kind: str, assets: dict[str, str]) -> None:
        self.manifest_path(kind).write_text(json.dumps({"assets": assets}, indent=2) + "\n")

    def packages(self, kind: str) -> list[Package]:
        pattern = FILENAME_PATTERNS[kind]
        packages = []
        for path in sorted((self.root / kind).glob(f"*.{kind}")):
            match = pattern.match(path.name)
            if match:
                packages.append(Package(path, match["name"], match["version"]))
        return packages

    def add_file(self, source: Path) -> None:
        kind = source.suffix.lstrip(".")
        if kind not in FILENAME_PATTERNS:
            sys.exit(f"unsupported package type: {source}")
        shutil.copy(source, self.root / kind / source.name)
        self.added[kind] += 1

    def prune(self) -> None:
        for kind in FILENAME_PATTERNS:
            by_name = defaultdict(list)
            for package in self.packages(kind):
                by_name[package.name].append(package)
            pruned_names = []
            for packages in by_name.values():
                versions = sorted({p.version for p in packages}, key=version_key)
                keep = set(versions[-self.keep_versions:])
                for package in packages:
                    if package.version not in keep:
                        print(f"pruning old {kind}: {package.path.name}")
                        package.path.unlink()
                        pruned_names.append(package.path.name)
            self.pruned[kind] += len(pruned_names)
            self.forget_assets(kind, pruned_names)

    def forget_assets(self, kind: str, filenames: list[str]) -> None:
        # A pruned file must lose its manifest entry so a rebuilt release re-imports.
        if not filenames or not self.manifest_path(kind).exists():
            return
        assets = {i: n for i, n in self.load_manifest(kind).items() if n not in filenames}
        self.save_manifest(kind, assets)

    def reindex(self, kind: str) -> None:
        directory = self.root / kind
        if kind == "deb":
            with open(directory / "Packages", "wb") as packages_file:
                run("dpkg-scanpackages", "--multiversion", ".", cwd=directory, stdout=packages_file)
            with open(directory / "Packages", "rb") as src, gzip.open(directory / "Packages.gz", "wb") as dst:
                shutil.copyfileobj(src, dst)
            release_options = {
                "Origin": APT_ORIGIN,
                "Label": APT_ORIGIN,
                "Suite": "stable",
                "Codename": "stable",
                "Architectures": APT_ARCHITECTURES,
            }
            command = ["apt-ftparchive"]
            for key, value in release_options.items():
                command += ["-o", f"APT::FTPArchive::Release::{key}={value}"]
            with open(directory / "Release", "wb") as release_file:
                run(*command, "release", ".", cwd=directory, stdout=release_file)
        else:
            run("createrepo_c", ".", cwd=directory)

    def reindex_changed(self) -> None:
        for kind in FILENAME_PATTERNS:
            if self.added[kind] + self.pruned[kind] > 0:
                self.reindex(kind)

    def commit_and_push(self, message: str) -> None:
        run("git", "add", "-A", cwd=self.root)
        status = subprocess.run(["git", "status", "--porcelain"], cwd=self.root, capture_output=True, text=True, check=True)
        if not status.stdout.strip():
            print("pool already up to date")
            return
        run("git", "-c", f"user.name={BOT_NAME}", "-c", f"user.email={BOT_EMAIL}",
            "commit", "-m", message, cwd=self.root)
        run("git", "push", cwd=self.root)

    def summary(self) -> str:
        return " ".join(f"{k}(+{self.added[k]}/-{self.pruned[k]})" for k in FILENAME_PATTERNS)


def import_release_assets(pool: Pool, repositories: list[str], token: str) -> None:
    manifests = {kind: pool.load_manifest(kind) for kind in FILENAME_PATTERNS}
    for repository in repositories:
        url = f"https://api.github.com/repos/{repository}/releases?per_page={RELEASES_PER_PAGE}"
        for release in json.loads(http_get(url, token)):
            for asset in release["assets"]:
                kind = asset["name"].rsplit(".", 1)[-1]
                asset_id = str(asset["id"])
                if kind not in manifests or asset_id in manifests[kind]:
                    continue
                print(f"importing {repository}@{release['tag_name']} ({kind}): {asset['name']}")
                (pool.root / kind / asset["name"]).write_bytes(http_get(asset["browser_download_url"]))
                manifests[kind][asset_id] = asset["name"]
                pool.added[kind] += 1
    for kind, assets in manifests.items():
        pool.save_manifest(kind, assets)


def newest_rpm_location(repository_packages: list[ET.Element], name: str) -> str:
    candidates = []
    for package in repository_packages:
        if package.findtext("c:name", namespaces=COMMON_NS) != name:
            continue
        version = package.find("c:version", COMMON_NS).attrib
        location = package.find("c:location", COMMON_NS).attrib["href"]
        candidates.append((version_key(f"{version['ver']}-{version['rel']}"), location))
    if not candidates:
        sys.exit(f"package not found upstream: {name}")
    return max(candidates)[1]


def mirror_rpms(pool: Pool, mirrors: list[str]) -> None:
    for line in mirrors:
        base_url, *names = line.split()
        base_url = base_url.rstrip("/") + "/"
        repomd = ET.fromstring(http_get(f"{base_url}repodata/repomd.xml"))
        primary_href = repomd.find("repo:data[@type='primary']/repo:location", REPOMD_NS).attrib["href"]
        primary = ET.fromstring(gzip.decompress(http_get(base_url + primary_href)))
        repository_packages = primary.findall("c:package", COMMON_NS)
        for name in names:
            location = newest_rpm_location(repository_packages, name)
            target = pool.root / "rpm" / Path(location).name
            if target.exists():
                continue
            print(f"mirroring {target.name} from {base_url}")
            target.write_bytes(http_get(base_url + location))
            pool.added["rpm"] += 1


def lines(variable: str) -> list[str]:
    return [line.strip() for line in os.environ.get(variable, "").splitlines() if line.strip()]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["collect", "publish", "reindex"])
    parser.add_argument("pool", type=Path)
    parser.add_argument("files", nargs="*", type=Path)
    args = parser.parse_args()

    pool = Pool(args.pool, int(os.environ.get("KEEP_VERSIONS", DEFAULT_KEEP_VERSIONS)))

    if args.command == "collect":
        import_release_assets(pool, lines("WATCHED"), os.environ["GH_TOKEN"])
        mirror_rpms(pool, lines("MIRRORED_RPMS"))
    elif args.command == "publish":
        if not args.files:
            sys.exit("publish needs at least one package file")
        for file in args.files:
            pool.add_file(file)
    else:
        for kind in FILENAME_PATTERNS:
            pool.reindex(kind)
        pool.commit_and_push("Reindex APT and RPM pools")
        return

    pool.prune()
    pool.reindex_changed()
    pool.commit_and_push(f"{args.command.capitalize()}: {pool.summary()}")


if __name__ == "__main__":
    main()
