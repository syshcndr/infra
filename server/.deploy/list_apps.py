#!/usr/bin/env python3
"""Scan ~/stacks and docker ps to emit a JSON summary of deployed user apps.

Never reads or prints secrets — only reads non-sensitive routing/image metadata.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
from pathlib import Path

STACKS_DIR = Path("/Users/suyash/stacks")
PROTECTED = {
    "cloudflare-tunnel",
    "dockge",
    "nextcloud",
    "uptime-kuma",
    "server-docs",
    "server-backups",
    "infra-portal",
    "infra",
}

# Known custom URL overrides for pre-existing stacks without SUBDOMAIN/DOMAIN in .env
KNOWN_URLS = {
    ("my-webserver", "prod"): "https://suyashchandra.com",
    ("my-webserver", "dev"): "https://dev.suyashchandra.com",
    ("snowball-game", "prod"): "https://snowball.suyashchandra.com",
    ("snowball-game", "dev"): "https://dev-snowball.suyashchandra.com",
}


def get_container_states() -> dict[str, str]:
    env = dict(os.environ)
    env["PATH"] = f"/usr/local/bin:/opt/homebrew/bin:{env.get('PATH', '')}"
    env["DOCKER_HOST"] = "unix:///Users/suyash/.docker/run/docker.sock"
    try:
        proc = subprocess.run(
            ["docker", "ps", "-a", "--format", "{{.Label \"com.docker.compose.project\"}}\t{{.State}}"],
            capture_output=True,
            text=True,
            env=env,
            timeout=10,
        )
        if proc.returncode != 0:
            return {}
    except Exception:
        return {}

    states: dict[str, set[str]] = {}
    for line in proc.stdout.splitlines():
        if "\t" not in line:
            continue
        proj, state = line.split("\t", 1)
        proj = proj.strip()
        state = state.strip().lower()
        if proj:
            states.setdefault(proj, set()).add(state)

    summary: dict[str, str] = {}
    for proj, st_set in states.items():
        summary[proj] = "running" if "running" in st_set else "stopped"
    return summary


def detect_owner(stack_dir: Path) -> str:
    for fname in (".env", "compose.yaml", "docker-compose.yml"):
        fpath = stack_dir / fname
        if not fpath.is_file():
            continue
        text = fpath.read_text(errors="ignore")
        m = re.search(r"ghcr\.io/([a-zA-Z0-9_-]+)/", text)
        if m:
            return m.group(1).lower()
    return "syshcndr"


def extract_env_meta(stack_dir: Path, app: str, env: str) -> dict[str, str]:
    env_file = stack_dir / ".env"
    sub = ""
    dom = ""
    port = ""
    if env_file.is_file():
        text = env_file.read_text(errors="ignore")
        m = re.search(r"^SUBDOMAIN=(.+)$", text, re.MULTILINE)
        if m:
            sub = m.group(1).strip()
        m = re.search(r"^DOMAIN=(.+)$", text, re.MULTILINE)
        if m:
            dom = m.group(1).strip()
        m = re.search(r"^(?:APP_BIND|HTTP_PORT)=(?:[0-9.]+:)?(\d+)", text, re.MULTILINE)
        if m:
            port = m.group(1).strip()

    if not port:
        for fname in ("compose.yaml", "docker-compose.yml"):
            fpath = stack_dir / fname
            if fpath.is_file():
                ctext = fpath.read_text(errors="ignore")
                pm = re.search(r'["\']?(?:[\d.]+:)?(\d{2,5}):\d{2,5}["\']?', ctext)
                if pm:
                    port = pm.group(1)
                    break

    if (app, env) in KNOWN_URLS and not sub:
        url = KNOWN_URLS[(app, env)]
    else:
        owner = detect_owner(stack_dir)
        if not dom:
            dom = "jishuyadav.com" if owner == "jishu-yadav" else "suyashchandra.com"
        if not sub:
            sub = app if env == "prod" else f"dev-{app}"
        url = f"https://{dom}" if sub == "@" else f"https://{sub}.{dom}"

    return {"url": url, "port": port}


def main() -> int:
    container_states = get_container_states()
    apps: dict[str, dict] = {}

    if STACKS_DIR.is_dir():
        for entry in sorted(STACKS_DIR.iterdir()):
            if not entry.is_dir() or entry.name.startswith("."):
                continue
            m = re.match(r"^([a-z0-9][a-z0-9-]*)-(prod|dev)$", entry.name)
            if m:
                app, env = m.group(1), m.group(2)
            elif (
                entry.name not in PROTECTED
                and (
                    (entry / "compose.yaml").is_file()
                    or (entry / "docker-compose.yml").is_file()
                )
            ):
                app, env = entry.name, "prod"
            else:
                continue
            if app in PROTECTED:
                continue

            owner = detect_owner(entry)
            meta = extract_env_meta(entry, app, env)
            state = container_states.get(entry.name, "stopped")

            rec = apps.setdefault(
                app,
                {
                    "app": app,
                    "owner": owner,
                    "entry": f"{owner}/{app}",
                    "prod": None,
                    "dev": None,
                },
            )
            if owner != "syshcndr":
                rec["owner"] = owner
                rec["entry"] = f"{owner}/{app}"

            rec[env] = {
                "url": meta["url"],
                "port": meta["port"],
                "state": state,
            }

    result = sorted(apps.values(), key=lambda x: (x["owner"], x["app"]))
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
