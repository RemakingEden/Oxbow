import hashlib
import json
from pathlib import Path
import tempfile
import unittest

from scripts.aws_migration_bundle import BundleError, validate_bundle


INSTALLATION_ID = "58a49f51-0fcd-47e8-a4c8-3e293a426263"
OBSERVATION_ID = "11111111-1111-4111-8111-111111111111"


class BundleValidationTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name) / "backup"
        (self.root / "photos" / "originals").mkdir(parents=True)
        (self.root / "photos" / "staging" / "reviews").mkdir(parents=True)
        (self.root / "database.dump").write_bytes(b"synthetic pg16 archive")
        (self.root / "photos" / "originals" / f"{OBSERVATION_ID}.jpg").write_bytes(
            b"\xff\xd8photo\xff\xd9"
        )
        self.counts = {"baselines": 1, "observations": 1, "pending": 0}
        self.schema = list(range(1, 8))
        self.seal()

    def seal(self):
        files = []
        directories = []
        for path in sorted(self.root.rglob("*")):
            relative = path.relative_to(self.root).as_posix()
            if relative in ("manifest.json", "COMPLETE"):
                continue
            if path.is_dir():
                directories.append(relative)
            elif path.is_file():
                content = path.read_bytes()
                files.append({
                    "path": relative,
                    "length": len(content),
                    "checksum": hashlib.sha256(content).hexdigest(),
                })
        manifest = {
            "formatVersion": 2,
            "postgresMajor": 16,
            "schemaVersions": self.schema,
            "createdAt": "2026-12-08T12:00:00.000Z",
            "installationId": INSTALLATION_ID,
            "projectConfig": {
                "name": "Example Project",
                "allowVisitorSpotCreation": False,
                "map": {"tileUrl": "https://tile.openstreetmap.org/{z}/{x}/{y}.png", "attribution": "OSM"},
                "stabilisation": {"enabled": True, "methods": ["sift_similarity"], "defaultMethod": "sift_similarity"},
            },
            "projectDigest": "a" * 64,
            "counts": self.counts,
            "directories": directories,
            "files": files,
        }
        raw = json.dumps(manifest, indent=2) + "\n"
        (self.root / "manifest.json").write_text(raw)
        (self.root / "COMPLETE").write_text(hashlib.sha256(raw.encode()).hexdigest() + "\n")

    def test_valid_schema_seven_bundle_exposes_stable_facts(self):
        bundle = validate_bundle(self.root)
        self.assertEqual(bundle.installation_id, INSTALLATION_ID)
        self.assertEqual(bundle.schema_version, 7)
        self.assertEqual(bundle.counts["observations"], 1)
        self.assertEqual(len(bundle.files), 2)

    def test_schema_nine_bundle_and_unknown_photo_rejection(self):
        self.schema = list(range(1, 10))
        self.seal()
        self.assertEqual(validate_bundle(self.root).schema_version, 9)
        (self.root / "photos" / "originals" / "unknown.jpg").write_bytes(b"unexpected")
        self.seal()
        with self.assertRaises(BundleError):
            validate_bundle(self.root)

    def test_schema_eleven_bundle_is_accepted(self):
        self.schema = list(range(1, 12))
        self.seal()
        self.assertEqual(validate_bundle(self.root).schema_version, 11)

    def test_changed_bytes_or_missing_seal_fail(self):
        (self.root / "database.dump").write_bytes(b"changed archive")
        with self.assertRaises(BundleError):
            validate_bundle(self.root)
        self.seal()
        (self.root / "COMPLETE").unlink()
        with self.assertRaises(BundleError):
            validate_bundle(self.root)

    def test_symlink_extra_file_and_traversal_fail(self):
        (self.root / "photos" / "originals" / "unexpected.jpg").symlink_to("/etc/hosts")
        with self.assertRaises(BundleError):
            validate_bundle(self.root)
        (self.root / "photos" / "originals" / "unexpected.jpg").unlink()
        (self.root / "extra").write_bytes(b"extra")
        with self.assertRaises(BundleError):
            validate_bundle(self.root)
        (self.root / "extra").unlink()
        manifest = json.loads((self.root / "manifest.json").read_text())
        manifest["files"][0]["path"] = "../database.dump"
        raw = json.dumps(manifest) + "\n"
        (self.root / "manifest.json").write_text(raw)
        (self.root / "COMPLETE").write_text(hashlib.sha256(raw.encode()).hexdigest() + "\n")
        with self.assertRaises(BundleError):
            validate_bundle(self.root)

    def test_unsupported_schema_and_pending_records_fail(self):
        self.schema = list(range(1, 7))
        self.seal()
        with self.assertRaises(BundleError):
            validate_bundle(self.root)
        self.schema = list(range(1, 8))
        self.counts["pending"] = 1
        self.seal()
        with self.assertRaises(BundleError):
            validate_bundle(self.root)


if __name__ == "__main__":
    unittest.main()
