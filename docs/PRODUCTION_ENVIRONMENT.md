# Production Environment Variables

Reference for all environment variables required by the AMCMS stack on Hostinger.

Secrets live **only** in `/opt/amconsultingllc/.env` (chmod 600, owned by deploy).
They are never committed to Git or stored in GitHub Secrets.

---

## Generating secrets

```bash
# Every secret below marked "random" should be generated with:
openssl rand -base64 48 | tr -d '\n/+=' ; echo
```

Run this once per secret. Paste the output into `.env`. Back up the file in a
password manager (1Password, Bitwarden) — losing `AUTH_SECRET` forces all staff
to re-enrol MFA.

---

## Required variables

### Domain and HTTPS

| Variable | Example value | Notes |
|---|---|---|
| `DOMAIN` | `amconsultingllc.net` | Used by Caddy; must match the DNS A record |
| `ACME_EMAIL` | `info@amconsultingllc.net` | Let's Encrypt expiry notices (not used in Hostinger setup — handled per-site in Caddyfile.amcms) |
| `PUBLIC_SITE_URL` | `https://amconsultingllc.net` | Canonical origin; baked into browser build; also used in emails and sitemap |

### Database

| Variable | Notes |
|---|---|
| `POSTGRES_SUPERUSER_PASSWORD` | Random 48+ chars. Used by the postgres container for the `postgres` superuser. Never used by the app directly. |
| `APP_DB_PASSWORD` | Random 48+ chars. Password for the `amcms` application role. Used in `DATABASE_URL`. |

### Security (all required, all random)

| Variable | Notes |
|---|---|
| `AUTH_SECRET` | Random 48+ chars. Signs document download links. Encrypts TOTP MFA secrets. **Rotating this requires all staff to re-enrol MFA.** Back it up. |
| `IP_HASH_SALT` | Random 48+ chars. One-way hash salt for IP addresses (abuse prevention without storing raw IPs). |
| `CRON_SECRET` | Random 48+ chars. Bearer token for the internal maintenance job (`POST /api/cron/maintenance`). |

### Image (managed by GitHub Actions)

| Variable | Notes |
|---|---|
| `APP_IMAGE` | Full GHCR image reference, e.g. `ghcr.io/hassenyare89-dot/amconsultingllc:app-abc1234`. GitHub Actions updates this on each deploy. Set to `placeholder` initially. |

---

## Optional variables

### Email (highly recommended for contact forms and staff invites)

| Variable | Example | Notes |
|---|---|---|
| `RESEND_API_KEY` | `re_...` | From resend.com dashboard. Without it, emails are logged as "skipped" but all data is still saved. |
| `LEAD_RECIPIENT_EMAIL` | `info@amconsultingllc.net` | Where contact form leads are delivered |
| `LEAD_FROM_EMAIL` | `"AM Consulting & Hauling" <notifications@amconsultingllc.net>` | Resend verified sender. Must match a verified domain in Resend. |

### Bot protection (Cloudflare Turnstile)

Both keys are needed to enable Turnstile. Without them, forms are unprotected by Turnstile (rate-limiting and honeypots still apply).

| Variable | Notes |
|---|---|
| `VITE_TURNSTILE_SITE_KEY` | Public key from Cloudflare Turnstile. Baked into the browser build. Also set as GitHub Secret `VITE_TURNSTILE_SITE_KEY` for the CI/CD build. |
| `TURNSTILE_SECRET_KEY` | Server-side verification key. Keep secret. VPS .env only. |

### Maps (address search)

| Variable | Notes |
|---|---|
| `VITE_GOOGLE_MAPS_API_KEY` | Google Maps Platform browser key (Places API + Geocoding). Visible in browser by design — restrict it in Google Cloud to your domain. Without it, OpenStreetMap/Nominatim is used. |

### CORS

| Variable | Notes |
|---|---|
| `ALLOWED_ORIGINS` | Comma-separated additional origins for POST endpoints (e.g. a staging domain). Usually empty in production. |

### Backups

| Variable | Default | Notes |
|---|---|---|
| `BACKUP_KEEP_DAYS` | `14` | Days of nightly backups kept on the VPS. Copy backups off-server. |

---

## Complete .env template

```bash
# Copy from .env.example:
cp /opt/amconsultingllc/.env.example /opt/amconsultingllc/.env
chmod 600 /opt/amconsultingllc/.env
```

Minimum required values for first deployment:

```bash
# Domain
DOMAIN=amconsultingllc.net
ACME_EMAIL=info@amconsultingllc.net
PUBLIC_SITE_URL=https://amconsultingllc.net
ALLOWED_ORIGINS=

# Database (generate with: openssl rand -base64 48 | tr -d '\n/+=' ; echo)
POSTGRES_SUPERUSER_PASSWORD=GENERATE_THIS
APP_DB_PASSWORD=GENERATE_THIS

# Security (generate each separately)
AUTH_SECRET=GENERATE_THIS
IP_HASH_SALT=GENERATE_THIS
CRON_SECRET=GENERATE_THIS

# Image (GitHub Actions sets this automatically after first build)
APP_IMAGE=placeholder

# Email (optional)
RESEND_API_KEY=
LEAD_RECIPIENT_EMAIL=info@amconsultingllc.net
LEAD_FROM_EMAIL="AM Consulting & Hauling" <notifications@amconsultingllc.net>

# Turnstile (optional)
VITE_TURNSTILE_SITE_KEY=
TURNSTILE_SECRET_KEY=

# Maps (optional)
VITE_GOOGLE_MAPS_API_KEY=

# Backups
BACKUP_KEEP_DAYS=14
```

---

## Third-party credentials that require external setup

| Credential | Service | Setup URL | Notes |
|---|---|---|---|
| `RESEND_API_KEY` | Resend | resend.com | Create account, verify domain, generate API key |
| `VITE_TURNSTILE_SITE_KEY` + `TURNSTILE_SECRET_KEY` | Cloudflare Turnstile | cloudflare.com | Free; create widget for `amconsultingllc.net` |
| `VITE_GOOGLE_MAPS_API_KEY` | Google Maps Platform | console.cloud.google.com | Enable Places API (New) + Geocoding API; restrict to your domain |

---

## Security notes

- Never print `.env` to terminal output or paste into chat/email.
- After editing `.env`, run `chmod 600 /opt/amconsultingllc/.env`.
- The deploy user owns this file and GitHub Actions never reads it (the VPS uses it directly).
- `AUTH_SECRET` encrypts stored MFA secrets — if it is compromised, rotate it
  immediately and require all staff to re-enrol TOTP.
