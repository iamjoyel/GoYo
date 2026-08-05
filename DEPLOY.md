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

---

## Updating later
```
cd GoYo && git pull && docker compose up -d --build
```
Back up `backend/.env` before editing it (`cp backend/.env backend/.env.bak.$(date +%s)`).

**After any deploy that adds a DB column**, confirm the migration actually
applied — the startup ALTERs are best-effort and silently skip on failure:
```
curl -s -X POST https://api.goyonders.com/api/auth/request-code \
  -H 'Content-Type: application/json' -d '{"email":"admin@goyo.com"}'
```
A JSON `{"status":"ok",...}` means the `login_codes` schema is current; a 500
means a migration was skipped.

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

**Next structural step — stop building on the VM.** `.github/workflows/cd.yml`
already publishes `ghcr.io/<owner>/goyo-backend`. Point `docker-compose.yml` at
that published image instead of `build: ./backend`, and deploying becomes
`docker compose pull && docker compose up -d` — seconds, and almost no CPU,
because the compile happens on GitHub's runners. Bigger win still: Oracle's
Always-Free **Ampere A1** shape gives 4 ARM cores and 24 GB RAM for the same
$0, versus the 956 MB here.

**Do not pipe the deploy through `ssh 'bash -s' <<EOF`** — `bash -s` reads the
script from stdin, which BuildKit needs for its own session, and the build
fails with `no active session`. Pass the command as an ssh argument instead.
