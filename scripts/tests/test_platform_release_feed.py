import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
spec = importlib.util.spec_from_file_location('feed', SCRIPTS / 'platform-release-feed.py')
feed = importlib.util.module_from_spec(spec)
spec.loader.exec_module(feed)


class PlatformFeedTest(unittest.TestCase):
    def setUp(self):
        self.empty = {'schema':1,'releases':[]}
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.addCleanup(self.tmp.cleanup)

    def entry(self, platform, version, data=b'fixture'):
        path = self.root / feed.PLATFORMS[platform][2]
        path.write_bytes(data)
        return feed.make_entry(platform, version, path)

    def test_windows_can_release_first_and_android_is_added_independently(self):
        old = self.entry('android','0.2.1')
        win = self.entry('windows','0.2.2')
        first = feed.merge(self.empty, win)
        self.assertEqual(first['releases'], [win])
        merged = feed.merge(first, old)
        self.assertEqual(merged['releases'], [old,win])
        self.assertTrue(win['url'].endswith('/windows-v0.2.2/oksana-vpn-windows-x64-setup.exe'))

    def test_independent_monotonic_versions_and_prefixed_android_url(self):
        win = self.entry('windows','0.4.0')
        merged = feed.merge(self.empty, win)
        android = self.entry('android','0.2.2')
        merged = feed.merge(merged, android)
        self.assertEqual(merged['releases'], [android,win])
        self.assertTrue(android['url'].endswith('/android-v0.2.2/oksana-vpn-android.apk'))
        self.assertEqual(android['build'], 2003)
        self.assertEqual(feed.merge(merged, android), merged)
        with self.assertRaises(ValueError):
            feed.merge(merged, self.entry('android','0.2.1'))
        with self.assertRaises(ValueError):
            feed.merge(merged, self.entry('windows','0.3.9'))
        with self.assertRaises(ValueError):
            feed.merge(merged, self.entry('android','0.2.2',b'different'))

    def test_manual_unsigned_and_wrong_urls_never_enter_feed(self):
        unsigned = self.root / 'oksana-vpn-windows-x64-UNSIGNED-bootstrap.exe'
        unsigned.write_bytes(b'fixture')
        with self.assertRaises(ValueError):
            feed.make_entry('windows','0.2.2',unsigned)
        with self.assertRaises(ValueError):
            feed.make_entry('macos','0.2.2',unsigned)
        signed = self.entry('windows','0.2.2')
        for url in (signed['url'].replace('windows-v','v'), signed['url'].replace('oksana-vpn-client','other'), signed['url']+'?foo=1', signed['url'].replace('windows-v0.2.2','windows-v0.2.3')):
            with self.assertRaises(ValueError):
                feed.merge(self.empty,{**signed,'url':url})

    def test_corrupted_previous_feed_fails_closed(self):
        existing = self.entry('android','0.2.1')
        with self.assertRaises(ValueError):
            feed.merge({'schema':1,'releases':[existing,existing]},self.entry('windows','0.2.2'))
        with self.assertRaises(ValueError):
            feed.merge({'schema':1,'releases':[{**existing,'build':7}]},self.entry('windows','0.2.2'))


if __name__ == '__main__':
    unittest.main()
