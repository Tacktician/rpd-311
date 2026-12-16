#!/usr/bin/env bash
# Course chapter 2: create the two private keys the proxy needs before it starts.
#   ca-private-key.pem         the proxy uses it to issue certificates to developer machines
#   reference-private-key.pem  the proxy uses it to decrypt secret references
#   reference-public-key.pem   registered in Passport in the next step (this one is not secret)
#
# These keys are never overwritten. A new reference key makes every existing secret reference
# stop working, and a new CA key means every machine must trust the new CA.
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
need_cmd openssl
valid_name "$NAME"
D="$(state_dir)/keys"; mkdir -p "$D"; chmod 700 "$D"

gen() { # gen <file> : RSA 2048 private key, only if missing
  if [ -s "$D/$1" ]; then log "$1 already exists, keeping it"; else
    ( umask 077; openssl genrsa -out "$D/$1" 2048 2>/dev/null ); log "created $1"; fi
}
gen ca-private-key.pem
gen reference-private-key.pem
openssl rsa -in "$D/reference-private-key.pem" -pubout -out "$D/reference-public-key.pem" 2>/dev/null
chmod 600 "$D"/*-private-key.pem

log "keys are in $D"
printf '  ca-private-key.pem         sha256 %s\n' "$(openssl dgst -sha256 "$D/ca-private-key.pem" | awk '{print $NF}' | cut -c1-16)"
printf '  reference-public-key.pem   sha256 %s\n' "$(openssl dgst -sha256 "$D/reference-public-key.pem" | awk '{print $NF}' | cut -c1-16)"
cat <<MSG

Back up both private keys somewhere offline that only the Passport admins can read. Losing
reference-private-key.pem means registering the proxy again and recreating every secret reference.
MSG
