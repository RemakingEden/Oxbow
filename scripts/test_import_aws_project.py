import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from scripts import import_aws_project as migration
from scripts.deploy_aws_project import DeploymentError


class ImportAwsProjectTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.env_file = Path(self.temporary.name) / ".env"
        self.env_file.write_text("\n".join([
            "COMPOSE_PROJECT_NAME=meadow",
            "AWS_REGION=eu-west-2",
            "PROJECT_DOMAIN=photos.example.org",
            "ADMIN_SECRET=" + "a" * 64,
            "BUDGET_EMAIL=owner@example.org",
            "PROJECT_NAME=Meadow",
        ]))
        self.bundle = type("Bundle", (), {
            "root": Path(self.temporary.name),
            "installation_id": "11111111-1111-4111-8111-111111111111",
            "schema_version": 7,
            "counts": {"baselines": 1, "observations": 1, "pending": 0},
            "files": [1, 2],
        })()

    def test_plan_checks_local_backup_without_aws_mutation(self):
        with patch.object(migration, "validate_bundle", return_value=self.bundle), \
             patch.object(migration, "aws_identity") as identity, \
             patch.object(migration, "command") as command, \
             patch.object(migration, "remote_init") as init:
            migration.run("plan", self.bundle.root, "import_meadow", self.env_file)
        init.assert_not_called()
        command.assert_not_called()
        identity.assert_not_called()

    def test_invalid_or_active_database_is_rejected_before_upload(self):
        with patch.object(migration, "validate_bundle", return_value=self.bundle):
            with self.assertRaises(DeploymentError):
                migration.run("plan", self.bundle.root, "arta", self.env_file)
            self.env_file.write_text(self.env_file.read_text() + "\nAWS_ACTIVE_DB_NAME=import_meadow\n")
            with patch.object(migration, "aws_identity", return_value="123456789012"), \
                 patch.object(migration, "command", return_value="abc1234"):
                with self.assertRaises(DeploymentError):
                    migration.run("plan", self.bundle.root, "import_meadow", self.env_file)

    def test_failed_task_never_reads_a_success_receipt(self):
        response = {"tasks": [{"lastStatus": "STOPPED", "stoppedReason": "Essential container exited",
                               "containers": [{"exitCode": 1}]}]}
        with patch.object(migration, "command", return_value=json.dumps(response)) as command:
            with self.assertRaisesRegex(DeploymentError, "Migration task failed"):
                migration.wait_for_task("cluster", "task", "eu-west-2")
        self.assertEqual(command.call_count, 1)


if __name__ == "__main__":
    unittest.main()
