# Passport lab: call the Postman API without holding the key (stretch goal)

This lab runs a Passport Proxy next to the rpd-311 cluster and protects one credential, your Postman API key. You will register an API, point a secret reference at a key in Vault, approve your own access, and call `api.getpostman.com` from the Passport CLI without the key ever appearing in your shell, a file or the command.

The lab teaches Passport, not Kubernetes or Vault. A `Makefile` in this folder starts the cluster, deploys the sample app, creates the keys and Secrets, runs a throwaway Vault and installs the proxy. You do the parts that live in the Passport app and CLI.

It is separate from the API Catalog capstone in [`../api-catalog/CAPSTONE.md`](../api-catalog/CAPSTONE.md). You do not need that lab, and it does not need this one.

Tested on minikube 1.38.1 (Docker driver, Apple silicon), Passport CLI 0.9.2 and Passport chart 0.6.0, on 2026-11-23. The `Makefile` targets that touch only local files and read-only cluster state were run; a full `make up` on a fresh machine has not been run end to end.

## What the lab sets up

| Piece | Where it runs | Created by |
|---|---|---|
| The three rpd-311 services, Postgres, Redis, LocalStack | namespace `rpd311` | `make app` |
| Passport CA and reference keys | `~/passport-lab/passport-keys` (outside this repo) and Secret `passport-keys` | `make keys` |
| A throwaway HashiCorp Vault in dev mode | namespace `passport` | `make vault` |
| Your Postman API key, stored in Vault as `postman-api-key` | Vault | `make vault-secret` |
| The Passport Proxy (2 replicas) | namespace `passport` | `make registry`, `make proxy` |

Two things differ from a real deployment. Vault runs in dev mode with a fixed token and keeps data in memory. The proxy is reached through `kubectl port-forward` instead of a load balancer with a DNS name and a certificate from a certificate authority.

## Before you start

You need:

- macOS or Linux, Docker (running), `minikube`, `kubectl`, Helm 3.8 or later, `openssl` and `make`. `make check` tests for them.
- Docker Desktop with at least 8 GB of memory (Settings, Resources). The default `MEMORY=7500` for minikube must fit inside it. If `minikube start` stops with `MK_USAGE: Docker Desktop has only ...`, raise the Docker limit or pass a smaller `MEMORY=...`.
- A Passport organization you can use for the lab. Sign up at <https://app.usepassport.ai/>, then:
  1. **Org Settings > Overview**: copy the **Organization ID** (it starts with `org_`).
  2. **Org Settings > Registry > Generate credential**: copy the credential. It is shown once.
  3. **Home > Create namespace**: create a namespace called `rpd311-apis`. (Passport namespaces are groups of APIs, not Kubernetes namespaces.)
- A Postman API key for your own account.

Export the three values in the shell you will run `make` from. `read -s` keeps them out of your history and off the screen:

```bash
read -rs "PASSPORT_REGISTRY_KEY?Registry credential: " && echo && export PASSPORT_REGISTRY_KEY
read -rs "POSTMAN_API_KEY?Postman API key: " && echo && export POSTMAN_API_KEY
export PASSPORT_ORG_ID="org_..."
```

(In bash, use `read -rsp "Registry credential: " PASSPORT_REGISTRY_KEY`.) The `read` command prints nothing while you type. Press Return when you are done.

## Start everything

From the repository root:

```bash
make -C docs/passport up
```

This runs, in order: `check`, `cluster`, `app`, `keys`, `vault`, `vault-secret`, `registry` and `proxy`. It takes several minutes the first time. Every step is safe to run again, and `make -C docs/passport help` lists each one. A few pod restarts in the first minutes are normal while Postgres and LocalStack start.

Then open a second terminal and leave this running:

```bash
make -C docs/passport forward
```

It forwards the proxy's management port (8081) and proxy port (8443) to `localhost`. If it stops, run it again. Restart it after any proxy restart, because it attaches to one pod.

Check the result with `make -C docs/passport status`. It lists the pods, asks the proxy if it is ready, and tells you whether Vault still holds the Postman key.

## Register the proxy in the Passport app

In the app, open **Access proxies** and click **Create access proxy**.

| Field | Value |
|---|---|
| Proxy name | `rpd311-lab-proxy` |
| Proxy endpoint | `https://localhost:8443` |
| Management host URL | `http://localhost:8081` |
| Vault providers | Hashicorp |
| Public key | the output of `make -C docs/passport public-key` |

You cannot change the public key after you create the access proxy. Paste the whole block, including the `BEGIN` and `END` lines.

On one trial organization the **Create access proxy** button did not appear, even though the docs describe it. If yours is missing, ask the Passport team. The console is the documented route, and this lab has no supported alternative.

If your organization already has registrations, the proxy you just made should be the default. Secret references are encrypted for the default proxy, and an old default can make new references fail with `502 failed to decrypt vault reference`.

## Add the API as a resource

Open the `rpd311-apis` namespace. These captures show the Postman API being added by hand.

![An empty namespace says No resources in this namespace yet and offers Add resources.](images/adding-resources/add-resource-step-1.png)

1. Open the **Resources** tab and click **Add resources**.

![The Import step offers a file drop, a pasted cURL, or Add an endpoint manually.](images/adding-resources/add-resource-step-2.png)

2. The wizard has five steps. Click **Add an endpoint manually**.

![The endpoint form filled in with host api.getpostman.com, method GET, path /me and auth header label X-API-Key.](images/adding-resources/add-resource-step-3.png)

3. Fill in the form, then click **Add manual endpoint**:

   | Field | Value |
   |---|---|
   | Resource host | `api.getpostman.com` (no port) |
   | HTTP method | `GET` |
   | Path or path pattern | `/me` |
   | Auth header label | `X-API-Key` |

![The Name group step describes a resource group as a folder inside the namespace.](images/adding-resources/add-resource-step-4.png)

4. Name the resource group `api.getpostman.com`.

![The Map secrets step shows 0 of 1 secrets mapped.](images/adding-resources/add-resource-step-5.png)

5. Leave the secret unmapped for now and click **Create resources**.

![The resource group page lists the endpoint with the Map secrets and Request access buttons.](images/adding-resources/add-resource-step-6.png)

6. The group page lists the endpoint. It reads **Mapping 0 of 1 endpoints mapped** until you map a secret.

## Create the secret reference

A secret reference tells Passport which entry in your store holds the credential. It does not contain the credential.

![The resource group page with the Map secrets button.](images/mapping-secrets/map-secrets-step-1.png)

1. On the resource group page, click **Map secrets**.

![The dialog lists X-API-Key as Not mapped, with a dropdown that says Choose or create a vault reference.](images/mapping-secrets/map-secrets-step-2.png)

2. Open the dropdown next to `X-API-Key`.

![The dropdown has a search box and Create new vault reference.](images/mapping-secrets/map-secrets-step-3.png)

3. Choose **Create new vault reference**.

![The create form with Secret Name, Vault type and Vault key.](images/mapping-secrets/map-secrets-step-4.png)

4. Fill it in, then click **Save vault reference**:

   | Field | Value |
   |---|---|
   | Secret Name | `postman-api` |
   | Vault type | Hashicorp |
   | Vault key | `postman-api-key` |

   The vault key has no `secret/` prefix. References cannot be edited or deleted in the console, so check all three values first.

![The header label now shows Mapped, and the dialog reports 1 of 1 secrets mapped.](images/mapping-secrets/map-secrets-step-5.png)

5. Click **Save mappings**. Saving the reference does not map it. This second click does.

![The group page reads Mapping 1 of 1 endpoints mapped and the endpoint lists the reference.](images/mapping-secrets/map-secrets-step-6.png)

6. The group page now reads **Mapping 1 of 1 endpoints mapped**.

## Request and approve access

In this lab you are both the requester and the approver, as an organization Admin.

![The namespace page with the Request access button.](images/requesting-access/request-access-step-1.png)

1. Open the namespace and click **Request access**.

![The resource group ticked, with a Request access button in the bar that appears.](images/requesting-access/request-access-step-2.png)

2. Tick the resource group, then click **Request access** in the bar.

![The Request credentials dialog with an access duration and a reason.](images/requesting-access/request-access-step-3.png)

3. Choose a duration (the default is 7 days), give a reason and click **Send request**.

![Approval requests, For your review, with a pending request and Approve and Reject buttons.](images/requesting-access/request-access-step-4.png)

4. Open **Approval requests > For your review**. Your request is **Pending**. Click **Approve**.

![The request status is Approved and the actions are gone.](images/requesting-access/request-access-step-5.png)

5. The status changes to **Approved**.

![My access, with the grant row to expand.](images/requesting-access/request-access-step-6.png)

6. Open **My access** and expand the row.

![The expanded row lists the secret reference for X-API-Key, with a Copy button.](images/requesting-access/request-access-step-7.png)

7. The expanded row shows the reference, `{{vault:<uuid>}}`. Copy it. It is a pointer, not a secret.

## Connect the Passport CLI and call the API

Install the CLI from the [Passport docs](https://docs.usepassport.ai). If you ever installed Passport CLI Community Edition, remove it first, because it also installs a command called `passport`.

```bash
passport login --no-setup
passport setup --management-url http://localhost:8081 --proxy-url https://localhost:8443 --no-daemon
```

`login` shows a confirmation code. Check that it matches the code in the browser. `http://localhost` is the one plain-HTTP management URL the CLI accepts, for local development. `setup` prints a warning that the Passport CA is not trusted by the machine. You do not need to trust it for `passport request`.

Your certificate lasts about five minutes. Refresh it, check the reference, then call the API:

```bash
passport refresh
passport whoami
passport request "https://api.getpostman.com/me" -H "X-API-Key: {{vault:<uuid-from-whoami>}}"
```

The response is your Postman account's details. No API key appears in your shell, your history or the command. Do not paste the output into a public place unredacted.

Use the UUID, not the secret name. `{{vault:postman-api}}` is not substituted. Run `passport refresh` again whenever calls start failing after a few minutes.

## Troubleshooting

Add `--show-headers` to `passport request` to see the response status and headers.

| What you see | Likely cause | Fix |
|---|---|---|
| `502`, header `x-passport-proxy-error: missing-ref`, body `missing vault reference: <uuid>` | The grant is fine but the value is not in Vault. Dev-mode Vault keeps data in memory and forgets it when its pod restarts, for example after `minikube start`. | `make -C docs/passport vault-secret` |
| `401` from the API (for Postman, `Invalid API Key`) and a header `x-passport-proxy-passthrough-refs: <uuid>` | The proxy did not recognise the reference, so it sent the text as it was. A typo, a revoked or expired grant, or a stale UUID. | Run `passport whoami` and use the UUID it lists now. A new grant for the same endpoint gets a **new** UUID. |
| `401` from the API, **no** `x-passport-proxy-passthrough-refs` header, and `whoami` lists the reference | The proxy replaced the reference, and the API rejected the stored value. It is wrong, expired or revoked at the API. | Store a good key: `make -C docs/passport vault-secret` |
| `passport whoami` says credentials are inactive, or calls stop after a few minutes | The certificate expired. | `passport refresh` |
| `connection refused` on `localhost:8081` or `:8443` | The port-forward stopped. | `make -C docs/passport forward` |
| The Docker proxy exits with `open /tmp/pp-local/ca.pem: no such file or directory` | macOS cleared `/tmp`, which held the proxy keys. | Keep the keys outside `/tmp`. See [Alternative: run the proxy in plain Docker](#alternative-run-the-proxy-in-plain-docker). |
| `502` and `x509: certificate signed by unknown authority` | The proxy does not trust an upstream's certificate. Only the stretch goal below needs this. | `make -C docs/passport stretch-up` |
| `minikube start` fails with `MK_USAGE: Docker Desktop has only ...` | Docker has less memory than `MEMORY`. | Raise Docker's memory, or run `make cluster MEMORY=6000`. |

## Alternative: run the proxy in plain Docker

If you only want to try Passport and do not need the cluster, you can run the proxy and a throwaway Vault as two Docker containers. The proxy then listens on `localhost:8443` and `localhost:8081` directly, so do not run it at the same time as `make forward`, which uses the same ports. Registering the proxy, adding an API and approving access in the Passport app work as described above. The container steps themselves come from the Passport setup guide, which the Passport Claude Code plugin runs for you when you ask it to "setup passport".

The one thing that goes wrong is where the keys live. That guide puts them in `/tmp/pp-local`, and macOS clears `/tmp` from time to time. When that happens the proxy exits at startup with:

```
startup failed: config: PASSPORT_PROXY_PRIVATE_KEY_PATH: open /tmp/pp-local/ca.pem: no such file or directory
```

Keep the keys somewhere that survives, outside this repository, and mount that folder instead:

```bash
KEYS=~/.passport-proxy-local
mkdir -p "$KEYS" && chmod 700 "$KEYS"
[ -f "$KEYS/ca.pem" ]  || openssl genrsa -out "$KEYS/ca.pem" 2048
[ -f "$KEYS/ref.pem" ] || openssl genrsa -out "$KEYS/ref.pem" 2048
openssl rsa -in "$KEYS/ref.pem" -pubout -out "$KEYS/reference-public-key.pem"

docker run -d --name pp-proxy-local --network pp-net -p 8443:8443 -p 8081:8081 \
  -v "$KEYS":/tmp/pp-local \
  -e PASSPORT_PROXY_PRIVATE_KEY_PATH=/tmp/pp-local/ca.pem \
  -e PASSPORT_PROXY_REFERENCE_PRIVATE_KEY_PATH=/tmp/pp-local/ref.pem \
  -e PASSPORT_PROXY_JWKS_URL=https://api.usepassport.ai/api/v1/bundles/.well-known/jwks.json \
  -e PASSPORT_PROXY_ALLOWED_TEAM_IDS="$PASSPORT_ORG_ID" \
  -e PASSPORT_PROXY_AUDIT_SINK=stdout \
  -e PASSPORT_PROXY_DATAPLANE_CERT_SANS=localhost \
  -e PASSPORT_PROXY_VAULT_SOURCE=hashicorp \
  -e VAULT_ADDR=http://pp-vault-dev:8200 \
  -e VAULT_TOKEN=root-token-for-local-dev \
  ociregistry.usepassport.ai/passport/passport-proxy:latest
```

This assumes the `pp-net` network and a `pp-vault-dev` container from the setup guide already exist. Check the proxy with `curl -s -o /dev/null -w "%{http_code}\n" http://localhost:8081/readyz`, which should print `200`.

Two consequences of losing the keys:

- **`ref.pem` is the reference key.** The proxy's public half is registered in the Passport app, and secret references are encrypted for it. A new `ref.pem` means a new proxy registration and new secret references. The old ones cannot be decrypted. Only generate it if the file is missing, as the commands above do.
- **The dev Vault is in memory.** If its container restarts it forgets every secret, and calls fail with `missing vault reference` until you store the value again.

### View the proxy console

The proxy image has a built-in web console that shows the requests it has handled. It is separate from the Passport app. It needs two things: a sign-in, and somewhere to read audit history from. The sign-in is off until you set a user and a password hash. The history comes from an audit sink the console can read. For a local run that means an S3 bucket, and LocalStack provides one. The `stdout` sink used above is not readable by the console, and neither was a `file` sink I tried: the console showed no audit source with both.

Tested with the proxy image built 2026-12-03. Older images only have the original console at `/console`, and the `PASSPORT_PROXY_CONSOLE_V2` setting below does nothing there. Pull again to get the new one: `docker pull ociregistry.usepassport.ai/passport/passport-proxy:latest`.

1. Create a console login. The password is bcrypt-hashed, and the hash is written to an env file because its `$` characters would be expanded by the shell if you passed it with `-e`:

   ```bash
   KEYS=~/.passport-proxy-local
   (umask 077
    PW=$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-20)
    printf 'user: admin\npassword: %s\n' "$PW" > "$KEYS/console-credentials"
    printf 'PASSPORT_PROXY_CONSOLE_USER=admin\nPASSPORT_PROXY_CONSOLE_PASSWORD_HASH=%s\n' \
      "$(htpasswd -nbBC 10 admin "$PW" | cut -d: -f2-)" > "$KEYS/console.env")
   cat "$KEYS/console-credentials"
   ```

   `htpasswd` ships with macOS. On Linux it is in `apache2-utils` or `httpd-tools`.

2. Start LocalStack with a bucket for the audit log. The proxy's S3 sink always uses virtual-host-style addressing (`<bucket>.<host>`), so the two network aliases make that name resolve to the LocalStack container:

   ```bash
   docker run -d --name pp-localstack --network pp-net \
     --network-alias s3.localhost.localstack.cloud \
     --network-alias pp-audit.s3.localhost.localstack.cloud \
     -e SERVICES=s3 localstack/localstack:3
   until docker exec pp-localstack awslocal s3 ls >/dev/null 2>&1; do sleep 2; done
   docker exec pp-localstack awslocal s3 mb s3://pp-audit
   ```

3. Recreate the proxy with the console and the S3 audit sink. This is the earlier `docker run` with `PASSPORT_PROXY_AUDIT_SINK=stdout` replaced and the console settings added:

   ```bash
   docker rm -f pp-proxy-local
   docker run -d --name pp-proxy-local --network pp-net -p 8443:8443 -p 8081:8081 \
     -v "$KEYS":/tmp/pp-local --env-file "$KEYS/console.env" \
     -e PASSPORT_PROXY_CONSOLE_V2=true \
     -e PASSPORT_PROXY_PRIVATE_KEY_PATH=/tmp/pp-local/ca.pem \
     -e PASSPORT_PROXY_REFERENCE_PRIVATE_KEY_PATH=/tmp/pp-local/ref.pem \
     -e PASSPORT_PROXY_JWKS_URL=https://api.usepassport.ai/api/v1/bundles/.well-known/jwks.json \
     -e PASSPORT_PROXY_ALLOWED_TEAM_IDS="$PASSPORT_ORG_ID" \
     -e PASSPORT_PROXY_AUDIT_SINK=s3 \
     -e PASSPORT_PROXY_AUDIT_S3_BUCKET=pp-audit \
     -e PASSPORT_PROXY_AUDIT_S3_REGION=us-east-1 \
     -e PASSPORT_PROXY_AUDIT_S3_PREFIX=audit/ \
     -e PASSPORT_PROXY_AUDIT_BATCH_FLUSH_MS=1000 \
     -e PASSPORT_PROXY_AUDIT_BATCH_MAX_EVENTS=1 \
     -e AWS_ENDPOINT_URL_S3=http://s3.localhost.localstack.cloud:4566 \
     -e AWS_ACCESS_KEY_ID=test -e AWS_SECRET_ACCESS_KEY=test \
     -e AWS_EC2_METADATA_DISABLED=true \
     -e PASSPORT_PROXY_DATAPLANE_CERT_SANS=localhost \
     -e PASSPORT_PROXY_VAULT_SOURCE=hashicorp \
     -e VAULT_ADDR=http://pp-vault-dev:8200 \
     -e VAULT_TOKEN=root-token-for-local-dev \
     ociregistry.usepassport.ai/passport/passport-proxy:latest
   ```

   The two `BATCH` settings make each request show up within a second. Without them the proxy batches events, and nothing appeared in the bucket for at least 26 seconds. Drop them if you do not mind waiting. The `audit/` prefix with a trailing slash produces keys that start `audit//`. That is harmless.

4. Make a few calls so there is something to see (`passport refresh`, then the `passport request` from the section above), and open <http://localhost:8081/v2/console/>. Sign in as `admin` with the password in `~/.passport-proxy-local/console-credentials`. The original console is still at <http://localhost:8081/console> and uses the same login.

#### What you will see

The new console (`/v2/console/`) has five pages, picked from the bar along the top. The **7d** menu at the right sets the time range. Every page is built from the proxy's own audit files, so it shows only calls that went through this proxy.

**Overview** counts the secrets that were protected by a Passport reference, the raw secrets seen in traffic, and the requests the proxy blocked. Three `curl` calls through the proxy appear as three protected requests and 100% protection coverage.

![The Overview page: 1 secret protected, 0 exposed, 100% protection coverage, 0 blocked, and a bar chart showing 3 protected requests today.](images/proxy-console/v2-overview.png)

**Secrets** lists each Passport reference the proxy saw used, which resource group it belongs to, and how protected it is. Values are never stored. A reference shows as `vault:` plus the first characters of its UUID.

![The Secrets page: one Passport reference, vault:9fbf5fff, for passport-demo.mock.postman.postman.dev GET /, shown as Protected 100% with 3 requests and 1 identity.](images/proxy-console/v2-secrets.png)

**Resource Monitoring** shows each API the proxy forwarded to, with its health, how many calls got a non-error answer, and the 95th-percentile response time, which includes the upstream API.

![The Resource Monitoring page: one healthy resource group, passport-demo.mock.postman.postman.dev, with 3 requests, 100% coverage, 0 exposed, 100% 2xx and a p95 of 578 ms.](images/proxy-console/v2-resource-monitoring.png)

**Activity** lists every call, newest first: who called, what the proxy decided, what the API answered, how long it took, and whether the call used a reference or sent a raw secret. The search box takes filters such as `status:5xx` or `caller:<name>`.

![The Activity page: three GET calls to passport-demo.mock.postman.postman.dev, each Forwarded with an upstream 200 and a Reference secret, plus filters for outcome, caller and raw secrets.](images/proxy-console/v2-activity.png)

**People** lists everyone who called through the proxy, how much of their traffic used references, and when they were last seen.

![The People page: one person with an identity, 3 requests, 1 resource group, 100% coverage, no raw secrets and none blocked.](images/proxy-console/v2-people.png)

At the bottom of Overview, **How this proxy is set up** summarizes the proxy's configuration: the secret store, how clients authenticate, certificate lifetime, rate limiting, certificate revocation, where the audit log goes, and whether raw-secret detection is on. It is the quickest way to audit a proxy you did not set up. The **Proxy settings** link opens the full list.

![The How this proxy is set up panel: HashiCorp Vault, certificates (mTLS), raw-secret detection Off with built-in patterns and no blocking, rate limiting Off, certificate revocation Off, audit log in Amazon S3, and password sign-in for the console.](images/proxy-console/v2-proxy-settings.png)

The original console (`/console`) shows the same traffic with a sidebar of Overview, Accessed APIs, Activity and Access. Its time range menu (top right) was set to the last 15 minutes in these screenshots, so widen it if calls made earlier do not appear. Select a request to see its details, including the reference that was resolved and the raw OTLP audit event.

![The original console's Overview page: 3 total requests, 100% success rate, 0 blocked, 0 secrets detected, 1 API reached, and a Top APIs table with one endpoint.](images/proxy-console/original-overview.png)

![The original console's request detail panel: outcome 200, the caller, duration, user agent, the resolved reference UUID, and the raw OTLP event below.](images/proxy-console/original-request-detail.png)

#### Turn on raw-secret detection

Raw-secret detection is **off by default**, and the Overview tiles look the same whether it is on or off. With it off, a request that carries a raw key is counted under **No secret detected**, and **Secrets exposed** stays at 0. A 0 on that tile is only meaningful once the setup panel shows detection as on.

![The Overview page with detection off: 1 secret protected, 0 secrets exposed, 100% coverage, and a chart counting 5 protected and 10 No secret detected requests.](images/proxy-console/v2-overview-detection-off.png)

Detection only observes. It never blocks a request (the setup panel shows **Blocks requests: No**). To turn it on for the Docker proxy, add this to the `docker run` command in step 3 above:

```bash
  -e PASSPORT_PROXY_SECRET_SCAN_LOG=1 \
```

The value must be `1`. The proxy ignored `true` here and the settings page kept showing it as off. Confirm it took effect with `docker logs pp-proxy-local 2>&1 | grep "secret scanning enabled"`, or by checking that **Log raw secrets** reads **On** on the Proxy settings page. The Helm chart exposes the same switch as `secretScan.logMode`. Rendering chart 0.6.0 with `logMode: true` sets `PASSPORT_PROXY_SECRET_SCAN_LOG` to `"1"`, so you do not need to set the string yourself.

To see it work, send a request that carries a made-up key in the shape of a GitHub personal access token (use a fake value, never a real one):

```bash
passport refresh
curl --proxy https://localhost:8443 --proxy-cacert ~/.passport/ca.pem \
  --proxy-cert ~/.passport/cert.pem --proxy-key ~/.passport/key.pem \
  --cacert ~/.passport-proxy-local/proxy-ca.pem \
  -H "Authorization: Bearer ghp_Z9y8X7w6V5u4T3s2R1q0P9o8N7m6L5k4J3i2" \
  https://passport-demo.mock.postman.postman.dev/
```

Detection happens in the proxy, so the status the upstream API returns does not matter. In a test with five fake keys, all four GitHub-style tokens were detected, whether they were in a header, a bearer token, a JSON body or a query string. The AWS documentation example key (`AKIAIOSFODNN7EXAMPLE`) was not. Each detection records the secret's type and a 4-character fingerprint, never the value. **Secrets exposed** counts distinct secrets, so the same token sent three times counts once, and the Activity page has a **Raw secret sent** filter for the calls. The request is still forwarded and the API answers it as usual.

##### Built-in and custom patterns

The proxy ships with a built-in list of secret patterns, and the GitHub personal access token pattern above came from that list. You do not need a patterns file for detection to work. The setup panel shows **Patterns: Built-in** until you add your own, and the Proxy settings page lists **Custom patterns** as **Built-in only**. This guide has not seen the full built-in list, so test with a fake value before you rely on a given secret type being covered.

To add your own patterns, point `PASSPORT_PROXY_SECRET_SCAN_PATTERNS_FILE` at a JSON file inside the container. Custom patterns are added to the built-ins, not swapped for them. For a second, step-by-step example that detects Anthropic admin keys, see [CUSTOM_PATTERNS.md](CUSTOM_PATTERNS.md). The keys folder is already mounted at `/tmp/pp-local`, so a file saved there is visible to the proxy:

```bash
cat > ~/.passport-proxy-local/scan-patterns.json <<'EOF'
[
  {"name": "Corp Test Token", "pattern": "CORP-[0-9]{8}"}
]
EOF
```

Add `-e PASSPORT_PROXY_SECRET_SCAN_PATTERNS_FILE=/tmp/pp-local/scan-patterns.json` to the `docker run` command, next to `PASSPORT_PROXY_SECRET_SCAN_LOG=1`, and recreate the container. Each entry has a `name`, which is what the console shows as the secret type, and a `pattern`, which is a regular expression. The proxy's error messages mention optional `filter_operations`, `auth_filters` and `context` fields too. They were not tested here, and the Passport documentation does not describe the file format, so ask the Passport team if you need them.

Check that the file loaded:

- The proxy log has `loaded extra secret-scan patterns`: `docker logs pp-proxy-local 2>&1 | grep "extra secret-scan patterns"`.
- **Custom patterns** on the Proxy settings page shows the file path instead of **Built-in only**.

In a test with the file above, a request carrying `CORP-12345678` was flagged as `Corp Test Token`. A GitHub-style token in the same test was still flagged by the built-in pattern, and a plain value was not flagged. A pattern whose `name` matches a built-in name is kept alongside it, according to the proxy's messages. We did not test that case. On Kubernetes, the Helm chart sets the same variable from `secretScan.patternsFile`. Its comment says the file "must be mounted separately", for example from a ConfigMap, so the chart does not create it for you.

##### Where detections show up

A detected secret appears in three places:

- **Overview:** the **Secrets exposed** tile counts distinct raw secrets, and the chart counts the requests that carried one as **Exposed**.
- **Activity:** the **Secret** column reads `Raw · <type>` in red for each call that carried a raw secret, such as `Raw · GitHub Personal Access Token` or `Raw · Corp Test Token`. A call with no secret shows a dash. The **Raw secret sent** tile counts those calls, and the **Raw secret sent** checkbox filters the list to them.
- **Secrets:** each detected secret gets its own entry, named by type and the 4-character fingerprint, such as `Corp Test Token fp 0prs`.

![The Activity page: 24 calls and 6 that carried a raw secret. The Secret column labels calls Raw GitHub Personal Access Token and Raw Corp Test Token in red, and shows a dash for a call with no secret. The Caller column is hidden.](images/proxy-console/v2-activity-raw-secrets.png)

The Upstream column in this screenshot reads 404 because the demo API no longer answers. That does not affect detection, which happens in the proxy before the API replies.

Open a secret's entry for the detail. It lists the endpoints that received the raw secret, who sent it, and the requests per day to the resource group, with the calls that went through a Passport reference in one color and the calls that carried this raw secret in another. If the resource group already has a Passport reference, the console suggests switching to it: give the person access, then rotate the exposed secret. The entry also has **Share reference**, **Copy as OTLP** and **Open in Activity** buttons.

![The detail page for a detected secret named Corp Test Token with fingerprint 0prs: 1 request, 45% coverage, partly protected, endpoints that received a raw secret, a chart of requests per day, and a suggestion to switch to the existing Passport reference. The person's identity is hidden.](images/proxy-console/v2-secret-detail.png)

##### More examples

Click a row in **Activity** to open its request detail. These are the cases worth recognizing. The caller's identity is hidden in each screenshot.

A raw GitHub token. The Secret section names the type and fingerprint, and links to the entry in Secrets:

![Request detail for a forwarded call that carried a raw GitHub Personal Access Token with fingerprint 1c0y. The Secrets section reads Raw secret, GitHub Personal Access Token.](images/proxy-console/v2-request-detail-github-pat.png)

A raw Anthropic API key, caught by a built-in pattern with no custom file:

![Request detail for a forwarded call that carried a raw Anthropic API Key with fingerprint 0fu0.](images/proxy-console/v2-request-detail-anthropic-key.png)

A call that used a Passport reference. The Secrets section reads **Injected** and shows the start of the reference UUID, never the credential:

![Request detail for a forwarded call whose Secrets section reads Injected, vault:9fbf5fff.](images/proxy-console/v2-request-detail-reference-injected.png)

A call with an expired client certificate. The proxy rejects it during the TLS handshake, so the caller is unknown and no request was read:

![Request detail for a CONNECT call with outcome mTLS rejected, reason client-cert-expired, identity None: no valid certificate. Upstream: never sent.](images/proxy-console/v2-request-detail-mtls-rejected.png)

The full **Activity** list, with callers hidden. The rows marked **Reference** in the Secret column are the calls that used a Passport reference; a dash means no secret was seen:

![The Activity page with 16 calls, filters for resource group, caller, outcome and user agent, and a table of forwarded calls. Two rows are marked Reference and one is mTLS rejected.](images/proxy-console/v2-activity-all-calls.png)

The Overview page's lower half, with the people list and the **How this proxy is set up** panel. Here detection is Off, patterns are Built-in, and the audit log goes to Amazon S3:

![The Overview Usage section: 16 requests, 1 person, 1 resource group, top resource groups and top people with the identity hidden, and the How this proxy is set up panel showing Raw-secret detection Off.](images/proxy-console/v2-overview-usage.png)

The secret detail for `Corp Test Token`, with the console's suggestion to switch to the existing reference:

![The Secrets detail page for Corp Test Token fp 0prs, with the identity hidden.](images/proxy-console/v2-secret-detail-corp-token.png)

If the page loads but shows no traffic, check the proxy log (`docker logs pp-proxy-local`). It should say `console v2 on` and should not say `console v2 on, but console auth or an audit reader is missing`. Then list the bucket: `docker exec pp-localstack awslocal s3 ls s3://pp-audit/ --recursive`.

The LocalStack container keeps the audit history in memory, so removing `pp-localstack` also clears the console. The login only protects this local container, but still do not commit `console-credentials` or `console.env`.
## Stretch goal: protect the sample app's own service token

rpd-311's services call each other with a shared secret, `SERVICE_TOKEN`, sent in an `X-Service-Token` header. [`CAPSTONE.md`](../api-catalog/CAPSTONE.md) has you put the same value in a Postman environment. This stretch goal keeps it out of your hands instead: you store it in Vault, reference it, and call a protected endpoint with only the reference.

The endpoint is reports-service `PATCH /v1/reports/{reportId}/status`. It needs the token, and it is already reachable through the ingress. triage-service also needs the token, but it has no ingress rule on purpose, so do not use it here.

### Extra setup

```bash
make -C docs/passport stretch-up
make -C docs/passport stretch-secret
```

`stretch-up` does three things the proxy needs before it can call the sample app. It puts a self-signed certificate on the `rpd311.local` ingress and adds the name to the cluster's DNS, so the proxy (which runs inside the cluster) can find the host. It then tells the proxy to trust that certificate, using the chart's `extraEnv`, `extraVolumes` and `extraVolumeMounts`, and reinstalls the proxy. Restart `make forward` afterwards, and re-run `passport refresh`. Without the trust step the proxy answers `502 ... x509: certificate signed by unknown authority`, because it checks the certificate of the API it calls.

`stretch-secret` copies `SERVICE_TOKEN` from the cluster into Vault as `service-token`. It never prints it.

### In the app

Add a resource group and reference the same way as above, with these values:

| Item | Value |
|---|---|
| Resource host | `rpd311.local` |
| HTTP method | `PATCH` |
| Path or path pattern | `/v1/reports/{reportId}/status` |
| Auth header label | `X-Service-Token` |
| Resource group name | `rpd311.local` |
| Secret Name | `rpd311-service-token` |
| Vault type, Vault key | Hashicorp, `service-token` |

Then request access, approve it, and copy the reference from **My access**.

### Try it

Create a report to update. `make hosts` adds `rpd311.local` to `/etc/hosts`, and `minikube tunnel` (in another terminal) makes the ingress reachable. The first request to a `.local` name can take about five seconds on macOS.

```bash
curl -s -X POST http://rpd311.local/v1/reports -H 'content-type: application/json' \
  -d '{"type":"POTHOLE","description":"Passport lab: service token test.","location":{"lat":44.7744,"lng":-93.2133}}'
```

Copy the `reportId` from the response. Without the token the service refuses the update:

```bash
curl -s -X PATCH http://rpd311.local/v1/reports/<reportId>/status \
  -H 'content-type: application/json' -d '{"status":"TRIAGED"}'
```

You get `401 UNAUTHORIZED` with the message `Service token missing or invalid`. Now send the reference instead of the token:

```bash
passport refresh
passport request -X PATCH --show-headers "https://rpd311.local/v1/reports/<reportId>/status" \
  -H "Content-Type: application/json" \
  -H "X-Service-Token: {{vault:<uuid-from-whoami>}}" \
  -d '{"status":"TRIAGED"}'
```

You get `200 OK` and the report's status is `TRIAGED`.

### What to know

- **Use `passport request` for this service. The daemon will not help.** `passport daemon` skips a built-in list of hosts, and you cannot override it. The list includes `*.local`, `*.internal`, `*.svc`, `*.cluster.local` and private and loopback IP ranges. Run `passport bypass list` to see it. A tool that goes through the daemon, such as `curl` or the `e2e/` scripts, connects straight to `rpd311.local` and never reaches the proxy.
- **A reference is replaced in the query string, the JSON body and any header, but not in the URL path.** It is not limited to the header named in the mapping.
- **Revoking works.** In **Governance**, click **Revoke** on the grant. In the one run we timed, calls stopped working within about a minute. The caller sees an ordinary `401` from the API, with the `x-passport-proxy-passthrough-refs` header. A rejected request creates no grant at all.
- **Failures look alike.** A missing token, a wrong stored value, an unknown reference and a revoked grant all return the service's own `401`. See the troubleshooting table: the passthrough header and `passport whoami` tell them apart.
- **To undo the setup**, re-apply `k8s/ingress/ingress-local.yaml`, remove the `tls` block from the ingress (the command is at the top of `stretch/ingress-rpd311-tls.yaml`), delete the `rpd311.local` line from the CoreDNS ConfigMap (`kubectl -n kube-system edit cm coredns`), delete the ConfigMap `rpd311-upstream-ca` in `passport`, delete `~/passport-lab/lab-values-upstream-ca.yaml`, and run `make -C docs/passport proxy`.

## Clean up

```bash
make -C docs/passport down            # removes the proxy and Vault, keeps the keys and the sample app
make -C docs/passport destroy CONFIRM=yes   # deletes the whole minikube cluster
```

In the Passport app, delete the access proxy under **Access proxies**. If the organization is not a throwaway, revoke or rotate the registry credential under **Org Settings > Registry**.

Do not delete `~/passport-lab/passport-keys` while the proxy is still registered. A new reference key breaks every existing reference. Never commit that folder. It holds private keys, and `make keys` refuses to write inside this repository.
