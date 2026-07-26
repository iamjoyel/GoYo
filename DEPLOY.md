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
ssh ubuntu@<VM_PUBLIC_IP>
```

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

## Handy
```
docker compose ps            # status
docker compose logs -f backend
docker compose restart backend
docker compose down          # stop everything
```
