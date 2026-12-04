#!/bin/sh
# Paste this whole file into Lightsail > Create instance > Add launch script.
export NOD_DOMAIN=auto
# Nod server bootstrap for a fresh Ubuntu 24.04 VM (AMD64 or ARM64).
# Follows https://nod.n8n.io/docs/deploy/cloud-vm/ (build-from-source path).
#
# Run as root on the VM:
#   curl -fsSL <raw URL of this file> -o bootstrap.sh && sudo sh bootstrap.sh
# Or paste it as cloud-init user data when creating the VM.
#
# Options (environment variables):
#   NOD_DOMAIN=nod.example.com   Public HTTPS with bundled Caddy. DNS A record must
#                                already point at this VM; ports 80/443 open.
#                                Leave unset for private SSH-tunnel access (default).
#   NOD_REF=<commit|branch>      Nod source revision. Default: commit tested 2026-12-04.
#   NOD_DIR=/opt/nod             Install location.
set -eu

NOD_REF=${NOD_REF:-c3771194929c3579e9d57acdf2145a773ab3fda0}
NOD_DIR=${NOD_DIR:-/opt/nod}
NOD_DOMAIN=${NOD_DOMAIN:-}
SELF=$NOD_DIR/deployment/self-host

[ "$(id -u)" -eq 0 ] || { echo 'Run as root (sudo sh bootstrap.sh).' >&2; exit 1; }

# NOD_DOMAIN=auto: give the VM a free HTTPS hostname from its public IP
# (e.g. 3-90-1-2.sslip.io), so no DNS setup is needed.
if [ "$NOD_DOMAIN" = auto ]; then
  t=$(curl -fsS -m 3 -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' 2>/dev/null || true)
  pub=$(curl -fsS -m 3 -H "X-aws-ec2-metadata-token: $t" http://169.254.169.254/latest/meta-data/public-ipv4 2>/dev/null || true)
  [ -n "$pub" ] || pub=$(curl -fsS -4 -m 5 https://ifconfig.me)
  NOD_DOMAIN="$(printf '%s' "$pub" | tr . -).sslip.io"
  echo "==> Public address will be https://$NOD_DOMAIN"
fi
. /etc/os-release
[ "${ID:-}" = ubuntu ] || echo "Warning: tested on Ubuntu 24.04, found ${PRETTY_NAME:-unknown}." >&2

mem_gb=$(awk '/MemTotal/ {printf "%d", $2/1024/1024}' /proc/meminfo)
[ "$mem_gb" -ge 7 ] || echo "Warning: ${mem_gb} GB RAM. Nod recommends 8 GB; source builds may fail below that." >&2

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

echo '==> Host firewall (defense in depth; also set the provider firewall)'
ufw allow OpenSSH
if [ -n "$NOD_DOMAIN" ]; then ufw allow 80/tcp; ufw allow 443/tcp; ufw allow 443/udp; fi
ufw --force enable

echo "==> Fetching Nod source at $NOD_REF"
if [ ! -d "$NOD_DIR/.git" ]; then
  git clone https://github.com/n8n-io/nod.git "$NOD_DIR"
fi
git -C "$NOD_DIR" fetch --quiet origin "$NOD_REF" 2>/dev/null || git -C "$NOD_DIR" fetch --quiet origin
git -C "$NOD_DIR" checkout --quiet "$NOD_REF" 2>/dev/null || git -C "$NOD_DIR" checkout --quiet FETCH_HEAD

echo '==> Generating private .env (token, Vault key, DB password)'
cd "$SELF"
unset NOD_AUTH_TOKEN NOD_VAULT_KEY NOD_POSTGRES_PASSWORD 2>/dev/null || true
sh setup.sh

PROFILE=''
if [ -n "$NOD_DOMAIN" ]; then
  if grep -q '^NOD_PUBLIC_URL=' .env; then
    sed -i "s|^NOD_PUBLIC_URL=.*|NOD_PUBLIC_URL=https://$NOD_DOMAIN|" .env
  else
    printf 'NOD_PUBLIC_URL=https://%s\n' "$NOD_DOMAIN" >> .env
  fi
  PROFILE='--profile https'
fi

echo '==> Building and starting the stack (first build takes several minutes)'
# shellcheck disable=SC2086
docker compose --file compose.yaml --env-file .env $PROFILE up -d --build --wait
docker compose --file compose.yaml --env-file .env $PROFILE ps

ip=$(curl -fsS -4 -m 5 https://ifconfig.me 2>/dev/null || hostname -I | awk '{print $1}')
echo
echo '==> Nod is running.'
echo "Access token:  sudo grep '^NOD_AUTH_TOKEN=' $SELF/.env | cut -d= -f2"
if [ -n "$NOD_DOMAIN" ]; then
  echo "Open:          https://$NOD_DOMAIN"
else
  echo "From your computer: ssh -L 4310:127.0.0.1:4310 <user>@$ip"
  echo "Then open:          http://localhost:4310"
fi
echo "Back up $SELF/.env (holds the Vault key) somewhere off this VM."
