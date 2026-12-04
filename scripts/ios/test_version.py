import unittest
from version import metadata


class VersionTests(unittest.TestCase):
    def test_release_and_prerelease_preserve_display_version(self):
        for tag, display in [('v1.2.3', '1.2.3'), ('v1.2.3-rc.1+build.7', '1.2.3-rc.1+build.7')]:
            result = metadata(tag, 'a' * 40, 1796342400)
            self.assertEqual('1.2.3', result['marketing_version'])
            self.assertEqual(display, result['display_version'])
            self.assertEqual(result, metadata(tag, 'a' * 40, 1796342400, bundled=True))

    def test_build_is_stable_and_advances_with_the_source_time(self):
        first = metadata('', 'a' * 40, 1577836800)
        later = metadata('', 'b' * 40, 1577840460)
        self.assertEqual('1.0.0', first['build_version'])
        self.assertEqual('1.1.1', later['build_version'])
        self.assertEqual('0.0.0', first['marketing_version'])
        self.assertEqual('0.0.0-dev+aaaaaaa', first['display_version'])
        self.assertEqual('0.0.0-bundled+aaaaaaa', metadata('', 'a' * 40, 1577836800, True)['display_version'])

    def test_invalid_tag_commit_and_timestamp_are_rejected(self):
        for tag, commit, timestamp in [('v1.2.3\nother=bad', 'a' * 40, 1796342400),
                                       ('v01.2.3', 'a' * 40, 1796342400),
                                       ('', 'not-a-commit', 1796342400), ('', 'a' * 40, 0)]:
            with self.subTest(tag=tag), self.assertRaises(ValueError):
                metadata(tag, commit, timestamp)


if __name__ == '__main__':
    unittest.main()
