# Universal WooCommerce Migration & Onboarding Runbook

Reusable, zero-order-loss playbook for migrating a live WordPress/WooCommerce storefront from a legacy host to a target host (e.g., Hostinger Cloud, cPanel/LiteSpeed, dhosting) and connecting it to `adsister-wp-ops`.

> **Golden Rule:** Never switch DNS nameservers and hosting simultaneously. Move DNS to Cloudflare first with legacy origin records untouched, test the target host via `/etc/hosts`, cut over web traffic in seconds, and migrate email separately.

## Phase 1 — Read-Only Pre-Migration Audit

Run non-destructive checks against DNS and the legacy server before changing anything:

1. **DNS & Email records** (authoritative query against current nameservers):
   - Record all `A`, `AAAA`, `CNAME`, `MX`, `TXT` (`SPF`, `_dmarc`, verification records), and DKIM selectors (e.g., `default._domainkey`).
   - Identify whether the domain has active mailboxes on the legacy host.
   - Confirm canonical HTTP redirect behavior (`apex` vs. `www.` — preserve it exactly in `--prod-url`).
2. **Legacy server inventory (SSH read-only)**:
   - PHP version, WP-CLI availability, `mysqldump --version`, WordPress core version, DB size & table prefix.
   - Disk breakdown of `wp-content/{uploads,plugins,themes,languages}` vs. disposable caches/archives (`cache/`, `wflogs/`, old `*.zip` backups).
   - Active order volume (last 7 days) to size the cutover maintenance window.
   - Active SMTP configuration (`mailer`, `from`, `host`, `port`) and WooCommerce webhook count.
   - Active payment/shipping plugins whose API hosts must be blocked on staging via `ADSISTER_ENV_BLOCKED_HOSTS`.
3. **CI forbidden-path pre-scan**:
   ```bash
   find wp-content/plugins wp-content/themes wp-content/mu-plugins wp-content/languages -type f \
     | grep -E '(^|/)dummy-data/|\.(zip|tar|tar\.gz|tgz|sql|sql\.gz|my\.cnf|log|pem|key|p12|po~)$'
   ```
   Classify every hit before creating the site repository:
   - Disposable logs/demo files (`debug.log`, theme `dummy-data/`): exclude from Git.
   - Required plugin runtime assets (`.sql` schemas, public `.pem` certs): add to the site repo's `scripts/rsync-includes.txt` and `extra_allowed_regex` (see [PLATFORM-EVOLUTION.md](PLATFORM-EVOLUTION.md)).

## Phase 2 — Zero-Downtime Cloudflare DNS Transition

1. Add the domain to Cloudflare (Free plan) and import existing DNS records.
2. Reconcile **1-to-1** against the legacy authoritative zone — auto-scanners frequently miss `CNAME` DKIM records such as `default._domainkey`.
3. Set **all** records to **DNS only (grey cloud)** during the nameserver switch so existing SSL and email stay uninterrupted.
   - Disable `Bot Preference Sync` if an SEO plugin already manages `robots.txt`.
   - Never proxy `mail`, `ftp`, `ssh`, `autoconfig`, `autodiscover`, or `default._domainkey`.
4. Set **SSL/TLS → Custom SSL/TLS → Full (strict)**.
5. Update nameservers at the registrar.
6. After Cloudflare reports the zone **Active** and Universal SSL is issued, switch **only** `@` and `www` to **Proxied (orange cloud)**.

## Phase 3 — Target Host Provisioning

1. Create an **empty PHP site** for production (matching the audited PHP version initially) and a separate subdomain for staging (e.g., `staging.example.com`).
2. Enable Redis / Object Cache if supported on the plan.
3. Enable SSH access (e.g., port `65002` on Hostinger) and install your deployment ED25519 public key.
4. Create **isolated MySQL databases and users** for production and staging:
   - Create `~/.config/backup/wp.my.cnf` and `~/.config/backup/staging.my.cnf` (`chmod 700 ~/.config/backup`, `chmod 600 *.my.cnf`) per [SECRETS-CONTRACT.md](SECRETS-CONTRACT.md).
   - Staging DB credentials must have **zero access** to the production database.
5. Verify two pipeline prerequisites via SSH:
   - `mysqldump --version` works (otherwise set `db_dump_mode: 'wp_cli'`).
   - `$HOME` and `public_html` share the same filesystem so `cp -al` hardlink snapshots work (`df -P "$HOME" "$PROD_PATH"`).

## Phase 4 — Initial Transfer & Pre-Cutover Verification

1. Transfer `wp-content/{uploads,plugins,themes,languages}` and WordPress core directly via SSH `rsync`, excluding disposable caches, `wflogs/`, and old backup archives.
2. Dump the legacy DB (`--single-transaction --quick`), verify `-- Dump completed`, compress, transfer, and import into the target DB.
3. Update `wp-config.php` with target DB credentials (keep `WP_ENVIRONMENT_TYPE` set to `'production'` on prod and `'staging'` on staging).
4. Replace legacy host-specific caching/migration plugins and drop-ins with the target host stack (e.g., LiteSpeed Cache + Redis).
5. Point your local workstation `/etc/hosts` temporarily to the target origin IP (placeholder example: `203.0.113.10`) and verify:
   - Homepage, category, product, cart, checkout, and `/wp-json/` return HTTP `200` with zero fatal errors.
   - Canonical `apex -> www.` redirect (if applicable) behaves identically.
   - Remove the `/etc/hosts` override after testing.

## Phase 5 — Short Cutover Window (Zero Split Orders)

1. Activate maintenance mode on the **legacy** host.
2. Sync the final `wp-content/uploads/` delta via `rsync`.
3. Take a fresh final DB dump on the legacy host, transfer, and import into the **target** host DB.
4. Flush object/page caches on the target host.
5. In Cloudflare DNS, change the origin IPv4 on `@` and `www` to the target host IP (keeps Proxied orange cloud — propagation takes ~10–30 seconds).
6. Smoke-check live HTTPS, `cf-ray`, checkout flow, payment/shipping callbacks, and error logs.
7. Deactivate maintenance mode on the target host; keep the legacy host parked (read-only/maintenance) until email migration completes.

## Phase 6 — Decoupled Email Migration & Pipeline Onboarding

1. **Email migration** (only after web traffic is stable on the target host):
   - Create matching mailboxes on the new email provider.
   - Import historical mail via IMAP sync.
   - Update `WP Mail SMTP` credentials and send a test email.
   - Update `MX`, `SPF`, `DKIM`, and `DMARC` records in Cloudflare and remove stale legacy-host records (`ftp`, `ssh`, `mail`, `autoconfig`, `autodiscover`).
2. **Pipeline onboarding**:
   - Follow [ONBOARDING.md](ONBOARDING.md) to bootstrap a private B-Strict repository pinned to `@v1` of `adsister-wp-ops`.
   - Clone production DB/uploads into staging, configure `ADSISTER_ENV_PROD_DOMAINS` and `ADSISTER_ENV_BLOCKED_HOSTS` in staging `wp-config.php`, and sanitize/disable live payment/shipping API keys on staging.
   - Protect staging with Cloudflare Zero Trust (`cf_zero_trust`) or HTTP Basic Auth (`basic_auth`).
   - Verify a complete `ci → deploy-staging → deploy-prod → rollback-prod` cycle.
   - Optionally install [health_watch.sh](../ops/health_watch.sh) in cron (`*/5 * * * *`) with Telegram and Healthchecks.io alerting.
