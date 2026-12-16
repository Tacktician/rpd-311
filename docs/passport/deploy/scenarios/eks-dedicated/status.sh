#!/usr/bin/env bash
# Read-only: shows what is running. Safe at any time.
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/common.sh"
need_cmd aws kubectl; aws_check
SD="$(state_dir)"
kubectl config use-context "$NAME" >/dev/null 2>&1 || die "no kubeconfig context '$NAME'. Has up.sh run?"
kubectl -n passport get pods,svc
echo; log "proxy log (last 5 lines)"; kubectl -n passport logs deploy/passport --tail=5 2>/dev/null || true
echo; [ -s "$SD/terraform.tfstate" ] && log "terraform manages $(grep -c '"type"' "$SD/terraform.tfstate") resources (state: $SD/terraform.tfstate)"
