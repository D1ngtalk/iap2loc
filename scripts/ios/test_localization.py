"""Check shipped localization coverage and interpolation safety without launching the app."""
import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RESOURCES = ROOT / "ios/iap2loc/Resources"


def read_strings(path):
    content = path.read_text(encoding="utf-8")
    pairs = re.findall(r'("(?:[^"\\]|\\.)*")\s*=\s*("(?:[^"\\]|\\.)*")\s*;', content)
    table = {json.loads(key): json.loads(value) for key, value in pairs}
    if len(table) != len(pairs):
        raise AssertionError(f"Duplicate keys in {path}")
    return table


class LocalizationResourcesTests(unittest.TestCase):
    def test_english_covers_chinese_and_preserves_argument_tokens(self):
        chinese = read_strings(RESOURCES / "zh-Hans.lproj/Localizable.strings")
        english = read_strings(RESOURCES / "en.lproj/Localizable.strings")
        self.assertGreater(len(chinese), 500)
        self.assertEqual(chinese.keys(), english.keys())
        for key, value in english.items():
            with self.subTest(key=key):
                self.assertTrue(value.strip())
                self.assertNotRegex(value, r"[\u4e00-\u9fff]")
                self.assertEqual(sorted(re.findall(r"\{\d+\}", key)),
                                 sorted(re.findall(r"\{\d+\}", value)))
                self.assertEqual(re.findall(r"%(?:ld|@|s)", key), re.findall(r"%(?:ld|@|s)", value))

    def test_permissions_and_shared_activity_resources_are_localized(self):
        expected = {"NSLocationWhenInUseUsageDescription", "NSLocationAlwaysAndWhenInUseUsageDescription",
                    "NSLocalNetworkUsageDescription"}
        for code in ("en", "zh-Hans"):
            self.assertEqual(read_strings(RESOURCES / f"{code}.lproj/InfoPlist.strings").keys(), expected)
        project = (ROOT / "ios/project.yml").read_text(encoding="utf-8")
        extension = project.split("  LocationActivityExtension:", 1)[1].split("  iap2locTests:", 1)[0]
        self.assertIn("path: iap2loc/Resources", extension)


if __name__ == "__main__":
    unittest.main()
