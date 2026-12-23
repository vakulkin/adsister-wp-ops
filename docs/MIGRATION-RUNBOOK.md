# Universal WooCommerce Migration & Onboarding Runbook

Reusable, zero-order-loss playbook for migrating a live WordPress/WooCommerce storefront from a legacy host to a target host (e.g., Hostinger Cloud, cPanel/LiteSpeed, dhosting) and connecting it to `adsister-wp-ops`.

> **Golden Rule:** Never switch DNS nameservers and hosting simultaneously. Move DNS to Cloudflare first with legacy origin records untouched, test the target host via `/etc/hosts`, cut over web traffic in seconds, and migrate email separately.

## Universal Site Pipeline Checklist

Living standard matrix applied to every storefront. Individual stages may be explicitly marked skipped or extended per project, while the standard policies below apply by default unless overridden:

| Stage | Requirement | Standard Policy / Default | When to Skip or Adapt |
| :--- | :--- | :--- | :--- |
| 1. Pre-Migration Audit | Required | Authoritative DNS/MX/DKIM snapshot, canonical `apex` vs `www.` check, PHP/DB/disk inventory, CI forbidden-path pre-scan | Greenfield sites skip legacy server inventory. |
| 2. Cloudflare DNS Transition | Default | Move nameservers to Cloudflare in DNS-only mode first; switch `@`/`www` to Proxied (`Full (strict)`) once active | Skip only if the domain stays permanently off Cloudflare. |
| 3. Origin SSL Certificate | Required | **Cloudflare Origin CA first** (`example.com` + `*.example.com`, 15-year RSA 2048) imported on target host whenever Cloudflare is active or planned — unlocks `443` before cutover and covers `staging` | Fall back to host-issued Let's Encrypt only when traffic is not proxied through Cloudflare. |
| 4. Target Host Provisioning & DB Isolation | Required | Empty PHP PROD + Staging docroots, SSH ED25519, isolated PROD/Staging DB users, `~/.config/backup/{wp,staging}.my.cnf` (`chmod 600`) with verified `Access denied` isolation, `mysqldump` + same-FS hardlink check | Adapt DB dump/deploy strategy per host prerequisites (`wp_cli` / `direct_maintenance`). |
| 5. Initial Transfer & Legacy Cleanup | Required | Files `rsync` + validated DB dump/import (normalize MySQL 8 `utf8mb4_0900_*` collations & `DEFINER` for MariaDB), `wp-config.php` (`chmod 600`), clean legacy `.htaccess`/`.user.ini`/`wordfence-waf.php` paths & headers (e.g., `# SGO Unset Vary`), deactivate legacy host plugins | Skip legacy cleanup on greenfield installs. |
| 6. Target Cache Stack & Pre-Cutover Smoke | Default | Configure target cache stack (e.g., LiteSpeed Cache + Redis + `WP_CACHE_KEY_SALT`), verify `443 -> 200 OK` via `curl --resolve`, full storefront smoke test via `/etc/hosts` | Adjust cache stack to host capabilities. |
| 7. Zero-Split-Order Cutover | Required (migrations) | Legacy maintenance mode -> final `uploads/` delta + final DB dump/import -> flush caches -> Cloudflare A-record flip -> live smoke check -> disable maintenance | Skip for greenfield launches. |
| 8. Email Migration (Decoupled) | Conditional | Create target mailboxes, IMAP sync, update `WP Mail SMTP`, switch `MX`/`SPF`/`DKIM`/`DMARC` after web traffic stabilizes | Skip if email is already hosted externally (e.g., Google Workspace / M365). |
| 9. LocalWP + Staging + `adsister-wp-ops` (`@v1`) | Required | Bootstrap private B-Strict repo pinned to `@v1`, set up LocalWP, clone PROD -> Staging with `00-adsister-env-guard.php` (`ADSISTER_ENV_PROD_DOMAINS`, `ADSISTER_ENV_BLOCKED_HOSTS`), sanitize live API keys, protect staging (`cf_zero_trust` / `basic_auth`), verify `ci -> deploy-staging -> deploy-prod -> rollback-prod` | Add site-specific excludes/includes in the site repo passport only. |
| 10. Monitoring & Uptime Alerts | Optional (recommended) | Install `ops/health_watch.sh` in cron (`*/5 * * * *`) with Telegram + Healthchecks.io | Skip only if external monitoring already covers HTTP + DB + cron health. |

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
   - Verify that owner/team mail clients (Apple Mail, iPhone, Outlook, Gmail POP3 fetcher) use `mail.example.com` (kept DNS-only) or the provider's mail hostname rather than bare `example.com` — proxying `@` blocks IMAP/POP3/SMTP on the apex even though Webmail and server SMTP continue working.

## Phase 3 — Target Host Provisioning

1. Create an **empty PHP site** for production (matching the audited PHP version initially) and a separate subdomain for staging (e.g., `staging.example.com`).
2. Enable Redis / Object Cache if supported on the plan (on Hostinger after creating an empty PHP site, the Object Cache toggle unlocks under **WordPress → Overview → Detect** once `wp-config.php` is in place in Phase 4).
3. Enable SSH access (e.g., port `65002` on Hostinger) and install your deployment ED25519 public key.
4. Create **isolated MySQL databases and users** for production and staging:
   - Create `~/.config/backup/wp.my.cnf` and `~/.config/backup/staging.my.cnf` (`chmod 700 ~/.config/backup`, `chmod 600 *.my.cnf`) per [SECRETS-CONTRACT.md](SECRETS-CONTRACT.md).
   - Staging DB credentials must have **zero access** to the production database. Verify isolation via a read-only connection test confirming `staging.my.cnf` receives `Access denied` when connecting to the production database.
5. Verify two pipeline prerequisites via SSH:
   - `mysqldump --version` works (otherwise set `db_dump_mode: 'wp_cli'`).
   - `$HOME` and `public_html` share the same filesystem so `cp -al` hardlink snapshots work (`df -P "$HOME" "$PROD_PATH"`).
6. **Origin SSL certificate:**
   - Whenever Cloudflare is active or planned, issue a **Cloudflare Origin CA Certificate** (`example.com` + `*.example.com`, 15-year RSA 2048) and import it on the target host (e.g., Hostinger hPanel → Security → SSL → Import SSL) **before** pre-cutover testing so port `443` serves HTTPS immediately and cutover has zero SSL gap.
   - Use host-issued Let's Encrypt only when traffic is not proxied through Cloudflare.
   - Cloudflare displays each Origin CA private key only once, and allows multiple active Origin CA certificates per zone — if a separate subdomain (e.g., `staging.example.com`) needs an Origin CA import later, simply create an additional Origin CA certificate without revoking the production one.

## Phase 4 — Initial Transfer & Pre-Cutover Verification

1. Transfer `wp-content/{uploads,plugins,themes,languages}` and WordPress core directly via SSH `rsync`, excluding disposable caches, `wflogs/`, and old backup archives.
2. Dump the legacy DB (`--single-transaction --quick`), verify `-- Dump completed`, compress, transfer, and import into the target DB.
   - If `wp db export` fails (e.g., `unknown variable 'tablespaces='` or disabled `proc_open()`), fall back to `mysqldump --defaults-extra-file=<tmp.cnf> --single-transaction --quick --no-tablespaces --set-gtid-purged=OFF`.
   - When importing from MySQL 8 into MariaDB, normalize `utf8mb4_0900_bin` -> `utf8mb4_bin`, `utf8mb4_0900_*` -> `utf8mb4_unicode_520_ci`, and `DEFINER` -> `CURRENT_USER`.
3. Update `wp-config.php` with target DB credentials (keep `WP_ENVIRONMENT_TYPE` set to `'production'` on prod and `'staging'` on staging).
4. Inspect `.htaccess`, `.user.ini`, `php.ini`, and `wordfence-waf.php` for stale legacy host paths (`auto_prepend_file`, custom PHP handlers) and legacy cache headers (such as SiteGround Optimizer's `Header unset Vary`), removing them after backing up outside `public_html` (e.g., `~/migration/`). Replace legacy host-specific caching/migration plugins and drop-ins with the target host stack (e.g., LiteSpeed Cache + Redis). Note that for Hostinger/LiteSpeed Object Cache drop-ins (`wp-content/object-cache.php`), `wp cache type` normally reports `Unknown` — verify the drop-in file exists, and verify LiteSpeed page cache (`x-litespeed-cache: miss` -> `hit`) with two `GET` requests (`curl -skS -D - -o /dev/null --resolve ...`) rather than `HEAD` (`-I`).
5. First verify `curl -skSI --resolve www.example.com:443:203.0.113.10 https://www.example.com/` returns `200 OK` (with the expected target `Server:` header). Then point your local workstation `/etc/hosts` temporarily to the target origin IP (placeholder example: `203.0.113.10`) and verify:
   - Homepage, category, product, cart, checkout, and `/wp-json/` return HTTP `200` with zero fatal errors.
   - Canonical `apex -> www.` redirect (if applicable) behaves identically.
   - Remove the `/etc/hosts` override after testing.

## Phase 5 — Short Cutover Window (Zero Split Orders)

1. Activate maintenance mode on the **legacy** host.
2. Sync the final `wp-content/uploads/` delta via `rsync`.
3. Take a fresh final DB dump on the legacy host, transfer, and import into the **target** host DB.
4. Immediately after the raw `mysql` DB import, run `wp cache flush --skip-plugins --skip-themes` **before** any `wp plugin activate/deactivate` commands (otherwise persistent Object Cache serves stale `alloptions` and silently turns plugin changes into no-ops). Then deactivate legacy host plugins, re-activate target cache plugins (e.g., `litespeed-cache`), and purge page cache (e.g., `wp litespeed-purge all`). Verify persistent Object Cache is active (`wp eval 'var_dump(wp_using_ext_object_cache());'` returns `true` and `wp-content/object-cache.php` exists); on Hostinger, if hPanel still displays Object Cache as ON after cutover while `wp_using_ext_object_cache()` returns `false`, toggle **Object Cache** `OFF -> ON` in hPanel to restore `wp-content/object-cache.php` before the first `deploy-prod`.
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
   - When setting up LocalWP (recommended: matching PHP version, `nginx`, and `MySQL 8.0.x` rather than `8.4`) from a MariaDB 11/12 staging dump, strip MariaDB's first-line sandbox directive (`awk 'NR==1 && /enable the sandbox mode/{next} {print}'`) and normalize UCA 14.0 collations (`utf8mb4_uca1400_*` -> `utf8mb4_unicode_520_ci`, `utf8mb3_uca1400_*` -> `utf8mb3_unicode_ci`) via `LC_ALL=C sed -E` before importing into MySQL 8.0.
   - Clone production DB/uploads into staging, configure `ADSISTER_ENV_PROD_DOMAINS` and `ADSISTER_ENV_BLOCKED_HOSTS` in staging `wp-config.php`, and sanitize/disable live payment/shipping API keys on staging.
   - Protect staging with Cloudflare Zero Trust (`cf_zero_trust`) or HTTP Basic Auth (`basic_auth`). On Hostinger with `basic_auth`, store `.htpasswd` in the staging domain parent directory (`~/domains/staging.example.com/.htpasswd`, outside `public_html`, `chmod 644`) rather than `~/.config/backup/` (`chmod 700`), because LiteSpeed reads `AuthUserFile` under group `apache`; include `Header always set X-Robots-Tag "noindex, nofollow, noarchive"` so even `401` responses carry `noindex`.
   - Verify a complete `ci → deploy-staging → deploy-prod → rollback-prod` cycle.
   - Optionally install [health_watch.sh](../ops/health_watch.sh) in cron (`*/5 * * * *`) with Telegram and Healthchecks.io alerting.
