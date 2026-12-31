#!/bin/sh
set -eu
image="${1:?candidate image required}"
[ "$(docker image inspect --format '{{.Config.User}}' "$image")" = "1000:1000" ]
id=''
volume=''
cleanup(){ [ -z "$id" ] || docker rm -f -v "$id" >/dev/null 2>&1 || true; [ -z "$volume" ] || docker volume rm "$volume" >/dev/null 2>&1 || true; }
trap cleanup EXIT INT TERM
wait_http(){ n=0;until docker exec "$id" /usr/local/bin/http-probe "$@" >/dev/null 2>&1;do n=$((n+1));[ "$n" -lt 35 ]||{ docker logs "$id" >&2;exit 1;};sleep 1;done; }
new_volume(){ v="hhf-f3-app-$$-$(date +%s)";if docker volume inspect "$v" >/dev/null 2>&1;then exit 1;fi;volume=$(docker volume create "$v"); }
helper='golang@sha256:d545147393d9f53226bb60624f0f53a6173493c9d3eb456ec800e15b9152036e'
new_volume
export ENCRYPTION_KEY="$(head -c 32 /dev/urandom | base64)"
id=$(docker run -d --network none --read-only --security-opt no-new-privileges --cap-drop ALL --tmpfs /tmp:mode=1777 -v "$volume:/pocket-id/var" -e APP_URL=https://pocket-test.invalid -e ENCRYPTION_KEY "$image")
wait_http http://127.0.0.1:1411/.well-known/openid-configuration 'pocket-test.invalid'
docker exec "$id" /usr/local/bin/pocket-id healthcheck
docker stop "$id" >/dev/null
docker start "$id" >/dev/null
wait_http http://127.0.0.1:1411/.well-known/openid-configuration 'pocket-test.invalid'
docker exec "$id" /usr/local/bin/pocket-id healthcheck
echo 'PASS Pocket ID basic OIDC discovery and restart; full passkey/token/PostgreSQL acceptance remains HOLD.'

# Independent additional regression; original staged smoke above unchanged.
cleanup
id=""
volume=""
python3 -B tests/auth_negative.py "$image"
