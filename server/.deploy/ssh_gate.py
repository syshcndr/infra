#!/usr/bin/env python3
"""Strict SSH ForcedCommand gate for the GitHub Actions deploy key.

Restricts SSH_ORIGINAL_COMMAND to ONLY:
  1. ~/stacks/deploy.sh <app> <dev|prod> [tag]
  2. ~/stacks/teardown.sh <app> [all|dev|prod]
  3. python3 ~/stacks/.deploy/list_apps.py

No shell is ever spawned; only allowlisted env vars and arguments are passed
directly to os.execve().
"""

from __future__ import annotations

import os
import re
import shlex
import sys

STACKS_ROOT = "/Users/suyash/stacks"
DEPLOY_SH = f"{STACKS_ROOT}/deploy.sh"
TEARDOWN_SH = f"{STACKS_ROOT}/teardown.sh"
LIST_APPS_PY = f"{STACKS_ROOT}/.deploy/list_apps.py"

ALLOWED_ENV_KEYS = {
    "GHCR_TOKEN",
    "GHCR_USER",
    "IMAGE_REPO",
    "CONTAINER_PORT",
    "MEM_LIMIT",
    "SUBDOMAIN",
    "DOMAIN",
    "COMPOSE_B64",
    "ENV_B64",
    "SKIP_CLOUDFLARE",
    "ENSURE_ROUTE",
    "BIND_HOST",
}

SLUG_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,39}$")
TAG_RE = re.compile(r"^[A-Za-z0-9._-]{1,128}$")


def deny(msg: str) -> int:
    print(f"SSH GATE DENIED: {msg}", file=sys.stderr)
    return 1


def norm_path(tok: str) -> str:
    if tok.startswith("~/"):
        return "/Users/suyash/" + tok[2:]
    return tok


def main() -> int:
    orig = os.environ.get("SSH_ORIGINAL_COMMAND", "").strip()
    if not orig:
        return deny("Interactive shell access is disabled for this key.")

    try:
        tokens = shlex.split(orig)
    except ValueError as exc:
        return deny(f"Malformed command: {exc}")

    if not tokens:
        return deny("Empty command.")

    # Build clean environment for child process
    child_env = {
        "HOME": "/Users/suyash",
        "USER": "suyash",
        "PATH": "/usr/local/bin:/opt/homebrew/bin:/Users/suyash/.local/bin:/usr/bin:/bin",
        "DOCKER_HOST": "unix:///Users/suyash/.docker/run/docker.sock",
    }

    idx = 0
    while idx < len(tokens) and "=" in tokens[idx] and not tokens[idx].startswith(("/", "~", ".")):
        k, v = tokens[idx].split("=", 1)
        if k not in ALLOWED_ENV_KEYS:
            return deny(f"Disallowed environment variable: {k}")
        if k == "GHCR_TOKEN" and v in ("$(cat)", "`cat`"):
            v = sys.stdin.read().strip()
        child_env[k] = v
        idx += 1

    cmd = tokens[idx:]
    if not cmd:
        return deny("No command specified.")

    prog = norm_path(cmd[0])
    args = cmd[1:]

    # 1. deploy.sh <app> <dev|prod> [tag]
    if prog == DEPLOY_SH:
        if len(args) not in (2, 3):
            return deny("deploy.sh requires 2 or 3 arguments.")
        app, env_name = args[0], args[1]
        if not SLUG_RE.match(app):
            return deny(f"Invalid app slug: {app}")
        if env_name not in ("dev", "prod"):
            return deny(f"Invalid environment: {env_name}")
        if len(args) == 3 and not TAG_RE.match(args[2]):
            return deny(f"Invalid image tag: {args[2]}")
        os.execve("/bin/bash", ["/bin/bash", DEPLOY_SH, *args], child_env)

    # 2. teardown.sh <app> [all|dev|prod]
    if prog == TEARDOWN_SH:
        if len(args) not in (1, 2):
            return deny("teardown.sh requires 1 or 2 arguments.")
        app = args[0]
        if not SLUG_RE.match(app):
            return deny(f"Invalid app slug: {app}")
        if len(args) == 2 and args[1] not in ("all", "dev", "prod"):
            return deny(f"Invalid teardown target: {args[1]}")
        os.execve("/bin/bash", ["/bin/bash", TEARDOWN_SH, *args], child_env)

    # 3. python3 ~/stacks/.deploy/list_apps.py
    if prog in ("python3", "/usr/bin/python3") and len(args) == 1 and norm_path(args[0]) == LIST_APPS_PY:
        os.execve("/usr/bin/python3", ["/usr/bin/python3", LIST_APPS_PY], child_env)

    return deny(f"Command not allowed: {cmd[0]}")


if __name__ == "__main__":
    raise SystemExit(main())
