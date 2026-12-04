#!/usr/bin/env bash
# One-shot Nod deploy on AWS Lightsail. Run in AWS CloudShell (already signed in):
#   curl -fsSL <raw URL of this file> | bash
# Finishes in about a minute. The server then installs Nod by itself (15-30 min).
# Running it again prints the address and token of the existing server.
set -euo pipefail

NAME=${NAME:-nod}
REGION=${REGION:-us-east-1}
AZ=${AZ:-${REGION}a}
BOOTSTRAP_URL=${BOOTSTRAP_URL:-https://raw.githubusercontent.com/nova3-labs/.github/597f879b454fb1bd61214bf316909578e68957d9/nod/bootstrap.sh}
export AWS_DEFAULT_REGION=$REGION AWS_PAGER=''
LS="aws lightsail"
PARAM=/nod/$NAME/auth-token

show() {
  ip=$($LS get-static-ip --static-ip-name "$NAME-ip" --query staticIp.ipAddress --output text)
  token=${1:-}
  [ -n "$token" ] || token=$(aws ssm get-parameter --name "$PARAM" --with-decryption --query Parameter.Value --output text 2>/dev/null || echo '(not stored; on the server: sudo grep NOD_AUTH_TOKEN /opt/nod/deployment/self-host/.env)')
  code=$(curl -s -o /dev/null -m 8 -w '%{http_code}' "https://$ip/" || true)
  case "$code" in 2*|3*|401) state='READY' ;; *) state='still installing (check again in a few minutes)' ;; esac
  printf '\n========================================\n'
  printf ' Nod address:  https://%s\n' "$ip"
  printf ' Access token: %s\n' "$token"
  printf ' Status:       %s\n' "$state"
  printf '========================================\n'
  printf 'Re-run the same command any time to see this again.\n'
}

if $LS get-instance --instance-name "$NAME" >/dev/null 2>&1; then
  echo "Server '$NAME' already exists in $REGION."
  show; exit 0
fi

echo "==> Picking Ubuntu 24.04 and the 2 vCPU / 8 GB plan"
BP=$($LS get-blueprints --query "blueprints[?platform=='LINUX_UNIX' && isActive && starts_with(blueprintId, 'ubuntu_24')].blueprintId | [0]" --output text)
read -r BUNDLE PRICE < <($LS get-bundles --query "sort_by(bundles[?isActive && cpuCount==\`2\` && ramSizeInGb>=\`7.5\` && ramSizeInGb<=\`8.5\` && contains(supportedPlatforms, 'LINUX_UNIX') && !contains(bundleId, 'ipv6') && !(publicIpv4AddressCount == \`0\`)], &price)[0].[bundleId, price]" --output text)
[ -n "$BP" ] && [ "$BP" != None ] || { echo 'No Ubuntu 24.04 image found.' >&2; exit 1; }
[ -n "$BUNDLE" ] && [ "$BUNDLE" != None ] || { echo 'No 2 vCPU / 8 GB plan found.' >&2; exit 1; }
echo "    image $BP, plan $BUNDLE (US\$$PRICE/month)"

echo "==> Reserving a fixed public IP"
$LS get-static-ip --static-ip-name "$NAME-ip" >/dev/null 2>&1 || $LS allocate-static-ip --static-ip-name "$NAME-ip" >/dev/null
IP=$($LS get-static-ip --static-ip-name "$NAME-ip" --query staticIp.ipAddress --output text)
echo "    $IP"

TOKEN=$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')
aws ssm put-parameter --name "$PARAM" --type SecureString --value "$TOKEN" --overwrite >/dev/null 2>&1 \
  || echo '    (could not save token to SSM Parameter Store; copy it from the box below)'

USERDATA="#!/bin/sh
curl -fsSL '$BOOTSTRAP_URL' -o /root/nod-bootstrap.sh
NOD_DOMAIN='$IP' NOD_TOKEN='$TOKEN' sh /root/nod-bootstrap.sh"

echo "==> Creating server '$NAME' in $AZ"
$LS create-instances --instance-names "$NAME" --availability-zone "$AZ" \
  --blueprint-id "$BP" --bundle-id "$BUNDLE" --user-data "$USERDATA" \
  --tags key=app,value=nod >/dev/null

echo "==> Waiting for it to start"
for _ in $(seq 1 60); do
  [ "$($LS get-instance-state --instance-name "$NAME" --query state.name --output text 2>/dev/null || true)" = running ] && break
  sleep 5
done

echo "==> Attaching the fixed IP and opening ports 22, 80, 443"
$LS attach-static-ip --static-ip-name "$NAME-ip" --instance-name "$NAME" >/dev/null
$LS put-instance-public-ports --instance-name "$NAME" --port-infos \
  fromPort=22,toPort=22,protocol=tcp fromPort=80,toPort=80,protocol=tcp \
  fromPort=443,toPort=443,protocol=tcp fromPort=443,toPort=443,protocol=udp >/dev/null

echo "==> Done. The server is now installing Nod by itself (15-30 minutes)."
show "$TOKEN"
