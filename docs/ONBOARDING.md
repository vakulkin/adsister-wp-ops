# Site Onboarding & Migration Guide

Target time for a new storefront: **15–30 minutes**.

## A. Onboarding a New Storefront

1. **Generate caller files** (add `--dry-run` first to preview):
   ```bash
   bash scripts/bootstrap-site.sh \
     --site-slug my-store \
     --prod-url https://www.example.com \
     --staging-url https://staging.example.com \
     --prod-path /home/deployuser/example.com/public_html \
     --staging-path /home/deployuser/staging.example.com/public_html \
     --profile hostinger \
     --php-version 8.2 \
     --staging-auth-mode cf_zero_trust \
     --with-env-guard \
     --output-dir /path/to/my-store-repo
   ```
   *(If migrating a live storefront from another host, follow [MIGRATION-RUNBOOK.md](MIGRATION-RUNBOOK.md) first.)*
2. **Verify two server prerequisites** (read-only SSH check):
   - `mysqldump --version` works (otherwise set `db_dump_mode: 'wp_cli'`).
   - `$HOME/releases` and `public_html` live on the same filesystem so `cp -al` works (`df -P "$HOME" "$PROD_PATH"`); otherwise set `deploy_strategy: 'direct_maintenance'`.
3. **Prepare server configs**:
   - Create `~/.config/backup/staging.my.cnf` and `~/.config/backup/wp.my.cnf` (`chmod 600`).
   - Optionally install `ops/health_watch.sh` + `~/.config/backup/health_watch.env` (`chmod 600`) in cron (e.g. `*/5 * * * *`).
4. **Configure GitHub**:
   - Create GitHub Environments: `staging` and `production` (restrict `production` to branch `main`).
   - Add canonical Repository Secrets from [SECRETS-CONTRACT.md](SECRETS-CONTRACT.md).
5. **Adapt site repo to the skeleton** (without modifying `adsister-wp-ops` — see [PLATFORM-EVOLUTION.md](PLATFORM-EVOLUTION.md)):
   - Wire existing test commands into `scripts/ci-test.sh`.
   - Add host/site-only exclusions to `scripts/rsync-excludes.txt`.
   - Add site-only plugin runtime assets (`.sql`, public `.pem`, etc.) to `scripts/rsync-includes.txt` and pair them with `extra_allowed_regex` in `.github/workflows/{ci,deploy-staging,deploy-prod}.yml`.
   - If using `00-adsister-env-guard.php`, define `ADSISTER_ENV_PROD_DOMAINS` and `ADSISTER_ENV_BLOCKED_HOSTS` in `wp-config.php` on Staging/Local (and keep `WP_ENVIRONMENT_TYPE` set to `'staging'` / `'local'`).
   - Install local hook: `git config core.hooksPath scripts/git-hooks`.
   - Create or update the site repo's `AGENTS.md` declaring its required local MCP plugins (e.g. `MCP: <site-slug>-hostinger, <site-slug>-local-db`) and `Gate-Fast:` / `Gate-Full:` commands so local Pre-Flight checks verify plugin toggles automatically.
6. **Validate end-to-end**:
   - Push to `staging` -> verify `ci` + `deploy-staging` pass.
   - Open PR `staging -> main` -> merge.
   - Run `Actions -> Deploy Production` with `confirm: DEPLOY-PROD` -> verify HTTP smoke checks.

## B. Recommended Migration Order for Existing Storefronts

Do **not** migrate live production sites simultaneously. After tagging `v1.0.0` of `adsister-wp-ops`:
1. Pilot on the **newest site first** (zero blast radius for existing revenue stores).
2. Migrate existing sites one by one on `staging` first, verifying a full `deploy-staging` + `deploy-prod` + `rollback-prod` cycle before moving to the next:
   - First: sites currently missing `gitleaks`, manual `DEPLOY-PROD` guard, and `rollback-prod`.
   - Second: sites currently missing `two_phase_hardlink` zero-downtime deploy and `rollback-prod`.
   - Last: sites already on `two_phase_hardlink` (consolidates duplicated lint/test steps and adds `gitleaks`).
