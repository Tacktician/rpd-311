#!/usr/bin/env bash
# EKS dedicated cluster: terraform builds the cluster, bucket and roles, then Helm installs the proxy.
#
# Required:  AWS_PROFILE            the AWS profile to use
#            PASSPORT_ORG_ID        Organization ID (org_...) from Passport Org Settings
#            PASSPORT_REGISTRY_KEY  registry credential from Passport (never printed)
#            PASSPORT_DATA_HOST     DNS name developers' machines will connect to (the data plane)
# Optional:  PASSPORT_SECRETS_KMS_KEY_ARN  existing KMS key your secrets are encrypted with (proxy gets kms:Decrypt)
#            PASSPORT_CREATE_KMS_KEY=1  create a customer-managed KMS key for the secrets instead
#            PASSPORT_STS_ENDPOINT  e.g. https://sts.us-east-1.amazonaws.com, for accounts where STS is off in your region
#            PASSPORT_ADMIN_ARNS (extra cluster admins), PASSPORT_KIT_NAME (default "passport"), AWS_REGION (default us-east-2)
#            PASSPORT_USE_MIRROR=1  pull the proxy image from the ECR mirror
source "$(dirname "${BASH_SOURCE[0]}")/../../lib/common.sh"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
need_cmd aws terraform kubectl helm openssl
valid_name "$NAME"; need_var PASSPORT_ORG_ID PASSPORT_REGISTRY_KEY PASSPORT_DATA_HOST
aws_check
SD="$(state_dir)"; TF="$HERE/terraform"
export TF_DATA_DIR="$SD/tf-data"
# The principal that creates the cluster is already a cluster admin. PASSPORT_ADMIN_ARNS (comma-separated
# IAM role or user ARNs) adds your teammates. Do not list the creator: EKS rejects a duplicate entry.
ADMINS="[]"; [ -n "${PASSPORT_ADMIN_ARNS:-}" ] && ADMINS="[\"$(printf '%s' "$PASSPORT_ADMIN_ARNS" | sed 's/,/","/g')\"]"
TFV=(-var "name=$NAME" -var "region=$AWS_REGION" -var "admin_principal_arns=$ADMINS")
[ -n "${PASSPORT_SECRETS_KMS_KEY_ARN:-}" ] && TFV+=(-var "secrets_kms_key_arn=$PASSPORT_SECRETS_KMS_KEY_ARN")
[ "${PASSPORT_CREATE_KMS_KEY:-}" = 1 ] && TFV+=(-var "create_secrets_kms_key=true")

log "1/5 trust-root keys"
PASSPORT_KIT_NAME="$NAME" "$KIT_ROOT/core/01-trust-root.sh" >/dev/null

log "2/5 terraform plan"
terraform -chdir="$TF" init -input=false -reconfigure -backend-config="path=$SD/terraform.tfstate" >/dev/null
terraform -chdir="$TF" plan -input=false -out="$SD/plan.tfplan" "${TFV[@]}" | tail -40
confirm_name "This creates an EKS cluster ('$NAME'), a VPC, an S3 audit bucket, IAM roles and an ECR repository in $ACCOUNT_ID / $AWS_REGION. The cluster costs about \$0.21/hour while it runs." "$NAME"

log "3/5 terraform apply (the control plane takes 10-15 minutes)"
terraform -chdir="$TF" apply -input=false "$SD/plan.tfplan"
out() { terraform -chdir="$TF" output -raw "$1"; }
# 02-register.sh reads this to create the demo secret with the right KMS key.
printf 'SECRETS_KMS_KEY_ARN=%s\n' "$(out secrets_kms_key_arn)" > "$SD/kit.env"

log "4/5 cluster access and Secrets"
aws eks update-kubeconfig --name "$NAME" --region "$AWS_REGION" --alias "$NAME" >/dev/null
NS="$(out namespace)"
kubectl get ns "$NS" >/dev/null 2>&1 || kubectl create namespace "$NS"
K="$SD/keys"
kubectl -n "$NS" create secret generic passport-keys \
  --from-file=ca-private-key="$K/ca-private-key.pem" --from-file=reference-private-key="$K/reference-private-key.pem" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null

CONSOLE_ENABLED=false; CONSOLE_USER=""
if command -v htpasswd >/dev/null; then
  CONSOLE_USER="admin"; CRED="$SD/console-credentials"
  if [ ! -s "$CRED" ]; then ( umask 077; printf 'user=%s\npassword=%s\n' "$CONSOLE_USER" "$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-20)" > "$CRED" ); fi
  HASH="$(htpasswd -nbBC 12 "$CONSOLE_USER" "$(sed -n 's/^password=//p' "$CRED")" | cut -d: -f2)"
  kubectl -n "$NS" create secret generic console-auth --from-literal=password-hash="$HASH" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  CONSOLE_ENABLED=true; log "console login is in $CRED"
else warn "htpasswd not found, so the console stays off. Install apache2-utils (or httpd-tools) and run this again."; fi

log "5/5 Helm install"
if [ "${PASSPORT_USE_MIRROR:-}" = 1 ] && [ -n "$(out image_mirror)" ]; then
  IMAGE_REPOSITORY="$(out image_mirror)"; IMAGE_TAG="${PASSPORT_MIRROR_TAG:-latest}"; PULL_SECRETS="    []"
  warn "run scenarios/../image-mirror step first so the ECR repository has the image (see the README)"
else
  IMAGE_REPOSITORY="$REGISTRY_HOST/passport/passport-proxy"; IMAGE_TAG=latest; PULL_SECRETS="    - name: passport-registry"
  kubectl -n "$NS" create secret docker-registry passport-registry --docker-server="$REGISTRY_HOST" \
    --docker-username=passport --docker-password="$PASSPORT_REGISTRY_KEY" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
fi
# The management port (/ca.pem, /issue-cert) stays inside the cluster in this version. Publishing it
# through the chart's ingress needs cert-manager and an ingress controller; see the README.
MGMT_HOST="$PASSPORT_DATA_HOST:8081"
INGRESS_ENABLED=false; INGRESS_CLASS=""; INGRESS_TLS="    []"

EXTRA_ENV="[]"
[ -n "${PASSPORT_STS_ENDPOINT:-}" ] && EXTRA_ENV="[{\"name\": \"AWS_ENDPOINT_URL_STS\", \"value\": \"$PASSPORT_STS_ENDPOINT\"}]"
sed -e "s|@IMAGE_REPOSITORY@|$IMAGE_REPOSITORY|" -e "s|@IMAGE_TAG@|$IMAGE_TAG|" \
    -e "s|@DATA_HOST@|$PASSPORT_DATA_HOST|" -e "s|@MGMT_HOST@|$MGMT_HOST|g" -e "s|@ORG_ID@|$PASSPORT_ORG_ID|" \
    -e "s|@REGION@|$AWS_REGION|g" -e "s|@SECRETS_PREFIX@|$(out secrets_prefix)|" -e "s|@AUDIT_BUCKET@|$(out audit_bucket)|" \
    -e "s|@CONSOLE_ENABLED@|$CONSOLE_ENABLED|" -e "s|@CONSOLE_USER@|$CONSOLE_USER|" \
    -e "s|@SERVICE_ACCOUNT@|$(out service_account)|" -e "s|@PROXY_ROLE_ARN@|$(out proxy_role_arn)|" \
    -e "s|@EXTRA_ENV@|$EXTRA_ENV|" -e "s|@INGRESS_ENABLED@|$INGRESS_ENABLED|" -e "s|@INGRESS_CLASS@|$INGRESS_CLASS|" \
    "$HERE/helm/values.tmpl.yaml" | awk -v ps="$PULL_SECRETS" -v it="$INGRESS_TLS" '{ if ($0=="@PULL_SECRETS@") print ps; else if ($0=="@INGRESS_TLS@") print it; else print }' > "$SD/values.yaml"
chmod 600 "$SD/values.yaml"

printf '%s' "$PASSPORT_REGISTRY_KEY" | helm registry login "$REGISTRY_HOST" --username passport --password-stdin >/dev/null
helm upgrade --install passport "oci://$REGISTRY_HOST/passport/passport" --version "$CHART_VERSION" -n "$NS" -f "$SD/values.yaml" --wait --timeout 10m

LB="$(kubectl -n "$NS" get svc -o jsonpath='{.items[?(@.spec.type=="LoadBalancer")].status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)"
cat <<MSG

Proxy installed. Next:
  1. Point DNS for $PASSPORT_DATA_HOST at the load balancer: ${LB:-"(still provisioning; run status.sh)"}
  2. Register the proxy in Passport with the public key: $K/reference-public-key.pem
  3. Create the API resources and secret references (core/ steps 02 onward).
Check anything, any time:  $HERE/status.sh
Tear everything down:      $HERE/down.sh
MSG
