#!/usr/bin/env python3
"""Prepare immutable per-platform release metadata and merge the stable update feed.

This script never publishes, contacts GitHub, reads credentials or signs artifacts.
Call it only after the native CI artifact verifier succeeds.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
from release_version import release_version

BASE = 'https://github.com/musiermoore/oksana-vpn-client/releases'
PLATFORMS = {
    'android': ('universal', 'apk', 'oksana-vpn-android.apk'),
    'windows': ('x64', 'installer-exe', 'oksana-vpn-windows-x64-setup.exe'),
}
LIMIT = 600 * 1024 * 1024


def version_parts(version):
    if not isinstance(version, str) or not re.fullmatch(r'(?:0|[1-9][0-9]{0,2})(?:\.(?:0|[1-9][0-9]{0,2})){2}', version):
        raise ValueError('Invalid semantic release version')
    return tuple(map(int, version.split('.')))


def internal_build(version):
    a, b, c = version_parts(version)
    return a * 1000000 + b * 1000 + c + 1


def tag_for(platform, version):
    version_parts(version)
    if platform not in PLATFORMS:
        raise ValueError('Unknown platform')
    return f'v{version}' if platform == 'android' else f'{platform}-v{version}'


def artifact_url(platform, version):
    return f'{BASE}/download/{tag_for(platform, version)}/{PLATFORMS[platform][2]}'


def validate_feed(payload):
    if not isinstance(payload, dict) or type(payload.get('schema')) is not int or payload['schema'] != 1 or not isinstance(payload.get('releases'), list):
        raise ValueError('Invalid feed schema')
    entries = {}
    for row in payload['releases']:
        if not isinstance(row, dict) or row.get('platform') not in PLATFORMS:
            raise ValueError('Unsupported feed platform')
        platform = row['platform']
        arch, kind, _ = PLATFORMS[platform]
        if platform in entries or row.get('arch') != arch or row.get('format') != kind:
            raise ValueError('Duplicate or mismatched feed platform')
        version = row.get('version')
        if type(row.get('build')) is not int or row['build'] != internal_build(version):
            raise ValueError('Noncanonical build number')
        if row.get('url') != artifact_url(platform, version):
            raise ValueError('Asset must use exact official repository, platform tag and filename')
        if type(row.get('size')) is not int or not 0 < row['size'] <= LIMIT:
            raise ValueError('Invalid artifact size')
        if not isinstance(row.get('sha256'), str) or not re.fullmatch('[a-f0-9]{64}', row['sha256']):
            raise ValueError('Invalid SHA-256')
        if not isinstance(row.get('notes', ''), str) or len(row.get('notes', '')) > 2000:
            raise ValueError('Invalid notes')
        entries[platform] = row
    return entries


def make_entry(platform, version, path):
    # Only signed Android and signed Windows artifacts can enter this workflow.
    if platform not in ('android', 'windows'):
        raise ValueError('Manual macOS is not an automatic update artifact')
    arch, kind, name = PLATFORMS[platform]
    path = Path(path)
    if path.name != name or not path.is_file():
        raise ValueError('Wrong artifact filename; unsigned Windows is never a feed asset')
    with path.open('rb') as f:
        digest = hashlib.file_digest(f, 'sha256').hexdigest()
    row = {'platform': platform, 'arch': arch, 'version': version,
           'build': internal_build(version), 'format': kind, 'url': artifact_url(platform, version),
           'size': path.stat().st_size, 'sha256': digest, 'notes': ''}
    validate_feed({'schema': 1, 'releases': [row]})
    return row


def merge(previous, entry):
    old = validate_feed(previous)
    new = validate_feed({'schema': 1, 'releases': [entry]})
    platform = entry['platform']
    existing = old.get(platform)
    if existing is not None:
        if version_parts(entry['version']) < version_parts(existing['version']):
            raise ValueError('Release would downgrade existing platform')
        if entry['version'] == existing['version'] and existing != entry:
            raise ValueError('Cannot replace existing version with different metadata')
    old.update(new)
    return {'schema': 1, 'releases': [old[k] for k in sorted(old)]}


def write_feed(path, payload):
    validate_feed(payload)
    data = json.dumps(payload, ensure_ascii=False, indent=2) + '\n'
    if len(data.encode()) > 65536:
        raise ValueError('Feed exceeds client size limit')
    Path(path).write_text(data, encoding='utf-8')


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--platform', choices=['android', 'windows'], required=True)
    p.add_argument('--artifact', type=Path, required=True)
    p.add_argument('--previous', type=Path, required=True)
    p.add_argument('--output', type=Path, required=True)
    p.add_argument('--release-entry', type=Path, required=True)
    p.add_argument('--pubspec', type=Path, default=Path(__file__).resolve().parents[1] / 'app' / 'pubspec.yaml')
    a = p.parse_args()
    version, _ = release_version(a.pubspec)
    entry = make_entry(a.platform, version, a.artifact)
    merged = merge(json.loads(a.previous.read_text()), entry)
    write_feed(a.output, merged)
    write_feed(a.release_entry, {'schema': 1, 'releases': [entry]})


if __name__ == '__main__':
    main()
