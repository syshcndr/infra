#!/usr/bin/env bash
set -euo pipefail

# Idempotent Mac mini bootstrap script for syshcndr/infra
# Safe to run on a brand-new macOS machine or to repair/sync ~/stacks scripts.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STACKS_DIR="${STACKS_DIR:-$HOME/stacks}"
SSH_KEY_PATH="${SSH_KEY_PATH:-$HOME/.ssh/github_deploy}"

echo "==> 1. Creating directory structure at $STACKS_DIR"
mkdir -p "$STACKS_DIR/.deploy" "$HOME/.ssh"
chmod 700 "$HOME/.ssh"

echo "==> 2. Installing/syncing host deployment scripts"
cp "$SCRIPT_DIR/server/deploy.sh" "$STACKS_DIR/deploy.sh"
cp "$SCRIPT_DIR/server/teardown.sh" "$STACKS_DIR/teardown.sh"
cp "$SCRIPT_DIR/server/.deploy/allocate_port.py" "$STACKS_DIR/.deploy/allocate_port.py"
cp "$SCRIPT_DIR/server/.deploy/cf_route.py" "$STACKS_DIR/.deploy/cf_route.py"
cp "$SCRIPT_DIR/server/.deploy/list_apps.py" "$STACKS_DIR/.deploy/list_apps.py"
cp "$SCRIPT_DIR/server/.deploy/ssh_gate.py" "$STACKS_DIR/.deploy/ssh_gate.py"
cp "$SCRIPT_DIR/server/.deploy/cf.env.example" "$STACKS_DIR/.deploy/cf.env.example"
chmod +x "$STACKS_DIR/deploy.sh" "$STACKS_DIR/teardown.sh" \
  "$STACKS_DIR/.deploy/allocate_port.py" \
  "$STACKS_DIR/.deploy/cf_route.py" \
  "$STACKS_DIR/.deploy/list_apps.py" \
  "$STACKS_DIR/.deploy/ssh_gate.py"

# Rewrite hardcoded /Users/suyash if bootstrapping under a different macOS username
if [ "$HOME" != "/Users/suyash" ]; then
  echo "==> Adapting paths for $HOME"
  for f in "$STACKS_DIR/deploy.sh" "$STACKS_DIR/teardown.sh" \
    "$STACKS_DIR/.deploy/allocate_port.py" "$STACKS_DIR/.deploy/cf_route.py" \
    "$STACKS_DIR/.deploy/list_apps.py" "$STACKS_DIR/.deploy/ssh_gate.py"; do
    sed -i '' "s|/Users/suyash|$HOME|g" "$f"
  done
fi

echo "==> 3. Seeding core stack compose templates (preserving existing files)"
for stack in cloudflare-tunnel dockge deploy-prod nextcloud; do
  mkdir -p "$STACKS_DIR/$stack"
  if [ ! -f "$STACKS_DIR/$stack/compose.yaml" ]; then
    cp "$SCRIPT_DIR/stacks/$stack/compose.yaml" "$STACKS_DIR/$stack/compose.yaml"
    if [ "$HOME" != "/Users/suyash" ]; then
      sed -i '' "s|/Users/suyash|$HOME|g" "$STACKS_DIR/$stack/compose.yaml"
    fi
  fi
  if [ -f "$SCRIPT_DIR/stacks/$stack/.env.example" ]; then
    cp "$SCRIPT_DIR/stacks/$stack/.env.example" "$STACKS_DIR/$stack/.env.example"
  fi
done

echo "==> 4. Seeding Deploy Cloud users file (if missing)"
if [ ! -f "$STACKS_DIR/.deploy/deploy-users.json" ]; then
  cat > "$STACKS_DIR/.deploy/deploy-users.json" <<'EOF'
[
  {
    "github": "syshcndr",
    "role": "admin",
    "defaultDomain": "suyashchandra.com",
    "addedAt": "2027-01-01T00:00:00.000Z"
  },
  {
    "github": "jishu-yadav",
    "role": "member",
    "defaultDomain": "jishuyadav.com",
    "addedAt": "2027-01-01T00:00:00.000Z"
  }
]
EOF
  chmod 600 "$STACKS_DIR/.deploy/deploy-users.json"
fi

echo "==> 5. Generating restricted SSH deploy key (if missing)"
if [ ! -f "$SSH_KEY_PATH" ]; then
  ssh-keygen -t ed25519 -N "" -C "github-actions-deploy" -f "$SSH_KEY_PATH"
fi
PUB_KEY="$(cat "${SSH_KEY_PATH}.pub")"
AUTH_KEYS="$HOME/.ssh/authorized_keys"
touch "$AUTH_KEYS"
chmod 600 "$AUTH_KEYS"
if ! grep -Fq "$PUB_KEY" "$AUTH_KEYS"; then
  echo "command=\"$STACKS_DIR/.deploy/ssh_gate.py\",no-port-forwarding,no-X11-forwarding,no-agent-forwarding,no-pty $PUB_KEY" >> "$AUTH_KEYS"
  echo "    Added locked-down deploy key to $AUTH_KEYS"
else
  echo "    Deploy key already present in $AUTH_KEYS"
fi

echo "==> 6. Checking Homebrew CLI tools (gh, cloudflared, jq)"
if command -v brew >/dev/null 2>&1; then
  for pkg in gh cloudflared jq; do
    if ! command -v "$pkg" >/dev/null 2>&1; then
      echo "    Installing $pkg..."
      brew install "$pkg"
    fi
  done
else
  echo "    Homebrew not found. Install from https://brew.sh then install: gh cloudflared jq"
fi

echo "==> 7. Creating Docker tunnel-net network (if Docker is running)"
if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
  docker network inspect tunnel-net >/dev/null 2>&1 || docker network create tunnel-net
else
  echo "    Docker is not running yet — run 'docker network create tunnel-net' once Docker Desktop starts."
fi

echo ""
echo "✅ Bootstrap complete!"
echo ""
echo "Next steps (see RECOVERY.md for full AI-guided instructions):"
echo "  1. Enable macOS Remote Login (SSH) and always-on power settings:"
echo "       sudo pmset -a sleep 0 displaysleep 10 disksleep 0 autorestart 1 womp 1 tcpkeepalive 1"
echo "  2. Create ~/stacks/.deploy/cf.env from cf.env.example (chmod 600)"
echo "  3. Create ~/stacks/cloudflare-tunnel/.env from .env.example (chmod 600)"
echo "  4. Create ~/stacks/deploy-prod/.env from .env.example (chmod 600)"
echo "  5. Start core stacks: cloudflare-tunnel, dockge, deploy-prod"
echo "  6. Upload ~/.ssh/github_deploy as MACMINI_SSH_KEY to syshcndr/infra and app repos"
