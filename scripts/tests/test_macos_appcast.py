import base64
import pathlib
import subprocess
import sys
import tempfile
import unittest
SCRIPTS=pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0,str(SCRIPTS))
from macos_appcast import make_xml, validate_appcast, archive_url, PREFIX, MARKER

class SparkleAppcastTest(unittest.TestCase):
    def test_signed_feed_exact_version_and_asset(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=pathlib.Path(tmp)
            key=root/'fixture.pem'
            subprocess.run(['openssl','genpkey','-algorithm','ED25519','-out',str(key)],check=True)
            public=subprocess.check_output(['openssl','pkey','-in',str(key),'-pubout','-outform','DER'])[len(PREFIX):]
            digest='ab'*32
            content=make_xml('1.2.3',12345,digest,base64.b64encode(bytes(64)).decode())
            def sign(content):
                (root/'message').write_bytes(content)
                sig=subprocess.check_output(['openssl','pkeyutl','-sign','-rawin','-inkey',str(key),'-in',str(root/'message')])
                return content+MARKER+b'edSignature: '+base64.b64encode(sig)+b'\nlength: '+str(len(content)).encode()+b'\n-->\n'
            data=sign(content)
            expected={'version':'1.2.3','size':12345,'sha256':digest,'url':archive_url('1.2.3')}
            self.assertEqual(validate_appcast(data,public,expected),expected)
            with self.assertRaises(ValueError): validate_appcast(data,bytes(32),expected)
            with self.assertRaises(ValueError): validate_appcast(data.replace(b'12345',b'10000'),public,expected)
            with self.assertRaises(ValueError): validate_appcast(data,public,{**expected,'sha256':'cc'*32})
            with self.assertRaises(ValueError): validate_appcast(sign(content.replace(b'github.com',b'example.test')),public)
