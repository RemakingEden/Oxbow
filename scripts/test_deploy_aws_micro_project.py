import unittest

from scripts import deploy_aws_micro_project as deploy


class DeployAwsMicroProjectTests(unittest.TestCase):
    def setUp(self):
        self.values = {
            "COMPOSE_PROJECT_NAME": "meadow",
            "AWS_REGION": "eu-west-2",
            "PROJECT_DOMAIN": "photos.example.org",
            "ADMIN_SECRET": "a" * 64,
            "PROJECT_NAME": "Meadow",
        }

    def test_defaults_choose_micro_and_keep_secret_out_of_instance_command(self):
        terraform, runtime = deploy.settings(self.values, "123456789012", "abc1234")
        self.assertEqual(terraform["instance_type"], "t4g.micro")
        self.assertEqual(terraform["root_volume_gib"], "30")
        self.assertEqual(runtime["STATE_KEY"], "projects/meadow/micro/terraform.tfstate")
        self.assertEqual(runtime["ACTIVE_DB_NAME"], "arta")
        self.assertEqual(runtime["SPOT_MIN_PUBLICATION_INTERVAL_SECONDS"], "3600")
        self.assertEqual(runtime["SPOT_REMOVAL_DAYS"], "30")
        self.assertEqual(runtime["UPLOAD_IMAGE_COMPRESSION"], "true")
        self.assertEqual(runtime["UPLOAD_IMAGE_MAX_BYTES"], "8388608")
        self.assertEqual(runtime["STABILISATION_ONLY_DEFAULT"], "false")
        self.assertNotIn("ADMIN_SECRET", runtime)
        self.assertNotIn("admin_secret", runtime)
        self.assertEqual(terraform["admin_secret"], "a" * 64)

    def test_stabilised_only_default_reaches_runtime_and_requires_a_method(self):
        self.values.update({
            "STABILISATION_ENABLED": "true",
            "STABILISATION_DEFAULT": "sift_similarity",
            "STABILISATION_ONLY_DEFAULT": "true",
        })
        _, runtime = deploy.settings(self.values, "123456789012", "abc1234")
        self.assertEqual(runtime["STABILISATION_ONLY_DEFAULT"], "true")
        self.values["STABILISATION_DEFAULT"] = "original"
        with self.assertRaisesRegex(deploy.DeploymentError, "STABILISATION_ONLY_DEFAULT"):
            deploy.settings(self.values, "123456789012", "abc1234")

    def test_existing_project_keeps_its_bucket_and_state(self):
        self.values.update({
            "AWS_PROJECT_SLUG": "legacyproject",
            "AWS_MICRO_STATE_KEY": "experiments/legacyproject-micro/terraform.tfstate",
            "AWS_MICRO_EXISTING_VPC_ID": "vpc-123",
            "AWS_MICRO_EXISTING_PUBLIC_SUBNET_ID": "subnet-123",
            "AWS_MICRO_EXISTING_PHOTO_BUCKET_NAME": "original-photo-bucket",
            "AWS_MICRO_EXISTING_ADMIN_SECRET_NAME": "example-legacyproject/admin-secret",
            "AWS_MICRO_BACKUP_BUCKET_NAME": "example-legacyproject-db-backups-123456789012-eu-west-2",
            "AWS_ACTIVE_DB_NAME": "legacy_final_20261208",
            "AWS_MICRO_EXPECTED_INSTALLATION_ID": "11111111-1111-4111-8111-111111111111",
        })
        terraform, runtime = deploy.settings(self.values, "123456789012", "abc1234")
        self.assertEqual(terraform["existing_photo_bucket_name"], "original-photo-bucket")
        self.assertEqual(terraform["existing_admin_secret_name"], "example-legacyproject/admin-secret")
        self.assertEqual(terraform["backup_bucket_name"], "example-legacyproject-db-backups-123456789012-eu-west-2")
        self.assertEqual(runtime["STATE_KEY"], "experiments/legacyproject-micro/terraform.tfstate")
        self.assertEqual(runtime["ACTIVE_DB_NAME"], "legacy_final_20261208")
        self.assertEqual(runtime["EXPECTED_INSTALLATION_ID"], "11111111-1111-4111-8111-111111111111")

    def test_invalid_infrastructure_or_image_settings_fail_before_apply(self):
        for key, value in (
            ("AWS_MICRO_STATE_KEY", "../wrong.tfstate"),
            ("AWS_MICRO_INSTANCE_TYPE", "t4g.nano"),
            ("AWS_MICRO_ROOT_VOLUME_GIB", "10"),
            ("AWS_ACTIVE_DB_NAME", "unsafe-name"),
            ("AWS_MICRO_EXPECTED_INSTALLATION_ID", "not-a-uuid"),
            ("SPOT_REMOVAL_DAYS", "0"),
            ("SPOT_MIN_PUBLICATION_INTERVAL_SECONDS", "604801"),
            ("STABILISATION_DEFAULT", "sift_similarity"),
        ):
            with self.subTest(key=key):
                invalid = dict(self.values, **{key: value})
                with self.assertRaises(deploy.DeploymentError) as result:
                    deploy.settings(invalid, "123456789012", "abc1234")
                self.assertNotIn(self.values["ADMIN_SECRET"], str(result.exception))
        self.values["AWS_MICRO_EXISTING_VPC_ID"] = "vpc-123"
        with self.assertRaisesRegex(deploy.DeploymentError, "both"):
            deploy.settings(self.values, "123456789012", "abc1234")


if __name__ == "__main__":
    unittest.main()
