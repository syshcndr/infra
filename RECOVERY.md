# Mac mini Disaster Recovery & AI Takeover Playbook

This document is designed so **any AI coding agent** (or human) can rebuild the entire Mac mini PaaS (`syshcndr/infra` + `syshcndr/deploy` + Cloudflare Tunnel + Dockge + all deployed apps) from scratch on a fresh macOS machine.

> **One-sentence prompt for an AI agent on a fresh Mac mini:**
>
> *"Clone `https://github.com/syshcndr/infra` and follow `RECOVERY.md` step by step to rebuild my Mac mini server. Ask me for the required secrets when you reach Phase 3."*

---

## Architecture Overview

- **Host:** macOS Mac mini running Docker Desktop (`~/stacks`)
- **Ingress:** Cloudflare Tunnel (`cloudflare-tunnel` container) — zero open router ports. Routes:
  - `ssh.suyashchandra.com` → `ssh://host.docker.internal:22` (for GitHub Actions SSH deploys via `cloudflared access ssh`)
  - `deploy.suyashchandra.com` → `http://host.docker.internal:8104` (Deploy Cloud PaaS UI — `syshcndr/deploy`)
  - `server.suyashchandra.com` → `http://host.docker.internal:5001` (Dockge)
  - All user apps (`*.suyashchandra.com` and `*.jishuyadav.com`) → auto-managed via `~/stacks/.deploy/cf_route.py`
- **Security model:**
  - `~/.ssh/github_deploy` is locked down in `~/.ssh/authorized_keys` via `command="~/stacks/.deploy/ssh_gate.py",no-port-forwarding,no-X11-forwarding,no-agent-forwarding,no-pty` so GitHub Actions can only execute `deploy.sh`, `teardown.sh`, and `list_apps.py`.
  - Deploy Cloud uses **GitHub OAuth 2.0** (no static GitHub PATs stored on disk).
- **Two repos (keep separate):**
  - `https://github.com/syshcndr/infra` (public) — reusable GitHub Actions workflows + all server host scripts (`server/`), core compose templates (`stacks/`), `bootstrap.sh`, and this playbook.
  - `https://github.com/syshcndr/deploy` — Next.js Deploy Cloud dashboard (`ghcr.io/syshcndr/deploy:prod`).

---

## The Only 4 Secrets You Need to Keep in a Password Manager

Everything else is in GitHub (`syshcndr/infra`, `syshcndr/deploy`, and your app repos). Keep these 4 items in Apple Passwords / 1Password / Bitwarden:

1. **Cloudflare Tunnel Token** (`CLOUDFLARE_TUNNEL_TOKEN`) — or copy it anytime from Cloudflare Zero Trust → Networks → Tunnels → your tunnel → Configure.
2. **Cloudflare Scoped API Token** (`CF_API_TOKEN`) — permissions: `Account → Cloudflare Tunnel → Edit`, `Zone → DNS → Edit` (for `suyashchandra.com` and `jishuyadav.com`), plus Account ID, Tunnel UUID, and Zone IDs.
3. **GitHub OAuth App Credentials** (`GITHUB_CLIENT_ID` and `GITHUB_CLIENT_SECRET`) — from GitHub Settings → Developer settings → OAuth Apps (callback URL: `https://deploy.suyashchandra.com/api/auth/github/callback`).
4. **Optional:** Nextcloud DB passwords & Dockge login (Dockge prompts to create an admin account on first visit).

---

## Phase 1: Base macOS & Docker Setup

1. Install **Homebrew** (if missing):
   ```bash
   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
   ```
2. Install **Docker Desktop for Mac** (`brew install --cask docker`), launch it, and wait for `docker info` to succeed.
3. Enable **Remote Login (SSH)**:
   - macOS System Settings → General → Sharing → **Remote Login: ON** (allow your macOS user).
4. Configure always-on server power settings:
   ```bash
   sudo pmset -a sleep 0 displaysleep 10 disksleep 0 autorestart 1 womp 1 tcpkeepalive 1
   ```
5. Authenticate GitHub CLI:
   ```bash
   gh auth login
   ```

---

## Phase 2: Run `bootstrap.sh`

```bash
git clone https://github.com/syshcndr/infra.git /tmp/syshcndr-infra
chmod +x /tmp/syshcndr-infra/bootstrap.sh
/tmp/syshcndr-infra/bootstrap.sh
```

This automatically:
- Copies `deploy.sh`, `teardown.sh`, `allocate_port.py`, `cf_route.py`, `list_apps.py`, and `ssh_gate.py` into `~/stacks/`.
- Seeds `compose.yaml` + `.env.example` for `cloudflare-tunnel`, `dockge`, `deploy-prod`, and `nextcloud`.
- Seeds `~/stacks/.deploy/deploy-users.json` (`syshcndr` admin + `jishu-yadav` member).
- Generates `~/.ssh/github_deploy` (ed25519) and adds the `ssh_gate.py`-restricted entry to `~/.ssh/authorized_keys`.
- Creates the external `tunnel-net` Docker network.

---

## Phase 3: Populate Secrets (Ask User, Never Commit)

Create the following three `.env` files with `chmod 600`:

1. **`~/stacks/.deploy/cf.env`** (from `cf.env.example`):
   ```env
   CF_API_TOKEN=<user-provided>
   CF_ACCOUNT_ID=<cloudflare-account-id>
   CF_TUNNEL_ID=<cloudflare-tunnel-uuid>
   CF_ZONE_ID=<default-zone-id>
   CF_ZONES=suyashchandra.com:<zone-id-1>,jishuyadav.com:<zone-id-2>
   ```
2. **`~/stacks/cloudflare-tunnel/.env`**:
   ```env
   CLOUDFLARE_TUNNEL_TOKEN=<user-provided>
   ```
3. **`~/stacks/deploy-prod/.env`** (generate `SESSION_SECRET` with `openssl rand -hex 32`):
   ```env
   APP_NAME=deploy
   IMAGE_REPO=ghcr.io/syshcndr/deploy
   IMAGE_TAG=prod
   APP_BIND=127.0.0.1:8104
   CONTAINER_PORT=3000
   CONTAINER_SUFFIX=
   MEM_LIMIT=384m
   SUBDOMAIN=deploy
   DOMAIN=suyashchandra.com
   SESSION_SECRET=<openssl rand -hex 32>
   PUBLIC_BASE_URL=https://deploy.suyashchandra.com
   PRIMARY_ADMIN_GITHUB=syshcndr
   GITHUB_CLIENT_ID=<user-provided>
   GITHUB_CLIENT_SECRET=<user-provided>
   ```

---

## Phase 4: Start Core Infrastructure Stacks

1. **Start Cloudflare Tunnel & Dockge:**
   ```bash
   docker compose -f ~/stacks/cloudflare-tunnel/compose.yaml up -d
   docker compose -f ~/stacks/dockge/compose.yaml up -d
   ```
2. **Pull & start Deploy Cloud (`deploy-prod`):**
   ```bash
   # If ghcr.io/syshcndr/deploy is private, log in first:
   # gh auth token | docker login ghcr.io -u syshcndr --password-stdin
   docker compose -f ~/stacks/deploy-prod/compose.yaml pull
   docker compose -f ~/stacks/deploy-prod/compose.yaml up -d
   ```
3. **Ensure Cloudflare Tunnel routes exist** (only needed if using a brand-new tunnel; an existing tunnel already has these):
   - `ssh.suyashchandra.com` → `ssh://host.docker.internal:22`
   - `deploy.suyashchandra.com` → `http://host.docker.internal:8104`
   - `server.suyashchandra.com` → `http://host.docker.internal:5001`

---

## Phase 5: Rotate `MACMINI_SSH_KEY` & Re-Deploy All Apps

Because `bootstrap.sh` generated a brand-new `~/.ssh/github_deploy` keypair:

1. **Update `MACMINI_SSH_KEY` secret** on `syshcndr/infra` and every app repo:
   ```bash
   for repo in syshcndr/infra syshcndr/deploy syshcndr/portfolio syshcndr/snowball-game; do
     gh secret set MACMINI_SSH_KEY --repo "$repo" < ~/.ssh/github_deploy
   done
   ```
   *(For `jishu-yadav`'s repos like `my-portfolio`, `networthdeck`, `trackly`, update `MACMINI_SSH_KEY` via Deploy Cloud's **Connect Existing Repo** or `gh secret set` with her account.)*
2. **Re-deploy every app automatically:**
   Trigger each repo's `Deploy to Mac mini` workflow on `main` (or via Deploy Cloud → **Services** → **Redeploy**). Because `deploy.sh` is self-provisioning, each workflow will automatically:
   - Pull the existing GHCR image
   - Allocate ports (`allocate_port.py`)
   - Create `~/stacks/<app>-prod/`
   - Sync Cloudflare Tunnel & DNS routes (`cf_route.py`)

---

## Phase 6: Verification Checklist

Run these checks and confirm all pass:

- [ ] `curl -fsS https://deploy.suyashchandra.com/api/health` returns `{"status":"ok"}`
- [ ] `curl -fsS -o /dev/null -w "%{http_code}\n" https://server.suyashchandra.com` returns `200` (Dockge)
- [ ] `ssh -i ~/.ssh/github_deploy -o ProxyCommand="cloudflared access ssh --hostname ssh.suyashchandra.com" suyash@ssh.suyashchandra.com "list_apps"` returns JSON
- [ ] Sign in at `https://deploy.suyashchandra.com` with GitHub OAuth and confirm all services appear
- [ ] Clean up `/tmp/syshcndr-infra`

---

## Notes on Local-Only Stacks

Any stack built locally without a GitHub repo (e.g., `chaosfighting`, `reels-network`) is **not** automatically recovered by GitHub Actions unless backed up to a private GitHub repo or external backup volume.
