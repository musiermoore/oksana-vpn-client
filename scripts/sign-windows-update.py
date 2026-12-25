#!/usr/bin/env python3
"""Sign an exact, verified unsigned Windows installer descriptor (not Authenticode)."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
from release_version import release_version

ROOT = Path(__file__).resolve().parents[1]
PUBLIC_KEY = ROOT / 'app/assets/update/windows-ed25519-public-key.txt'
PREFIX = bytes.fromhex('302a300506032b6570032100')
DOMAIN = b'OksanaVPN Windows Update v1\n'
FILENAME = 'oksana-vpn-windows-x64-UNSIGNED-bootstrap.exe'
BASE = 'https://github.com/musiermoore/oksana-vpn-client/releases/download'


def sign_descriptor(artifact: Path, version: str, build: int, private_key: bytes, public_pin: bytes, openssl='openssl'):
    if artifact.name != FILENAME or not artifact.is_file() or len(public_pin) != 32:
        raise ValueError('Wrong artifact or public key')
    size = artifact.stat().st_size
    if not 0 < size <= 600 * 1024 * 1024:
        raise ValueError('Invalid installer size')
    with artifact.open('rb') as stream:
        digest = hashlib.file_digest(stream, 'sha256').hexdigest()
    payload = json.dumps({
        'schema': 1, 'platform': 'windows', 'arch': 'x64', 'mode': 'unsigned-manual',
        'version': version, 'build': build, 'name': FILENAME,
        'url': f'{BASE}/windows-v{version}/{FILENAME}', 'size': size, 'sha256': digest,
    }, sort_keys=True, separators=(',', ':')).encode()
    with tempfile.TemporaryDirectory(prefix='oksana-update-sign-') as temp:
        root = Path(temp)
        key = root / 'key.pem'
        key.write_bytes(private_key)
        key.chmod(0o600)
        public_der = subprocess.check_output([openssl, 'pkey', '-in', str(key), '-pubout', '-outform', 'DER'])
        if public_der != PREFIX + public_pin:
            raise ValueError('Signing key does not match the pinned public key')
        message = root / 'message'
        message.write_bytes(DOMAIN + payload)
        signature = subprocess.check_output([openssl, 'pkeyutl', '-sign', '-rawin', '-inkey', str(key), '-in', str(message)])
        if len(signature) != 64:
            raise ValueError('Invalid Ed25519 signature length')
        pub = root / 'pub.der'
        pub.write_bytes(public_der)
        sig = root / 'signature'
        sig.write_bytes(signature)
        subprocess.run([openssl, 'pkeyutl', '-verify', '-rawin', '-pubin', '-keyform', 'DER', '-inkey', str(pub), '-in', str(message), '-sigfile', str(sig)], check=True, stdout=subprocess.DEVNULL)
    return {'schema': 1, 'payload': base64.b64encode(payload).decode(),
            'signature': base64.b64encode(signature).decode()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('artifact', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    encoded = os.environ.pop('OKSANA_WINDOWS_UPDATE_SIGNING_KEY_B64', '')
    if not 1 <= len(encoded) <= 16384:
        raise SystemExit('Windows update-signing key is not configured')
    private = base64.b64decode(encoded, validate=True)
    pin = base64.b64decode(PUBLIC_KEY.read_text().strip(), validate=True)
    version, build = release_version()
    envelope = sign_descriptor(args.artifact, version, build, private, pin)
    args.output.write_text(json.dumps(envelope, sort_keys=True, separators=(',', ':'))+'\n')
    print(f'Created verified signed update descriptor for Windows {version}')


if __name__ == '__main__':
    main()
