#!/usr/bin/env python3
"""Produce release metadata locally; never upload or publish anything."""
import argparse
import hashlib
import json
from pathlib import Path
import re
from urllib.parse import unquote, urljoin, urlsplit
from release_version import release_version


FORMATS = {"android": ("apk", {"universal", "arm64-v8a", "armeabi-v7a", "x86_64"}),
           "windows": ("installer-exe", {"x64"}),
           "macos": ("dmg", {"arm64"})}
SUFFIXES = {"apk": ".apk", "installer-exe": ".exe", "dmg": ".dmg"}
LIMIT = 600 * 1024 * 1024
OFFICIAL_REPO = 'musiermoore/oksana-vpn-client'
OFFICIAL_FEED = f'https://raw.githubusercontent.com/{OFFICIAL_REPO}/update-feed/platforms.json'
OFFICIAL_NAMES = {'android': 'oksana-vpn-android.apk', 'windows': 'oksana-vpn-windows-x64-setup.exe'}


def origin(value):
    url = urlsplit(value)
    if url.scheme != "https" or not url.hostname or url.username is not None or url.fragment:
        raise ValueError("An absolute HTTPS URL without user info or fragment is required")
    return (url.scheme, url.hostname, url.port or 443)


def github_asset(value):
    url = urlsplit(value)
    if url.hostname != "github.com" or url.port not in (None, 443) or url.query:
        return None
    parts = [unquote(x) for x in url.path.strip('/').split('/')]
    if len(parts) != 6 or parts[2] != 'releases' or any(
            x in ('.', '..') or not re.fullmatch(r'[A-Za-z0-9._+\-]+', x) for x in parts):
        return None
    repository = '/'.join(parts[:2]).lower()
    if parts[3] == 'download':
        return repository, parts[4], parts[5]
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest-url", required=True, help="Exact build-time manifest HTTPS URL")
    parser.add_argument("--pubspec", default=Path(__file__).resolve().parents[1] / "app" / "pubspec.yaml", type=Path)
    parser.add_argument("--asset", nargs=5, action="append", required=True,
                        metavar=("PLATFORM", "ARCH", "FORMAT", "FILE", "URL"),
                        help="Repeat for each finalized signed artifact")
    parser.add_argument("--notes", default="")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    manifest_origin = origin(args.manifest_url)
    official = args.manifest_url == OFFICIAL_FEED
    name, build = release_version(args.pubspec)
    if len(args.notes) > 2000:
        raise ValueError("Release notes must be at most 2000 characters")
    releases, seen = [], set()
    for platform, arch, kind, filename, url in args.asset:
        expected = FORMATS.get(platform)
        if expected is None or expected[0] != kind or arch not in expected[1]:
            raise ValueError(f"Unsupported platform/architecture/format: {platform}/{arch}/{kind}")
        if (platform, arch) in seen:
            raise ValueError(f"Duplicate release asset: {platform}/{arch}")
        seen.add((platform, arch))
        asset_url = urljoin(args.manifest_url, url)
        if official:
            origin(asset_url)
            if platform not in OFFICIAL_NAMES or github_asset(asset_url) != (OFFICIAL_REPO, f'{platform}-v{name}', OFFICIAL_NAMES[platform]):
                raise ValueError("GitHub release asset must target the official repo, platform tag and filename")
        elif origin(asset_url) != manifest_origin:
            raise ValueError("Artifact URL must be on the exact manifest HTTPS origin")
        path = Path(filename)
        if path.suffix.lower() != SUFFIXES[kind] or not path.is_file():
            raise ValueError(f"Wrong file type or missing artifact: {path}")
        size = path.stat().st_size
        if not 0 < size <= LIMIT:
            raise ValueError("Artifact must be smaller than or equal to 600 MiB")
        digest = hashlib.sha256()
        with path.open("rb") as source:
            for block in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(block)
        releases.append({"platform": platform, "arch": arch, "version": name,
                         "build": build, "format": kind, "url": url,
                         "size": size, "sha256": digest.hexdigest(), "notes": args.notes})
    payload = json.dumps({"schema": 1, "releases": releases}, ensure_ascii=False, indent=2) + "\n"
    if len(payload.encode("utf-8")) > 65536:
        raise ValueError("Release manifest exceeds client limit")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(payload, encoding="utf-8")


if __name__ == "__main__":
    main()
