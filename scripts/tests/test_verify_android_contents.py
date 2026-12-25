from pathlib import Path
import struct
import sys
import tempfile
import unittest
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from verify_android_contents import ABIS, ASSETS, LIBS, verify, verify_library


def elf(abi, alignment=16384):
    data = bytearray(128)
    bits, machine = ABIS[abi]
    data[:6] = b'\x7fELF' + bytes([bits, 1])
    struct.pack_into('<H', data, 18, machine)
    struct.pack_into('<Q', data, 32, 64)
    struct.pack_into('<HH', data, 54, 56, 1)
    struct.pack_into('<I', data, 64, 1)
    struct.pack_into('<Q', data, 112, alignment)
    return data


def apk(path, abis):
    with ZipFile(path, 'w') as archive:
        for name in ASSETS:
            archive.writestr(name, 'fixture')
        for abi in abis:
            for lib in LIBS:
                archive.writestr(f'lib/{abi}/{lib}', elf(abi))


class AndroidContentsTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.universal = self.root / 'oksana-vpn-android.apk'

    def test_universal_requires_all_three_abis(self):
        apk(self.universal, ABIS)
        self.assertEqual(verify(self.universal, 'universal')['arch'], 'universal')
        apk(self.universal, ['arm64-v8a', 'x86_64'])
        with self.assertRaisesRegex(ValueError, 'Unexpected or incomplete'):
            verify(self.universal, 'universal')

    def test_local_arm64_only_and_extra_abi_rejected(self):
        local = self.root / 'oksana-vpn-android-arm64-v8a.apk'
        apk(local, ['arm64-v8a'])
        self.assertEqual(verify(local, 'arm64-v8a')['arch'], 'arm64-v8a')
        apk(local, ['arm64-v8a', 'x86_64'])
        with self.assertRaisesRegex(ValueError, 'Unexpected or incomplete'):
            verify(local, 'arm64-v8a')

    def test_unexpected_native_library_rejected(self):
        apk(self.universal, ABIS)
        with ZipFile(self.universal, 'a') as archive:
            archive.writestr('lib/unknown/extra.so', b'stale')
        with self.assertRaisesRegex(ValueError, 'Unexpected or incomplete'):
            verify(self.universal, 'universal')

    def test_missing_packaged_license_rejected(self):
        missing = 'assets/flutter_assets/licenses/cryptography-Apache-2.0.txt'
        self.assertIn(missing, ASSETS)
        with ZipFile(self.universal, 'w') as archive:
            for name in ASSETS - {missing}:
                archive.writestr(name, 'fixture')
            for abi in ABIS:
                for lib in LIBS:
                    archive.writestr(f'lib/{abi}/{lib}', elf(abi))
        with self.assertRaisesRegex(ValueError, 'Missing notices or geodata'):
            verify(self.universal, 'universal')

    def test_wrong_elf_and_bad_segment_alignment(self):
        for data in [elf('x86_64'), elf('arm64-v8a', 4096)]:
            with self.assertRaises(ValueError):
                verify_library(data, 'arm64-v8a')
        with self.assertRaises(ValueError):
            verify(self.universal, '*')
