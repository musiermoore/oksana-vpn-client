#!/usr/bin/env python3
"""One deterministic release version from a plain bounded semantic version."""
import argparse
import re
from pathlib import Path


def release_version(path=Path(__file__).resolve().parents[1] / 'app' / 'pubspec.yaml'):
    match = re.search(r'^version:[ \t]*((?:0|[1-9][0-9]{0,2})\.(?:0|[1-9][0-9]{0,2})\.(?:0|[1-9][0-9]{0,2}))[ \t]*$', path.read_text(), re.M)
    if not match:
        raise ValueError('pubspec version must be plain x.y.z (each component 0–999)')
    name = match[1]
    major, minor, patch = map(int, name.split('.'))
    return name, major * 1_000_000 + minor * 1_000 + patch + 1


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('field', choices=['name', 'build', 'full', 'tag'])
    args = parser.parse_args()
    name, build = release_version()
    print({'name': name, 'build': build, 'full': f'{name}+{build}', 'tag': f'v{name}'}[args.field])
