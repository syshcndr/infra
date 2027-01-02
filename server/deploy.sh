#!/usr/bin/env bash
set -euo pipefail

# Ensure Docker & Homebrew tools are on PATH for non-interactive SSH (GitHub Actions)
export PATH="/usr/local/bin:/opt/homebrew/bin:${HOME}/.local/bin:${PATH}"
export DOCKER_HOST="unix:///Users/suyash/.docker/run/docker.sock"

STACKS_ROOT="/Users/suyash/stacks"
DEPLOY_LIB="${STACKS_ROOT}/.deploy"

APP="${1:-}"
ENV="${2:-}"
IMAGE_TAG="${3:-}"

if [ -z "$APP" ] || [ -z "$ENV" ]; then
  echo "Usage: $0 <app-slug> <dev|prod> [image_tag|from-dev]" >&2
  exit 1
fi

# Validate app slug (lowercase alphanumeric + hyphens, max 40 chars)
if ! [[ "$APP" =~ ^[a-z0-9][a-z0-9-]{0,39}$ ]]; then
  echo "ERROR: Invalid app name '$APP'. Use lowercase letters, numbers, and hyphens only." >&2
  exit 1
fi

# Protect core infrastructure stacks from accidental overwrite
case "$APP" in
  cloudflare-tunnel|dockge|nextcloud|uptime-kuma|server-docs|server-backups|infra-portal)
    echo "ERROR: '$APP' is a reserved infrastructure stack." >&2
    exit 1
    ;;
esac

case "$ENV" in
  dev|prod) ;;
  *)
    echo "Usage: $0 <app-slug> <dev|prod> [image_tag|from-dev]" >&2
    exit 1
    ;;
esac

STACK_DIR="${STACKS_ROOT}/${APP}-${ENV}"
NEW_STACK=0

# Helper: upsert KEY=VALUE into .env safely (without sed delimiter collisions)
upsert_env() {
  local env_file="$1"
  local key="$2"
  local val="$3"
  python3 - "$env_file" "$key" "$val" <<'PYEOF'
import pathlib, sys
path, key, val = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
lines = path.read_text().splitlines() if path.exists() else []
out = []
replaced = False
prefix = f"{key}="
for line in lines:
    if line.startswith(prefix):
        if not replaced:
            out.append(f"{key}={val}")
            replaced = True
    else:
        out.append(line)
if not replaced:
    out.append(f"{key}={val}")
path.write_text("\n".join(out) + "\n")
PYEOF
  chmod 600 "$env_file"
}

# 1. Auto-provision stack directory if this is a brand-new app/env
if [ ! -d "$STACK_DIR" ]; then
  NEW_STACK=1
  echo "==> First deploy detected: auto-provisioning ${STACK_DIR}"
  mkdir -p "$STACK_DIR"

  GHCR_OWNER="${GHCR_USER:-syshcndr}"
  IMAGE_REPO="${IMAGE_REPO:-ghcr.io/${GHCR_OWNER}/${APP}}"
  CONTAINER_PORT="${CONTAINER_PORT:-3000}"
  MEM_LIMIT="${MEM_LIMIT:-256m}"
  if [ -z "${DOMAIN:-}" ]; then
    if [ "$GHCR_OWNER" = "jishu-yadav" ]; then
      DOMAIN="jishuyadav.com"
    else
      DOMAIN="suyashchandra.com"
    fi
  fi
  if [ "$ENV" = "prod" ]; then
    DEFAULT_SUBDOMAIN="${APP}"
    CONTAINER_SUFFIX=""
    BIND_HOST="${BIND_HOST:-127.0.0.1}"
  else
    DEFAULT_SUBDOMAIN="dev-${APP}"
    CONTAINER_SUFFIX="-dev"
    BIND_HOST="${BIND_HOST:-127.0.0.1}"
  fi
  if [ "${SUBDOMAIN:-}" = "@" ]; then
    [ "$ENV" = "prod" ] && SUBDOMAIN="@" || SUBDOMAIN="dev"
  elif [ -n "${SUBDOMAIN:-}" ]; then
    if [ "$ENV" = "dev" ] && [[ "${SUBDOMAIN}" != dev-* ]] && [ "${SUBDOMAIN}" != "dev" ]; then
      SUBDOMAIN="dev-${SUBDOMAIN}"
    fi
  else
    SUBDOMAIN="$DEFAULT_SUBDOMAIN"
  fi

  PORT="$(python3 "${DEPLOY_LIB}/allocate_port.py" "$APP" "$ENV")"
  echo "==> Allocated host port ${BIND_HOST}:${PORT} -> container :${CONTAINER_PORT}"

  if [ -n "${COMPOSE_B64:-}" ]; then
    printf '%s' "$COMPOSE_B64" | base64 --decode > "${STACK_DIR}/compose.yaml"
    echo "==> Wrote custom compose.yaml from repo"
  else
    cat > "${STACK_DIR}/compose.yaml" <<'EOF'
services:
  app:
    image: ${IMAGE_REPO}:${IMAGE_TAG:-prod}
    container_name: ${APP_NAME}${CONTAINER_SUFFIX:-}
    restart: unless-stopped
    mem_limit: ${MEM_LIMIT:-256m}
    ports:
      - "${APP_BIND}:${CONTAINER_PORT:-3000}"
    env_file:
      - .env
    environment:
      - NODE_ENV=production
      - PORT=${CONTAINER_PORT:-3000}
      - TZ=Asia/Kolkata
    networks:
      - app-net
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"

networks:
  app-net:
    driver: bridge
EOF
    echo "==> Generated default compose.yaml"
  fi

  touch "${STACK_DIR}/.env"
  chmod 600 "${STACK_DIR}/.env"
  upsert_env "${STACK_DIR}/.env" "APP_NAME" "$APP"
  upsert_env "${STACK_DIR}/.env" "IMAGE_REPO" "$IMAGE_REPO"
  upsert_env "${STACK_DIR}/.env" "IMAGE_TAG" "${IMAGE_TAG:-$ENV}"
  upsert_env "${STACK_DIR}/.env" "APP_BIND" "${BIND_HOST}:${PORT}"
  upsert_env "${STACK_DIR}/.env" "CONTAINER_PORT" "$CONTAINER_PORT"
  upsert_env "${STACK_DIR}/.env" "CONTAINER_SUFFIX" "$CONTAINER_SUFFIX"
  upsert_env "${STACK_DIR}/.env" "MEM_LIMIT" "$MEM_LIMIT"
  upsert_env "${STACK_DIR}/.env" "SUBDOMAIN" "$SUBDOMAIN"
  upsert_env "${STACK_DIR}/.env" "DOMAIN" "$DOMAIN"
else
  # Allow existing stacks to sync an updated compose.yaml from the repo if explicitly passed
  if [ -n "${COMPOSE_B64:-}" ]; then
    printf '%s' "$COMPOSE_B64" | base64 --decode > "${STACK_DIR}/compose.yaml"
    echo "==> Updated compose.yaml from repo"
  fi
fi

cd "$STACK_DIR"
echo "==> Deploying ${APP}-${ENV} in ${STACK_DIR} (image-only mode)"

# 2. Resolve IMAGE_TAG ("from-dev" copies the exact version tag currently running in *-dev)
if [ "$IMAGE_TAG" = "from-dev" ] && [ "$ENV" = "prod" ]; then
  DEV_ENV="${STACKS_ROOT}/${APP}-dev/.env"
  if [ -f "$DEV_ENV" ]; then
    IMAGE_TAG="$(grep -E '^IMAGE_TAG=' "$DEV_ENV" | tail -n 1 | cut -d= -f2- || true)"
  fi
  IMAGE_TAG="${IMAGE_TAG:-prod}"
fi

# Pin IMAGE_TAG in local .env when provided (so Dockge & docker ps show the exact deployed version)
if [ -n "$IMAGE_TAG" ]; then
  touch .env
  chmod 600 .env
  upsert_env ".env" "IMAGE_TAG" "$IMAGE_TAG"
  echo "==> Set IMAGE_TAG=${IMAGE_TAG}"
fi

# Optionally merge extra KEY=VALUE pairs passed via ENV_B64 from GitHub Actions
if [ -n "${ENV_B64:-}" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    [ -z "$line" ] && continue
    case "$line" in \#*) continue ;; esac
    key="${line%%=*}"
    val="${line#*=}"
    if [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
      upsert_env ".env" "$key" "$val"
    fi
  done < <(printf '%s' "$ENV_B64" | base64 --decode)
  echo "==> Merged runtime env vars into .env"
fi

# 3. Headless GHCR auth (bypasses macOS Keychain lock in SSH sessions)
TOKEN="${GHCR_TOKEN:-}"
if [ -z "$TOKEN" ] && command -v gh >/dev/null 2>&1; then
  TOKEN="$(gh auth token 2>/dev/null || true)"
fi

TMP_DOCKER_CFG=""
LOCK_DIR="/tmp/macmini-deploy.lock"
LOCK_HELD=0

cleanup() {
  [ -n "$TMP_DOCKER_CFG" ] && rm -rf "$TMP_DOCKER_CFG"
  [ "$LOCK_HELD" -eq 1 ] && rmdir "$LOCK_DIR" 2>/dev/null || true
}
trap cleanup EXIT

# Serialize Docker pull/up/prune across concurrent deploys (prevents containerd "lease does not exist" race)
acquire_deploy_lock() {
  local waited=0
  while ! mkdir "$LOCK_DIR" 2>/dev/null; do
    # Clear stale lock older than 10 minutes
    if [ -d "$LOCK_DIR" ] && [ -n "$(find "$LOCK_DIR" -maxdepth 0 -mmin +10 2>/dev/null)" ]; then
      rmdir "$LOCK_DIR" 2>/dev/null || true
      continue
    fi
    if [ "$waited" -eq 0 ]; then
      echo "==> Another deploy is running; waiting for deploy lock..."
    fi
    sleep 2
    waited=$((waited + 2))
    if [ "$waited" -ge 180 ]; then
      echo "ERROR: Timed out waiting for deploy lock ($LOCK_DIR)" >&2
      exit 1
    fi
  done
  LOCK_HELD=1
}
acquire_deploy_lock

if [ -n "$TOKEN" ]; then
  TMP_DOCKER_CFG="$(mktemp -d)"
  GHCR_LOGIN_USER="${GHCR_USER:-syshcndr}"
  AUTH_B64="$(printf '%s:%s' "$GHCR_LOGIN_USER" "$TOKEN" | base64 | tr -d '\n')"
  cat > "${TMP_DOCKER_CFG}/config.json" <<EOF
{
  "auths": {
    "ghcr.io": {
      "auth": "${AUTH_B64}"
    }
  }
}
EOF
  export DOCKER_CONFIG="$TMP_DOCKER_CFG"
fi

# 4. Pull pre-built image from ghcr.io and restart containers (zero source code / zero build on Mac mini)
echo "==> Pulling pre-built images from ghcr.io"
docker compose pull || {
  echo "==> Retrying docker compose pull after transient error..."
  sleep 3
  docker compose pull
}

echo "==> Starting containers"
docker compose up -d --no-build --remove-orphans

# 5. Auto-register Cloudflare Tunnel + DNS route (idempotent; also ensures route after a retried first deploy)
if [ "${SKIP_CLOUDFLARE:-0}" != "1" ]; then
  ROUTE_PORT="$(grep -E '^APP_BIND=' .env | tail -n 1 | sed -E 's/^APP_BIND=([0-9.]+:)?([0-9]+).*/\2/' || true)"
  ROUTE_SUB="$(grep -E '^SUBDOMAIN=' .env | tail -n 1 | cut -d= -f2- || true)"
  ROUTE_DOM="$(grep -E '^DOMAIN=' .env | tail -n 1 | cut -d= -f2- || true)"
  ROUTE_DOM="${ROUTE_DOM:-suyashchandra.com}"
  if [ -z "$ROUTE_SUB" ]; then
    [ "$ENV" = "prod" ] && ROUTE_SUB="$APP" || ROUTE_SUB="dev-${APP}"
  fi
  if [ -n "$ROUTE_PORT" ]; then
    if [ "$ROUTE_SUB" = "@" ]; then
      ROUTE_HOST="${ROUTE_DOM}"
    else
      ROUTE_HOST="${ROUTE_SUB}.${ROUTE_DOM}"
    fi
    python3 "${DEPLOY_LIB}/cf_route.py" "${ROUTE_HOST}" "http://host.docker.internal:${ROUTE_PORT}"
  fi
fi

echo "==> Pruning unused images"
docker image prune -f >/dev/null || true

echo "==> Current stack status"
docker compose ps
