import base64
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0,str(SCRIPTS))
spec=importlib.util.spec_from_file_location('sign_windows_update',SCRIPTS/'sign-windows-update.py')
sign=importlib.util.module_from_spec(spec)
spec.loader.exec_module(sign)

class WindowsUpdateSigningTest(unittest.TestCase):
    def test_descriptor_is_deterministic_and_bound_to_exact_artifact(self):
        openssl=shutil.which('openssl')
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp)
            key=root/'fixture.pem'
            subprocess.run([openssl,'genpkey','-algorithm','ED25519','-out',str(key)],check=True)
            public=subprocess.check_output([openssl,'pkey','-in',str(key),'-pubout','-outform','DER'])
            pin=public[len(sign.PREFIX):]
            installer=root/sign.FILENAME
            installer.write_bytes(b'synthetic fixture, not executable')
            envelope=sign.sign_descriptor(installer,'1.2.3',1002004,key.read_bytes(),pin,openssl)
            self.assertEqual(envelope,sign.sign_descriptor(installer,'1.2.3',1002004,key.read_bytes(),pin,openssl))
            payload=json.loads(base64.b64decode(envelope['payload']))
            self.assertEqual(payload['version'],'1.2.3')
            self.assertEqual(payload['size'],installer.stat().st_size)
            self.assertTrue(payload['url'].endswith('/windows-v1.2.3/'+sign.FILENAME))
            installer.write_bytes(b'changed fixture')
            self.assertNotEqual(envelope,sign.sign_descriptor(installer,'1.2.3',1002004,key.read_bytes(),pin,openssl))
            with self.assertRaises(ValueError):
                sign.sign_descriptor(installer,'1.2.3',1002004,key.read_bytes(),b'0'*32,openssl)
