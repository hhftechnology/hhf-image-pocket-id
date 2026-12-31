#!/usr/bin/env python3
"""Disposable Pocket ID negative authentication and JWKS persistence checks."""
import base64
import json
import os
import secrets
import subprocess
import sys
import time

HELPER = "golang@sha256:d545147393d9f53226bb60624f0f53a6173493c9d3eb456ec800e15b9152036e"
BASE = "http://127.0.0.1:1411"
ISSUER = "https://pocket-test.invalid"


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def docker(*args, env=None, allow_failure=False):
    result = subprocess.run(["docker", *args], env=env, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=180)
    if not allow_failure:
        require(result.returncode == 0, f"Docker {args[0]} failed")
    return result


def query(container, *args):
    return docker("run", "--rm", "--network", f"container:{container}", "--read-only",
                  "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
                  "--user", "1000:1000", "--entrypoint", "curl", HELPER,
                  "--noproxy", "*", "--silent", "--show-error", "--max-time", "5",
                  *args).stdout


def check(container):
    discovery = json.loads(query(container, BASE + "/.well-known/openid-configuration"))
    require(discovery["issuer"] == ISSUER and discovery["jwks_uri"] == ISSUER + "/.well-known/jwks.json",
            "incorrect OIDC discovery issuer or JWKS URL")
    keys = json.loads(query(container, BASE + "/.well-known/jwks.json"))["keys"]
    require(isinstance(keys, list) and keys and all(isinstance(k.get("kid"), str) and k["kid"] for k in keys),
            "missing public signing keys")
    # Compare the complete public JWK set across restart, not just a response marker.
    canonical = sorted(json.dumps(k, sort_keys=True, separators=(",", ":")) for k in keys)
    for path in ("/api/users/me", "/api/admin/users", "/api/admin/clients", "/api/oidc/userinfo"):
        status = query(container, "-o", "/dev/null", "-w", "%{http_code}", BASE + path).strip()
        require(status == "401", f"anonymous protected endpoint {path} did not refuse with 401")
    status = query(container, "-o", "/dev/null", "-w", "%{http_code}", "-H",
                   "Authorization: Bearer synthetic.invalid.token", BASE + "/api/oidc/userinfo").strip()
    require(status == "401", "invalid bearer token not refused")
    raw = query(container, "-w", "\n%{http_code}", "-X", "POST",
                "--data-urlencode", "grant_type=authorization_code",
                "--data-urlencode", "client_id=synthetic-unknown-client",
                "--data-urlencode", "code=synthetic-invalid-code",
                "--data-urlencode", "redirect_uri=https://local-test.invalid/callback",
                BASE + "/api/oidc/token")
    body, status = raw.rsplit("\n", 1)
    response = json.loads(body)
    require(status.strip() == "401" and response.get("error") == "invalid_client"
            and not any(k in response for k in ("access_token", "id_token", "refresh_token")),
            "unknown client/invalid code not refused")
    return canonical


def ready(container):
    for _ in range(40):
        if docker("exec", container, "/usr/local/bin/pocket-id", "healthcheck", allow_failure=True).returncode == 0:
            return
        time.sleep(1)
    raise RuntimeError("Pocket ID health timeout")


def main(image):
    suffix = secrets.token_hex(10)
    name = "hhf-pocket-auth-" + suffix
    volume = "hhf-pocket-auth-data-" + suffix
    require(docker("volume", "inspect", volume, allow_failure=True).returncode != 0, "volume exists")
    require(docker("container", "inspect", name, allow_failure=True).returncode != 0, "container exists")
    volume_created = False
    container_created = False
    try:
        docker("volume", "create", volume)
        volume_created = True
        env = dict(os.environ, APP_URL=ISSUER, ENCRYPTION_KEY=base64.b64encode(secrets.token_bytes(32)).decode())
        launched = docker("run", "-d", "--name", name, "--network", "none", "--read-only",
               "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
               "--tmpfs", "/tmp:mode=1777", "-v", volume + ":/pocket-id/var",
               "-e", "APP_URL", "-e", "ENCRYPTION_KEY", image, env=env, allow_failure=True)
        container_created = docker("container", "inspect", name, allow_failure=True).returncode == 0
        require(launched.returncode == 0 and container_created, "Pocket ID disposable launch failed")
        ready(name)
        before = check(name)
        docker("stop", name)
        docker("start", name)
        ready(name)
        require(check(name) == before, "public JWK set changed after persistent restart")
        print("PASS private discovery and JWKS persistence; four anonymous endpoints, invalid bearer and unknown client refused before and after restart. Full passkey/token issuance/PostgreSQL/multi-replica acceptance remains HOLD.")
    finally:
        if container_created:
            docker("rm", "-f", "-v", name)
        if volume_created:
            docker("volume", "rm", volume)


if __name__ == "__main__":
    require(len(sys.argv) == 2, "expected exact candidate image")
    main(sys.argv[1])
