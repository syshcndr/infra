#!/usr/bin/env python3
"""Idempotently register a hostname in Cloudflare Tunnel + DNS CNAME.

Reads credentials from /Users/suyash/stacks/.deploy/cf.env (or env vars):
  CF_API_TOKEN   - Scoped token with Account:Cloudflare Tunnel:Edit + Zone:DNS:Edit
  CF_ACCOUNT_ID  - Cloudflare Account ID
  CF_TUNNEL_ID   - Cloudflare Tunnel UUID
  CF_ZONE_ID     - Cloudflare Zone ID for suyashchandra.com
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import urllib.parse
from pathlib import Path

CF_ENV_FILE = Path("/Users/suyash/stacks/.deploy/cf.env")
API_BASE = "https://api.cloudflare.com/client/v4"


def load_env_file(path: Path) -> None:
    if not path.is_file():
        return
    for raw in path.read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        k = k.strip()
        v = v.strip().strip('"').strip("'")
        if k and k not in os.environ:
            os.environ[k] = v


def cf_request(method: str, endpoint: str, token: str, payload: dict | None = None) -> dict:
    url = f"{API_BASE}{endpoint}"
    cmd = [
        "/usr/bin/curl",
        "-sS",
        "--max-time", "20",
        "-X", method,
        "-H", f"Authorization: Bearer {token}",
        "-H", "Content-Type: application/json",
        "-w", "\n%{http_code}",
        url,
    ]
    if payload is not None:
        cmd.extend(["--data", json.dumps(payload)])

    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        raise RuntimeError(f"curl failed on {method} {endpoint}: {proc.stderr.strip()}")

    raw_out = proc.stdout
    body_str, _, status_str = raw_out.rpartition("\n")
    status = int(status_str.strip() or "0")
    try:
        body = json.loads(body_str)
    except ValueError as exc:
        raise RuntimeError(f"Cloudflare API {method} {endpoint} returned non-JSON ({status}): {body_str}") from exc

    if status >= 400 or not body.get("success", False):
        raise RuntimeError(f"Cloudflare API {method} {endpoint} failed ({status}): {body.get('errors')}")
    return body


def ensure_tunnel_ingress(token: str, account_id: str, tunnel_id: str, hostname: str, service: str) -> str:
    endpoint = f"/accounts/{account_id}/cfd_tunnel/{tunnel_id}/configurations"
    current = cf_request("GET", endpoint, token)
    config = (current.get("result") or {}).get("config") or {}
    ingress = list(config.get("ingress") or [])

    # Check if hostname already exists
    for rule in ingress:
        if rule.get("hostname") == hostname:
            if rule.get("service") == service:
                return "unchanged"
            rule["service"] = service
            config["ingress"] = ingress
            cf_request("PUT", endpoint, token, {"config": config})
            return "updated"

    # Insert before the catch-all rule (rule without hostname)
    new_rule = {"hostname": hostname, "service": service}
    catch_all_idx = next((i for i, r in enumerate(ingress) if not r.get("hostname")), len(ingress))
    ingress.insert(catch_all_idx, new_rule)
    if catch_all_idx == len(ingress) - 1:
        # Ensure a fallback catch-all exists if config was empty
        ingress.append({"service": "http_status:404"})

    config["ingress"] = ingress
    cf_request("PUT", endpoint, token, {"config": config})
    return "added"


def ensure_dns_cname(token: str, zone_id: str, tunnel_id: str, hostname: str) -> str:
    target = f"{tunnel_id}.cfargotunnel.com"
    query = urllib.parse.urlencode({"type": "CNAME", "name": hostname})
    existing = cf_request("GET", f"/zones/{zone_id}/dns_records?{query}", token)
    records = existing.get("result") or []

    payload = {
        "type": "CNAME",
        "name": hostname,
        "content": target,
        "proxied": True,
        "ttl": 1,
    }

    if records:
        rec = records[0]
        if rec.get("content") == target and rec.get("proxied") is True:
            return "unchanged"
        cf_request("PUT", f"/zones/{zone_id}/dns_records/{rec['id']}", token, payload)
        return "updated"

    cf_request("POST", f"/zones/{zone_id}/dns_records", token, payload)
    return "created"


def remove_tunnel_ingress(token: str, account_id: str, tunnel_id: str, hostname: str) -> str:
    endpoint = f"/accounts/{account_id}/cfd_tunnel/{tunnel_id}/configurations"
    current = cf_request("GET", endpoint, token)
    config = (current.get("result") or {}).get("config") or {}
    ingress = list(config.get("ingress") or [])

    new_ingress = [r for r in ingress if r.get("hostname") != hostname]
    if len(new_ingress) == len(ingress):
        return "not-found"

    config["ingress"] = new_ingress
    cf_request("PUT", endpoint, token, {"config": config})
    return "removed"


def remove_dns_cname(token: str, zone_id: str, hostname: str) -> str:
    query = urllib.parse.urlencode({"type": "CNAME", "name": hostname})
    existing = cf_request("GET", f"/zones/{zone_id}/dns_records?{query}", token)
    records = existing.get("result") or []
    if not records:
        return "not-found"

    for rec in records:
        cf_request("DELETE", f"/zones/{zone_id}/dns_records/{rec['id']}", token)
    return "deleted"


def resolve_zone_id(hostname: str) -> str:
    host = hostname.lower().rstrip(".")
    raw_zones = os.environ.get("CF_ZONES", "")
    for item in raw_zones.split(","):
        if ":" not in item:
            continue
        dom, zid = item.split(":", 1)
        dom = dom.strip().lower().rstrip(".")
        zid = zid.strip()
        if dom and zid and (host == dom or host.endswith("." + dom)):
            return zid
    return os.environ.get("CF_ZONE_ID", "")


def main() -> int:
    delete_mode = len(sys.argv) == 3 and sys.argv[1] == "--delete"
    if not delete_mode and len(sys.argv) != 3:
        print(
            f"Usage:\n  {sys.argv[0]} <hostname> <service_url>\n  {sys.argv[0]} --delete <hostname>",
            file=sys.stderr,
        )
        return 1

    load_env_file(CF_ENV_FILE)
    token = os.environ.get("CF_API_TOKEN", "")
    account_id = os.environ.get("CF_ACCOUNT_ID", "")
    tunnel_id = os.environ.get("CF_TUNNEL_ID", "")

    if delete_mode:
        hostname = sys.argv[2]
        zone_id = resolve_zone_id(hostname)
        if not all([token, account_id, tunnel_id, zone_id]):
            print(f"==> Skipping Cloudflare cleanup for {hostname} (configure {CF_ENV_FILE} to enable)")
            return 0
        ingress_status = remove_tunnel_ingress(token, account_id, tunnel_id, hostname)
        dns_status = remove_dns_cname(token, zone_id, hostname)
        print(f"==> Cloudflare route cleaned: {hostname} (tunnel: {ingress_status}, dns: {dns_status})")
        return 0

    hostname = sys.argv[1]
    service = sys.argv[2]
    zone_id = resolve_zone_id(hostname)

    if not all([token, account_id, tunnel_id, zone_id]):
        print(
            f"==> Skipping Cloudflare auto-routing for {hostname} -> {service} "
            f"(configure {CF_ENV_FILE} to enable)"
        )
        return 0

    ingress_status = ensure_tunnel_ingress(token, account_id, tunnel_id, hostname, service)
    dns_status = ensure_dns_cname(token, zone_id, tunnel_id, hostname)
    print(f"==> Cloudflare route ready: https://{hostname} -> {service} (tunnel: {ingress_status}, dns: {dns_status})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
