#!/usr/bin/env python3
"""Allocate and persist a unique host port for a stack (<app>-<env>).

Scans existing ~/stacks/*/.env, compose files, and ~/.deploy/ports.json
so new apps never collide with existing services.
"""

from __future__ import annotations

import json
import os
import re
import sys
from pathlib import Path

STACKS_DIR = Path("/Users/suyash/stacks")
REGISTRY_PATH = STACKS_DIR / ".deploy" / "ports.json"

PROD_RANGE = (8100, 8999)
DEV_RANGE = (18100, 18999)

# Reserved / well-known ports currently used on this Mac mini
RESERVED_PORTS = {
    22, 80, 443, 3000, 3001, 5001, 5900, 7443,
    8080, 8081, 8085, 8090, 8091, 8095, 8445,
    13000, 17581, 18080, 18085, 18095, 18443,
}


def load_registry() -> dict[str, int]:
    if REGISTRY_PATH.exists():
        try:
            data = json.loads(REGISTRY_PATH.read_text())
            return {k: int(v) for k, v in data.items()}
        except (ValueError, OSError):
            pass
    return {}


def save_registry(registry: dict[str, int]) -> None:
    REGISTRY_PATH.parent.mkdir(parents=True, exist_ok=True)
    tmp = REGISTRY_PATH.with_suffix(".tmp")
    tmp.write_text(json.dumps(dict(sorted(registry.items())), indent=2) + "\n")
    os.chmod(tmp, 0o600)
    tmp.replace(REGISTRY_PATH)


def scan_used_ports() -> set[int]:
    used = set(RESERVED_PORTS)
    port_patterns = [
        re.compile(r"APP_BIND=(?:[0-9.]+:)?(\d+)"),
        re.compile(r"(?:HTTP_PORT|HTTPS_PORT|BACKEND_PORT|PORT)=(\d+)"),
        re.compile(r'["\']?(?:0\.0\.0\.0|127\.0\.0\.1):(\d+):\d+["\']?'),
    ]
    if STACKS_DIR.exists():
        for entry in STACKS_DIR.iterdir():
            if not entry.is_dir() or entry.name.startswith("."):
                continue
            for fname in (".env", "compose.yaml", "docker-compose.yml"):
                fpath = entry / fname
                if not fpath.is_file():
                    continue
                try:
                    text = fpath.read_text(errors="ignore")
                except OSError:
                    continue
                for pat in port_patterns:
                    for match in pat.findall(text):
                        used.add(int(match))
    return used


def extract_existing_stack_port(stack_name: str) -> int | None:
    env_file = STACKS_DIR / stack_name / ".env"
    if not env_file.is_file():
        return None
    text = env_file.read_text(errors="ignore")
    m = re.search(r"^APP_BIND=(?:[0-9.]+:)?(\d+)", text, re.MULTILINE)
    if m:
        return int(m.group(1))
    return None


def main() -> int:
    if len(sys.argv) < 3:
        print(f"Usage: {sys.argv[0]} <app> <dev|prod> [--dry-run]", file=sys.stderr)
        return 1

    app = sys.argv[1]
    env = sys.argv[2]
    dry_run = "--dry-run" in sys.argv[3:]
    stack_name = f"{app}-{env}"

    registry = load_registry()
    if stack_name in registry:
        print(registry[stack_name])
        return 0

    existing = extract_existing_stack_port(stack_name)
    if existing is not None:
        if not dry_run:
            registry[stack_name] = existing
            save_registry(registry)
        print(existing)
        return 0

    used = scan_used_ports() | set(registry.values())
    start, end = PROD_RANGE if env == "prod" else DEV_RANGE

    for port in range(start, end + 1):
        if port not in used:
            if not dry_run:
                registry[stack_name] = port
                save_registry(registry)
            print(port)
            return 0

    print(f"ERROR: No free port available in range {start}-{end}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
