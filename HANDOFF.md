# Handoff

Written 2026-12-17 by the previous owner. Read this first, then `CLAUDE.md`. This file lists what exists, what is
not finished, what was left running, and what to do next.

## What is in this repository

| Area | What it is | Where to start |
|---|---|---|
| The RPD 311 app | Three services, Kubernetes manifests, CI | `README.md`, `CLAUDE.md` |
| `deploy-prod` (CI) | Deploys the app to the `rpd311-prod` EKS cluster on a merge to `main` | `infra/terraform/README.md`, *Set up deploy-prod* below |
| Passport lab | A local lab: a Passport proxy next to the app on minikube | `docs/passport/PASSPORT.md` |
| Passport deployment kit | Scripts and Terraform that install a Passport proxy on a new EKS cluster. It does not need the app. | `docs/passport/deploy/README.md` |

## Status

| Item | State |
|---|---|
| App services and CI gate | Working. `minikube-e2e` was broken by minikube v1.39 (default runtime changed to containerd). It is fixed by pinning `--container-runtime=docker` in `.github/workflows/ci.yaml`. |
| `deploy-prod` | **Not set up in the Postman repository.** It skips itself until the repo variables exist. See below. |
| Passport kit, EKS scenario | Run once on a real AWS account on 2026-12-16: apply, register, test, teardown. It works. |
| Passport kit, ECS and EC2 scenarios | Not written. |
| Console data view in the kit | Not checked. The login works. Nobody confirmed that the console shows the test calls. |
| KMS options in the kit | `terraform plan` only. Apply was not run. |

## Set up deploy-prod in this repository

`deploy-prod` runs only on a push to `main`, after `docker-build`, `integration` and `minikube-e2e` pass. It skips
itself when `AWS_ROLE_ARN` or `TF_STATE_BUCKET` is empty. Nothing in this repository has set them yet.

1. Choose an AWS account where the team can run an EKS cluster (about $0.21 each hour while it runs).
2. In `infra/terraform/bootstrap`, run `terraform apply`. It creates the state bucket, the GitHub OIDC provider
   (set `create_oidc_provider = false` if the account has one) and the CI role. It keeps its state locally. Store that state
   somewhere the team can reach.
3. Set `github_repo` to the repository that runs the workflow (`owner/repo`). The CI role trusts only that one repository.
   A role that trusts a different repository rejects the run.
4. Add two repository **variables**: `AWS_ROLE_ARN` (a bootstrap output) and `TF_STATE_BUCKET`. `AWS_REGION` is optional (default `us-east-1`).
5. Add two repository **secrets**: `SERVICE_TOKEN` and `POSTMAN_API_KEY`. `k8s/prod/create-secret.sh` refuses an empty or
   placeholder `SERVICE_TOKEN`. Use a Postman API key from an account that the team controls.
6. Create a GitHub environment named `production`. Add required reviewers if you want a person to approve each deploy.
7. Merge to `main`. A cold start takes 15 to 20 minutes. Tear down with the `teardown` workflow (run it manually and type the cluster name).

## What testing left behind

The previous owner tested the Passport kit in a personal AWS account and a throwaway Passport organization on 2026-12-16.
On 2026-12-17 they removed everything that the test created:

- **AWS:** nothing is left. The cluster, VPC, load balancer, ECR repository, IAM roles, demo secret and the audit S3 bucket are deleted.
- **Passport (throwaway org):** the test proxy registration `passport-kit-test`, and the namespace, resource group, secret reference,
  endpoint and grant inside it, are deleted.
- **Still in that Passport org, not from the kit:** older registrations from the local lab (`rpd311-lab-proxy`, `passport-proxy-local-dev`,
  `passport-proxy-local-dev-py312`, `passport-proxy-local-dev-20261215`). They belong to the previous owner. Ignore them or delete them.
- **The previous owner's laptop:** a stale Terraform state, keys and a console login are in `~/.passport-kit/passport-kit-test/`.
  They are not in this repository, and nobody else needs them.

If you run the kit, it creates the same things again. Use `down.sh`, and then delete the demo secret and the Passport objects by hand
(see the kit README, "Cost and cleanup").

## Open items, in priority order

1. Set up `deploy-prod` here (above), if the team wants it.
2. Confirm that the Passport console shows calls from the kit's test (run the kit once more, or check an existing deployment).
3. Give developers access to the proxy: publish `/ca.pem` and `/issue-cert` (needs cert-manager and an ingress controller), then invite them and roll out the CLI.
4. Write the ECS and EC2 scenarios, or remove them from the kit README.
5. Write a cleanup script for the demo secret and the Passport test objects (`down.sh` does not remove them).
6. Move the kit's Terraform state to S3 before more than one person uses it.
7. Make the proxy load balancer internal, and add a DNS name and TLS.
8. A security scanner (Wiz) flags Terraform. The ECR tag setting is fixed. Expect more findings on the prod stack.

## Idea, not built: the app on the kit's cluster

The kit's EKS cluster already has IRSA, Secrets Manager and the console. A lab could apply the RPD 311 manifests to that cluster, register
the app's `SERVICE_TOKEN` as a secret reference, and inject it through the proxy. Do **not** put the proxy in `rpd311-prod`. That cluster
deliberately has no IRSA or Secrets Manager, so that it stays nearly identical to the minikube gate (see `CLAUDE.md`).

## Gotchas

- **STS can be off in a region.** The proxy then cannot write audit records or read secrets (`RegionDisabledException`). See the kit README.
- **Use the ID from `passport whoami`** in `{{vault:...}}`, not the ID that the API returns.
- **macOS has bash 3.2.** Expanding an empty array under `set -u` fails. Guard it: `${ARR[@]+"${ARR[@]}"}`.
- **Do not fix the OpenAPI specs.** The governance findings are the point of the lessons (`CLAUDE.md`).
