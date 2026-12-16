#!/usr/bin/env bash
# Course chapter 7 check: send real requests through the deployed proxy so they show up in the console.
# Uses a private CLI directory ($STATE/cli) so your normal ~/.passport (and any local Docker proxy) is untouched.
# Sends: one clean call, one call using the secret reference, and one call with a made-up GitHub-style
# token (to show secret detection). Nothing real is sent.
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
need_cmd jq curl kubectl passport dig
valid_name "$NAME"; need_var PASSPORT_DATA_HOST; aws_check
STATE="$(state_dir)"; IDS="$STATE/ids.env"; [ -f "$IDS" ] || die "run core/02-register.sh first"
# shellcheck disable=SC1090
source "$IDS"
PORT="${PASSPORT_MGMT_LOCAL_PORT:-18081}"; HOST="passport-demo.mock.postman.postman.dev"
CLI="$STATE/cli"; mkdir -p "$CLI"; chmod 700 "$CLI"
SRC="${PASSPORT_DIR:-$HOME/.passport}/passportrc"; [ -f "$SRC" ] || die "no Passport login found; run: passport login"
cp "$SRC" "$CLI/passportrc"; chmod 600 "$CLI/passportrc"
export PASSPORT_DIR="$CLI"

aws eks update-kubeconfig --name "$NAME" --region "$AWS_REGION" >/dev/null
PF=""; if ! curl -fs "http://localhost:$PORT/knockknock" >/dev/null 2>&1; then
  kubectl -n passport port-forward deploy/passport-passport "$PORT:8081" >/dev/null 2>&1 & PF=$!
  trap '[ -n "$PF" ] && kill "$PF" 2>/dev/null' EXIT
  for _ in 1 2 3 4 5 6 7 8; do curl -fs "http://localhost:$PORT/knockknock" >/dev/null 2>&1 && break; sleep 1; done
fi
curl -fs "http://localhost:$PORT/knockknock" >/dev/null || die "cannot reach the proxy management port through kubectl"

LB="$(kubectl -n passport get svc passport-passport -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')"
IP="$(dig +short "$LB" | head -1)"; [ -n "$IP" ] || die "load balancer $LB does not resolve yet; wait a few minutes"
log "load balancer $LB -> $IP (this stands in for DNS: $PASSPORT_DATA_HOST)"

log "getting a client certificate from the proxy"
passport setup --no-daemon --management-url "http://localhost:$PORT" --proxy-url "https://$PASSPORT_DATA_HOST:8443" >/dev/null 2>&1 \
  || die "passport setup failed (run it with --verbose for detail)"
curl -fs "http://localhost:$PORT/ca.pem" -o "$STATE/proxy-ca.pem"

call() { # call <label> <header> ; prints status and body
  curl -sS --max-time 30 --resolve "$PASSPORT_DATA_HOST:8443:$IP" --proxy "https://$PASSPORT_DATA_HOST:8443" \
    --proxy-cacert "$CLI/ca.pem" --proxy-cert "$CLI/cert.pem" --proxy-key "$CLI/key.pem" --cacert "$STATE/proxy-ca.pem" \
    ${2:+-H "$2"} "https://$HOST/"
}
# The id that goes in {{vault:...}} is the one in the issued certificate, NOT the id the API returned.
VREF="$(passport whoami 2>/dev/null | grep -o '{{vault:[0-9a-f-]*}}' | head -1 | sed 's/{{vault:\(.*\)}}/\1/')"
[ -n "$VREF" ] || die "no secret reference in the certificate (passport whoami); is the grant active?"
log "1/3 clean call"; call clean "" | head -c 200; echo
log "2/3 call with the secret reference (the proxy should swap in the AWS secret)"
R="$(call ref "x-demo-api-key: {{vault:$VREF}}")"; echo "$R" | head -c 300; echo
if echo "$R" | jq -e '(.key // "")|startswith("kit-t")' >/dev/null 2>&1; then log "INJECTED: the API received the real secret value"
else warn "NOT injected. If the body shows '{{vau...' the reference was not resolved; check: kubectl -n passport logs deploy/passport-passport | tail"; fi
log "3/3 call with a made-up GitHub-style token (detection check)"
call leak "Authorization: Bearer ghp_$(printf 'a%.0s' $(seq 36))" | head -c 120; echo
cat <<MSG

Now look at the console: open http://localhost:$PORT/console (keep this tunnel open:
  kubectl -n passport port-forward deploy/passport-passport $PORT:8081 ).
Log in with the user and password in $STATE/console-credentials.
The calls above should appear within about a minute (the proxy batches audit writes to S3).
MSG
