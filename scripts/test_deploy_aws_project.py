import tempfile
from pathlib import Path
import unittest
from unittest.mock import patch, Mock
import json

from scripts import deploy_aws_project as deploy


class DeployAwsProjectTests(unittest.TestCase):
    def setUp(self):
        self.values = {
            "COMPOSE_PROJECT_NAME": "meadow",
            "AWS_REGION": "eu-west-2",
            "PROJECT_DOMAIN": "photos.example.org",
            "ADMIN_SECRET": "a" * 64,
            "BUDGET_EMAIL": "owner@example.org",
            "PROJECT_NAME": "Meadow",
        }

    def test_env_is_data_and_does_not_execute_shell_text(self):
        with tempfile.TemporaryDirectory() as directory:
            marker = Path(directory) / "executed"
            source = Path(directory) / ".env"
            source.write_text(f"PROJECT_NAME=$(touch {marker})\nADMIN_SECRET={'a' * 64}\n")
            result = deploy.parse_env(source)
            self.assertEqual(result["PROJECT_NAME"], f"$(touch {marker})")
            self.assertFalse(marker.exists())

    def test_shared_config_builds_the_account_scoped_image_and_limits(self):
        options = deploy.settings(self.values, "123456789012", "abc1234")
        self.assertEqual(options["image_uri"], "123456789012.dkr.ecr.eu-west-2.amazonaws.com/arta-meadow:abc1234")
        self.assertEqual(options["worker_image_uri"], "123456789012.dkr.ecr.eu-west-2.amazonaws.com/arta-meadow:abc1234-worker")
        self.assertEqual(options["migration_image_uri"], "123456789012.dkr.ecr.eu-west-2.amazonaws.com/arta-meadow:abc1234-migration")
        self.assertEqual(options["active_db_name"], "arta")
        self.values["AWS_ACTIVE_DB_NAME"] = "import_meadow"
        self.assertEqual(deploy.settings(self.values, "123456789012", "abc1234")["active_db_name"], "import_meadow")
        del self.values["AWS_ACTIVE_DB_NAME"]
        self.assertEqual(options["stabilisation_enabled"], "false")
        self.assertEqual(options["stabilisation_only_default"], "false")
        self.assertEqual(options["upload_image_compression"], "true")
        self.assertEqual(options["upload_image_max_bytes"], "8388608")
        self.values["DISPLAY_IMAGE_COMPRESSION"] = "true"
        self.assertNotIn("display_image_compression", deploy.settings(self.values, "123456789012", "abc1234"))
        self.values["UPLOAD_IMAGE_COMPRESSION"] = "true"
        self.values["UPLOAD_IMAGE_MAX_EDGE"] = "2560"
        self.values["UPLOAD_IMAGE_QUALITY"] = "85"
        compressed = deploy.settings(self.values, "123456789012", "abc1234")
        self.assertEqual((compressed["upload_image_compression"], compressed["upload_image_max_edge"], compressed["upload_image_quality"]), ("true", "2560", "85"))
        self.values["STABILISATION_ENABLED"] = "true"
        self.values["STABILISATION_METHODS"] = "sift_similarity,ecc_rigid,sift_perspective"
        enabled = deploy.settings(self.values, "123456789012", "abc1234")
        self.assertEqual(enabled["stabilisation_methods"], "sift_similarity,ecc_rigid,sift_perspective")
        self.assertEqual(enabled["stabilisation_enabled"], "true")
        self.values["STABILISATION_DEFAULT"] = "sift_similarity"
        self.values["STABILISATION_ONLY_DEFAULT"] = "true"
        self.assertEqual(
            deploy.settings(self.values, "123456789012", "abc1234")["stabilisation_only_default"],
            "true",
        )
        self.values["STABILISATION_DEFAULT"] = "original"
        with self.assertRaisesRegex(deploy.DeploymentError, "STABILISATION_ONLY_DEFAULT"):
            deploy.settings(self.values, "123456789012", "abc1234")
        del self.values["STABILISATION_ONLY_DEFAULT"]
        del self.values["STABILISATION_DEFAULT"]
        self.assertEqual(options["project_daily_upload_count"], "0")
        self.assertEqual(options["enable_ip_rate_limit"], "true")
        self.values["AWS_ENABLE_IP_RATE_LIMIT"] = "false"
        self.assertEqual(deploy.settings(self.values, "123456789012", "abc1234")["enable_ip_rate_limit"], "false")
        del self.values["AWS_ENABLE_IP_RATE_LIMIT"]
        self.assertEqual(options["admin_secret_version"], "1")
        self.values["ADMIN_SECRET_VERSION"] = "2"
        self.assertEqual(deploy.settings(self.values, "123456789012", "abc1234")["admin_secret_version"], "2")
        self.assertNotIn("route53_zone_id", options)
        self.values["ROUTE53_ZONE_ID"] = "Z123456"
        self.assertEqual(deploy.settings(self.values, "123456789012", "abc1234")["route53_zone_id"], "Z123456")

    def test_worker_image_uses_checked_in_dockerfile(self):
        options = deploy.settings(self.values, "123456789012", "abc1234")
        with patch.object(deploy, "call") as call:
            deploy.build_image(options["worker_image_uri"], "Worker.Dockerfile")
        self.assertEqual(call.call_args_list[0].args[0][:5],
                         ["docker", "buildx", "build", "--platform", "linux/amd64"])
        self.assertIn(str(deploy.ROOT / "backend" / "Worker.Dockerfile"), call.call_args_list[0].args[0])
        self.assertEqual(call.call_args_list[1].args[0], ["docker", "push", options["worker_image_uri"]])

    def test_migration_image_uses_arm64_and_repository_context(self):
        options = deploy.settings(self.values, "123456789012", "abc1234")
        with patch.object(deploy, "call") as call:
            deploy.build_image(options["migration_image_uri"], "Migration.Dockerfile")
        build = call.call_args_list[0].args[0]
        self.assertEqual(build[4], "linux/arm64")
        self.assertEqual(build[-1], str(deploy.ROOT))

    def test_invalid_inputs_fail_without_echoing_secret(self):
        for key, value in (("ADMIN_SECRET", "x" * 64), ("AWS_REGION", "bad"),
                           ("PROJECT_DOMAIN", "example.org"), ("AWS_MAX_ACU", "4.3"),
                           ("PROJECT_DAILY_UPLOAD_COUNT", "-1"),
                           ("UPLOAD_IMAGE_MAX_EDGE", "100"),
                           ("UPLOAD_IMAGE_QUALITY", "99"),
                           ("ADMIN_SECRET_VERSION", "0"),
                           ("AWS_ACTIVE_DB_NAME", "unsafe-name"),
                           ("AWS_PROJECT_SLUG", "a" * 28),
                           ("AWS_PROJECT_SLUG", "abc-")):
            with self.subTest(key=key):
                invalid = dict(self.values)
                invalid[key] = value
                with self.assertRaises(deploy.DeploymentError) as raised:
                    deploy.settings(invalid, "123456789012", "abc1234")
                self.assertNotIn(self.values["ADMIN_SECRET"], str(raised.exception))

    def test_duplicate_env_key_fails(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / ".env"
            source.write_text("PROJECT_NAME=One\nPROJECT_NAME=Two\n")
            with self.assertRaises(deploy.DeploymentError):
                deploy.parse_env(source)

    def test_state_bucket_rejects_wrong_owner_and_missing_protection(self):
        with patch.object(deploy.subprocess, "run", return_value=Mock(returncode=1, stderr="403 Forbidden")):
            with self.assertRaisesRegex(deploy.DeploymentError, "owned"):
                deploy.bucket_exists("state-bucket", "123456789012")
        responses = iter([
            json.dumps({"ServerSideEncryptionConfiguration": {"Rules": [{"ApplyServerSideEncryptionByDefault": {"SSEAlgorithm": "AES256"}}]}}),
            json.dumps({"Status": "Enabled"}),
            json.dumps({"PublicAccessBlockConfiguration": {"BlockPublicAcls": True, "IgnorePublicAcls": True, "BlockPublicPolicy": False, "RestrictPublicBuckets": True}}),
        ])
        with patch.object(deploy, "bucket_exists", return_value=True), patch.object(deploy, "call", side_effect=lambda *args, **kwargs: next(responses)):
            with self.assertRaisesRegex(deploy.DeploymentError, "public access"):
                deploy.verify_bucket("state-bucket", "123456789012")

    def test_first_state_bucket_is_created_by_checked_in_terraform(self):
        with patch.object(deploy, "bucket_exists", return_value=False), \
             patch.object(deploy, "verify_bucket") as verify, \
             patch.object(deploy, "call") as call:
            deploy.ensure_bucket("arta-tfstate-123456789012-eu-west-2", "eu-west-2", "123456789012")
        self.assertEqual(call.call_count, 2)
        self.assertEqual(call.call_args_list[0].args[0][:2], ["terraform", "init"])
        self.assertEqual(call.call_args_list[1].args[0][:2], ["terraform", "apply"])
        self.assertEqual(call.call_args_list[1].kwargs["cwd"], deploy.STATE_BOOTSTRAP)
        verify.assert_called_once()

    def test_preview_uses_checked_in_resources_with_only_local_state_backend(self):
        with tempfile.TemporaryDirectory() as directory:
            destination = Path(directory)
            deploy.prepare_preview_configuration(destination)
            source_files = sorted(path.name for path in deploy.TERRAFORM.glob("*.tf"))
            self.assertEqual(sorted(path.name for path in destination.glob("*.tf")), source_files)
            for name in source_files:
                original = (deploy.TERRAFORM / name).read_text()
                expected = original.replace('backend "s3" {}', 'backend "local" {}')
                self.assertEqual((destination / name).read_text(), expected)
            self.assertEqual(
                (destination / ".terraform.lock.hcl").read_bytes(),
                (deploy.TERRAFORM / ".terraform.lock.hcl").read_bytes(),
            )


if __name__ == "__main__":
    unittest.main()
