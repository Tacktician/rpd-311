#!/usr/bin/env bash
# Shared helpers. Source this file; do not run it.
#   source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
#
# Rules every script in this kit follows:
#   - Never print a secret: registry key, private keys, tokens. Print sha256 or "set"/"unset" instead.
#   - Nothing is created in AWS without the operator typing the name of what is being created or destroyed.
#   - Every script is safe to run again.

set -euo pipefail

KIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Load deploy/.env if present. Variables already set in the environment win. Values are never printed.
if [ -f "$KIT_ROOT/.env" ]; then
  while IFS='=' read -r _k _v; do
    case "$_k" in ''|\#*) continue ;; esac
    [ -n "${_v}" ] && [ -z "${!_k:-}" ] && export "$_k=$_v"
  done < "$KIT_ROOT/.env"
  unset _k _v
fi
# Private keys and generated files live here, outside any git repository.
KIT_HOME="${PASSPORT_KIT_HOME:-$HOME/.passport-kit}"
# Everything the kit creates is named from this. Lowercase letters, digits and hyphens only.
NAME="${PASSPORT_KIT_NAME:-passport}"
export AWS_REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-2}}"
export AWS_DEFAULT_REGION="$AWS_REGION"
CHART_VERSION="${PASSPORT_CHART_VERSION:-0.6.0}"
REGISTRY_HOST="ociregistry.usepassport.ai"

log()  { printf '\033[1m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }

need_cmd() { for c in "$@"; do command -v "$c" >/dev/null 2>&1 || die "missing tool: $c"; done; }

# Fails if a variable is empty. Never prints the value.
need_var() { for v in "$@"; do [ -n "${!v:-}" ] || die "set $v first (see the README)"; done; }

valid_name() { [[ "$1" =~ ^[a-z][a-z0-9-]{1,30}$ ]] || die "name '$1' must be lowercase letters, digits and hyphens, 2-31 chars, starting with a letter"; }

# Checks the AWS profile works. Read-only. Prints the account and the caller, never credentials.
aws_check() {
  need_cmd aws
  [ -n "${AWS_PROFILE:-}" ] || die "set AWS_PROFILE (for example: export AWS_PROFILE=james.tacker-academy-developer)"
  local out
  out="$(aws sts get-caller-identity --query '[Account,Arn]' --output text 2>&1)" \
    || die "AWS sign-in failed for profile '$AWS_PROFILE'. For SSO run: aws sso login --profile $AWS_PROFILE"$'\n'"$out"
  ACCOUNT_ID="$(printf '%s' "$out" | awk '{print $1}')"
  CALLER_ARN="$(printf '%s' "$out" | awk '{print $2}')"
  export ACCOUNT_ID CALLER_ARN
  log "AWS account $ACCOUNT_ID, region $AWS_REGION, profile $AWS_PROFILE"
}

# confirm_name <thing> <expected>: the operator must type the exact name. Used before create and destroy.
confirm_name() {
  local what="$1" expected="$2" typed
  [ "${PASSPORT_KIT_YES:-}" = "$expected" ] && return 0   # unattended runs set PASSPORT_KIT_YES=<name>
  printf '%s\nType "%s" to continue: ' "$what" "$expected"
  read -r typed
  [ "$typed" = "$expected" ] || die "not confirmed"
}

state_dir() { mkdir -p "$KIT_HOME/$NAME"; chmod 700 "$KIT_HOME" "$KIT_HOME/$NAME"; printf '%s' "$KIT_HOME/$NAME"; }
