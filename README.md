# S3 bucket backup/restore

[![Artifact Hub](https://img.shields.io/endpoint?url=https://artifacthub.io/badge/repository/bucket-backup-restore)](https://artifacthub.io/packages/search?repo=bucket-backup-restore)
[![security-scan](https://github.com/abohatyrenko/bucket-backup-restore/actions/workflows/security-scan.yml/badge.svg)](https://github.com/abohatyrenko/bucket-backup-restore/actions/workflows/security-scan.yml)

Backups of an S3-compatible bucket (DigitalOcean Spaces, AWS S3, Cloudflare R2, MinIO, ... or any other
[rclone remote](https://rclone.org/overview/)) into dated, optionally encrypted `tar.gz` archives in another
bucket, and restore from them. Ships as a Docker image and a Helm chart that runs backups as a Kubernetes CronJob.

Features:

- verified: the file count of every archive is checked, uploads and restores are compared by checksum
- optional client-side encryption with [age](https://age-encryption.org), retention
- hard to misuse: a restore needs an explicit confirmation, an empty source bucket fails the backup
- Slack notifications and heartbeat pings (healthchecks.io, Better Stack, Cronitor, ...)
- AWS credentials from env vars or the default credential chain (IRSA, EKS Pod Identity, instance profile, ...)
- non-root, read-only root filesystem friendly image for `linux/amd64` and `linux/arm64`

Limitations:

- every backup is a full copy; for hundreds of GB and more, consider provider-side replication with versioning or
  `rclone sync --backup-dir` instead
- the bucket and its archive must fit on the local disk, about 2x the bucket size
- object metadata and ACLs are not kept, see [Restoring](#restoring)

## Usage

### Kubernetes

Minimal `values.yaml`:

```yaml
backup:
  schedule: "0 2 * * *"
env:
  SOURCE: s3://my-bucket
  DESTINATION: s3://my-backups/buckets
  BACKUP_NAME: my-bucket
  AWS_REGION: eu-central-1
secrets: # or existingSecret, or IRSA
  AWS_ACCESS_KEY_ID: ...
  AWS_SECRET_ACCESS_KEY: ...
workDir:
  sizeLimit: 10Gi # about 2x the bucket size
```

```sh
helm upgrade --install my-backup oci://ghcr.io/abohatyrenko/charts/bucket-backup-restore -f values.yaml
```

Restores, other providers and all values: [chart README](helm/README.md).

### Docker

```sh
docker run --rm \
  -e SOURCE=s3://my-bucket \
  -e DESTINATION=s3://my-backups/buckets \
  -e BACKUP_NAME=my-bucket \
  -e AWS_ACCESS_KEY_ID=... -e AWS_SECRET_ACCESS_KEY=... -e AWS_REGION=eu-central-1 \
  abohatyrenko/bucket-backup-restore backup
```

### Other providers

When the source and the destination are with different providers or accounts, define an rclone remote for one of
them, here `spaces`. Either mount an [rclone.conf](rclone_example.conf):

```sh
  -v ~/.config/rclone/rclone.conf:/config/rclone/rclone.conf:ro \
  -e SOURCE=spaces:my-bucket \
```

or use environment variables only:

```sh
  -e SOURCE=spaces:my-bucket \
  -e RCLONE_CONFIG_SPACES_TYPE=s3 \
  -e RCLONE_CONFIG_SPACES_PROVIDER=DigitalOcean \
  -e RCLONE_CONFIG_SPACES_ENDPOINT=fra1.digitaloceanspaces.com \
  -e RCLONE_CONFIG_SPACES_ACCESS_KEY_ID=... \
  -e RCLONE_CONFIG_SPACES_SECRET_ACCESS_KEY=... \
```

### Commands

| Command | Description |
|---|---|
| `backup` | Archive `SOURCE` and upload it to `DESTINATION` |
| `restore [file]` | Restore the latest backup (or the given file name, or a full `remote:path` / `s3://` path) into `RESTORE_TARGET` |
| `list [name]` | List backups of `BACKUP_NAME` (or the given name), oldest first |

The script also runs outside Docker; it needs `bash`, `rclone`, GNU `tar`, `pigz`, `curl` and, for encryption, `age`.

### Configuration

**Source and destination**

| Variable | Default | Description |
|---|---|---|
| `SOURCE` | (required) | Bucket to back up, e.g. `spaces:my-bucket` or `spaces:my-bucket/images` |
| `DESTINATION` | (required) | Where archives are stored, e.g. `s3://my-backups/buckets` or `backup:my-backups/buckets` |
| `BACKUP_NAME` | (required) | Name of the backup set: archives are stored as `DESTINATION/<BACKUP_NAME>/<BACKUP_NAME>-<YYYYmmddTHHMMSSZ>.tar.gz[.age]` |
| `S3_ENDPOINT` | AWS | For `s3://` paths outside AWS, e.g. `https://fra1.digitaloceanspaces.com` |
| `S3_PROVIDER` | `AWS`, or `Other` with `S3_ENDPOINT` | rclone [S3 provider](https://rclone.org/s3/#s3-provider) for `s3://` paths |
| `AWS_REGION` | | Region for `s3://` paths |
| `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` | | Credentials for `s3://` paths, optional (see below) |
| `RCLONE_CONFIG` | `/config/rclone/rclone.conf` | rclone config file. Optional when remotes come from `RCLONE_CONFIG_<REMOTE>_*` variables |
| `RCLONE_<FLAG>` | | Any [rclone flag](https://rclone.org/flags/), e.g. `RCLONE_TRANSFERS=16`, `RCLONE_BWLIMIT=10M`, `RCLONE_TPSLIMIT=20`, `RCLONE_EXCLUDE=cache/**` |

All paths are [rclone paths](https://rclone.org/docs/#syntax-of-remote-paths) (`remote:bucket/path`) or
`s3://bucket/path`. All `s3://` paths share one set of AWS credentials and `S3_ENDPOINT`.

Without `AWS_ACCESS_KEY_ID`, any other [AWS credential source](https://docs.aws.amazon.com/sdkref/latest/guide/standardized-credentials.html)
works (IRSA, shared credentials file, ...). With `S3_ENDPOINT` the EC2 instance profile is off
(`AWS_EC2_METADATA_DISABLED=true`) unless set otherwise.

**Backup**

| Variable | Default | Description |
|---|---|---|
| `BACKUP_KEEP_DAYS` | `0` (keep all) | Delete backups older than N days after a successful backup |
| `BACKUP_ALLOW_EMPTY` | `false` | Allow backups of a source without files (usually means a wrong `SOURCE` or credentials) |
| `AGE_RECIPIENTS` | | age public key(s), comma or space separated. When set, backups are encrypted |

Retention never deletes the newest backup. A failed deletion is reported to the log and Slack, the backup still
counts as successful.

**Restore**

| Variable | Default | Description |
|---|---|---|
| `RESTORE_TARGET` | (required) | Where to restore to, e.g. `spaces:my-bucket-restored` (can be the original bucket) |
| `RESTORE_CONFIRM` | (required) | Must equal `RESTORE_TARGET` |
| `RESTORE_DELETE` | `false` | Also delete files in the target that are not in the backup (`rclone sync` instead of `rclone copy`) |
| `AGE_IDENTITY` / `AGE_IDENTITY_FILE` | | age secret key (content or file path) to decrypt `.age` backups |

**Notifications, other**

| Variable | Default | Description |
|---|---|---|
| `SLACK_WEBHOOK_URL` | | Slack incoming webhook |
| `NOTIFY_ON` | `failure` | `failure`, `always` or `never` |
| `HEARTBEAT_URL` | | Pinged after every successful backup. Use a dead man's switch to get alerted when backups stop running at all |
| `HEARTBEAT_FAIL_URL` | | Pinged when a backup fails, e.g. `https://hc-ping.com/<uuid>/fail` |
| `WORK_DIR` | `/tmp/bucket-backup-restore` | Scratch space; needs room for the bucket **and** its archive (about 2x the bucket size) |

### Encryption

```sh
docker run --rm --entrypoint age-keygen abohatyrenko/bucket-backup-restore
# Public key: age1...        -> AGE_RECIPIENTS for backups
# AGE-SECRET-KEY-1...        -> AGE_IDENTITY for restores, store it somewhere safe outside the cluster
```

Only the public key is needed to make backups, so a compromised backup job cannot read old backups.

### Restoring

```sh
docker run --rm \
  -e DESTINATION=s3://my-backups/buckets -e BACKUP_NAME=my-bucket \
  -e RESTORE_TARGET=s3://my-bucket-restored -e RESTORE_CONFIRM=s3://my-bucket-restored \
  -e AWS_ACCESS_KEY_ID=... -e AWS_SECRET_ACCESS_KEY=... -e AWS_REGION=eu-central-1 \
  abohatyrenko/bucket-backup-restore restore                 # latest
  # ...                                restore my-bucket-20261030T110000Z.tar.gz
```

Test your restores regularly, e.g. with a scheduled restore into a scratch bucket.

Archives contain the files and their modification times. Object metadata is not kept: on restore,
`Content-Type` is derived from the file extension, and ACLs come from the target remote settings
(e.g. `acl = public-read` in rclone.conf for a public CDN bucket).

## Recommendations for production

- Store backups with another provider or at least in another account / region than the source.
- Enable versioning and Object Lock (or at least a lifecycle rule) on the destination bucket, and give the backup
  credentials only `s3:PutObject`, `s3:GetObject`, `s3:ListBucket` (+ `s3:DeleteObject` if `BACKUP_KEEP_DAYS` is used).
- Use read-only credentials for the source bucket in backup jobs.
- Set `HEARTBEAT_URL` or alert on failed Kubernetes Jobs (e.g. `kube_job_status_failed` from kube-state-metrics).

## What is tested

CI runs [`test/e2e.sh`](test/e2e.sh) on amd64 and arm64 against an S3-compatible server
([SeaweedFS](https://github.com/seaweedfs/seaweedfs)): backups, restores compared with the source, retention,
notifications, failure cases, and restoring a backup made by the previous release.

The image is scanned with [Trivy](https://trivy.dev) before it is published. The published image is rescanned every
week, and a patch version is released automatically when a rebuild fixes critical or high vulnerabilities.

Not tested yet (should work, feedback welcome): DigitalOcean Spaces, AWS S3, Cloudflare R2 and other hosted
storage, IRSA / EKS Pod Identity.

## Development

```sh
docker build -t bucket-backup-restore .
test/e2e.sh   # see "What is tested" above
```

rclone is installed from Alpine packages, so the rclone version follows the Alpine release in the `Dockerfile`.

Releases: see [`scripts/release.sh`](scripts/release.sh).

## License

[MIT](LICENSE)
