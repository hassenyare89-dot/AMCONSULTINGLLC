# GitHub Actions Setup

Configure GitHub Actions CI/CD for the Hostinger VPS deployment.

---

## 1. Authenticate the GitHub CLI

```powershell
# Windows PowerShell / terminal
gh auth login
# Choose: GitHub.com → HTTPS → Authenticate with a web browser
```

Verify: `gh auth status`

---

## 2. Create a dedicated deploy SSH key (never use your personal root key)

Generate a new ED25519 key pair **specifically for GitHub Actions**:

```bash
# Run on your local machine (Git Bash / WSL / macOS)
ssh-keygen -t ed25519 -C "github-actions-amconsultingllc" \
  -f ~/.ssh/amcms_deploy_key -N ""
```

This creates:
- `~/.ssh/amcms_deploy_key` — private key (goes into GitHub Secrets)
- `~/.ssh/amcms_deploy_key.pub` — public key (goes onto the VPS)

---

## 3. Add the public key to the VPS deploy user

```bash
ssh -i ~/.ssh/hostinger_vps root@2.25.102.244 \
  "cat >> /home/deploy/.ssh/authorized_keys" \
  < ~/.ssh/amcms_deploy_key.pub
```

Verify it was added:
```bash
ssh -i ~/.ssh/hostinger_vps root@2.25.102.244 \
  "cat /home/deploy/.ssh/authorized_keys"
```

Test connectivity (should succeed without a password):
```bash
ssh -i ~/.ssh/amcms_deploy_key -o BatchMode=yes deploy@2.25.102.244 echo "deploy SSH OK"
```

---

## 4. Create a classic GitHub PAT for GHCR image pull

The VPS needs to pull the Docker image from GitHub Container Registry.
**Use a classic PAT** — fine-grained tokens do not reliably support `read:packages`
for GHCR image pulls from external hosts (the `packages:read` permission on
fine-grained tokens is scoped differently and will fail `docker pull`).

1. Go to **GitHub → Settings → Developer settings → Personal access tokens → Tokens (classic)**
2. Click **Generate new token (classic)**
   - **Note**: `amconsultingllc-ghcr-pull`
   - **Expiration**: 90 days or 1 year (set a calendar reminder to rotate before expiry)
   - **Scopes**: tick **`read:packages`** only — nothing else is needed
3. Click **Generate token** and copy it immediately — you will not see it again

> **Why classic?** Fine-grained tokens can only grant package access at the
> organisation level, not for a specific package on a personal account. Classic
> PATs with `read:packages` are the documented and reliable method for
> authenticating external `docker pull` calls against ghcr.io.

---

## 5. Add GitHub Secrets

Go to **GitHub → hassenyare89-dot/AMCONSULTINGLLC → Settings → Secrets and variables → Actions**.

Add the following repository secrets. Never paste secret values into chat or commits.

### Infrastructure secrets

| Secret name | Value | How to get it |
|---|---|---|
| `HOSTINGER_VPS_IP` | `2.25.102.244` | Known |
| `HOSTINGER_HOST_KEY` | See below | From VPS |
| `HOSTINGER_DEPLOY_KEY` | Contents of `~/.ssh/amcms_deploy_key` | Generated in step 2 |
| `GHCR_PULL_TOKEN` | Classic PAT with `read:packages` from step 4 | Generated in step 4 |

**Getting `HOSTINGER_HOST_KEY`:**

```bash
ssh -i ~/.ssh/hostinger_vps root@2.25.102.244 \
  "echo '2.25.102.244' \$(cat /etc/ssh/ssh_host_ed25519_key.pub)"
```

The output will look like:
```
2.25.102.244 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGSTp2/A7bo9BksPBUILkqt74PMi0i0XQba8Qw+qyFLx root@srv1897056
```

Copy the entire line (starting with `2.25.102.244`) as the secret value.

### Production environment secrets

These are passed to the Docker build (VITE_ prefix, baked into the browser bundle)
and to the VPS .env file. See `docs/PRODUCTION_ENVIRONMENT.md` for full descriptions.

| Secret name | Required | Notes |
|---|---|---|
| `VITE_TURNSTILE_SITE_KEY` | Optional | Cloudflare Turnstile site key (public, browser-safe) |
| `VITE_GOOGLE_MAPS_API_KEY` | Optional | Google Maps browser key (public, restrict to your domain) |

The remaining production secrets (database passwords, AUTH_SECRET, etc.) are set
directly in `/opt/amconsultingllc/.env` on the VPS. They are never stored in GitHub.

---

## 6. Create the production GitHub Environment

1. Go to **GitHub → Settings → Environments → New environment**
2. Name: `production-hostinger`
3. Under **Deployment protection rules**:
   - Enable **Required reviewers**
   - Add yourself (`hassenyare89` or your GitHub username)
   - This requires manual approval for every deployment initially

After the first deployment is verified and stable, you can remove the reviewer
requirement for automatic future deploys. Leave it in place if you prefer to review
every deployment.

---

## 7. Make the GHCR package public (optional, simplifies pull auth)

If the repository is public or you prefer not to manage GHCR credentials:

1. Go to **GitHub → Packages → amconsultingllc**
2. **Package settings → Change visibility → Public**

If public, remove the GHCR_PULL_TOKEN from the deploy script (edit `deploy/deploy-vps.sh`
to skip the `docker login` step) and from GitHub Secrets.

---

## 8. Verify the CI workflow

Before the first deploy, make sure CI passes:

```bash
# From your local project
gh run list --workflow=ci.yml --limit=5
gh run view $(gh run list --workflow=ci.yml --limit=1 --json databaseId -q '.[0].databaseId')
```

---

## 9. Trigger the first deployment

```bash
# Option A: Merge the feature/hostinger-deployment branch to main
gh pr create --title "feat: Hostinger VPS deployment configuration" \
  --body "Adds docker-compose.hostinger.yml, GitHub Actions deploy workflow, and documentation."

# Option B: Push directly to main (if no PR protection)
git checkout main && git merge feature/hostinger-deployment && git push
```

Go to **GitHub → Actions → Deploy — Hostinger VPS** and approve the deployment.

---

## Rotating secrets

| Secret | Rotation procedure |
|---|---|
| `HOSTINGER_DEPLOY_KEY` | Generate new key pair → update VPS authorized_keys → update GitHub Secret → remove old key |
| `GHCR_PULL_TOKEN` | Generate new PAT → update GitHub Secret → revoke old PAT |
| VPS `AUTH_SECRET` | Rotates MFA enrolments — all staff must re-enrol TOTP. Update in `.env` and restart app. |
| VPS database passwords | Update `.env`, recreate DB user password, restart app and scheduler. |

---

## Troubleshooting

**"Host key verification failed"**
The VPS host key has changed. Verify you are connecting to the correct server
(check with Hostinger panel), then update `HOSTINGER_HOST_KEY`.

**"Permission denied (publickey)"**
Check that `HOSTINGER_DEPLOY_KEY` is the private key (starts with `-----BEGIN OPENSSH PRIVATE KEY-----`)
and that the matching public key is in `/home/deploy/.ssh/authorized_keys`.

**"image not found" or "denied"**
Check `GHCR_PULL_TOKEN` has `read:packages` permission and is not expired.

**Health check timeout**
Check container logs on the VPS:
```bash
docker compose -f /opt/amconsultingllc/docker-compose.hostinger.yml \
  --env-file /opt/amconsultingllc/.env -p amconsultingllc logs app
```
