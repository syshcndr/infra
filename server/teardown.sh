#!/usr/bin/env bash
set -euo pipefail

export PATH="/usr/local/bin:/opt/homebrew/bin:${HOME}/.local/bin:${PATH}"
export DOCKER_HOST="unix:///Users/suyash/.docker/run/docker.sock"

STACKS_ROOT="/Users/suyash/stacks"
DEPLOY_LIB="${STACKS_ROOT}/.deploy"

APP="${1:-}"
TARGET="${2:-all}"

if [ -z "$APP" ]; then
  echo "Usage: $0 <app-slug> [all|dev|prod]" >&2
  exit 1
fi

if ! [[ "$APP" =~ ^[a-z0-9][a-z0-9-]{0,39}$ ]]; then
  echo "ERROR: Invalid app name '$APP'." >&2
  exit 1
fi

# Protect core infrastructure stacks from deletion
case "$APP" in
  cloudflare-tunnel|dockge|nextcloud|uptime-kuma|server-docs|server-backups|infra-portal|infra)
    echo "ERROR: '$APP' is a protected infrastructure stack and cannot be torn down." >&2
    exit 1
    ;;
esac

case "$TARGET" in
  all)  ENVS="dev prod" ;;
  dev)  ENVS="dev" ;;
  prod) ENVS="prod" ;;
  *)
    echo "Usage: $0 <app-slug> [all|dev|prod]" >&2
    exit 1
    ;;
esac

for ENV in $ENVS; do
  STACK_NAME="${APP}-${ENV}"
  STACK_DIR="${STACKS_ROOT}/${STACK_NAME}"

  ROUTE_SUB=""
  ROUTE_DOM="suyashchandra.com"

  if [ -d "$STACK_DIR" ]; then
    echo "==> Tearing down ${STACK_NAME} (${STACK_DIR})"
    if [ -f "${STACK_DIR}/.env" ]; then
      ROUTE_SUB="$(grep -E '^SUBDOMAIN=' "${STACK_DIR}/.env" | tail -n 1 | cut -d= -f2- || true)"
      DOM_VAL="$(grep -E '^DOMAIN=' "${STACK_DIR}/.env" | tail -n 1 | cut -d= -f2- || true)"
      [ -n "$DOM_VAL" ] && ROUTE_DOM="$DOM_VAL"
    fi

    (
      cd "$STACK_DIR"
      docker compose down --volumes --remove-orphans || true
    )

    rm -rf "$STACK_DIR"
    echo "==> Removed stack directory ${STACK_DIR}"
  else
    echo "==> Stack directory not found: ${STACK_DIR} (skipping docker compose down)"
  fi

  # Release allocated port from ports.json
  python3 - "$STACK_NAME" <<'PYEOF'
import json, pathlib, sys
stack_name = sys.argv[1]
reg = pathlib.Path("/Users/suyash/stacks/.deploy/ports.json")
if reg.is_file():
    data = json.loads(reg.read_text())
    if stack_name in data:
        port = data.pop(stack_name)
        reg.write_text(json.dumps(dict(sorted(data.items())), indent=2) + "\n")
        print(f"==> Released port {port} from ports.json")
PYEOF

  # Clean up Cloudflare Tunnel ingress + DNS CNAME
  if [ -z "$ROUTE_SUB" ]; then
    [ "$ENV" = "prod" ] && ROUTE_SUB="$APP" || ROUTE_SUB="dev-${APP}"
  fi
  if [ "${SKIP_CLOUDFLARE:-0}" != "1" ]; then
    if [ "$ROUTE_SUB" = "@" ]; then
      ROUTE_HOST="${ROUTE_DOM}"
    else
      ROUTE_HOST="${ROUTE_SUB}.${ROUTE_DOM}"
    fi
    python3 "${DEPLOY_LIB}/cf_route.py" --delete "${ROUTE_HOST}"
  fi
done

echo "==> Pruning unused images"
docker image prune -f >/dev/null || true
echo "==> Teardown complete for ${APP} (${TARGET})"
