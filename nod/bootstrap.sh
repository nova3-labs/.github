#!/bin/sh
# Nod server bootstrap for a fresh Ubuntu 24.04 VM (AMD64 or ARM64).
# Follows https://nod.n8n.io/docs/deploy/cloud-vm/ (build-from-source path).
#
# Run as root on the VM, or as cloud-init user data (aws-lightsail-deploy.sh does this).
#
# Options (environment variables):
#   NOD_DOMAIN=nod.example.com   Public HTTPS via bundled Caddy (DNS must point here).
#   NOD_DOMAIN=203.0.113.10      Public HTTPS on the VM's own IPv4 address, using a
#                                Let's Encrypt IP certificate (no domain needed).
#   (unset)                      Private: reach it through an SSH tunnel.
#   NOD_TOKEN=<64 hex chars>     Use this access token instead of a generated one.
#   NOD_REF=<commit>             Nod source revision. Default: commit checked 2026-12-04.
#   NOD_DIR=/opt/nod             Install location.
set -eu

NOD_REF=${NOD_REF:-c3771194929c3579e9d57acdf2145a773ab3fda0}
NOD_DIR=${NOD_DIR:-/opt/nod}
NOD_DOMAIN=${NOD_DOMAIN:-}
NOD_TOKEN=${NOD_TOKEN:-}
SELF=$NOD_DIR/deployment/self-host

[ "$(id -u)" -eq 0 ] || { echo 'Run as root (sudo sh bootstrap.sh).' >&2; exit 1; }

is_ipv4() { printf '%s' "$1" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; }

. /etc/os-release
[ "${ID:-}" = ubuntu ] || echo "Warning: tested on Ubuntu 24.04, found ${PRETTY_NAME:-unknown}." >&2
mem_gb=$(awk '/MemTotal/ {printf "%d", $2/1024/1024}' /proc/meminfo)
[ "$mem_gb" -ge 7 ] || echo "Warning: ${mem_gb} GB RAM. Nod recommends 8 GB." >&2

echo '==> Installing Docker Engine + Compose v2, Git, OpenSSL'
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -yq ca-certificates curl git openssl ufw
if ! command -v docker >/dev/null 2>&1; then
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable" \
    > /etc/apt/sources.list.d/docker.list
  apt-get update -q
  apt-get install -yq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
systemctl enable --now docker
docker compose version

echo '==> Host firewall (defense in depth; the provider firewall is the real boundary)'
ufw allow OpenSSH
if [ -n "$NOD_DOMAIN" ]; then ufw allow 80/tcp; ufw allow 443/tcp; ufw allow 443/udp; fi
ufw --force enable

echo "==> Fetching Nod source at $NOD_REF"
[ -d "$NOD_DIR/.git" ] || git clone https://github.com/n8n-io/nod.git "$NOD_DIR"
git -C "$NOD_DIR" fetch --quiet origin "$NOD_REF" 2>/dev/null || git -C "$NOD_DIR" fetch --quiet origin
git -C "$NOD_DIR" checkout --quiet "$NOD_REF" 2>/dev/null || git -C "$NOD_DIR" checkout --quiet FETCH_HEAD

echo '==> Generating private .env (token, Vault key, DB password)'
cd "$SELF"
unset NOD_AUTH_TOKEN NOD_VAULT_KEY NOD_POSTGRES_PASSWORD 2>/dev/null || true
sh setup.sh
if [ -n "$NOD_TOKEN" ]; then
  printf '%s' "$NOD_TOKEN" | grep -Eq '^[0-9a-f]{64}$' || { echo 'NOD_TOKEN must be 64 lowercase hex characters.' >&2; exit 1; }
  sed -i "s|^NOD_AUTH_TOKEN=.*|NOD_AUTH_TOKEN=$NOD_TOKEN|" .env
fi

PROFILE=''
if [ -n "$NOD_DOMAIN" ]; then
  if grep -q '^NOD_PUBLIC_URL=' .env; then
    sed -i "s|^NOD_PUBLIC_URL=.*|NOD_PUBLIC_URL=https://$NOD_DOMAIN|" .env
  else
    printf 'NOD_PUBLIC_URL=https://%s\n' "$NOD_DOMAIN" >> .env
  fi
  PROFILE='--profile https'
fi

if [ -n "$NOD_DOMAIN" ] && is_ipv4 "$NOD_DOMAIN"; then
  # Public CAs issue IP certificates only on Let's Encrypt's short-lived profile,
  # and browsers send no SNI to an IP, so Caddy must be told both explicitly.
  cat > Caddyfile <<EOF
{
	default_sni $NOD_DOMAIN
}

{\$NOD_PUBLIC_URL} {
	tls {
		issuer acme {
			profile shortlived
		}
	}
	reverse_proxy server:{\$PORT}
}
EOF
  echo "==> Waiting until this VM's public IP is $NOD_DOMAIN (static IP attach)"
  i=0
  until [ "$(curl -fsS -4 -m 5 https://checkip.amazonaws.com 2>/dev/null | tr -d '[:space:]')" = "$NOD_DOMAIN" ]; do
    i=$((i + 1)); [ "$i" -le 90 ] || { echo 'Public IP never matched; continuing.' >&2; break; }
    sleep 10
  done
fi

echo '==> Building and starting the stack (first build takes 15-30 minutes)'
# shellcheck disable=SC2086
docker compose --file compose.yaml --env-file .env $PROFILE up -d --build --wait
# shellcheck disable=SC2086
docker compose --file compose.yaml --env-file .env $PROFILE ps

echo
echo '==> Nod is running.'
echo "Access token:  sudo grep '^NOD_AUTH_TOKEN=' $SELF/.env | cut -d= -f2"
if [ -n "$NOD_DOMAIN" ]; then
  echo "Open:          https://$NOD_DOMAIN"
else
  echo "From your computer: ssh -L 4310:127.0.0.1:4310 <user>@<server-ip>"
  echo "Then open:          http://localhost:4310"
fi
echo "Back up $SELF/.env (holds the Vault key) somewhere off this VM."
