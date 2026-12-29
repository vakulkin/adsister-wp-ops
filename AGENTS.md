# AGENTS.md — `adsister-wp-ops`

Shared, public-safe WordPress/WooCommerce B-Strict CI/CD & operations platform.

## Reference Docs
- **Project-Code:** `WPOPS`
- **Tracker-Deploy:** `standard`
- `docs/DECISIONS.md` — Architecture & Operations Decisions Clearbook (`ADR-001..ADR-005`).
- `docs/MIGRATION-RUNBOOK.md` — Zero-order-loss migration & Email/FluentSMTP playbook.
- `docs/PLAN.md` — Active multi-stage platform roadmap.

## Permanent Safety Boundaries
- **Public & anonymized:** Never commit real client domains, IPv4 addresses (use RFC 5737 TEST-NET only, e.g. `203.0.113.10`), SSH usernames, server paths, DB names, tokens, or brand names anywhere in code, docs, templates, or tests.
- **Cross-org compatibility:** Never use `secrets: inherit` in workflows or templates. Always declare and pass explicit `secrets:` mappings.
- **Bash 3.2 compatibility:** All shell scripts under `ops/`, `scripts/`, `templates/scripts/`, and `tests/` must run cleanly on macOS default Bash 3.2.57 (no `declare -A`, `mapfile`, `readarray`, `${var,,}`, `${var^^}`, `|&`).
- **Base excludes SSoT:** Keep `config/rsync-excludes-base.txt` synchronized with the embedded excludes in `.github/workflows/deploy-staging.yml` and `.github/workflows/deploy-prod.yml` (enforced by `tests/test-workflows.sh`).
- **Tag pinning:** Caller templates and `bootstrap-site.sh` default to `@v1` (never `@main`).

## Verification Gates
- **Gate-Fast:** `bash tests/test-workflows.sh && php tests/test-env-guard.php`
- **Gate-Full:** `bash tests/run-all.sh` (plus `sp-verify.py`; run `shellcheck` / `actionlint` when installed locally)

## Runbook Evolution (Proactive Proposals)
- **Trigger:** When live migration, hosting, Cloudflare/SSL, DB, or CI/CD work reveals a reusable best practice, default preference, or host gotcha not yet captured in `docs/MIGRATION-RUNBOOK.md`, append a 1-line proposal at the end of the reply asking whether to record it (with suggested status: `Required`, `Default`, `Conditional`, or `Optional`).
- **Signal filter:** Propose only practices reusable across `>=2` storefronts (skip one-off single-site quirks).
- **Approval & hygiene:** Never modify `docs/MIGRATION-RUNBOOK.md` silently; wait for user confirmation, write strictly anonymized examples (`example.com`, `203.0.113.10`), and run `bash tests/run-all.sh`.
