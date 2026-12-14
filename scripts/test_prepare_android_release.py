import unittest

from scripts.prepare_android_release import (
    AndroidVersion,
    next_version,
    parse_pubspec_version,
    parse_release_tags,
)



class AndroidReleaseVersionTests(unittest.TestCase):
    def test_first_release_uses_pubspec_version(self) -> None:
        current = AndroidVersion(0, 1, 0, 4059)
        self.assertEqual(current, next_version(current, [], set()))

    def test_app_change_increments_patch_and_build(self) -> None:
        current = AndroidVersion(0, 1, 0, 4059)
        previous = AndroidVersion(0, 1, 0, 4059)
        self.assertEqual(
            AndroidVersion(0, 1, 1, 4060), next_version(current, [previous], set())
        )

    def test_manually_raised_minor_version_keeps_its_visible_version(self) -> None:
        current = AndroidVersion(0, 2, 0, 4060)
        previous = AndroidVersion(0, 1, 9, 4070)
        self.assertEqual(
            AndroidVersion(0, 2, 0, 4071), next_version(current, [previous], set())
        )

    def test_rerun_at_tagged_commit_does_not_create_another_version(self) -> None:
        current = AndroidVersion(0, 1, 1, 4060)
        self.assertEqual(
            current, next_version(current, [current], {"v0.1.1+4060"})
        )

    def test_rerun_at_clean_tagged_commit_does_not_create_another_version(self) -> None:
        current = AndroidVersion(0, 1, 2, 4064)
        self.assertEqual(current, next_version(current, [current], {"v0.1.2"}))

    def test_next_release_after_clean_tag_increases_patch_and_build(self) -> None:
        previous = AndroidVersion(0, 1, 2, 4064)
        self.assertEqual(
            AndroidVersion(0, 1, 3, 4065),
            next_version(previous, [previous], set()),
        )

    def test_first_clean_release_after_legacy_tag(self) -> None:
        previous = AndroidVersion(0, 1, 1, 4063)
        self.assertEqual(
            AndroidVersion(0, 1, 2, 4064),
            next_version(previous, [previous], set()),
        )

    def test_non_release_tags_are_ignored(self) -> None:
        self.assertEqual(
            [AndroidVersion(0, 1, 0, 4059)],
            parse_release_tags(["v0.1.0+4059", "v1.0", "release-test"]),
        )

    def test_clean_tag_reads_build_number_from_tagged_pubspec(self) -> None:
        self.assertEqual(
            [AndroidVersion(0, 1, 2, 4064)],
            parse_release_tags(
                ["v0.1.2"],
                lambda tag: "version: 0.1.2+4064\n",
            ),
        )

    def test_clean_tag_rejects_mismatched_pubspec(self) -> None:
        with self.assertRaisesRegex(ValueError, "does not match"):
            parse_release_tags(
                ["v0.1.2"],
                lambda tag: "version: 0.1.1+4064\n",
            )

    def test_pubspec_requires_android_build_number(self) -> None:
        with self.assertRaises(ValueError):
            parse_pubspec_version("version: 0.1.0\n")


if __name__ == "__main__":
    unittest.main()
