# Mac mini Infrastructure Workflows

## Live Deployed Apps

<!-- APPS_TABLE_START -->
_Last synced from Mac mini: `2027-01-02 04:13 UTC`_

| Owner | App | Prod | Dev | Status |
|---|---|---|---|---|
| `jishu-yadav` | **my-portfolio** | [jishuyadav.com](https://jishuyadav.com) | [dev.jishuyadav.com](https://dev.jishuyadav.com) | 🟢 prod (`:8100`) / 🟢 dev (`:18100`) |
| `jishu-yadav` | **networthdeck** | [networthdeck.jishuyadav.com](https://networthdeck.jishuyadav.com) | [dev-networthdeck.jishuyadav.com](https://dev-networthdeck.jishuyadav.com) | 🟢 prod (`:8101`) / 🟢 dev (`:18101`) |
| `jishu-yadav` | **trackly** | [trackly.jishuyadav.com](https://trackly.jishuyadav.com) | [dev-trackly.jishuyadav.com](https://dev-trackly.jishuyadav.com) | 🟢 prod (`:8103`) / 🟢 dev (`:18103`) |
| `syshcndr` | **chaosfighting** | [chaosfighting.suyashchandra.com](https://chaosfighting.suyashchandra.com) | — | 🟢 prod (`:8110`) |
| `syshcndr` | **deploy** | [deploy.suyashchandra.com](https://deploy.suyashchandra.com) | [dev-deploy.suyashchandra.com](https://dev-deploy.suyashchandra.com) | 🟢 prod (`:8104`) / ⚪ dev (`:18104`) |
| `syshcndr` | **portfolio** | [suyashchandra.com](https://suyashchandra.com) | [dev.suyashchandra.com](https://dev.suyashchandra.com) | 🟢 prod (`:8102`) / 🟢 dev (`:18102`) |
| `syshcndr` | **reels-network** | [reels-network.suyashchandra.com](https://reels-network.suyashchandra.com) | — | 🟢 prod (`:8120`) |
| `syshcndr` | **snowball-game** | [snowball.suyashchandra.com](https://snowball.suyashchandra.com) | [dev-snowball.suyashchandra.com](https://dev-snowball.suyashchandra.com) | 🟢 prod (`:8085`) / 🟢 dev (`:18085`) |
<!-- APPS_TABLE_END -->

---

Automation hub for zero-touch container deployments to `suyashs-mac-mini` (GHCR + Dockge + Cloudflare Tunnel).

> **Disaster Recovery / Rebuild from Scratch:** See [`RECOVERY.md`](./RECOVERY.md) + [`bootstrap.sh`](./bootstrap.sh) — includes all host scripts (`server/`), core Compose templates (`stacks/`), and an AI-ready playbook to rebuild the entire Mac mini automatically.

## 1. Create a New App Repo in One Click

Go to **Actions → Create New App Repo → Run workflow** and enter:
- **repo_name** (e.g. `my-app`)
- **visibility** (`private` or `public`)
- **starter** (`node`, `python`, or `static`)
- **container_port**, **mem_limit**, optional **subdomain**

The action automatically:
1. Creates `syshcndr/<repo_name>` on GitHub.
2. Copies `MACMINI_SSH_KEY` into the new repo's Actions secrets.
3. Scaffolds a starter app + `Dockerfile` + `.github/workflows/deploy.yml` and pushes `main` & `dev`.
4. Triggers the deploy workflow so `https://<repo_name>.suyashchandra.com` and `https://dev-<repo_name>.suyashchandra.com` go live automatically.

### Required One-Time Secrets on `syshcndr/infra`
Add these under **Settings → Secrets and variables → Actions**:
- **`REPO_ADMIN_TOKEN`** — Classic GitHub PAT with `repo` + `workflow` scopes (needed to create repos, set secrets, and trigger workflows on push).
- **`MACMINI_SSH_KEY`** — Private SSH key for `suyash@ssh.suyashchandra.com` (automatically copied into every new repo created).

---

## 2. Use in an Existing App Repo

Add a `Dockerfile` and `.github/workflows/deploy.yml`:

```yaml
name: Deploy to Mac mini

on:
  push:
    branches: [dev, main]

jobs:
  deploy:
    uses: syshcndr/infra/.github/workflows/deploy-macmini.yml@main
    with:
      container_port: "3000"
      mem_limit: "256m"
    secrets:
      MACMINI_SSH_KEY: ${{ secrets.MACMINI_SSH_KEY }}
```

- Pushing to `dev` deploys `<app>-dev` (`https://dev-<app>.suyashchandra.com`).
- Merging to `main` deploys `<app>-prod` (`https://<app>.suyashchandra.com`).
