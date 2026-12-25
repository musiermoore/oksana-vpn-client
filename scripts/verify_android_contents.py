# ZIP verification independent of the signer and Android manifest checks.
import hashlib
from pathlib import Path
import struct
import sys
import zipfile


ABIS = {'arm64-v8a': (2, 183), 'armeabi-v7a': (1, 40), 'x86_64': (2, 62)}
LIBS = {'libapp.so', 'libflutter.so', 'libgojni.so', 'libdartjni.so'}
ASSETS = {'assets/flutter_assets/' + name for name in (
    'LICENSE', 'THIRD_PARTY_NOTICES.md', 'NOTICES.Z',
    'licenses/libXray-MIT.txt', 'licenses/Xray-core-MPL-2.0.txt',
    'licenses/Sparkle-2.11.1.txt', 'licenses/Wintun-0.14.1-Prebuilt-Binaries-License.txt',
    'licenses/Xray-rules-dat-GPL-3.0.txt', 'licenses/Xray-rules-dat-GeoSite-MIT.txt',
    'licenses/Xray-rules-dat-GeoSite-inherited.txt', 'licenses/cryptography-Apache-2.0.txt',
)} | {'assets/xray/' + name for name in ('LICENSE', 'geoip.dat', 'geosite.dat')}


def verify_library(data, abi):
    bits, machine = ABIS[abi]
    if len(data) < (52 if bits == 1 else 64):
        raise ValueError('Truncated ELF header')
    if data[:6] != b'\x7fELF' + bytes([bits, 1]) or struct.unpack_from('<H', data, 18)[0] != machine:
        raise ValueError(f'ELF architecture mismatch for {abi}')
    if bits == 1:
        return
    offset = struct.unpack_from('<Q', data, 32)[0]
    stride, count = struct.unpack_from('<HH', data, 54)
    loads = []
    if stride < 56 or offset + count * stride > len(data):
        raise ValueError('Invalid ELF program table')
    for index in range(count):
        start = offset + index * stride
        if struct.unpack_from('<I', data, start)[0] == 1:
            loads.append(struct.unpack_from('<Q', data, start + 48)[0])
    if not loads or min(loads) < 16384:
        raise ValueError('64-bit PT_LOAD alignment below 16 KiB')


def verify(path, arch):
    abis = set(ABIS) if arch == 'universal' else {arch}
    if not abis <= ABIS.keys():
        raise ValueError('Unknown architecture')
    expected = {f'lib/{abi}/{name}' for abi in abis for name in LIBS}
    with zipfile.ZipFile(path) as apk:
        names = set(apk.namelist())
        if len(apk.infolist()) != len(names):
            raise ValueError('Duplicate ZIP entry')
        actual = {name for name in names if name.startswith('lib/') and name.endswith('.so')}
        if actual != expected:
            raise ValueError('Unexpected or incomplete native libraries')
        if not ASSETS <= names or any(not apk.getinfo(name).file_size for name in ASSETS):
            raise ValueError('Missing notices or geodata')
        for name in actual:
            verify_library(apk.read(name), name.split('/')[1])
    with path.open('rb') as source:
        sha = hashlib.sha256()
        for block in iter(lambda: source.read(1024 * 1024), b''):
            sha.update(block)
        digest = sha.hexdigest()
    return {'arch': arch, 'file': path.name, 'size': path.stat().st_size, 'sha256': digest}


if __name__ == '__main__':
    print(verify(Path(sys.argv[1]), sys.argv[2]))
