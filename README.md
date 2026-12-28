# Mac mini Infrastructure Workflows

Reusable GitHub Actions workflow for zero-touch container deployments to `suyashs-mac-mini` (GHCR + Dockge + Cloudflare Tunnel).

## Usage in Any App Repo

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
