# AWS micro project stack

This stack is for a small, independently owned Oxbow project. It keeps PostgreSQL, the API, one optional alignment worker, and Caddy HTTPS on one ARM64 EC2 instance. Uploaded photos live in private, versioned S3 storage. Use the [backend deployment guide](../../backend/README.md#low-cost-micro-deployment-default) for the operator path and cost estimate; the existing [Fargate stack](../aws/README.md) remains available for larger workloads.

## Deploy from the repository root

Use a committed backend revision, Terraform 1.11 or newer, AWS CLI, Docker `buildx`, and Python 3. Add these values to a private root `.env` (or pass `--env-file` to the command):

```dotenv
COMPOSE_PROJECT_NAME=my-field-project
AWS_PROJECT_SLUG=my-field-project
AWS_REGION=eu-west-2
PROJECT_DOMAIN=photos.example.org
PROJECT_NAME=My Field Project
ADMIN_SECRET=<64-hex-character-secret>
STABILISATION_ENABLED=true
STABILISATION_METHODS=sift_similarity,ecc_rigid,sift_perspective
STABILISATION_DEFAULT=sift_similarity
UPLOAD_IMAGE_COMPRESSION=true
UPLOAD_IMAGE_MAX_EDGE=2560
UPLOAD_IMAGE_QUALITY=85
```

Use `openssl rand -hex 32` to create the admin secret. Keep `.env` private. `ADMIN_SECRET` enters Terraform through an ephemeral input and a write-only Secrets Manager version, so it is absent from Terraform state. The PostgreSQL password is generated on the instance and stored in a root-only file on its encrypted disk. To rotate a new project's admin secret, change `ADMIN_SECRET` and increase `ADMIN_SECRET_VERSION` together. A project that reuses a retained Secrets Manager secret should keep that resource name in its private `.env`.

The Terraform state bucket is [`../aws/state/`](../aws/state/), shared with the Fargate deployment but with a distinct state key. Bootstrap that bucket before the first plan if it does not exist. Then run:

```sh
scripts/deploy-aws-micro-project plan
scripts/deploy-aws-micro-project apply
scripts/deploy-aws-micro-project status
```

`apply` creates the infrastructure, builds immutable ARM64 API and worker images, pushes them to ECR, and configures the instance through Systems Manager. It does not require SSH. A new project gets its own public VPC and subnet without a NAT gateway, S3 gateway endpoint, photo bucket, backup bucket, ECR repository, and admin secret. The stack defaults to `t4g.micro` and a 30 GiB gp3 root disk. `AWS_MICRO_INSTANCE_TYPE=t4g.small` or `t4g.medium` and `AWS_MICRO_ROOT_VOLUME_GIB` can be set before first deployment for more capacity. Increasing these later needs a reviewed Terraform plan and downtime.

For external DNS, point a DNS-only A record for `PROJECT_DOMAIN` at the `public_ip` printed after apply. Caddy obtains and renews its certificate once DNS resolves to that address. With `ROUTE53_ZONE_ID`, Terraform creates the A record. Check `/health/ready`, `/api/v1/project`, a real photo, and an upload retry before sharing the URL. The domain and installation identity must stay the same for saved phone projects.

## Tear down a project

The deployment command has no teardown mode. The instance, photo bucket,
backup bucket, ECR repository, and administrator secret are protected against
routine Terraform destruction. Stopping the instance still leaves its disk
and other resources. When a project is finished, back up any database and
photos you need to keep, then deliberately remove the entire stack:

1. Keep the project's private `.env` and record its state key
   (`projects/<slug>/micro/terraform.tfstate` by default), instance
   ID, root EBS volume ID, photo and backup bucket names, ECR repository, and
   secret name. Check that every name belongs to this project and that the
   backups are usable. Do not use another project's state key or resources.
2. Copy the Terraform files and lock file to a temporary directory. In that
   copy only, set each `prevent_destroy` to `false`, enable `force_destroy` on
   both S3 buckets and `force_delete` on ECR, and set the secret recovery
   window to `0`. Initialize it against the **same** S3 state key and supply
   the same Terraform variables as the deployment. Run `terraform plan
   -destroy` and confirm that it only removes this project. Keep
   the protected files in this repository unchanged.
3. Empty both buckets before destroying: remove **all versions and delete
   markers** from both the photo and backup buckets. Remove the project's
   ECR images. A provider can still use the old
   `force_destroy` and `force_delete` settings stored in state, so changing
   the temporary files alone may not empty them. Run `terraform destroy` from
   the temporary directory and repeat it after clearing any remaining
   objects. Check that its state list is empty.
4. The root volume has `delete_on_termination=false`. After the instance is
   terminated and that specific volume is detached, delete the volume.
   Verify that no project instance, volume, public IP, VPC, S3 bucket, or ECR
   repository remains. A force-deleted secret can still appear briefly with
   a `DeletedDate` while AWS finishes removing it.
5. Only after the state is empty, remove all versions and delete markers of
   this project's Terraform state key and `.tflock` key from the shared
   state bucket. Leave every other project's state untouched.

## What runs and what persists

Terraform owns the EC2 instance, EIP, security group, instance role, backup bucket, and any new VPC, photo bucket, ECR repository, and admin secret. The deployment command owns Docker containers and root-only runtime files on the instance. The API, worker, PostgreSQL, and proxy use Docker restart policies. PostgreSQL uses a named volume on the encrypted root disk; the instance has 1 GiB of swap. Port 22 is closed; only 80 and 443 are public. S3 access is limited to this project's photo and backup buckets.

The deploy command pulls new images before stopping the old API or worker. The worker gets up to two minutes to finish an alignment before it is stopped. API startup applies ordered migrations. A database switch requires `AWS_MICRO_EXPECTED_INSTALLATION_ID` and a matching identity in the existing target database; follow the [micro import guide](../../docs/operations/compose-to-aws-micro.md). The database volume and photo bucket are preserved during normal image updates.

The daily systemd timer takes a consistent PostgreSQL dump at 03:30 UTC, uploads it to the separate encrypted S3 backup bucket, and checks the uploaded byte count. The bucket expires backups after 30 days. Check `systemctl list-timers <slug>-db-backup.timer` on the instance and verify a `db/` object in the backup bucket. Stored uploads under `originals/` have no expiry rule; temporary `staging/`, `reviews/`, and `migration-staging/` objects expire after seven days. S3 versioning preserves overwritten photo objects and also adds storage charges.

The instance and data buckets have `prevent_destroy`. Its root EBS volume also has `delete_on_termination=false`, but Terraform does **not** automatically reattach that volume to a replacement instance. Plan a database restore from S3 before intentionally replacing the instance. Do not treat a successful Terraform plan as a tested restore.

This small server has no load balancer, Aurora, NAT gateway, or WAF by default. One alignment worker processes jobs serially; more uploads can queue. A `t4g.micro` has only 1 GiB of RAM and earns CPU burst credits at the instance's baseline rate. Sustained excess CPU in Unlimited mode can add charges; large photos or concurrent requests can exhaust memory or cause swap delays. Watch CPU credit balance, memory, swap, alignment backlog, and billing. The [backend guide](../../backend/README.md#cost-and-capacity) gives a pilot example and pricing categories. A budget alert, if separately configured, warns but does not cap charges.
