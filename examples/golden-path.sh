#!/usr/bin/env bash
#
# golden-path.sh — headless Postman API Catalog pipeline for RPD 311
# (Level 3 Capstone: docs/api-catalog/CAPSTONE.md)
#
# This is a DRAFT built against the Capstone's "Suggested Rubric" section.
# It has NOT been run end to end yet — see the ⚠️ VERIFY markers below,
# which mirror the "⚠️ Verify as you go" callouts in CAPSTONE.md. Several
# Postman API endpoint shapes, field names, and CLI flags are best-guess
# and are expected to need correction against live docs/UI before this
# actually passes.
#
# Usage:
#   ./golden-path.sh                  run the full pipeline (Steps 0-6 + failure gate)
#   ./golden-path.sh --skip-baseline  skip Step 0 (assume the app stack is already green)
#   ./golden-path.sh --demo-failures  after the happy path, run the three induced-failure demos
#   ./golden-path.sh --teardown       delete this branch's workspace + agent, then exit
#   ./golden-path.sh -h|--help
#
# Rubric coverage (docs/api-catalog/CAPSTONE.md "Suggested rubric"):
#   Step 0   baseline reproducible from a clean clone ......... step0_baseline
#   Step 1-2 auth + workspace/environment provisioning ........ step1_authenticate / step2_provision_workspace
#   Step 3   all three specs catalogued, governance non-gating . step3_catalog_specs
#   Step 4   collection generated with working auth handling .. step4_generate_collection
#   Step 5   two stage-scoped gates, exit codes enforced ....... step5_run_cli_gates
#   Step 6   agent deployed, credential lifetime handled ....... step6_deploy_insights_agent
#   Failure conditions 1-3 ...................................... demo_contract_drift / demo_shadow_api / demo_missing_dependency_edge
#   Idempotency + teardown ...................................... find_or_create_* / teardown
#
# DECISIONS.md callouts baked into this draft (see also the header note above):
#   - Base URL strategy: defaults to the macOS-safe port-forward path
#     (http://localhost:18080 with Host: rpd311.local), not raw rpd311.local,
#     because that's the capstone's documented common failure on the docker driver.
#     Override via BASE_URL_MODE=ingress if rpd311.local is directly routable for you.
#   - Step 4 auth handling: chosen option 1 (inject X-Service-Token via the
#     {{serviceToken}} environment variable into the generated collection),
#     not scoping the run to public endpoints only.
#   - Step 6 credential lifetime: chosen option 1 (a separate, durable
#     POSTMAN_INSIGHTS_API_KEY for the agent, distinct from the short-lived
#     Step 1 service-account JWT used only for Steps 2-5 control-plane calls).
#
set -euo pipefail

# --- bash version guard (CAPSTONE.md prerequisites: macOS ships bash 3.2) ---
if [ -z "${BASH_VERSINFO:-}" ] || [ "${BASH_VERSINFO[0]}" -lt 4 ]; then
  echo "golden-path.sh requires bash 4.0+. On macOS: brew install bash, then run with that bash." >&2
  exit 1
fi

# ============================================================================
# Configuration
# ============================================================================

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE_DIR="${GOLDEN_PATH_STATE_DIR:-$REPO_ROOT/.golden-path}"
mkdir -p "$STATE_DIR"

BRANCH_NAME="${GOLDEN_PATH_BRANCH:-$(git -C "$REPO_ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || echo local)}"
BRANCH_SLUG="$(echo "$BRANCH_NAME" | tr -c 'A-Za-z0-9' '-' | sed 's/-\+/-/g; s/^-//; s/-$//')"
WORKSPACE_NAME="RPD-311-${BRANCH_SLUG}"
STATE_FILE="$STATE_DIR/${BRANCH_SLUG}.json"

# Postman control plane
# ⚠️ VERIFY (Step 1): confirm this is the current service-account token-exchange
# endpoint, request shape, and response field name from live Postman docs.
POSTMAN_TOKEN_EXCHANGE_URL="${POSTMAN_TOKEN_EXCHANGE_URL:-https://identity.getpostman.com/api/service-accounts/token}"
POSTMAN_API_BASE_URL="${POSTMAN_API_BASE_URL:-https://api.getpostman.com}"

# Application base URL — see the DECISIONS note above.
BASE_URL_MODE="${BASE_URL_MODE:-port-forward}"   # port-forward | ingress
INGRESS_HOST="${INGRESS_HOST:-rpd311.local}"
PORT_FORWARD_LOCAL_PORT="${PORT_FORWARD_LOCAL_PORT:-18080}"

# Service token — must match k8s/base/secret-local.yaml's SERVICE_TOKEN
SERVICE_TOKEN="${SERVICE_TOKEN:-changeme-service-token}"

# Insights Agent — durable credential, distinct from the Step 1 short-lived JWT.
# ⚠️ VERIFY (Step 6): confirm the agent accepts a long-lived API key (vs. a
# service-account token) and what "Workspace Mode" is currently called.
POSTMAN_INSIGHTS_API_KEY="${POSTMAN_INSIGHTS_API_KEY:-}"
INSIGHTS_NAMESPACE="${INSIGHTS_NAMESPACE:-postman-insights-namespace}"

MINIKUBE_PROFILE="${MINIKUBE_PROFILE:-minikube}"
NAMESPACE="rpd311"

SKIP_BASELINE=false
DEMO_FAILURES=false
TEARDOWN=false

# Tracks background PIDs (port-forwards) so cleanup() can kill them.
declare -a BG_PIDS=()

# ============================================================================
# Logging / small helpers
# ============================================================================

log()  { printf '[%s] %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$*"; }
warn() { printf '[%s] WARN: %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$*" >&2; }
die()  { printf '[%s] FATAL: %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$*" >&2; exit 1; }

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Required tool '$1' not found on PATH."
}

require_env() {
  local name="$1"
  if [ -z "${!name:-}" ]; then
    die "Required environment variable '$name' is unset. A headless run cannot proceed with an empty credential."
  fi
}

cleanup() {
  local pid
  for pid in "${BG_PIDS[@]:-}"; do
    [ -n "$pid" ] && kill "$pid" >/dev/null 2>&1 || true
  done
}
trap cleanup EXIT

# State file (per-branch) — backs idempotent find-or-create and teardown.
state_get() {
  local key="$1"
  [ -f "$STATE_FILE" ] && jq -r --arg k "$key" '.[$k] // empty' "$STATE_FILE" || true
}
state_set() {
  local key="$1" value="$2"
  local tmp="$STATE_FILE.tmp"
  [ -f "$STATE_FILE" ] || echo '{}' > "$STATE_FILE"
  jq --arg k "$key" --arg v "$value" '.[$k] = $v' "$STATE_FILE" > "$tmp" && mv "$tmp" "$STATE_FILE"
}

# ============================================================================
# Postman API wrapper — auth header + 429 backoff (rubric: "mind API rate limits")
# ============================================================================

# postman_api METHOD PATH [JSON_BODY]
# PATH is relative to POSTMAN_API_BASE_URL. Prints response body on stdout.
postman_api() {
  local method="$1" path="$2" body="${3:-}"
  local url="${POSTMAN_API_BASE_URL}${path}"
  local attempt=0 max_attempts=5 backoff=2

  while true; do
    attempt=$((attempt + 1))
    local http_code
    local resp_file
    resp_file="$(mktemp)"

    if [ -n "$body" ]; then
      http_code=$(curl -sS -o "$resp_file" -w '%{http_code}' \
        -X "$method" "$url" \
        -H "Authorization: Bearer ${POSTMAN_API_KEY}" \
        -H "Content-Type: application/json" \
        -d "$body") || die "postman_api: curl transport failure calling $method $path"
    else
      http_code=$(curl -sS -o "$resp_file" -w '%{http_code}' \
        -X "$method" "$url" \
        -H "Authorization: Bearer ${POSTMAN_API_KEY}") || die "postman_api: curl transport failure calling $method $path"
    fi

    if [ "$http_code" = "429" ]; then
      if [ "$attempt" -ge "$max_attempts" ]; then
        rm -f "$resp_file"
        die "postman_api: rate-limited (429) on $method $path after $max_attempts attempts."
      fi
      warn "postman_api: 429 on $method $path, backing off ${backoff}s (attempt $attempt/$max_attempts)."
      sleep "$backoff"
      backoff=$((backoff * 2))
      rm -f "$resp_file"
      continue
    fi

    if [ "${http_code:0:1}" != "2" ]; then
      warn "postman_api: $method $path returned HTTP $http_code. Body:"
      cat "$resp_file" >&2
      rm -f "$resp_file"
      die "postman_api: non-2xx response, aborting."
    fi

    cat "$resp_file"
    rm -f "$resp_file"
    return 0
  done
}

# ============================================================================
# Step 0: Green baseline (per docs/api-catalog/CAPSTONE.md "Step 0")
# ============================================================================

step0_baseline() {
  log "Step 0: building baseline application stack on minikube."

  eval "$(minikube -p "$MINIKUBE_PROFILE" docker-env)"
  local svc
  for svc in reports-service triage-service status-service; do
    log "Building rpd311/${svc}:1.0.0"
    docker build -t "rpd311/${svc}:1.0.0" "$REPO_ROOT/services/${svc}"
  done

  kubectl apply -f "$REPO_ROOT/k8s/base/namespace.yaml"
  kubectl apply -f "$REPO_ROOT/k8s/base/configmap-common.yaml"
  kubectl apply -f "$REPO_ROOT/k8s/base/secret-local.yaml"
  kubectl apply -f "$REPO_ROOT/k8s/dev/datastores.yaml"
  kubectl -n "$NAMESPACE" rollout status deployment/postgres --timeout=120s
  kubectl apply -f "$REPO_ROOT/k8s/reports-service/"
  kubectl apply -f "$REPO_ROOT/k8s/triage-service/"
  kubectl apply -f "$REPO_ROOT/k8s/status-service/"
  kubectl apply -f "$REPO_ROOT/k8s/ingress/ingress-local.yaml"

  kubectl -n "$NAMESPACE" rollout status deployment/reports-service --timeout=180s
  kubectl -n "$NAMESPACE" rollout status deployment/triage-service --timeout=180s
  kubectl -n "$NAMESPACE" rollout status deployment/status-service --timeout=180s

  start_service_port_forwards

  log "Step 0: running e2e/test_flow.py against the live stack."
  (
    cd "$REPO_ROOT/e2e"
    python3 -m venv .venv-golden-path >/dev/null 2>&1 || true
    # shellcheck disable=SC1091
    source .venv-golden-path/bin/activate
    pip install -q -r requirements.txt
    REPORTS_URL="http://localhost:3001/v1" \
    TRIAGE_URL="http://localhost:3002/v1" \
    STATUS_URL="http://localhost:3003/v1" \
    SERVICE_TOKEN="$SERVICE_TOKEN" \
      pytest -q
  ) || die "Step 0: e2e/test_flow.py failed. Fix the application stack before touching Postman automation (see CAPSTONE.md Step 0)."

  log "Step 0: baseline is green."
}

# Direct pod port-forwards, used by Step 0's e2e run and by Step 5's CLI gates
# when BASE_URL_MODE=port-forward.
start_service_port_forwards() {
  kubectl -n "$NAMESPACE" port-forward svc/reports-service 3001:80 >/tmp/golden-path-pf-reports.log 2>&1 &
  BG_PIDS+=("$!")
  kubectl -n "$NAMESPACE" port-forward svc/triage-service 3002:80 >/tmp/golden-path-pf-triage.log 2>&1 &
  BG_PIDS+=("$!")
  kubectl -n "$NAMESPACE" port-forward svc/status-service 3003:80 >/tmp/golden-path-pf-status.log 2>&1 &
  BG_PIDS+=("$!")
  sleep 2
}

# Ingress port-forward, used by Step 5's Dev-environment CLI gate.
start_ingress_port_forward() {
  kubectl -n ingress-nginx port-forward svc/ingress-nginx-controller "${PORT_FORWARD_LOCAL_PORT}:80" \
    >/tmp/golden-path-pf-ingress.log 2>&1 &
  BG_PIDS+=("$!")
  sleep 2
}

dev_base_url() {
  case "$BASE_URL_MODE" in
    port-forward) echo "http://localhost:${PORT_FORWARD_LOCAL_PORT}/v1" ;;
    ingress)      echo "http://${INGRESS_HOST}/v1" ;;
    *)            die "Unknown BASE_URL_MODE '$BASE_URL_MODE' (expected port-forward|ingress)." ;;
  esac
}

# ============================================================================
# Step 1: Headless machine authentication
# ============================================================================

step1_authenticate() {
  log "Step 1: exchanging service account key for a short-lived session token."
  require_env POSTMAN_SERVICE_ACCOUNT_KEY

  local resp
  # ⚠️ VERIFY: confirm request shape (grant_type / client_credentials style?)
  # and the response field name for the token + its expiry.
  resp=$(curl -sS -X POST "$POSTMAN_TOKEN_EXCHANGE_URL" \
    -H "Content-Type: application/json" \
    -d "$(jq -n --arg key "$POSTMAN_SERVICE_ACCOUNT_KEY" '{serviceAccountKey: $key}')") \
    || die "Step 1: token exchange request failed (transport error)."

  POSTMAN_API_KEY=$(echo "$resp" | jq -r '.token // .accessToken // empty')
  local expires_in
  expires_in=$(echo "$resp" | jq -r '.expiresIn // .expires_in // 900')

  if [ -z "$POSTMAN_API_KEY" ] || [ "$POSTMAN_API_KEY" = "null" ]; then
    # Never echo the raw response — it may contain the token. Log shape only.
    warn "Step 1: token exchange response did not contain a recognizable token field. Keys present: $(echo "$resp" | jq -r 'keys | join(",")' 2>/dev/null || echo unknown)"
    die "Step 1: could not extract session token from the exchange response."
  fi

  local now expiry
  now=$(date +%s)
  expiry=$((now + expires_in))
  export POSTMAN_API_KEY
  TOKEN_EXPIRY_EPOCH="$expiry"
  log "Step 1: authenticated. Session token expires at $(date -u -r "$expiry" +'%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -d "@$expiry" +'%Y-%m-%dT%H:%M:%SZ'). Token value redacted."
}

# Halts the script (rather than pressing on into confusing 401s) if the
# control-plane token is at risk of expiring before the remaining steps finish.
assert_token_not_expiring_soon() {
  local now buffer_seconds=60
  now=$(date +%s)
  if [ -n "${TOKEN_EXPIRY_EPOCH:-}" ] && [ $((TOKEN_EXPIRY_EPOCH - now)) -lt "$buffer_seconds" ]; then
    die "Session token is expiring within ${buffer_seconds}s and Step 6 has not started yet. Re-run Step 1 or shorten the pipeline (see CAPSTONE.md Step 1 callout)."
  fi
}

# ============================================================================
# Step 2: Workspace & environment provisioning (idempotent: find-or-create)
# ============================================================================

find_or_create_workspace() {
  local existing_id
  existing_id="$(state_get workspaceId)"
  if [ -n "$existing_id" ]; then
    log "Step 2: reusing workspace '${WORKSPACE_NAME}' (${existing_id}) from state file."
    WORKSPACE_ID="$existing_id"
    return
  fi

  log "Step 2: looking for an existing workspace named '${WORKSPACE_NAME}'."
  local list_resp found_id
  list_resp=$(postman_api GET "/workspaces")
  found_id=$(echo "$list_resp" | jq -r --arg name "$WORKSPACE_NAME" '.workspaces[]? | select(.name == $name) | .id' | head -n1)

  if [ -n "$found_id" ]; then
    log "Step 2: found existing workspace ${found_id}, reusing it."
    WORKSPACE_ID="$found_id"
  else
    log "Step 2: creating workspace '${WORKSPACE_NAME}'."
    local create_resp
    create_resp=$(postman_api POST "/workspaces" "$(jq -n --arg name "$WORKSPACE_NAME" \
      '{workspace: {name: $name, type: "team", description: "Headless golden-path run for RPD 311"}}')")
    WORKSPACE_ID=$(echo "$create_resp" | jq -r '.workspace.id')
    [ -n "$WORKSPACE_ID" ] && [ "$WORKSPACE_ID" != "null" ] || die "Step 2: workspace creation did not return an id."
  fi

  state_set workspaceId "$WORKSPACE_ID"
}

# find_or_create_environment NAME BASE_URL -> sets ENV_ID
find_or_create_environment() {
  local env_name="$1" base_url="$2" state_key="$3"
  local existing_id
  existing_id="$(state_get "$state_key")"
  if [ -n "$existing_id" ]; then
    log "Step 2: reusing environment '${env_name}' (${existing_id}) from state file; refreshing variable values."
    ENV_ID="$existing_id"
    update_environment_variables "$ENV_ID" "$base_url"
    return
  fi

  log "Step 2: looking for an existing environment named '${env_name}' in workspace ${WORKSPACE_ID}."
  # ⚠️ VERIFY: confirm whether GET /environments filters by ?workspace= or
  # returns everything and needs client-side filtering.
  local list_resp found_id
  list_resp=$(postman_api GET "/environments?workspace=${WORKSPACE_ID}")
  found_id=$(echo "$list_resp" | jq -r --arg name "$env_name" '.environments[]? | select(.name == $name) | .uid // .id' | head -n1)

  if [ -n "$found_id" ]; then
    log "Step 2: found existing environment ${found_id}, reusing it."
    ENV_ID="$found_id"
    update_environment_variables "$ENV_ID" "$base_url"
  else
    log "Step 2: creating environment '${env_name}'."
    local body create_resp
    body=$(environment_payload "$env_name" "$base_url")
    # ⚠️ VERIFY: confirm whether workspace association is a query param
    # (as assumed here) or a body field.
    create_resp=$(postman_api POST "/environments?workspace=${WORKSPACE_ID}" "$body")
    ENV_ID=$(echo "$create_resp" | jq -r '.environment.uid // .environment.id')
    [ -n "$ENV_ID" ] && [ "$ENV_ID" != "null" ] || die "Step 2: environment creation did not return an id."
  fi

  state_set "$state_key" "$ENV_ID"
}

# ⚠️ VERIFY: confirm "baseUrl" is actually the variable name the generated
# collection references (CAPSTONE.md Step 2 callout says to check this by
# hand). If it differs, change VAR_BASE_URL below — every other call site
# reads it from here.
VAR_BASE_URL="baseUrl"

environment_payload() {
  local env_name="$1" base_url="$2"
  jq -n \
    --arg name "$env_name" \
    --arg baseUrlKey "$VAR_BASE_URL" \
    --arg baseUrlVal "$base_url" \
    --arg tokenVal "$SERVICE_TOKEN" \
    '{
      environment: {
        name: $name,
        values: [
          {key: $baseUrlKey, value: $baseUrlVal, type: "default", enabled: true},
          {key: "serviceToken", value: $tokenVal, type: "secret", enabled: true},
          {key: "reportId", value: "", type: "default", enabled: true},
          {key: "assignmentId", value: "", type: "default", enabled: true}
        ]
      }
    }'
}

update_environment_variables() {
  local env_id="$1" base_url="$2"
  local body
  body=$(environment_payload "updated" "$base_url")
  # PUT the values array only, keep whatever name is already set server-side.
  postman_api PUT "/environments/${env_id}" "$(echo "$body" | jq --arg id "$env_id" '.environment.id = $id')" >/dev/null
}

step2_provision_workspace() {
  log "Step 2: provisioning workspace + Dev/Test environments for branch '${BRANCH_NAME}'."
  find_or_create_workspace

  local base_url
  base_url="$(dev_base_url)"
  # Dev and Test point at the same minikube stack in this local capstone —
  # a real staged pipeline would point Test at a separate deployment.
  find_or_create_environment "RPD-311-${BRANCH_SLUG}-Dev"  "$base_url" devEnvId
  DEV_ENV_ID="$ENV_ID"
  find_or_create_environment "RPD-311-${BRANCH_SLUG}-Test" "$base_url" testEnvId
  TEST_ENV_ID="$ENV_ID"

  log "Step 2: workspace=${WORKSPACE_ID} devEnv=${DEV_ENV_ID} testEnv=${TEST_ENV_ID}"
}

# ============================================================================
# Step 3: Spec ingestion & cataloging (governance findings logged, not gating)
# ============================================================================

# catalog_spec SERVICE_NAME SPEC_PATH -> sets DEFINITION_ID
catalog_spec() {
  local service_name="$1" spec_path="$2"
  local state_key="specId_${service_name}"
  local existing_id
  existing_id="$(state_get "$state_key")"

  local spec_contents
  spec_contents=$(cat "$spec_path")

  if [ -n "$existing_id" ]; then
    log "Step 3: updating existing API definition for ${service_name} (${existing_id})."
    # ⚠️ VERIFY: confirm whether updating an existing definition is PUT to
    # /apis/{id} or a separate /apis/{id}/versions call.
    postman_api PUT "/apis/${existing_id}" "$(jq -n --arg spec "$spec_contents" '{api: {schema: {type: "openapi3", language: "yaml", schema: $spec}}}')" >/dev/null
    DEFINITION_ID="$existing_id"
  else
    log "Step 3: creating API Catalog entry for ${service_name}."
    # ⚠️ VERIFY: confirm whether the spec is posted as raw text, base64, or
    # multipart, and whether the API entity + its first schema version are
    # created in one call (as assumed here) or two.
    local create_resp
    create_resp=$(postman_api POST "/apis?workspace=${WORKSPACE_ID}" "$(jq -n \
      --arg name "$service_name" \
      --arg spec "$spec_contents" \
      '{api: {name: $name, schema: {type: "openapi3", language: "yaml", schema: $spec}}}')")
    DEFINITION_ID=$(echo "$create_resp" | jq -r '.api.id')
    [ -n "$DEFINITION_ID" ] && [ "$DEFINITION_ID" != "null" ] || die "Step 3: API creation for ${service_name} did not return an id."
    state_set "$state_key" "$DEFINITION_ID"
  fi

  run_governance_lint_report_only "$service_name" "$spec_path"
}

# Governance/spec-quality findings are a teaching artifact of this repo
# (docs/api-catalog/CAPSTONE.md: "do NOT fix the specs to pass linting"). Log findings,
# never fail the build on them.
run_governance_lint_report_only() {
  local service_name="$1" spec_path="$2"
  log "Step 3: running governance lint for ${service_name} in report-only mode (non-gating)."
  local lint_log="$STATE_DIR/governance-${service_name}.log"
  if command -v postman >/dev/null 2>&1; then
    postman api lint "$spec_path" > "$lint_log" 2>&1 || true
    local finding_count
    finding_count=$(grep -c . "$lint_log" 2>/dev/null || echo 0)
    log "Step 3: ${service_name} governance findings logged to ${lint_log} (${finding_count} lines). Not gating the pipeline."
  else
    warn "Step 3: postman CLI not found, skipping governance lint for ${service_name} (findings are informational only anyway)."
  fi
}

step3_catalog_specs() {
  log "Step 3: cataloging all three OpenAPI specs."
  catalog_spec "reports-service" "$REPO_ROOT/services/reports-service/openapi.yaml"
  REPORTS_API_ID="$DEFINITION_ID"
  catalog_spec "triage-service" "$REPO_ROOT/services/triage-service/openapi.yaml"
  TRIAGE_API_ID="$DEFINITION_ID"
  catalog_spec "status-service" "$REPO_ROOT/services/status-service/openapi.yaml"
  STATUS_API_ID="$DEFINITION_ID"
  log "Step 3: catalogued reports=${REPORTS_API_ID} triage=${TRIAGE_API_ID} status=${STATUS_API_ID}"
}

# ============================================================================
# Step 4: Collection & test generation, with auth handling for internal
# endpoints (docs/api-catalog/CAPSTONE.md table of endpoints requiring X-Service-Token).
# ============================================================================

generate_collection_from_api() {
  local api_id="$1" service_name="$2"
  log "Step 4: generating collection + baseline test suite for ${service_name}."
  # ⚠️ VERIFY (highest-risk step): confirm the import endpoint can be
  # instructed via payload to generate assertions (status codes,
  # pm.response.to.have.jsonSchema), vs. requests-only. If not, the fallback
  # is to script assertions in afterward via the collections API — not done
  # in this draft.
  local resp
  resp=$(postman_api POST "/apis/${api_id}/generate/collection" "$(jq -n '
    {
      name: null,
      options: {
        folderStrategy: "Tags",
        requestNameSource: "Fallback",
        includeAuthInfoInExample: false,
        includeTests: true,
        includeStatusCodeAssertion: true,
        includeSchemaAssertion: true
      }
    }')")
  local collection_id
  collection_id=$(echo "$resp" | jq -r '.collection.uid // .collection.id')
  [ -n "$collection_id" ] && [ "$collection_id" != "null" ] || die "Step 4: collection generation for ${service_name} did not return an id."
  echo "$collection_id"
}

# Injects X-Service-Token: {{serviceToken}} onto the requests that legitimately
# require it (see the table in CAPSTONE.md Step 4), rather than scoping the
# run away from them.
inject_service_token_header() {
  local collection_id="$1"
  local raw patched
  raw=$(postman_api GET "/collections/${collection_id}")

  patched=$(echo "$raw" | jq '
    def needs_token:
      (.request.method as $m
       | (.request.url.raw // "") as $u
       | ( ($m == "PATCH" and ($u | test("/reports/[^/]+/status"))) or
           ($u | test("/triage")) or
           ($u | test("/queue/")) or
           ($u | test("/assignments/")) or
           ($m == "POST" and ($u | test("/internal/cache/invalidate"))) ) );
    walk(
      if (type == "object" and has("request")) and needs_token then
        .request.header = ((.request.header // []) + [
          {key: "X-Service-Token", value: "{{serviceToken}}", type: "text"}
        ])
      else . end
    )
  ')

  postman_api PUT "/collections/${collection_id}" "$patched" >/dev/null
  log "Step 4: injected X-Service-Token header on internal endpoints for collection ${collection_id}."
}

step4_generate_collection() {
  log "Step 4: generating collections for all three catalogued specs."
  REPORTS_COLLECTION_ID=$(generate_collection_from_api "$REPORTS_API_ID" "reports-service")
  TRIAGE_COLLECTION_ID=$(generate_collection_from_api "$TRIAGE_API_ID" "triage-service")
  STATUS_COLLECTION_ID=$(generate_collection_from_api "$STATUS_API_ID" "status-service")

  inject_service_token_header "$REPORTS_COLLECTION_ID"
  inject_service_token_header "$TRIAGE_COLLECTION_ID"
  inject_service_token_header "$STATUS_COLLECTION_ID"

  state_set collectionId_reports "$REPORTS_COLLECTION_ID"
  state_set collectionId_triage "$TRIAGE_COLLECTION_ID"
  state_set collectionId_status "$STATUS_COLLECTION_ID"

  log "Step 4: collections ready. reports=${REPORTS_COLLECTION_ID} triage=${TRIAGE_COLLECTION_ID} status=${STATUS_COLLECTION_ID}"
}

# ============================================================================
# Step 5: Multi-stage CLI gating (Dev & Test tabs)
# ============================================================================

# run_cli_gate COLLECTION_ID ENV_ID REPORT_EVENT LABEL
run_cli_gate() {
  local collection_id="$1" env_id="$2" report_event="$3" label="$4"
  log "Step 5: running ${label} gate (--report-events ${report_event}) for collection ${collection_id}."
  # ⚠️ VERIFY: confirm --report-events is current, DEV/TEST are accepted
  # values, and -e accepts an environment UID directly (vs. requiring a
  # local file export first).
  if postman collection run "$collection_id" -e "$env_id" --report-events "$report_event"; then
    log "Step 5: ${label} gate passed (exit 0)."
    return 0
  else
    local code=$?
    warn "Step 5: ${label} gate FAILED with exit code ${code}."
    return "$code"
  fi
}

step5_run_cli_gates() {
  log "Step 5: running staged CLI gates against Dev and Test environments."

  case "$BASE_URL_MODE" in
    port-forward) start_ingress_port_forward ;;
    ingress) : ;;
  esac

  local dev_rc=0 test_rc=0 triage_rc=0 status_rc=0

  run_cli_gate "$REPORTS_COLLECTION_ID" "$DEV_ENV_ID" DEV "reports-service Dev"  || dev_rc=$?
  run_cli_gate "$STATUS_COLLECTION_ID"  "$DEV_ENV_ID" DEV "status-service Dev"  || status_rc=$?
  run_cli_gate "$REPORTS_COLLECTION_ID" "$TEST_ENV_ID" TEST "reports-service Test" || test_rc=$?
  # triage-service has no public ingress route; its Test-tab gate must run
  # against the in-cluster port-forward, not the shared Dev/Test base URL.
  run_cli_gate "$TRIAGE_COLLECTION_ID"   "$TEST_ENV_ID" TEST "triage-service Test" || triage_rc=$?

  if [ "$dev_rc" -ne 0 ] || [ "$test_rc" -ne 0 ] || [ "$triage_rc" -ne 0 ] || [ "$status_rc" -ne 0 ]; then
    die "Step 5: one or more CLI gates failed (dev=$dev_rc status_dev=$status_rc test=$test_rc triage_test=$triage_rc). Halting deployment — this is the contract-drift failure condition working as intended."
  fi

  log "Step 5: all CLI gates passed."
}

# ============================================================================
# Step 6: Production telemetry ingestion (Insights Agent)
# ============================================================================

render_insights_agent_manifest() {
  local out_file="$1"
  # ⚠️ VERIFY: this manifest is authored from scratch — k8s/README.md only
  # has commented-out placeholders (Lesson 6). Confirm the current DaemonSet
  # shape, image tag, and "Workspace Mode" env vars from Postman's live
  # Insights Agent install docs before relying on this.
  cat > "$out_file" <<EOF
apiVersion: apps/v1
kind: DaemonSet
metadata:
  name: postman-insights-agent
  namespace: ${INSIGHTS_NAMESPACE}
  labels:
    app.kubernetes.io/part-of: rpd311
spec:
  selector:
    matchLabels:
      app: postman-insights-agent
  template:
    metadata:
      labels:
        app: postman-insights-agent
    spec:
      hostNetwork: true
      hostPID: true
      containers:
        - name: postman-insights-agent
          image: postman/postman-insights-agent:latest
          securityContext:
            privileged: true
          env:
            - name: POSTMAN_API_KEY
              valueFrom:
                secretKeyRef:
                  name: postman-agent-secrets
                  key: POSTMAN_API_KEY
            - name: POSTMAN_INSIGHTS_PROJECT_ID
              valueFrom:
                secretKeyRef:
                  name: postman-agent-secrets
                  key: WORKSPACE_ID
            - name: POSTMAN_INSIGHTS_MODE
              value: "WORKSPACE"
EOF
}

step6_deploy_insights_agent() {
  log "Step 6: deploying Insights Agent (Workspace Mode) to minikube."

  if [ -z "$POSTMAN_INSIGHTS_API_KEY" ]; then
    die "Step 6: POSTMAN_INSIGHTS_API_KEY is unset. This must be a durable API key, distinct from the Step 1 short-lived session token (see CAPSTONE.md Step 6 credential-lifetime callout)."
  fi

  kubectl get namespace "$INSIGHTS_NAMESPACE" >/dev/null 2>&1 || kubectl create namespace "$INSIGHTS_NAMESPACE"

  kubectl create secret generic postman-agent-secrets \
    --namespace "$INSIGHTS_NAMESPACE" \
    --from-literal=POSTMAN_API_KEY="$POSTMAN_INSIGHTS_API_KEY" \
    --from-literal=WORKSPACE_ID="$WORKSPACE_ID" \
    --dry-run=client -o yaml | kubectl apply -f -

  local manifest="$STATE_DIR/insights-agent-daemonset.yaml"
  render_insights_agent_manifest "$manifest"
  kubectl apply -f "$manifest"
  kubectl -n "$INSIGHTS_NAMESPACE" rollout status daemonset/postman-insights-agent --timeout=120s || \
    warn "Step 6: DaemonSet rollout status check timed out/failed — verify manually with 'kubectl -n ${INSIGHTS_NAMESPACE} get pods'."

  log "Step 6: driving traffic with e2e/generate_traffic.py so the agent has a call graph to observe."
  (
    cd "$REPO_ROOT/e2e"
    # shellcheck disable=SC1091
    source .venv-golden-path/bin/activate 2>/dev/null || { python3 -m venv .venv-golden-path && source .venv-golden-path/bin/activate && pip install -q -r requirements.txt; }
    REPORTS_URL="http://localhost:3001/v1" \
    STATUS_URL="http://localhost:3003/v1" \
    TRIAGE_URL="http://localhost:3002/v1" \
      python3 generate_traffic.py -n 50 -d 0.5
  )

  log "Step 6: traffic generation complete. Telemetry may take a few minutes to surface in the Catalog — do not conclude failure after 60 seconds (see CAPSTONE.md Step 6 callout)."
}

# ============================================================================
# The "Three Greens" Validation Gate — induced-failure demonstrations
# ============================================================================

demo_contract_drift() {
  log "Failure demo 1/3: Contract Drift."
  local scratch_spec="$STATE_DIR/reports-service-drifted.openapi.yaml"
  cp "$REPO_ROOT/services/reports-service/openapi.yaml" "$scratch_spec"

  # Add a bogus required response field the service does not actually return.
  # This mutates only a scratch copy — the real spec in the repo is untouched.
  python3 - "$scratch_spec" <<'PYEOF'
import sys, yaml
path = sys.argv[1]
with open(path) as f:
    spec = yaml.safe_load(f)
schemas = spec.get("components", {}).get("schemas", {})
report_schema = schemas.get("Report")
if report_schema is not None:
    report_schema.setdefault("required", []).append("contractDriftCanaryField")
    report_schema.setdefault("properties", {})["contractDriftCanaryField"] = {"type": "string"}
with open(path, "w") as f:
    yaml.safe_dump(spec, f, sort_keys=False)
PYEOF

  log "Failure demo 1/3: cataloging drifted spec as a scratch API definition."
  local drift_resp drift_api_id drift_collection_id
  drift_resp=$(postman_api POST "/apis?workspace=${WORKSPACE_ID}" "$(jq -n \
    --arg name "reports-service-drift-check" \
    --arg spec "$(cat "$scratch_spec")" \
    '{api: {name: $name, schema: {type: "openapi3", language: "yaml", schema: $spec}}}')")
  drift_api_id=$(echo "$drift_resp" | jq -r '.api.id')
  drift_collection_id=$(generate_collection_from_api "$drift_api_id" "reports-service-drift-check")
  inject_service_token_header "$drift_collection_id"

  local rc=0
  run_cli_gate "$drift_collection_id" "$DEV_ENV_ID" DEV "reports-service drift-check" || rc=$?

  if [ "$rc" -ne 0 ]; then
    log "Failure demo 1/3: PASS — CLI gate correctly returned non-zero (exit ${rc}) on injected contract drift."
  else
    warn "Failure demo 1/3: FAIL — expected a non-zero exit code, got 0. The drift was not caught."
  fi

  log "Failure demo 1/3: cleaning up scratch API definition ${drift_api_id}."
  postman_api DELETE "/apis/${drift_api_id}" >/dev/null || warn "Failure demo 1/3: could not delete scratch API ${drift_api_id}, remove it manually."
}

demo_shadow_api() {
  log "Failure demo 2/3: Shadow API trap (triage-service)."

  local base_url
  base_url="$(dev_base_url)"
  log "Failure demo 2/3: confirming triage-service is unreachable from the edge (expect 404)."
  local edge_status
  edge_status=$(curl -s -o /dev/null -w '%{http_code}' -H "Host: ${INGRESS_HOST}" "${base_url%/v1}/v1/triage/health" || echo "000")
  if [ "$edge_status" = "404" ]; then
    log "Failure demo 2/3: confirmed — edge probe of triage-service returned 404 as expected."
  else
    warn "Failure demo 2/3: expected 404 from the edge for triage-service, got ${edge_status}. Do not 'fix' this by adding an ingress rule (see k8s/triage-service/triage-service.yaml)."
  fi

  log "Failure demo 2/3: confirming triage-service IS reachable in-cluster."
  kubectl run "golden-path-shadow-check-$(date +%s)" --image=curlimages/curl -it --rm -n "$NAMESPACE" --restart=Never -- \
    curl -sS -o /dev/null -w 'in-cluster triage-service status: %{http_code}\n' http://triage-service.rpd311.svc.cluster.local/v1/health \
    || warn "Failure demo 2/3: in-cluster probe pod failed to run."

  log "Failure demo 2/3: check the Postman API Catalog Service Discovery view for workspace ${WORKSPACE_ID} — triage-service should only appear there once the Insights Agent (Step 6) has discovered it from inside the cluster, not from this edge probe."
}

demo_missing_dependency_edge() {
  log "Failure demo 3/3: Missing dependency edge (disable traceparent propagation)."

  log "Failure demo 3/3: setting TRACEPARENT_PROPAGATION_ENABLED=false and restarting pods."
  kubectl -n "$NAMESPACE" patch configmap rpd311-common --type merge \
    -p '{"data":{"TRACEPARENT_PROPAGATION_ENABLED":"false"}}'
  kubectl -n "$NAMESPACE" rollout restart deployment/reports-service deployment/triage-service deployment/status-service
  kubectl -n "$NAMESPACE" rollout status deployment/reports-service --timeout=120s
  kubectl -n "$NAMESPACE" rollout status deployment/triage-service --timeout=120s
  kubectl -n "$NAMESPACE" rollout status deployment/status-service --timeout=120s

  log "Failure demo 3/3: driving traffic with tracing disabled."
  (
    cd "$REPO_ROOT/e2e"
    # shellcheck disable=SC1091
    source .venv-golden-path/bin/activate 2>/dev/null || { python3 -m venv .venv-golden-path && source .venv-golden-path/bin/activate && pip install -q -r requirements.txt; }
    REPORTS_URL="http://localhost:3001/v1" \
    STATUS_URL="http://localhost:3003/v1" \
    TRIAGE_URL="http://localhost:3002/v1" \
      python3 generate_traffic.py -n 20 -d 0.5
  )
  log "Failure demo 3/3: MANUAL CHECK REQUIRED — open the API Catalog Overview tab for workspace ${WORKSPACE_ID} and confirm the dependency edges between services are gone (no query-able API for edge counts is assumed here)."

  log "Failure demo 3/3: restoring TRACEPARENT_PROPAGATION_ENABLED=true."
  kubectl -n "$NAMESPACE" patch configmap rpd311-common --type merge \
    -p '{"data":{"TRACEPARENT_PROPAGATION_ENABLED":"true"}}'
  kubectl -n "$NAMESPACE" rollout restart deployment/reports-service deployment/triage-service deployment/status-service
  kubectl -n "$NAMESPACE" rollout status deployment/reports-service --timeout=120s
  kubectl -n "$NAMESPACE" rollout status deployment/triage-service --timeout=120s
  kubectl -n "$NAMESPACE" rollout status deployment/status-service --timeout=120s
  log "Failure demo 3/3: tracing restored. Drive traffic again separately if you want to reconfirm the edges reappear."
}

demo_all_failures() {
  demo_contract_drift
  demo_shadow_api
  demo_missing_dependency_edge
}

# ============================================================================
# Teardown (idempotency requirement: re-runnable + a real cleanup path)
# ============================================================================

teardown() {
  log "Teardown: removing Postman workspace + Insights Agent for branch '${BRANCH_NAME}'."

  if [ -f "$STATE_FILE" ]; then
    if [ -z "${POSTMAN_API_KEY:-}" ]; then
      step1_authenticate
    fi

    local workspace_id dev_env_id test_env_id
    workspace_id="$(state_get workspaceId)"
    dev_env_id="$(state_get devEnvId)"
    test_env_id="$(state_get testEnvId)"

    [ -n "$dev_env_id" ] && { postman_api DELETE "/environments/${dev_env_id}" >/dev/null || warn "Teardown: could not delete Dev environment ${dev_env_id}."; }
    [ -n "$test_env_id" ] && { postman_api DELETE "/environments/${test_env_id}" >/dev/null || warn "Teardown: could not delete Test environment ${test_env_id}."; }
    [ -n "$workspace_id" ] && { postman_api DELETE "/workspaces/${workspace_id}" >/dev/null || warn "Teardown: could not delete workspace ${workspace_id}."; }

    rm -f "$STATE_FILE"
    log "Teardown: Postman resources for '${WORKSPACE_NAME}' removed and state file cleared."
  else
    log "Teardown: no state file found for branch '${BRANCH_NAME}' — nothing to delete in Postman."
  fi

  if kubectl get namespace "$INSIGHTS_NAMESPACE" >/dev/null 2>&1; then
    kubectl delete daemonset postman-insights-agent -n "$INSIGHTS_NAMESPACE" --ignore-not-found
    kubectl delete secret postman-agent-secrets -n "$INSIGHTS_NAMESPACE" --ignore-not-found
    log "Teardown: Insights Agent removed from namespace ${INSIGHTS_NAMESPACE}."
  else
    log "Teardown: namespace ${INSIGHTS_NAMESPACE} does not exist — Insights Agent already absent."
  fi
}

# ============================================================================
# Argument parsing / main
# ============================================================================

usage() {
  sed -n '2,25p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

main() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --skip-baseline) SKIP_BASELINE=true ;;
      --demo-failures) DEMO_FAILURES=true ;;
      --teardown) TEARDOWN=true ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown argument: $1 (see --help)" ;;
    esac
    shift
  done

  require_cmd kubectl
  require_cmd minikube
  require_cmd jq
  require_cmd curl
  require_cmd python3
  require_cmd git

  if [ "$TEARDOWN" = true ]; then
    teardown
    exit 0
  fi

  require_cmd postman
  require_env POSTMAN_SERVICE_ACCOUNT_KEY

  log "golden-path.sh starting for branch '${BRANCH_NAME}' -> workspace '${WORKSPACE_NAME}'."

  if [ "$SKIP_BASELINE" = false ]; then
    step0_baseline
  else
    log "Step 0: skipped by --skip-baseline. Starting port-forwards for existing pods."
    start_service_port_forwards
  fi

  step1_authenticate
  step2_provision_workspace
  assert_token_not_expiring_soon
  step3_catalog_specs
  step4_generate_collection
  assert_token_not_expiring_soon
  step5_run_cli_gates

  if [ "$DEMO_FAILURES" = true ]; then
    demo_all_failures
  fi

  step6_deploy_insights_agent

  log "golden-path.sh complete. Workspace: ${WORKSPACE_NAME} (${WORKSPACE_ID})"
  log "Run './golden-path.sh --teardown' when this branch is done to clean up."
}

main "$@"
