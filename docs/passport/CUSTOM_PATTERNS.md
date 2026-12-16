# Guide: detect Anthropic admin keys with a custom pattern

This guide assumes the local Docker proxy from [PASSPORT.md](PASSPORT.md), with the keys folder mounted at `/tmp/pp-local`. Every key below is made up. Never test with a real key.

**What to expect.** The proxy already flags standard `sk-ant-api03-…` keys with its built-in patterns. This test adds a custom pattern for `sk-ant-admin01-…` admin keys, which the built-ins did not flag in our test. If you add a pattern that overlaps a built-in one, the console shows only the built-in type, so use the admin-key shape for a clear result.

## 1. Create the patterns file

In the keys folder (`KEYS=~/.passport-proxy-local`):

```bash
cat > "$KEYS/scan-patterns.json" <<'EOF'
[
  {"name": "Anthropic Admin Key (custom test)", "pattern": "sk-ant-admin[0-9]{2}-[A-Za-z0-9_-]{80,}"}
]
EOF
python3 -c "import json,sys; print(len(json.load(open(sys.argv[1]))), 'pattern(s), valid JSON')" "$KEYS/scan-patterns.json"
```

The pattern is a regular expression, and backslashes in JSON must be doubled, so this one avoids them.

## 2. Recreate the proxy with two extra settings

Add these to your existing `docker run` command:

```bash
-e PASSPORT_PROXY_SECRET_SCAN_LOG=1 \
-e PASSPORT_PROXY_SECRET_SCAN_PATTERNS_FILE=/tmp/pp-local/scan-patterns.json \
```

The value must be `1`, not `true`. The file is read at startup, so recreate the container after any change to it.

## 3. Confirm it loaded

```bash
docker logs pp-proxy-local 2>&1 | grep -E "extra secret-scan patterns|secret scanning enabled"
```

Both lines should appear. In the proxy console (`/v2/console/`), **Proxy settings** should show **Log raw secrets: On** and **Custom patterns** set to the file path instead of "Built-in only".

## 4. Send a made-up admin key through the proxy

Send one, plus a control that should not match:

```bash
passport refresh
FAKE="sk-ant-admin01-$(LC_ALL=C tr -dc 'A-Za-z0-9_-' </dev/urandom | head -c 93)AA"
curl -sS -o /dev/null -w "%{http_code}\n" \
  --proxy https://localhost:8443 --proxy-cacert ~/.passport/ca.pem \
  --proxy-cert ~/.passport/cert.pem --proxy-key ~/.passport/key.pem \
  --cacert "$KEYS/proxy-ca.pem" \
  -H "x-api-key: $FAKE" https://passport-demo.mock.postman.postman.dev/
```

Repeat with `-H "x-api-key: sk-ant-not-a-real-key"` as the control. The HTTP status is the upstream's own answer and doesn't matter for detection. `proxy-ca.pem` comes from `curl -s http://localhost:8081/ca.pem`.

## 5. Check the result

After about a second (audit batching), in the proxy console:

- **Activity** shows `Raw · Anthropic Admin Key (custom test)` in the **Secret** column for the first call and a dash for the control.
- **Overview**'s **Secrets exposed** goes up by 1.

The detection stores the type and a 4-character fingerprint, never the key.

## 6. Troubleshooting

- **Custom patterns still "Built-in only":** the variable name or path is wrong, or the container wasn't recreated.
- **Detection is off:** `PASSPORT_PROXY_SECRET_SCAN_LOG` isn't exactly `1`.
- **No console data:** the console needs an S3 audit sink (see the console section in [PASSPORT.md](PASSPORT.md)).
- **Nothing flagged for a standard `sk-ant-api03-…` key under your custom name:** expected. The built-in type shows instead.

## 7. Clean up

Remove the two `-e` settings and recreate the container, then delete the patterns file. Detection only observes, so nothing was blocked at any point.
