# Architecture

`adsister-wp-ops` standardizes WordPress + WooCommerce storefronts (B-Strict model: `wp-content/{plugins,themes,mu-plugins,languages}` in Git; core, `wp-config.php`, `.htaccess`, caches, and `uploads/` excluded) across different hosting providers using four decoupled layers.

## Layer 1 — Shared Reusable Workflows (this repo)
All 5 lifecycle workflows live in `.github/workflows/` and expose `on: workflow_call`:
1. `ci.yml` — gitlink guard, forbidden-path guard, plugin vendor `.gitignore` guard, `gitleaks`, parallel `php -l`, `bash -n`, and project hook `scripts/ci-test.sh`.
2. `deploy-staging.yml` — runs `ci.yml`, validates non-prod guards, pre-deploy DB dump, `rsync`, optional `post_deploy_hook`, conditional `core update-db`/`wc update`, env-guard runtime check, and HTTP guard smoke check (`basic_auth` or `cf_zero_trust`).
3. `deploy-prod.yml` — requires `workflow_dispatch`, allowed branch (`main`), and `confirm: DEPLOY-PROD`; runs `ci.yml`; supports `two_phase_hardlink` (zero-downtime WAN stage -> `cp -al` snapshot -> local `rsync`) or `direct_maintenance`; guaranteed `if: always()` maintenance deactivation; HTTP HTML + error-string smoke check.
4. `rollback-prod.yml` — restores a `cp -al` hardlink code snapshot in seconds with `ROLLBACK-PROD` confirmation and strict release-name validation.
5. `wp-core-update.yml` — unified `environment`/`version`/`locale`/`confirm: UPDATE-PROD` inputs across all storefronts.

## Layer 2 — Thin Site Passport (each client repo)
Each private client repository keeps only:
- `.github/workflows/{ci,deploy-staging,deploy-prod,rollback-prod,wp-core-update}.yml` (thin caller wrappers pinned to `@v1`).
- `scripts/ci-test.sh` (single entrypoint wrapping PHPUnit, standalone PHP scripts, or shell suites).
- `scripts/rsync-excludes.txt` (only patterns unique to that storefront).
- `scripts/rsync-includes.txt` (optional site-specific plugin runtime assets, paired with `extra_allowed_regex` in caller workflows).
- `scripts/git-hooks/pre-push` (blocks accidental pushes to `main`).
- Optional `post_deploy_hook` script (`.php` or `.sh`) for site-specific migrations.

See [PLATFORM-EVOLUTION.md](PLATFORM-EVOLUTION.md) for the skeleton vs. site-passport boundary, hardlink retention policy, and release rollout cadence.

## Layer 3 — Unified Runtime Guard & Server Monitoring
- `mu-plugins/00-adsister-env-guard.php`: strict production no-op; traps `wp_mail` + PHPMailer (JSONL), disables WC webhooks, blocks configured outbound HTTP hosts, enforces `noindex` / `blog_public=0`, adds Admin Bar badge, optionally rewrites production URLs in browser, and fixes WoodMart OTF missing local upload URLs.
- `ops/health_watch.sh`: cron-friendly monitor reading `~/.config/backup/health_watch.env` (site name, log paths, thresholds, Telegram + optional Healthchecks.io heartbeat with `/fail`).

## Layer 4 — MCP Server Conventions (Local Operator Workstation)
MCP servers run locally on the operator machine rather than inside GitHub Actions. Keep them separated by blast radius:

| Scope | Naming Convention | Default State | Examples |
| :--- | :--- | :--- | :--- |
| **Shared infrastructure** | `<service>` | Enabled | `cloudflare`, `gdrive`, `gsheets`, `github` (RO), `spec-pipeline` |
| **Per-client integration** | `<site-slug>-<service>` | `disabled: true` | `<site>-klaviyo` (RO), `<site>-baselinker` |
| **Local dev DB** | `<site-slug>-local-db` or single parameterized wrapper | `disabled: true` | Read-only LocalWP MySQL |

Rules:
- Never bundle multiple clients' API tokens into a single MCP plugin.
- Keep read-only defaults wherever the provider supports it.
- Toggle client-specific MCP plugins manually only while working on that storefront to avoid cross-client calls and tool-context bloat.
- Declare each storefront's required MCP plugins in its own `AGENTS.md` (e.g. `MCP: <site-slug>-hostinger, <site-slug>-local-db`) so local Pre-Flight checks verify toggles automatically.
- Enforce programmatic 3-tier MCP & CLI access control locally (`allow` / `force_ask` / `deny`) via a standalone global fail-closed `PreToolUse` hook (`~/.gemini/config/hooks.json`, locked with `chflags uchg`), managed outside this CI/CD repository.
