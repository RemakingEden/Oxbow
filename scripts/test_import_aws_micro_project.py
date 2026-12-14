import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from scripts import import_aws_micro_project as migration
from scripts.deploy_aws_project import DeploymentError


class ImportAwsMicroProjectTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.env_file = Path(self.temporary.name) / ".env"
        self.env_file.write_text("\n".join([
            "COMPOSE_PROJECT_NAME=meadow",
            "AWS_REGION=eu-west-2",
            "PROJECT_DOMAIN=photos.example.org",
            "ADMIN_SECRET=" + "a" * 64,
            "PROJECT_NAME=Meadow",
        ]))
        self.bundle = type("Bundle", (), {
            "root": Path(self.temporary.name),
            "installation_id": "11111111-1111-4111-8111-111111111111",
            "schema_version": 11,
            "counts": {"baselines": 1, "observations": 1, "pending": 0},
            "files": [1, 2],
        })()

    def test_plan_validates_without_contacting_aws(self):
        with patch.object(migration, "validate_bundle", return_value=self.bundle), \
             patch.object(migration, "aws_identity") as identity, \
             patch.object(migration, "command") as command, \
             patch.object(migration, "terraform_init") as init:
            migration.run("plan", self.bundle.root, "import_meadow", self.env_file)
        identity.assert_not_called()
        command.assert_not_called()
        init.assert_not_called()

    def test_active_database_is_rejected_before_staging(self):
        self.env_file.write_text(self.env_file.read_text() + "\nAWS_ACTIVE_DB_NAME=import_meadow\n")
        with patch.object(migration, "validate_bundle", return_value=self.bundle), \
             patch.object(migration, "command") as command:
            with self.assertRaises(DeploymentError):
                migration.run("plan", self.bundle.root, "import_meadow", self.env_file)
        command.assert_not_called()


if __name__ == "__main__":
    unittest.main()
