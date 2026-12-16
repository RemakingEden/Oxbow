# Managed AWS project stack

This Terraform stack runs a project on ECS Fargate, Aurora Serverless v2,
and S3. Run it through [`scripts/deploy-aws-project`](../../scripts/deploy-aws-project)
from the repository root; the [backend guide](../../backend/README.md#managed-fargate-alternative)
has the operator steps. To import a Compose backup, follow the
[Compose-to-AWS guide](../../docs/operations/compose-to-aws.md).

## State and secrets

The checked-in [`state/`](state/) bootstrap creates an encrypted, versioned S3
state bucket on its first `apply`. It uses a local, ignored
`infra/aws/state/terraform.tfstate` during bootstrap; keep a private backup
of that file. Later project plans use S3 state with lock files. The first
`plan`, before the bucket exists, uses a disposable local-state preview.
Protect access to both state locations.

`ADMIN_SECRET` enters Terraform through an ephemeral input and a Secrets
Manager write-only value, keeping its plaintext out of state and plans.
Increase `ADMIN_SECRET_VERSION` whenever you change it. Aurora generates its
own database password in Secrets Manager; ECS supplies both secrets to the
API task.

## Data and network layout

- The private S3 photo bucket is encrypted and versioned. Originals have no
  expiry rule; `staging/`, `reviews/`, and migration staging expire after seven
  days.
- Aurora runs in private subnets. Fargate tasks use public subnets and public
  IPs to reach ECR and AWS service APIs without a NAT gateway. Only the load
  balancer can connect to the tasks, and only the API security group can
  connect to Aurora. An S3 gateway endpoint carries photo traffic.
- The load balancer serves HTTPS with an ACM certificate. Without
  `ROUTE53_ZONE_ID`, run `dns-records` to get the external DNS validation and
  target CNAMEs. With a zone ID, Terraform requires a public zone containing
  the project subdomain.

`AWS_ACTIVE_DB_NAME` selects the API and worker database. Its default,
`arta`, is the existing internal database name. The one-off migration task
is defined in Terraform but runs only when `scripts/import-aws-project run`
starts it.

## Running cost and limits

With alignment disabled, one API task and the load balancer stay on. Aurora
may pause after five idle minutes: the load balancer health check does not
query PostgreSQL, although review cleanup wakes it hourly. Enabling
`STABILISATION_ENABLED` adds a worker task whose regular database polling
keeps Aurora active. The stack pins Aurora PostgreSQL 16.15; check zero-ACU
support and engine availability outside London before deploying. Terraform
uses AWS's regional dual-stack CloudWatch Logs endpoint for control-plane
calls.

`AWS_MAX_INSTANCES` and `AWS_MAX_ACU` cap capacity. `MONTHLY_BUDGET_USD`
sends account-wide alerts at 80% actual and 100% forecast spend; it does not
stop resources. `AWS_ENABLE_IP_RATE_LIMIT=true` enables a charged WAF rule
at 1,000 requests per five minutes per IP by default. Set it to `false` to
turn WAF off. Shared IPs share the allowance, including administrators.
PostgreSQL quotas can separately limit daily project and spot upload counts
and bytes.

## Recovery and validation

Terraform blocks routine deletion of the photo bucket, Aurora cluster and
instance, and ECR repository. Allow for ACM validation and DNS propagation,
then check HTTPS before sharing the project address.

`terraform validate` checks syntax and provider schema. It cannot prove
regional Aurora availability, billing, DNS, or live upload and restart
behavior. Check those on the deployed project.

## Tear down a project

Stopping Fargate tasks does not remove the load balancer, database, versioned
photos, ECR images, secret, network, certificate, logs, budget, or Terraform
state. To remove a project deliberately:

1. Keep its private `.env` and record its installation ID, Terraform state key
   (`projects/<slug>/terraform.tfstate` by default), photo bucket, ECR
   repository, and database identifiers. Take a final Aurora
   snapshot and copy every photo version you need to keep. Verify those backups.
2. Copy this stack's Terraform files and lock file to a temporary directory.
   In that copy, set each `prevent_destroy` to `false`, enable S3
   `force_destroy` and ECR `force_delete`, and disable Aurora deletion
   protection. Configure the temporary directory with the **same** S3 state
   key and project variables. Review `terraform plan -destroy`; every resource
   must belong to this project. Leave the protected repository files unchanged.
3. Remove all photo bucket object versions and delete markers and all ECR
   images before `terraform destroy`. Terraform can use the old deletion
   settings stored in state despite changes to the temporary files. If
   destruction stops on a nonempty bucket or repository, clear it and repeat.
   Check that `terraform state list` is empty.
4. Remove any unneeded manual Aurora snapshots and old ECS task definitions
   belonging to this project. Verify that its database, ECS services and
   cluster, load balancer, network, S3 bucket, ECR repository, and other named resources are
   gone. Only then remove all versions of its state key and `.tflock` key from
   the shared state bucket. Keep every other project's resources and state.
