#!/usr/bin/env bash
# Runs on the server on every deploy (see .github/workflows/deploy.yml), or by hand: bash /opt/grains/setup-https.sh
# Starts Caddy in its own container on ports 80/443, next to the app stack. The app's compose stack does not manage it.
# Safe to run again (for example after editing the Caddyfile).
set -euo pipefail
cd /opt/grains
NAME=grains-caddy
IMAGE=caddy:2-alpine
NETWORK=grains_default

[ -f Caddyfile ] || { echo "/opt/grains/Caddyfile is missing" >&2; exit 1; }
docker network inspect "$NETWORK" >/dev/null 2>&1 || { echo "Network $NETWORK not found: is the app running?" >&2; exit 1; }

# Other projects may share this server: never take ports away from them.
if ! docker ps --format '{{.Names}}' | grep -qx "$NAME"; then
  busy="$(sudo ss -ltnpH '( sport = :80 or sport = :443 )')"
  if [ -n "$busy" ]; then
    echo "Ports 80/443 are already in use, so nothing was changed:" >&2
    echo "$busy" >&2
    docker ps --format '{{.Names}}\t{{.Ports}}' >&2
    exit 1
  fi
fi

docker pull -q "$IMAGE"
# check the config before replacing a running proxy
docker run --rm -v "$PWD/Caddyfile:/etc/caddy/Caddyfile:ro" "$IMAGE" caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile

docker rm -f "$NAME" >/dev/null 2>&1 || true
docker run -d --name "$NAME" --restart unless-stopped --network "$NETWORK" \
  -p 80:80 -p 443:443 -p 443:443/udp \
  -v "$PWD/Caddyfile:/etc/caddy/Caddyfile:ro" \
  -v grains_caddy_data:/data -v grains_caddy_config:/config \
  --log-opt max-size=10m --log-opt max-file=3 \
  "$IMAGE" >/dev/null

echo "Waiting for certificates..."
for url in https://agriglobal.co.in/healthz https://api.agriglobal.co.in/api/health https://www.agriglobal.co.in; do
  ok=0
  for _ in $(seq 1 30); do
    if curl -fsS -m 5 -o /dev/null "$url" 2>/dev/null; then ok=1; break; fi
    sleep 4
  done
  if [ "$ok" = 1 ]; then echo "OK      $url"; else
    echo "FAILED  $url" >&2
    echo "Check that the EC2 security group allows inbound TCP 80 and 443. Recent Caddy log:" >&2
    docker logs --tail 40 "$NAME" >&2
    exit 1
  fi
done
echo "HTTPS is live."
