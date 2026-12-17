# Oxbow backend

One backend serves one independently owned project. For the fastest local setup, use the [repository quick start](../README.md#deploy-a-local-backend). It runs PostgreSQL and keeps uploaded photograph bytes in a host `config/` folder. The [API contract](../api/openapi.yaml) describes capture and retry behavior.

## Run locally with Docker Compose

From the repository root, follow the [quick start](../README.md#deploy-a-local-backend)
to create `config/.env`, `config/db/`, and `config/images/`, then run
`docker compose --env-file config/.env up --build -d api database`. Check
`http://127.0.0.1:3000/api/v1/project`. Keep the Compose project name and
`config/` folder during updates. The [self-hosting guide](../docs/self-hosting.md)
explains private-network access, HTTPS for trusted remote users, and backups.

The supplied Compose deployment is for a project shared with people you trust.
It has no nudity check or public-edge WAF. The API validates settings at
startup in [`src/config.ts`](src/config.ts).

The quick start runs only the API and database. To align repeat photos locally,
set `STABILISATION_ENABLED=true` and `STABILISATION_DEFAULT=sift_similarity` in
`config/.env`, then run `docker compose --env-file config/.env up --build -d` from the repository root to
start the alignment worker too.

### Upload and photo settings

- `PHOTO_STORAGE=filesystem` keeps exact uploaded photo bytes in
  `config/images/`. Back up the database and photos together.
- `PROJECT_DAILY_UPLOAD_COUNT`, `PROJECT_DAILY_UPLOAD_BYTES`,
  `SPOT_DAILY_UPLOAD_COUNT`, and `SPOT_DAILY_UPLOAD_BYTES` are UTC daily limits.
  The supplied deployment examples allow 24 uploads or 120 MiB per project
  and 12 uploads or 60 MiB per spot each day. Set a limit to `0` to disable it.
  They are shared through PostgreSQL; a
  rejected upload returns `429` with `Retry-After`.
- `SPOT_MIN_PUBLICATION_INTERVAL_SECONDS` defaults to `3600` (one hour);
  `0` disables it. A visitor who publishes another photo at the same spot too
  soon gets `429` with `Retry-After`. Cancelling an unpromoted review stage
  frees its daily upload allowance. Verified administrators bypass these
  limits and the per-spot interval. `GET /api/v1/spots/:spotId/capture-availability`
  reports `retryAfterSeconds` so the app can explain the wait before opening
  the camera. Uploads still check the interval in case another visitor
  publishes in the meantime.
- `UPLOAD_IMAGE_COMPRESSION=true` tells Oxbow to upload a
  capture-scoped JPEG. `UPLOAD_IMAGE_MAX_EDGE` defaults to `2560` pixels and
  `UPLOAD_IMAGE_QUALITY` to `85`. The original remains on the phone. When
  compression is enabled, the API enforces the maximum edge and an 8 MiB
  upload byte limit. Set `UPLOAD_IMAGE_MAX_BYTES` to change that byte limit;
  Render uses 5 MiB. Both direct uploads and review staging use these limits.
  The supplied local and AWS setups enable upload compression by default;
  setting `UPLOAD_IMAGE_COMPRESSION=false` disables these extra bounds.
  Compose passes the compression settings from `config/.env` to the API.
  `DISPLAY_IMAGE_COMPRESSION=true` separately creates
  smaller JPEG viewing copies on request, without reducing upload or stored
  original bytes.

### Removal and aligned photos

`SPOT_REMOVAL_DAYS` defaults to `30` (allowed `1`–`3650`). Administrators can
mark a spot for removal, restore it before its stored deadline, or request
permanent deletion. Visitors cannot read a marked spot. Permanent cleanup
retries at startup and every minute. A purged spot cannot be restored in the
app; keep independent backups.

An administrator can also permanently delete an individual repeat photo.
The first photo anchors the spot and can only be removed with the whole spot.
The API hides a deleted repeat immediately, removes its stored original and
aligned images, and retains its ID as a tombstone so an old upload cannot
recreate it. Failed storage cleanup retries. Copies already saved on phones
remain there, but uploads to a removed spot are cancelled.

The Android app requests **built-in WebP quality 90** viewing copies
for ready aligned photos; there is no WebP quality setting to enable. This
reduces transfer size without replacing the stored upload. In a five-photo
pilot, the aligned images totalled 3.2 MB as WebP 90 versus 21.1 MB as PNG.
On a Pixel 6 over 4G, a fresh app loaded the WebP view in about 6.3 seconds
with the server encoding cache warm. A previous PNG view took about 11.5
seconds to become usable; an earlier cold visit took about 45 seconds. The
conditions were not identical, so these are observations, not promised times.

### Nudity checks on AWS

Both supplied AWS stacks enable Amazon Rekognition's `DetectModerationLabels`
for visitor uploads. **The supplied local Compose deployment does not run this
check.** It is intended for trusted users on a private network; setting
`NUDITY_CHECK_ENABLED=true` in its `config/.env` does not enable scanning. Verified
administrator uploads bypass the AWS check.

On AWS, the API checks a small temporary derivative at a 90% label-confidence
threshold without changing the captured original. A flagged photo is rejected
with `photo_flagged`, its temporary review copy is removed, and the app asks
for another photo. If Rekognition is unavailable, publication waits for a
retry. Review-stage uploads are checked again at confirmation, so
[per-image charges](https://aws.amazon.com/rekognition/pricing/) may apply
twice. Label confidence is not an accuracy guarantee; test representative
photos before relying on it.

## Deploy a project on AWS

### Low-cost micro deployment (default)

The [micro Terraform stack](../infra/aws-micro/README.md) runs PostgreSQL,
the API, an optional alignment worker, and HTTPS on one `t4g.micro`. Uploaded
photos and daily database dumps use separate private S3 buckets. This avoids
an always-on load balancer and Aurora, but the 1 GiB instance has limited
headroom and no automatic scaling.

1. Install Terraform 1.11 or newer, AWS CLI, Docker with `buildx`, and Python
   3. Check the target account with `aws sts get-caller-identity` and choose a
   project subdomain.
2. In a private root `.env`, set `PROJECT_NAME`, `ADMIN_SECRET`, `AWS_REGION`,
   `AWS_PROJECT_SLUG`, and `PROJECT_DOMAIN`. Set `STABILISATION_ENABLED=true`
   for aligned photos; choose upload compression and quotas as needed. The
   default is `t4g.micro` with a 30 GiB disk. The instance generates its own
   PostgreSQL password; Compose's `POSTGRES_PASSWORD` is not used there.
3. From a committed branch, run `scripts/deploy-aws-micro-project plan` and
   review it before `scripts/deploy-aws-micro-project apply`. If the Terraform
   state bucket is absent, bootstrap [`infra/aws/state`](../infra/aws/state/)
   first or let `apply` create it. The command builds ARM64 images and
   configures the instance through Systems Manager.
4. Point a DNS-only A record for `PROJECT_DOMAIN` at the printed public IP.
   `ROUTE53_ZONE_ID` lets Terraform create the record instead. Once the
   instance gets its HTTPS certificate, check `/health/ready` and
   `/api/v1/project`. `scripts/deploy-aws-micro-project status` shows its IP
   again.

For updates, keep the slug, domain, state key, photo bucket, database name,
and admin secret stable; saved phone projects depend on the backend
installation ID. Review `plan` before each `apply`. See the
[micro operator notes](../infra/aws-micro/README.md#deploy-from-the-repository-root)
when reusing AWS resources. To move a Compose project, follow the
[sealed-backup import guide](../docs/operations/compose-to-aws-micro.md).

### Cost and capacity

**The instance, disk, and public IP charge continuously**, even when the app
is idle. For one `t4g.micro` in London, the 11 December 2026 list-price
estimate used 730 hours per month:

| Always-on item | Approximate monthly cost |
| --- | ---: |
| EC2 `t4g.micro` | $6.86 |
| 30 GiB gp3 disk | $2.78 |
| One public IPv4 address | $3.65 |

Add S3 photos and versions, database backups, ECR images, Secrets Manager,
storage requests, and transfer beyond the account's allowance. A rarely used
project with about 1 GiB of photos was estimated at **$14–16/month before tax**
(about **£13–15 with 20% UK VAT** at $1.30/£). This is not a spending cap.
Check current [EC2](https://aws.amazon.com/ec2/pricing/on-demand/),
[EBS](https://aws.amazon.com/ebs/pricing/),
[IPv4](https://aws.amazon.com/vpc/pricing/),
[S3](https://aws.amazon.com/s3/pricing/), and
[Secrets Manager](https://aws.amazon.com/secrets-manager/pricing/) prices for
your region. AWS's first [100 GB of monthly internet transfer](https://aws.amazon.com/about-aws/global-infrastructure/global-network/faqs/)
is shared across the account.

The micro earns CPU credits while idle and spends them on bursts. Sustained
excess CPU in Unlimited mode can add charges. Memory has no credits: large
photos or concurrent requests can exhaust its 1 GiB of RAM, and one worker
processes alignments serially. In a short pilot with 10 spots and 40
observations, the worker's sampled peak was 229 MiB, available host memory
fell as low as 202 MiB, and swap peaked at 77 MiB. Six new alignments
completed without a new failure. These are observations, not a capacity
promise. Monitor memory, swap, backlog, CPU credits, and billing before
inviting many users.

### Managed Fargate alternative

The [Fargate stack](../infra/aws/README.md) uses ECS Fargate, an HTTPS load
balancer, and Aurora Serverless v2. Choose it when the micro's capacity or
recovery model is insufficient. The API and load balancer charge while idle;
an enabled alignment worker keeps Aurora awake. WAF is on by default and also
adds charges unless `AWS_ENABLE_IP_RATE_LIMIT=false`. Review current
[Fargate](https://aws.amazon.com/fargate/pricing/),
[load balancer](https://aws.amazon.com/elasticloadbalancing/pricing/),
[Aurora](https://aws.amazon.com/rds/aurora/pricing/), and
[WAF](https://aws.amazon.com/waf/pricing/) prices before applying. A budget
alert warns about account-wide spending but does not stop resources.

Keep the root `.env` and add `AWS_REGION`, `AWS_PROJECT_SLUG`,
`PROJECT_DOMAIN`, and `BUDGET_EMAIL`. Set `STABILISATION_ENABLED=true` for
alignment. `STABILISATION_ONLY_DEFAULT=false` starts visitors with every
published photo visible; `true` requires an enabled aligned
`STABILISATION_DEFAULT`. Once a visitor changes the app's filter, that saved
choice takes precedence across projects. Optional settings include
`MONTHLY_BUDGET_USD`, `AWS_MAX_INSTANCES`, `AWS_MAX_ACU`, daily upload limits,
and `ROUTE53_ZONE_ID`.

Run `scripts/deploy-aws-project plan`, then `apply`. External DNS requires
the two printed CNAME checkpoints for certificate validation and the load
balancer. Run `status` and check `https://<PROJECT_DOMAIN>/api/v1/project`.
For an existing Compose project, follow the
[Compose-to-AWS guide](../docs/operations/compose-to-aws.md).

## Verify and back up

After the first deployment, check `/health/ready`, project discovery, one JPEG upload and identical retry, the original image checksum, `429` and `Retry-After` if limits are enabled, and the display endpoint. The live deployment and DNS must be tested in your AWS account; Terraform validation alone cannot verify them.

Both AWS stacks keep uploaded photos in versioned S3 storage and expire temporary stages after seven days. The micro runs a daily PostgreSQL dump to S3 with 30-day retention; verify its timer and a backup object after deployment. Aurora in the Fargate stack retains automated backups for seven days. Before an upgrade or teardown, copy the whole photo bucket including versions and take a separate database backup. The [Docker backup guide](../docs/operations/backup-restore.md) applies only to local filesystem storage. Both stacks protect their data resources from routine `terraform destroy`; see the [micro](../infra/aws-micro/README.md) and [Fargate](../infra/aws/README.md) operator notes.

## Develop and test

Install Node **24** and Docker. From the repository root, start a disposable PostgreSQL **16** database, then run the backend checks:

```sh
docker run -d --name oxbow-test-db \
  -e POSTGRES_PASSWORD=rewilding_test -e POSTGRES_DB=rewilding_test \
  -p 127.0.0.1:55439:5432 postgres:16-alpine
cd backend
npm ci
npm run format:check
npm run typecheck
npm run lint
npm test
npm run build
cd ..
docker rm -f oxbow-test-db
```

Tests use `TEST_DATABASE_URL` when set. Schema changes go in a new numbered migration; startup serializes migrations with a PostgreSQL advisory lock. Follow the [code style guide](../docs/code-style.md) and update the [OpenAPI contract](../api/openapi.yaml) when wire behavior changes.

## Moderating project photos

Upgrade the backend and apply migration 013 before distributing the new app.
Back up the database and photos first. Use the matching backend version to
restore an older backup, then upgrade. Older servers cannot receive reports.

Assign an administrator to check **Project settings → Reported photos**
regularly and respond promptly. The queue shows the oldest 50 reported photos
first. Duplicate reasons are combined. Review the image and reasons, then
dismiss unfounded reports or act on abuse. Use **Block uploads** before
removing content if needed. Blocking leaves the report open for review.
Deleting a repeat photo is permanent. Removing a first photo hides the whole
spot and starts the usual spot removal period. A restored spot can bring
unresolved reports back into the queue.

The app’s photo menu lets viewers report or hide a photo or an identified
contributor. Hiding applies only to this device. Administrators can review
and lift project upload blocks under **Project settings → Blocked users**.

Upgrading requires a matching client. Staging, confirmation, direct uploads
and reports require a lowercase UUIDv4 in the `X-Oxbow-Contributor` header.
Only its SHA-256 digest is public. The server rejects reports against the
same contributor ID. An upload block still allows reporting other users.
The app sends the UUID during camera checks too. Browsing and ordinary
access discovery remain available without a token.

This identifies an installation within a project. There is no account.
A new token creates a new identity. Blocks from earlier test builds still
refer to their former IDs. Older photos without an ID support individual
moderation only. Keep a public contact route available for concerns about
project operators or older servers.
