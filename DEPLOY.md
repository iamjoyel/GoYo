# Deploying the GoYo backend on an Oracle Cloud VM

Runs the FastAPI backend behind Caddy (automatic HTTPS) at
`https://api.goyonders.com`. The container is **stateless** — all data lives in
Supabase (Postgres) and Cloudflare R2, and secrets come from `backend/.env`, so
there is nothing on the VM to back up.

Prerequisite: a running Ubuntu VM (Phase 1) and its **public IP**.

---

## 0. Open the Oracle network (web console, one time)
Networking → your instance's **VCN → subnet → Security List → Add Ingress Rules**:

| Source | Protocol | Dest. port |
|--------|----------|------------|
| 0.0.0.0/0 | TCP | 80 |
| 0.0.0.0/0 | TCP | 443 |

(Port 22 for SSH is already open.)

## 1. SSH in
```
ssh -i <path-to-private-key> ubuntu@<VM_PUBLIC_IP>
```
The VM only accepts key auth. The key is the one Oracle generated when the
instance was created — on Joyel's machine it is
`C:\Users\joyel\Downloads\ssh-key-2026-07-26.key` (NOT in `~/.ssh`, so a bare
`ssh ubuntu@<IP>` fails with `Permission denied (publickey)`). Copy it to
`~/.ssh/` and add a `~/.ssh/config` entry to avoid passing `-i` every time.

## 2. Open the host firewall
Oracle's Ubuntu image also blocks 80/443 locally with iptables:
```
sudo iptables -I INPUT -p tcp --dport 80 -j ACCEPT
sudo iptables -I INPUT -p tcp --dport 443 -j ACCEPT
sudo netfilter-persistent save
```

## 3. Install Docker
```
curl -fsSL https://get.docker.com | sudo sh
sudo usermod -aG docker ubuntu
exit
```
Reconnect so the docker group applies: `ssh ubuntu@<VM_PUBLIC_IP>`

## 4. Get the code
```
git clone https://github.com/iamjoyel/GoYo.git
cd GoYo
```

## 5. Create the production secrets file
```
nano backend/.env
```
Paste the same keys as your local `backend/.env` — `GOYO_DATABASE_URL`, all
`GOYO_R2_*`, `GOYO_JWT_SECRET`, `GOYO_COIN_SECRET`, `GOYO_SEED_SAMPLE=0` — and
set the admin panel's public origin so the browser is allowed to call the API:
```
GOYO_CORS_ORIGINS=https://admin.goyonders.com
```

**Leave `GOYO_PUBLIC_DOCS` out of this file.** It serves `/docs`, `/redoc` and
`/openapi.json`, which published all 124 routes and every schema to anyone who
asked (QA B-01). Unset means off; `dev_sqlite.py` sets it for local work.

## 6. Point DNS at the VM (Cloudflare)
Cloudflare → `goyonders.com` → DNS → Add record:
- **Type** A · **Name** `api` · **IPv4** `<VM_PUBLIC_IP>` · **Proxy** *DNS only* (grey cloud)

Grey cloud lets Caddy complete the Let's Encrypt challenge. You can switch on the
orange-cloud proxy afterwards if you want Cloudflare in front.

## 7. Launch
```
docker compose up -d --build
docker compose logs -f          # watch startup + Caddy fetching the TLS cert
```

## 8. Verify
```
curl https://api.goyonders.com/api/app/categories
```
Expect a JSON array over HTTPS.

The API docs must not answer, and the host must ask browsers to stay on https:
```
curl -s -o /dev/null -w '%{http_code}
' https://api.goyonders.com/openapi.json   # 404
curl -sI https://api.goyonders.com/ | grep -i strict-transport-security
```
Expect `404` and `strict-transport-security: max-age=31536000; includeSubDomains`.
A `curl https://api.goyonders.com/` answers `{"service": "GoYo App API"}` rather
than redirecting to the docs.

---

## Updating later

The image is built by GitHub Actions, **not on the server** — the free-tier VM
can't build it (see below). Deploy is a pull:
```
cd GoYo && git pull && docker compose pull && docker compose up -d
```
That takes ~50 s at load ~1. Building on the box took 30+ minutes at load 23.

Pushing to `main` publishes `ghcr.io/iamjoyel/goyo-backend:latest`
(`publish-backend.yml`) for **amd64 and arm64**. Check it finished before
deploying:
```
gh run list --workflow=publish-backend.yml --limit 1
```
To build locally during development instead:
```
docker compose -f docker-compose.yml -f docker-compose.build.yml up -d --build
```
Back up `backend/.env` before editing it (`cp backend/.env backend/.env.bak.$(date +%s)`).

**A `Caddyfile` change needs Caddy restarted** — `docker compose up -d` alone
does not re-read it:
```
docker compose restart caddy && docker compose logs --tail 20 caddy
```

**The first deploy that runs the backend as an unprivileged user** (the image's
`USER goyo`, uid 10001, with `cap_drop: ALL` and `no-new-privileges` in
`docker-compose.yml`; audit finding 24) should be watched, since nothing in CI starts
the container. Confirm it came up clean:
```
docker compose ps && docker compose exec backend id -u     # 10001, not 0
docker compose logs --tail 40 backend                      # no "Permission denied"
curl -s https://api.goyonders.com/                         # {"service":"GoYo App API"}
```
If it crash-loops or logs `Permission denied`, something it writes is outside `/app`.
Put the previous image back (every push is also tagged `sha-<short>`): set
`image: ghcr.io/iamjoyel/goyo-backend:sha-<previous>` in `docker-compose.yml`,
`docker compose up -d`, and report the path from the log.

**After any deploy that adds a DB column**, confirm the migration actually
applied — the startup ALTERs are best-effort and silently skip on failure:
```
curl -s -X POST https://api.goyonders.com/api/auth/request-code \
  -H 'Content-Type: application/json' -d '{"email":"admin@goyo.com"}'
```
A JSON `{"status":"ok",...}` means the `login_codes` schema is current; a 500
means a migration was skipped.

## Share links

A completed spot's Share button sends `https://goyonders.com/p/<token>`. The page
and the two files that let the link open GoYo are served by the backend
(`/p/{token}`, `/.well-known/assetlinks.json`,
`/.well-known/apple-app-site-association`). The website's Worker
(`GoYo website/frontend/worker/index.js`) passes those three paths on
`goyonders.com` through to `api.goyonders.com`, so **the backend and the website
both have to be deployed** before a link opens anything.

Set in `backend/.env`, then `docker compose up -d`:

1. `GOYO_SHARE_LINK_SECRET`: a new random value, set once and never changed
   (changing it breaks every link already sent).
2. `GOYO_ANDROID_APP_LINKS=com.goyonders.goyo=<PLAY_APP_SIGNING_SHA256>|<UPLOAD_KEY_SHA256>`.
   Both fingerprints are on Play Console > Test and release > App integrity >
   App signing ("App signing key certificate" and "Upload key certificate",
   SHA-256).
3. `GOYO_IOS_TEAM_ID=<APPLE_TEAM_ID>` from developer.apple.com > Account >
   Membership details.

Apple side, **before the next Codemagic iOS build** (or signing fails on the new
entitlement): Certificates, Identifiers & Profiles > Identifiers >
`com.goyonders.goyo` > enable **Associated Domains** > Save; then regenerate the
App Store provisioning profile and upload it again to Codemagic under Code
signing identities.

Check after deploying:
```
curl -s https://goyonders.com/.well-known/assetlinks.json
curl -s https://goyonders.com/.well-known/apple-app-site-association
curl -s https://app-site-association.cdn-apple.com/a/v1/goyonders.com   # Apple's cached copy, can lag a day
curl -s -A 'WhatsApp/2.23.20.0' https://goyonders.com/p/<token> | grep og:
adb shell pm verify-app-links --re-verify com.goyonders.goyo
adb shell pm get-app-links com.goyonders.goyo        # goyonders.com: verified
```

## Handy
```
docker compose ps            # status
docker compose logs -f backend
docker compose restart backend
docker compose down          # stop everything
```

---

## VM capacity — why builds used to hang (2026-08-05)

The instance is an Oracle Always-Free `VM.Standard.E2.1.Micro`: **2 burstable
vCPU, 956 MB RAM**. Building the backend image (the OpenCV/FastAPI stack) needs
more memory than that, and there was **no swap**, so a deploy would drive the
load average past 20, time out BuildKit sessions
(`session healthcheck failed fatally`) and eventually refuse SSH
(`Connection timed out during banner exchange`). Fixed:

| Change | Effect |
|---|---|
| 2 GB swapfile (`/swapfile`, in `/etc/fstab`) | build went from 30 min of thrashing → **~100 s** |
| Removed the `lxd` snap (0 containers) + orphaned `core20`/`core22` | fewer refresh jobs, less RAM/disk |
| `snap set system refresh.timer=sun,03:00-05:00` | was refreshing **4×/day at random times**, spiking CPU mid-deploy |
| `docker builder prune -af` | reclaimed 1.9 GB of stale cache |

Check swap survived a reboot with `swapon --show` (expect `/swapfile 2G`).

**Done (2026-08-05):** the build moved to CI — see "Updating later" above.

---

## Making the repo private

The plumbing is already in place (2026-08-05), so flipping visibility no longer
breaks deploys.

**Already done — the VM pulls over SSH with a read-only deploy key.**
`~/.ssh/goyo_deploy` was generated *on the server* (the private half has never
left it), registered on the repo as a **read-only** deploy key, and bound to
`github.com` alone via `~/.ssh/config` with `IdentitiesOnly yes`. The remote is
now `git@github.com:iamjoyel/GoYo.git`. Verified: `git pull` works, and
`git push` is refused — a compromised server cannot rewrite your source. No
account-wide credential (PAT) exists anywhere on the box.

**The one thing to check after flipping: the container image.** The VM pulls
`ghcr.io/iamjoyel/goyo-backend` anonymously because the package is public.
Package visibility is separate from repo visibility, so it may stay public —
in which case nothing breaks, but note the image contains `main.py`, so a
public image undercuts a private repo. To make it genuinely private (security
audit 2026-10-31, finding 15; on 2026-11-01 an anonymous request for the image's
manifest still returned 200):

**Log the VM in BEFORE flipping the package.** A login works against a public
package too, whereas flipping first makes the next `docker compose pull` fail
with "unauthorized" until the login is done. The running container is not
affected either way; only a pull is.

1. Create a token that can read it: Settings → Developer settings → **Personal
   access tokens (classic)** → Generate → scope **`read:packages`** only, and an
   expiry (fine-grained tokens cannot read packages). Put the expiry in your
   calendar: the deploy fails the day it lapses.
2. On the VM, log Docker in (paste the token at the prompt — never as an
   argument, which `ps` would expose):
   ```
   ssh -i <key> ubuntu@79.72.82.113
   read -s -p 'token: ' T && echo "$T" | docker login ghcr.io -u iamjoyel --password-stdin && unset T
   cd ~/GoYo && docker compose pull          # still works: the package is still public
   ```
3. Only now: GitHub → your profile → **Packages** → `goyo-backend` → Package
   settings → **Change visibility** → Private. (There is no API for this; it is
   a button.)
4. Check both sides. From any machine, an anonymous request must now be refused
   (it printed 200 before):
   ```
   TOK=$(curl -s "https://ghcr.io/token?scope=repository:iamjoyel/goyo-backend:pull" | python3 -c "import sys,json; print(json.load(sys.stdin).get('token',''))")
   curl -s -o /dev/null -w "%{http_code}\n" -H "Authorization: Bearer $TOK" \
     -H "Accept: application/vnd.oci.image.index.v1+json" \
     https://ghcr.io/v2/iamjoyel/goyo-backend/manifests/latest      # expect 401, 403 or 404
   ```
   and on the VM `cd ~/GoYo && docker compose pull && docker compose up -d` must
   still succeed.
5. If a deploy ever fails with "unauthorized": the token expired or was revoked
   (create a new one and repeat step 2), or flip the package back to Public to
   get going again.

CI is unaffected: `publish-backend.yml` pushes with the workflow's own
`GITHUB_TOKEN`, which can write to a private package.

**Unaffected:** Cloudflare Pages (the admin dashboard) authorises through the
GitHub App and works fine with private repos. GitHub Actions keeps working —
private repos get 2,000 free minutes/month and these image builds run in about
a minute thanks to layer caching, so it is not a constraint.

**Worth being clear about what private does and does not buy.** It is a
backstop against a *future* accidental secret commit; it is not a security
control for the API. Every hole fixed on 2026-08-05 was reachable over HTTPS
by anyone, with or without the source. Nothing sensitive is in the history
today either — `backend/.env` was never committed and the real Supabase
project ref appears in zero commits.

---

## Moving to Ampere A1 (4 cores / 24 GB, still $0)

The current shape has 956 MB. Oracle's Always Free tier also includes
**VM.Standard.A1.Flex** — up to 4 ARM cores and 24 GB RAM, no payment method
required. Everything on our side is already ARM-ready:

| Piece | arm64 |
|---|---|
| `ghcr.io/iamjoyel/goyo-backend` | published for amd64 **and** arm64 |
| `caddy:2` | official multi-arch image |
| All 16 Python pins | every one ships an aarch64 or pure-python wheel |

So the migration is just "stand up a new box and point DNS at it" — no code,
image or compose changes.

**Read this first.** A1 capacity on a card-less Always Free account is scarce;
`Out of host capacity` on create is common and can persist for days,
especially in `uk-london-1`. Retry at off-peak hours, or try another
availability domain in the same region. Adding a payment method (upgrading to
Pay As You Go, which keeps Always Free resources free) is what usually clears
it — but that is explicitly not wanted here, so treat this as "retry until it
lands" rather than a scheduled cutover. **Keep the old VM running until the new
one serves traffic** — nothing here is destructive.

### Steps

1. **Create the instance** — Oracle Console → Compute → Instances → Create:
   - Image **Ubuntu 22.04/24.04**, shape **VM.Standard.A1.Flex**, 4 OCPU / 24 GB
   - Reuse the same SSH public key (`ssh-key-2026-07-26.key.pub`)
   - Note the new public IP
2. **Open the ports** — the new instance's VCN subnet Security List needs
   ingress on TCP 80 and 443 (as in section 0), then on the box:
   ```
   sudo iptables -I INPUT -p tcp --dport 80 -j ACCEPT
   sudo iptables -I INPUT -p tcp --dport 443 -j ACCEPT
   sudo netfilter-persistent save
   ```
3. **Docker + code**
   ```
   curl -fsSL https://get.docker.com | sudo sh
   sudo usermod -aG docker ubuntu && exit
   ssh -i <key> ubuntu@<NEW_IP>
   git clone https://github.com/iamjoyel/GoYo.git && cd GoYo
   ```
4. **Secrets** — copy `backend/.env` across (it is gitignored, so it does not
   come with the clone). From your machine:
   ```
   scp -i <key> ubuntu@79.72.82.113:GoYo/backend/.env /tmp/goyo.env
   scp -i <key> /tmp/goyo.env ubuntu@<NEW_IP>:GoYo/backend/.env
   rm /tmp/goyo.env
   ```
   With 24 GB you can raise `WEB_CONCURRENCY` from 2 to 4.
5. **Start it** — Docker pulls the arm64 variant automatically:
   ```
   docker compose pull && docker compose up -d
   docker compose exec backend uname -m     # expect: aarch64
   ```
6. **Verify before switching DNS**, bypassing the domain:
   ```
   curl -k -H 'Host: api.goyonders.com' https://<NEW_IP>/api/app/categories
   ```
7. **Cut over** — Cloudflare → DNS → `api` A record → new IP, proxy still
   **DNS only** (grey cloud) so Caddy can complete the ACME challenge. Watch
   `docker compose logs -f caddy` for certificate issuance.
8. **Confirm, then retire** — `curl https://api.goyonders.com/api/app/categories`,
   sign in on the phone, then terminate the old instance. Swap is worth adding
   on the new box too, though 24 GB makes it far less critical.

Nothing else points at the IP: the app, admin panel and website all use
`api.goyonders.com`, and state lives in Supabase and R2, so the server holds
no data to migrate.

**Do not pipe the deploy through `ssh 'bash -s' <<EOF`** — `bash -s` reads the
script from stdin, which BuildKit needs for its own session, and the build
fails with `no active session`. Pass the command as an ssh argument instead.
