# adsister-wp-ops

Unified, anonymized, B-Strict CI/CD & operations platform for WordPress + WooCommerce storefronts deployed across heterogeneous hosting providers (Hostinger Cloud, cPanel/LiteSpeed, dhosting Alt-PHP).

Each client repository stays thin (only 5 caller workflows of ~20–45 lines, `scripts/ci-test.sh`, `scripts/rsync-excludes.txt`, `scripts/rsync-includes.txt`, and `scripts/git-hooks/pre-push`) and pins a versioned release tag (`@v1`) of this repository.

> **Public-safe repository:** Contains zero real client domains, IP addresses, usernames, server paths, database names, or credentials.

## Quickstart: Bootstrap a New Storefront

```bash
bash scripts/bootstrap-site.sh \
  --site-slug example-store \
  --prod-url https://example-store.com \
  --staging-url https://staging.example-store.com \
  --prod-path /home/deployuser/example-store.com/public_html \
  --staging-path /home/deployuser/staging.example-store.com/public_html \
  --profile hostinger \
  --with-env-guard \
  --output-dir /path/to/example-store-repo
```

Supported `--profile` values: `hostinger`, `cpanel`, `dhosting`.

## Repository Map

| Path | Purpose |
| :--- | :--- |
| `.github/workflows/{ci,deploy-staging,deploy-prod,rollback-prod,wp-core-update}.yml` | 5 reusable (`on: workflow_call`) workflows |
| `.github/workflows/self-ci.yml` | Platform self-validation (`run-all.sh` + `actionlint`) |
| `config/rsync-excludes-base.txt` | Canonical B-Strict exclusions (kept in sync with deploy workflows) |
| `mu-plugins/00-adsister-env-guard.php` | Universal non-production guard (strict production no-op) |
| `ops/health_watch.sh` + `ops/health_watch.env.example` | Parameterized server monitor (Telegram + Healthchecks.io) |
| `scripts/bootstrap-site.sh` | Generates caller workflows & helper scripts for a site |
| `templates/workflows/` | Reference thin caller wrappers pinned to `@v1` |
| `templates/scripts/` | `ci-test.sh`, `rsync-excludes.txt`, `rsync-includes.txt`, `git-hooks/pre-push` |
| `templates/examples/` | Anonymized Hostinger, cPanel, and dhosting profiles |
| `docs/` | `ARCHITECTURE.md`, `SECRETS-CONTRACT.md`, `ONBOARDING.md`, `MIGRATION-RUNBOOK.md`, `PLATFORM-EVOLUTION.md`, `MCP-READONLY-GUARD.md` |
| `tests/` | YAML, workflow contract, PHP env-guard, health_watch, and bootstrap tests |

## Versioning Policy

- Client repositories must pin **tags** (`@v1`, `@v1.1.0`), **never `@main`**.
- Breaking input/secret changes require a new major tag (`@v2`).
- Every tag is cut only after `bash tests/run-all.sh` and `self-ci.yml` pass.

## Local Verification

```bash
bash tests/run-all.sh
```

## License

MIT — see [LICENSE](LICENSE).
