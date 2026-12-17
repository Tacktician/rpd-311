# Passport deployment quickstart

Use these scripts to install a Postman Passport proxy on a new EKS cluster in AWS. Then send test traffic through it and look at the audit console. This kit does not use the RPD 311 app. You can copy it out of this repository.

> **Status:** the EKS scenario was tested from start to finish on 2026-12-16 (apply, register, test, teardown). The ECS and EC2 scenarios are not written.

## What you need

- An AWS profile that can create IAM, VPC, EKS, S3 and ECR resources.
- These tools: `aws`, `terraform` (1.10 or later), `kubectl`, `helm` (3.8 or later), `openssl`, `jq`, `node`. Install `htpasswd` if you want the console.
- A Passport organization. Get the **Organization ID** (`org_…`) and the **registry key** from Org Settings in the Passport app. Do not put the key in a file or in a chat.
- The Passport CLI. Run `passport login`.
- A DNS name for the proxy. For a test, use a placeholder such as `passport.example.test`.

## Quickstart

1. **Set up.** Copy `.env.example` to `.env`. Fill in `AWS_PROFILE`, `PASSPORT_ORG_ID` and `PASSPORT_DATA_HOST`. Export `PASSPORT_REGISTRY_KEY` in your shell. Git ignores `.env`. A variable in your shell has priority over the file.
2. **Install.** Run `scenarios/eks-dedicated/up.sh`. Type the name when it asks. The cluster takes 15 to 20 minutes.
3. **Check the console.** Run `kubectl -n passport port-forward svc/passport-passport-mgmt 18081:8081`. Open `http://localhost:18081/console` (no slash at the end). The login is in `~/.passport-kit/<name>/console-credentials`.
4. **Register and test.** Run `core/02-register.sh`. Then run `core/03-test.sh`. It sends three calls through the proxy: a clean call, a call with a secret reference and a call with a made-up token.
5. **Look at the result.** Reload the console. The calls show after about one minute.
6. **Remove it.** Run `scenarios/eks-dedicated/down.sh`. See *Cost and cleanup*.

## What the scripts do

| Script | What it does |
|---|---|
| `core/01-trust-root.sh` | Makes the CA key and the reference key in `~/.passport-kit/<name>/keys`. It never overwrites them. `up.sh` runs it. |
| `scenarios/eks-dedicated/up.sh` | Creates the VPC, EKS cluster, IAM roles, S3 audit bucket and ECR repository. Then it installs the proxy with Helm. Secret detection and the console are on. |
| `core/02-register.sh` | In Passport: registers the proxy, a namespace, a resource group, a reference, an endpoint and a grant. In AWS: creates the secret `passport/demo-api-key` (made-up value). |
| `core/03-test.sh` | Sends the test calls. It uses its own CLI directory, so your `~/.passport` stays unchanged. |
| `scenarios/eks-dedicated/status.sh` | Shows the state of the cluster. It changes nothing. |
| `scenarios/eks-dedicated/down.sh` | Removes the Helm release, the load balancer, the cluster and the other Terraform resources. |

## Settings

Put these in `.env` (all are in `.env.example`). The Passport values are not Terraform variables, because Terraform writes variable values into its state file.

| Setting | Use |
|---|---|
| `PASSPORT_KIT_NAME` | Name for all resources. Default: `passport`. |
| `PASSPORT_SECRETS_KMS_KEY_ARN` | Your KMS key for Secrets Manager. The proxy role gets `kms:Decrypt` on it. |
| `PASSPORT_CREATE_KMS_KEY=1` | Make a new KMS key (rotation on). |
| `PASSPORT_ADMIN_ARNS` | More cluster admins (comma-separated IAM ARNs). |
| `PASSPORT_STS_ENDPOINT` | Use this if STS is off in your region. See *Known gaps*. |
| `PASSPORT_USE_MIRROR=1`, `PASSPORT_MIRROR_TAG` | Pull the proxy image from your ECR repository. Use a version tag, not `latest`. |

## Cost and cleanup

The cluster costs about **$0.21 each hour**. Run `down.sh` when you finish.

`down.sh` keeps the S3 audit bucket and the private keys on purpose. If you lose `reference-private-key.pem`, every secret reference stops working. To delete the audit data, set `PASSPORT_KIT_DELETE_AUDIT=1`.

`down.sh` does not remove these. Remove them by hand:

- The secret. Run `aws secretsmanager delete-secret --secret-id passport/demo-api-key --force-delete-without-recovery`. It costs about $0.40 each month.
- The Passport test objects. Their IDs are in `~/.passport-kit/<name>/ids.env`.

## Safety

- The scripts create or destroy nothing until you type the name.
- The scripts do not print secrets. Keys, state and the console login are in `~/.passport-kit/<name>/` (mode 600). Keep this folder private.
- Detection only observes. It records the type of a secret and a 4-character fingerprint. It never records the value. It never blocks a request.

## Known gaps

- **Developer access.** Developer CLIs need `/ca.pem` and `/issue-cert` from the management port. This port is private. To publish it, the chart needs cert-manager and an ingress controller. The kit does not add them. The kit also does not invite developers or install their CLIs.
- **DNS and TLS.** `up.sh` prints the load balancer name. You must create the DNS record. The load balancer is public. For real use, add the internal-scheme annotation.
- **STS.** In the test account, STS was off in `us-east-2`. The proxy could not write audit records or read secrets. Look for `RegionDisabledException` in the proxy log. Fix it: turn on STS in that region, or set `PASSPORT_STS_ENDPOINT=https://sts.us-east-1.amazonaws.com`.
- **Reference ID.** In `{{vault:...}}`, use the ID from `passport whoami`. Do not use the ID that the API returns.
- **Console.** The chart installs the original console. The v2 console ran only in plain Docker.
- **Terraform state** is local, in `~/.passport-kit/<name>`. Move it to S3 before more than one person uses the kit.
- **Image mirror.** The kit creates the ECR repository (immutable tags). It does not copy the image into it.
- **macOS bash 3.2.** Do not expand an empty array under `set -u`.

## What was tested

| Tested on a real AWS account | Result |
|---|---|
| `up.sh` | 44 resources. 2 proxy pods ready. |
| Console login | Works. A wrong password gives 401. |
| `core/02-register.sh` and `core/03-test.sh` | The reference was injected from Secrets Manager. Audit objects reached S3. |
| `down.sh` | Removed the cluster, VPC, load balancer, ECR and IAM roles. |

| **Not** tested | Status |
|---|---|
| Console data view and the detection row for the made-up token | Not checked |
| KMS options | `terraform plan` only |
| `PASSPORT_STS_ENDPOINT` in `up.sh` | Not run (applied by hand with the same result) |
| `shellcheck` | Not installed |
