#!/usr/bin/env bash
# Removes the proxy and everything terraform built. Asks you to type the cluster name.
#
# KEPT on purpose, so a teardown can never erase evidence or break references:
#   - the S3 audit bucket and its contents (terraform refuses to delete it while it holds objects)
#   - the private keys in ~/.passport-kit/<name>/keys  (losing reference-private-key.pem breaks every reference)
# To delete the audit data too, set PASSPORT_KIT_DELETE_AUDIT=1 (it empties the bucket first).
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/common.sh"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
need_cmd aws terraform kubectl helm
valid_name "$NAME"; aws_check
SD="$(state_dir)"; TF="$HERE/terraform"; export TF_DATA_DIR="$SD/tf-data"
[ -s "$SD/terraform.tfstate" ] || die "no terraform state at $SD/terraform.tfstate. Nothing to tear down from here."
terraform -chdir="$TF" init -input=false -reconfigure -backend-config="path=$SD/terraform.tfstate" >/dev/null
BUCKET="$(terraform -chdir="$TF" output -raw audit_bucket 2>/dev/null || true)"

confirm_name "This DESTROYS the EKS cluster '$NAME' and its VPC, node group, roles and ECR repository in $ACCOUNT_ID / $AWS_REGION." "$NAME"

# The load balancer belongs to the Kubernetes Service, not terraform. Delete the release first or the
# VPC cannot be removed.
if kubectl config use-context "$NAME" >/dev/null 2>&1; then
  log "removing the Helm release (and its load balancer)"
  helm -n passport uninstall passport >/dev/null 2>&1 || true
  kubectl -n passport wait --for=delete svc --all --timeout=300s >/dev/null 2>&1 || true
fi

EXTRA=()
if [ "${PASSPORT_KIT_DELETE_AUDIT:-}" = 1 ] && [ -n "$BUCKET" ]; then
  confirm_name "ALSO deletes every audit record in s3://$BUCKET. This cannot be undone." "$BUCKET"
  aws s3 rm "s3://$BUCKET" --recursive >/dev/null
  EXTRA=(-var audit_force_destroy=true)
fi

log "terraform destroy"
terraform -chdir="$TF" destroy -input=false -auto-approve \
  -var "name=$NAME" -var "region=$AWS_REGION" ${EXTRA[@]+"${EXTRA[@]}"} \
  || warn "destroy stopped. If it is the audit bucket, that is by design; set PASSPORT_KIT_DELETE_AUDIT=1 to remove it."
log "done. Keys are still in $SD/keys"
