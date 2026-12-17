# Passport deployment kit

Scripts and Terraform to stand up a Postman Passport proxy in AWS and get to the secrets audit
quickly. It follows the *Passport for Admins* course, in order, and it does not depend on the
RPD 311 app. Everything here can be copied out of this repository.

> **Status: the EKS scenario works end to end; the others are not written.** On 2026-12-16 it was applied to a real AWS
> account, a secret reference was injected from AWS Secrets Manager, audit records reached S3, and it was torn down. What
> is tested and what is not is in the table at the bottom. Open items for the team are under *Known gaps*.

## Pick a scenario

| Scenario | Runs the proxy on | Teardown | Status |
|---|---|---|---|
| [`eks-dedicated`](scenarios/eks-dedicated) | A new EKS cluster, installed with the Helm chart | `down.sh` (destroys the cluster, keeps the audit bucket and keys) | **Tested end to end** (apply, register, test, teardown) |
| `standalone-ecs` | An ECS Fargate service, image mirrored in ECR | | Not written yet |
| `standalone-ec2` | One EC2 instance with Docker | | Not written yet. Will build on the `passport-setup` skill's AWS guide |

Every scenario ships `up.sh`, `status.sh` and `down.sh`.

## Before you start

| You need | How to check |
|---|---|
| An AWS profile with permission to create IAM, VPC, EKS, S3 and ECR resources | `aws sts get-caller-identity --profile <profile>` |
| Tools: `aws`, `terraform` (1.10+), `kubectl`, `helm` (3.8+), `openssl` | `core/` and `lib/` check for them |
| `htpasswd` (optional) | Without it the console stays off |
| A Passport organization and its **Organization ID** (`org_…`) | Passport app, Org Settings |
| A Passport **registry key** | Passport app, Org Settings. Never paste it into a file or chat |
| A DNS name for the data plane that you can point at the load balancer | Developers' CLIs connect to this name |

Put the settings in `deploy/.env` (copy `.env.example`; `.env` is git-ignored and real environment variables win over it),
or export them:

```bash
export AWS_PROFILE=<your-profile>      # for SSO: aws sso login --profile <your-profile>
export AWS_REGION=us-east-2
export PASSPORT_ORG_ID=org_...
export PASSPORT_REGISTRY_KEY=...        # read it from your password manager; do not echo it
export PASSPORT_DATA_HOST=passport.example.com
scenarios/eks-dedicated/up.sh
```

Optional settings (all in `.env.example`): `PASSPORT_KIT_NAME`, `PASSPORT_ADMIN_ARNS`, `PASSPORT_SECRETS_KMS_KEY_ARN`,
`PASSPORT_CREATE_KMS_KEY=1`, `PASSPORT_STS_ENDPOINT`, `PASSPORT_USE_MIRROR=1`. The Passport values are not Terraform
variables on purpose: Terraform writes variable values into its state file, and only the Helm step needs them.

## What the scripts follow (the course, in order)

| Course chapter | Where it lives |
|---|---|
| 1. Organization and registry key | You, in the Passport app. The scripts check the variables are set |
| 2. Trust root (CA and reference keys) | `core/01-trust-root.sh`. Keys go to `~/.passport-kit/<name>/keys` and are never overwritten |
| 3. Passport CLI | You. The registration and test steps need `passport login` done |
| 4. Secret store | Terraform grants the proxy read access to AWS Secrets Manager under the `passport/` prefix, plus `kms:Decrypt` on your KMS key if you set one |
| 5. Deploy the proxy | `scenarios/<scenario>/up.sh` |
| 6–7, 10. Register the proxy, an API, a secret reference, and a grant | `core/02-register.sh` for one test API and one reference. `core/03-test.sh` proves it. Registering your own APIs in bulk is *not written yet* |
| 8–9. Invite developers, roll out the CLI | *Not written yet* (needs the management port published; see Known gaps) |
| Secrets audit | Built into `up.sh`: raw-secret detection on, audit log to S3, console on. `core/03-test.sh` sends a made-up token to show detection |

## Walkthrough with a person in the loop

0. **Human:** create an org in Passport and get the registry key (course lessons 1-2). Copy `.env.example` to `.env`.
1. Run `scenarios/eks-dedicated/up.sh`. Then check by hand: `kubectl -n passport port-forward svc/passport-passport-mgmt 18081:8081`
   and open `http://localhost:18081/console` (no trailing slash). The login is in `~/.passport-kit/<name>/console-credentials`.
2. Run `core/02-register.sh` (registers the proxy, one test API, one reference to a made-up AWS secret, one grant), then
   `core/03-test.sh` (three calls through the proxy: clean, with the reference, with a made-up token).
3. **Human:** reload the console. The calls appear about a minute later. Then tear down with `down.sh`.

### What each script does

| Script | Creates or changes | Needs |
|---|---|---|
| `core/01-trust-root.sh` | Two private keys and one public key under `~/.passport-kit/<name>/keys` | `openssl` |
| `scenarios/eks-dedicated/up.sh` | AWS: VPC, EKS, node group, IAM and OIDC, S3 audit bucket, ECR, optional KMS key. Cluster: namespace, three secrets, the Helm release | AWS profile, the Passport variables, `terraform`, `kubectl`, `helm` |
| `core/02-register.sh` | Passport: proxy registration, namespace, resource group, reference, endpoint, grant. AWS: the secret `passport/demo-api-key` (made-up value). Briefly makes this proxy the team default, then restores the old default | `passport login`; types the name to confirm |
| `core/03-test.sh` | Nothing permanent. Uses its own CLI directory (`~/.passport-kit/<name>/cli`), so your normal `~/.passport` is untouched. Opens a port-forward if none is running | the cluster up, `02` done |
| `scenarios/eks-dedicated/status.sh` | Nothing (read-only) | |
| `scenarios/eks-dedicated/down.sh` | Deletes the Helm release, the load balancer, the cluster and the rest of the Terraform resources | types the name to confirm |

## Safety rules

- **Nothing is created or destroyed until you type the name.** `up.sh` shows the plan, `down.sh` shows what goes.
- **Teardown keeps the audit bucket and the keys.** Losing `reference-private-key.pem` breaks every secret
  reference. Delete the audit data only with `PASSPORT_KIT_DELETE_AUDIT=1`, which asks you to type the bucket name.
- **No secret is printed or written to a file in this repository.** Keys, state, rendered values and the console
  login live under `~/.passport-kit/<name>/` (mode 600). Terraform state can contain sensitive values, so keep that
  folder private.
- **Detection only observes.** `PASSPORT_PROXY_SECRET_SCAN_LOG=1` records a secret's type and a 4-character
  fingerprint. It never records the value and never blocks a request.

## Cost

The EKS scenario costs about **$0.21/hour** while it runs (control plane plus two `t3.medium` nodes), plus
S3 and ECR storage. It takes 15–20 minutes to create. Run `down.sh` when you are done.

## Known gaps

- **Publishing `/ca.pem` and `/issue-cert`.** Developers' CLIs fetch the CA from the management port. The
  chart can publish those two paths through an ingress, but only with cert-manager and an ingress controller
  installed. This version keeps the port inside the cluster, so reach it with `kubectl port-forward` while
  registering. Wiring up ingress is the next change to the EKS scenario.
- **DNS and TLS for the data plane.** `up.sh` prints the load balancer name. You create the DNS record.
- **The v2 console.** The chart renders the original console. The v2 console was only run in plain Docker.
- **Remote Terraform state.** State is local, under `~/.passport-kit/<name>`. A team should move it to S3
  before more than one person runs `down.sh`.
- **A working proxy is not yet a rollout.** Nothing here invites developers or installs their CLIs (course lessons 8-9).
  Developers need to reach `/ca.pem` and `/issue-cert`, which is the first gap above.
- **STS can be switched off in a region.** In the test account, STS was deactivated in `us-east-2`, so the proxy's
  IRSA login failed: audit writes to S3 and secret reads both broke, with `RegionDisabledException` in the proxy
  log. Test with `kubectl -n passport create token passport-proxy --audience sts.amazonaws.com`, then
  `aws sts assume-role-with-web-identity --region <region> ...`. Fix: activate STS in that region (IAM, Account
  settings), or set `PASSPORT_STS_ENDPOINT=https://sts.us-east-1.amazonaws.com` in `.env`, which `up.sh` passes to the chart as
  `extraEnv` (this is what the test did, by hand with `helm upgrade`; the `up.sh` option itself was not run).
- **Use the id from `passport whoami`** in `{{vault:...}}`, not the id the API returns for the reference.
- **Where the secrets live (KMS).** KMS holds keys, not secrets. The usual setup is AWS Secrets Manager with a
  customer-managed KMS key, and that is what the kit supports. Set `PASSPORT_SECRETS_KMS_KEY_ARN` in `.env` to use your
  key, or `PASSPORT_CREATE_KMS_KEY=1` to have the kit create one (rotation on). The proxy role then gets `kms:Decrypt`
  on that key, only through Secrets Manager. Your key's own policy must also allow the role (or the account root with
  IAM delegation, the default). Only `terraform plan` was checked (2 to add, 1 to change); apply was not run.
- **Teardown leaves things behind.** `down.sh` removes only what Terraform built. It does not remove the demo secret
  `passport/demo-api-key` that `02-register.sh` creates (about $0.40 a month if forgotten; delete it with
  `aws secretsmanager delete-secret --secret-id passport/demo-api-key --force-delete-without-recovery`), or the Passport
  objects (proxy registration, namespace, resource group, reference, endpoint, grant), whose IDs are in
  `~/.passport-kit/<name>/ids.env`. The audit bucket stays (small, but not free) until you run `down.sh` with
  `PASSPORT_KIT_DELETE_AUDIT=1`. A cleanup script for the secret and the Passport objects is not written yet.
- **The load balancer is public.** The chart warns about it. For real use, add the internal-scheme annotation.
- **Bash 3.2 (macOS).** The scripts avoid empty-array expansion under `set -u`, which broke `down.sh` once. Keep that in
  mind when you edit them.
- **Image mirror.** The ECR repository is created, but copying the proxy image into it is not scripted yet. Its tags are
  immutable (a security scanner flagged mutable tags), so push a version tag such as `0.16.1` and set `PASSPORT_MIRROR_TAG`
  to match; you cannot overwrite `latest`.

## What has been tested

| Check | Result |
|---|---|
| `core/01-trust-root.sh`: creates keys, mode 600, safe to re-run | Run for real |
| `terraform validate` on the EKS scenario and both modules | Passes |
| Helm values rendered through chart 0.6.0 | Renders the IAM role, Secrets Manager, S3 audit, secret scan, console and the NLB annotations |
| `bash -n` on every script | Passes (`shellcheck` is not installed, so it was not run) |
| `terraform plan` / `apply` + `up.sh` against AWS (EKS, default profile) | Run for real: 44 resources, 2 proxy pods Ready (about 15 minutes) |
| Console login through `kubectl port-forward` | Works (200 good password, 401 bad) |
| `core/02-register.sh`, `core/03-test.sh` | Run for real: reference injected from AWS Secrets Manager; audit objects land in S3. The `aws` vault type was accepted by the API. Detection of the made-up token was sent but its row was not checked in the console |
| Console data view | **Not checked.** The login page and login work. Whether the original console showed the calls was not confirmed |
| `PASSPORT_SECRETS_KMS_KEY_ARN` / `PASSPORT_CREATE_KMS_KEY` | Plan only |
| `PASSPORT_STS_ENDPOINT` option in `up.sh` | Not run (the same setting was applied by hand and fixed the STS error) |
| `down.sh` | Run for real, after one fix (an empty-array bug). Cluster, VPC, load balancer, ECR and IAM roles removed. The audit bucket is kept by design (stops with `BucketNotEmpty`) |
| After teardown | The demo secret was deleted by hand. The audit bucket (3 small objects) and the Passport test objects were left in place |
