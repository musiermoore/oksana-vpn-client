import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from release_plan import release_plan


class ReleasePlanTest(unittest.TestCase):
    def test_default_builds_both_with_manual_windows(self):
        plan = release_plan("1.3.7", 1003008, "branch", "main")
        self.assertEqual(plan["platform"], "all")
        self.assertEqual(plan["android_tag"], "android-v1.3.7")
        self.assertEqual(plan["windows_tag"], "windows-v1.3.7")
        self.assertEqual(plan["common_tag"], "v1.3.7")
        self.assertTrue(plan["manifest_url"].endswith("/platforms.json"))
        self.assertEqual(plan["windows_mode"], "unsigned-manual")

    def test_independent_and_signed_opt_in(self):
        win = release_plan("1.3.7", 1003008, "branch", "main", "windows", "v1.3.7", "signed")
        self.assertFalse(win["android_tag"])
        self.assertEqual(win["windows_tag"], "windows-v1.3.7")
        self.assertEqual(win["windows_mode"], "signed")
        android = release_plan("2.3.7", 2003008, "branch", "main", "android", "2.3.7")
        self.assertFalse(android["windows_tag"])
        self.assertEqual(android["android_tag"], "android-v2.3.7")

    def test_tag_push_and_invalid_versions(self):
        plan = release_plan("1.3.7", 1003008, "tag", "windows-v1.3.7")
        self.assertEqual(plan["platform"], "windows")
        self.assertEqual(release_plan("1.3.7", 1003008, "tag", "android-v1.3.7")["platform"], "android")
        self.assertEqual(plan["windows_mode"], "unsigned-manual")
        for args in [
            ("tag", "v1.3.7"),
            ("tag", "android-v1.3.8"),
            ("branch", "dev"),
            ("branch", "main", "all", "v1.3.8"),
            ("branch", "main", "macos"),
            ("branch", "main", "all", "", "invalid"),
        ]:
            with self.assertRaises(ValueError):
                release_plan("1.3.7", 1003008, *args)
