import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import sys
import json
import hashlib


sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
SPEC = importlib.util.spec_from_file_location(
    "import_project", Path(__file__).with_name("import_project.py")
)
import_project = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(import_project)
from aws_migration_bundle import BundleFile


class ImportTests(unittest.TestCase):
    def test_fresh_database_refuses_existing_name_before_restore(self):
        with patch.object(import_project, "run_command", side_effect=import_project.ImportError("exists")) as command:
            with self.assertRaises(import_project.ImportError):
                import_project.restore_database(type("Bundle", (), {"root": Path("/tmp"), "schema_version": 7})(),
                                                "existing_database", {})
        self.assertEqual(command.call_count, 1)
        self.assertEqual(command.call_args.args[0][0], "createdb")

    def test_schema_seven_upgrade_uses_checked_in_migrations(self):
        with patch.object(import_project, "run_command", return_value="") as command:
            import_project.restore_database(type("Bundle", (), {"root": Path("/tmp"), "schema_version": 7})(),
                                            "new_database", {})
        self.assertEqual([call.args[0][0] for call in command.call_args_list],
                         ["createdb", "pg_restore", "psql"])

    def test_schema_eleven_restores_without_reapplying_migrations(self):
        with patch.object(import_project, "run_command", return_value="") as command:
            import_project.restore_database(type("Bundle", (), {"root": Path("/tmp"), "schema_version": 11})(),
                                            "new_database", {})
        self.assertEqual([call.args[0][0] for call in command.call_args_list],
                         ["createdb", "pg_restore"])
        self.assertEqual(import_project.database_environment(
            '{"username":"rewilding","password":"secret"}', "db", "disable")["PGSSLMODE"],
            "disable")

    def test_photo_key_conflict_is_rejected(self):
        item = type("File", (), {"path": "photos/originals/111.jpg", "length": 3,
                                  "checksum": "0" * 64})()
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / item.path).parent.mkdir(parents=True)
            (root / item.path).write_bytes(b"abc")
            def fake_command(arguments, **_):
                Path(arguments[-1]).write_bytes(b"bad")
                return ""
            with patch.object(import_project.subprocess, "run", return_value=type("Result", (), {"returncode": 1})()), \
                 patch.object(import_project, "run_command", side_effect=fake_command):
                with self.assertRaises(import_project.ImportError):
                    import_project.put_photo("bucket", item, root)

    def test_receipt_is_only_written_after_success(self):
        def fake_sync(arguments, **_):
            raw = json.dumps({"directories": []}).encode()
            Path(arguments[4], "manifest.json").write_bytes(raw)
            Path(arguments[4], "COMPLETE").write_bytes(hashlib.sha256(raw).hexdigest().encode() + b"\n")
            return ""
        with patch.object(import_project, "database_environment", return_value={}), \
             patch.object(import_project, "run_command", side_effect=fake_sync), \
             patch.object(import_project, "validate_bundle", side_effect=import_project.BundleError("changed")), \
             patch.object(import_project, "restore_database") as restore:
            with self.assertRaises(import_project.BundleError):
                import_project.import_project("bucket", "migration-staging/11111111-1111-4111-8111-111111111111/",
                                              "fresh_database", "host", "{}")
        restore.assert_not_called()

    def test_database_photo_facts_must_match_sealed_bytes(self):
        original = BundleFile("photos/originals/111.jpg", 3, "a" * 64)
        bundle = type("Bundle", (), {"installation_id": "installation", "schema_version": 9, "counts": {
            "baselines": 1, "observations": 1, "pending": 0}, "files": [original]})()
        facts = {"installationId": "installation", "versions": list(range(1, 10)),
                 "baselines": 1, "observations": 1, "pending": 0, "reviewStages": 0,
                 "originals": [{"path": "originals/111.jpg", "length": 3, "checksum": "a" * 64}],
                 "derived": []}
        self.assertEqual(import_project.verify_facts(bundle, facts), [original])
        facts["originals"][0]["checksum"] = "b" * 64
        with self.assertRaises(import_project.ImportError):
            import_project.verify_facts(bundle, facts)
        facts["originals"][0]["checksum"] = "a" * 64
        facts["reviewStages"] = 1
        with self.assertRaises(import_project.ImportError):
            import_project.verify_facts(bundle, facts)


if __name__ == "__main__":
    unittest.main()
