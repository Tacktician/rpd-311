#!/usr/bin/env bash
# Course chapters 6-7 and 10: tell Passport about this proxy, register one test API, create one secret
# reference to a made-up value in AWS Secrets Manager, and grant it to the logged-in admin.
#
# Needs: `passport login` done (the same session the CLI uses), the proxy installed by the scenario's
# up.sh, PASSPORT_DATA_HOST set, and AWS_PROFILE for the account the proxy runs in.
#
# What it creates (all named from $NAME, all listed again in $STATE/ids.env for cleanup):
#   Passport:  one proxy registration, one namespace, one resource group, one secret reference,
#              one endpoint, one access grant
#   AWS:       one Secrets Manager secret  passport/demo-api-key  holding a made-up value
# The team's default proxy is switched to this one while the reference is created (references are
# encrypted for the default proxy), then switched back.
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
need_cmd jq node openssl aws
valid_name "$NAME"; need_var PASSPORT_DATA_HOST; aws_check
STATE="$(state_dir)"; PUB="$STATE/keys/reference-public-key.pem"; IDS="$STATE/ids.env"
[ -s "$PUB" ] || die "no reference public key; run core/01-trust-root.sh first"
api() { node "$KIT_ROOT/lib/passport-api.js" "$@"; }
SECRET_ID="${PASSPORT_SECRETS_PREFIX:-passport/}demo-api-key"
TEST_HOST="passport-demo.mock.postman.postman.dev"
[ -f "$IDS" ] && { log "already registered ($IDS); run 03-test.sh, or delete that file after cleanup to start over"; exit 0; }

api GET /api/v2/tenant/config >/dev/null || die "Passport API sign-in failed. Run: passport login"
confirm_name "About to create in Passport (proxy registration, namespace, resource group, secret reference,
endpoint, grant) and in AWS account $ACCOUNT_ID (secret $SECRET_ID, made-up value)." "$NAME"

PREV_DEFAULT="$(api GET /api/v2/tenant/config | jq -r '[.body.data[]|select(.isDefault==true)][0].proxyId // empty')"
restore_default() { [ -n "${PREV_DEFAULT:-}" ] && api PUT "/api/v2/tenant/config/$PREV_DEFAULT" '{"isDefault":true}' >/dev/null && log "restored previous default proxy"; }
trap restore_default EXIT

log "registering the proxy (as the default, only while references are created)"
jq -n --rawfile k "$PUB" --arg n "$NAME" --arg e "https://$PASSPORT_DATA_HOST:8443" \
  '{encryptionMode:"B",publicKey:$k,proxyName:$n,proxyEndpoint:$e,managementHostUrl:null,isDefault:true}' > "$STATE/register-body.json"
PROXY_ID="$(api POST /api/v2/tenant/config @"$STATE/register-body.json" | jq -r .body.data.proxyId)"
WANT="$(openssl pkey -pubin -in "$PUB" -outform DER | openssl dgst -sha256 | awk '{print $NF}')"
GOT="$(api GET /api/v2/tenant/config | jq -r --arg p "$PROXY_ID" '.body.data[]|select(.proxyId==$p).publicKey' | openssl pkey -pubin -outform DER | openssl dgst -sha256 | awk '{print $NF}')"
[ "$WANT" = "$GOT" ] || die "registered key does not match ours (proxy $PROXY_ID); not continuing"
log "proxy $PROXY_ID registered, public key matches"

if ! aws secretsmanager describe-secret --secret-id "$SECRET_ID" >/dev/null 2>&1; then
  log "creating AWS secret $SECRET_ID (made-up value)"
  [ -f "$STATE/kit.env" ] && source "$STATE/kit.env"
  KMS_ARGS=(); [ -n "${SECRETS_KMS_KEY_ARN:-}" ] && KMS_ARGS=(--kms-key-id "$SECRETS_KMS_KEY_ARN") && log "encrypting it with the KMS key from kit.env"
  aws secretsmanager create-secret --name "$SECRET_ID" --secret-string "kit-test-$(openssl rand -hex 8)" \
    ${KMS_ARGS[@]+"${KMS_ARGS[@]}"} --tags Key=ManagedBy,Value=passport-kit >/dev/null
fi

PP_USER="$(node -e 'const fs=require("fs"),os=require("os"),p=require("path");const rc=JSON.parse(fs.readFileSync(p.join(process.env.PASSPORT_DIR||p.join(os.homedir(),".passport"),"passportrc"),"utf8"));console.log(JSON.parse(Buffer.from(rc.login._profiles[0].workos.accessToken.split(".")[1],"base64url")).sub)')"
NS="$(api POST /api/v1/namespaces "$(jq -nc --arg n "$NAME-test" '{name:$n,description:"passport-kit test"}')" | jq -r .body.data.id)"
RG="$(api POST "/api/v1/namespaces/$NS/resource-groups" "$(jq -nc --arg n "$TEST_HOST" '{name:$n,description:"passport-kit test",source:"manual"}')" | jq -r .body.data.id)"
REF="$(api POST /api/v2/secret-references "$(jq -nc --arg ns "$NS" --arg k "demo-api-key" --arg t "${PASSPORT_VAULT_TYPE:-aws}" '{namespaceId:$ns,name:$k,vaultType:$t,vaultKey:$k}')" | jq -r .body.data.id)"
EP="$(api POST /api/v2/resource-endpoints "$(jq -nc --arg ns "$NS" --arg r "$REF" --arg g "$RG" --arg h "$TEST_HOST" '{namespaceId:$ns,method:"GET",host:$h,path:"/",secrets:[{label:"x-demo-api-key",secretReferenceId:$r}],resourceGroupIds:[$g]}')" | jq -r .body.data.id)"
GR="$(api POST /api/v2/access-grants "$(jq -nc --arg u "$PP_USER" --arg ns "$NS" --arg e "$EP" '{userId:$u,namespaceId:$ns,endpointIds:[$e],reason:"passport-kit test",validity:1}')" | jq -r '.body.data[0].id')"

MISSING=""; for v in PROXY_ID NS RG REF EP GR; do case "${!v:-}" in ''|null) MISSING="$MISSING $v";; esac; done
[ -z "$MISSING" ] || die "incomplete, missing:$MISSING. Anything created is listed in the Passport web app under namespace $NAME-test; delete it there, then re-run."
printf 'PROXY_ID=%s\nPREV_DEFAULT=%s\nNS=%s\nRG=%s\nREF=%s\nEP=%s\nGR=%s\nSECRET_ID=%s\n' \
  "$PROXY_ID" "$PREV_DEFAULT" "$NS" "$RG" "$REF" "$EP" "$GR" "$SECRET_ID" > "$IDS"
log "done. IDs saved to $IDS. Next: core/03-test.sh"
