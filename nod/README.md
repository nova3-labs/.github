# Nod on a cloud VM

Deploy kit for a personal Nod server, following the official guide at
https://nod.n8n.io/docs/deploy/cloud-vm/ (docs read 2026-12-04, Nod source
commit `c3771194929c3579e9d57acdf2145a773ab3fda0`).

One Nod server belongs to one person. The access token gives full access to
the assistant and every connected account.

## Fastest path: AWS Lightsail from your phone

1. Open the AWS Console app (or console.aws.amazon.com), region N. Virginia, and open CloudShell.
2. Paste the one-line command from `aws-lightsail-deploy.sh`'s header (raw GitHub URL, pinned to a commit).

In about a minute it prints your Nod address (`https://<static IP>`) and access token.
The server installs Nod by itself in 15 to 30 minutes. Run the same line again to check status.
Cost: the Lightsail 2 vCPU / 8 GB plan (US$44/month on 2026-12-04, shown when the script runs).
HTTPS uses a Let's Encrypt IP certificate, so no domain is needed.

## Manual path

## 1. Create the VM

| Setting | Value |
| --- | --- |
| Provider | Hetzner Cloud (the docs' first pick for a persistent server). DigitalOcean, AWS and GCP also work. |
| Image | Ubuntu 24.04 |
| Size | At least 2 vCPU, 8 GB RAM, 50 GB disk. AMD64 or ARM64. |
| SSH | Add your public key. |
| Provider firewall | Inbound TCP 22 from your own IP only. Add TCP 80 and 443 only if you use a public domain. |
| AWS only | Set instance metadata to IMDSv2 required, hop limit 1. |

Check the provider's current price before you create the server. Hetzner bills
a server while it is powered off, until you delete it.

## 2. Install Nod

SSH in, then run:

```sh
# Private (default): reach it through an SSH tunnel, no public ports
sudo sh bootstrap.sh

# Public HTTPS: point the domain's DNS A record at the VM first
sudo NOD_DOMAIN=nod.example.com sh bootstrap.sh
```

You can also paste `bootstrap.sh` in as cloud-init user data when you create
the VM.

The script installs Docker Engine and Compose v2, enables the host firewall,
clones Nod at the tested commit, generates the private `.env` (access token,
Vault key, database password), builds the stack and starts it. Before it
exits it waits for every container to report healthy. The first build takes
several minutes.

## 3. Connect

Get the token from the VM:

```sh
sudo grep '^NOD_AUTH_TOKEN=' /opt/nod/deployment/self-host/.env | cut -d= -f2
```

- Private: on your own computer, run `ssh -L 4310:127.0.0.1:4310 <user>@<vm-ip>`,
  keep that session open, and open http://localhost:4310.
- Public: open `https://<your domain>`.

Enter the token and finish onboarding to connect a model. In the desktop app,
open the setup screen, choose **Connect to a server**, and enter the same
address and token. Telegram and WhatsApp are set up on the server's
**Channels** page.

## 4. Keep it safe

- Never expose Nod over plain HTTP on a public address.
- Never publish PostgreSQL, the browser, the workspace or the Docker API.
  Docker-published ports bypass `ufw`, so the provider firewall is the real
  boundary.
- If the token leaks, rotate it: https://nod.n8n.io/docs/deploy/server-operations/#rotate-access
- Back up the server and keep a copy off the VM. A restore needs the Vault key
  from `.env`:

  ```sh
  cd /opt/nod/deployment/self-host && sudo sh backup.sh /root/nod-backup-$(date +%F)
  ```

## Operating notes

- Containers restart on their own when Docker starts, so a reboot needs no
  action.
- Operate an HTTPS install with `--profile https` on every `docker compose`
  command.
- Updates: follow https://nod.n8n.io/docs/deploy/server-operations/ and take a
  backup before the first update.
- If Docker Hub answers `429 Too Many Requests` during the build (common on
  shared IPs), add `{"registry-mirrors":["https://mirror.gcr.io"]}` to
  `/etc/docker/daemon.json`, run `systemctl restart docker`, and rerun the
  script. The script can safely be run again: an existing `.env` and its keys
  are kept.
