# Secrets & Cross-Organization Contract

Every storefront managed by `adsister-wp-ops` uses the **exact same secret names**.

## Canonical Secret Names

| Secret Name | Required | Format / Purpose |
| :--- | :---: | :--- |
| `DEPLOY_SSH_KEY` | Yes | Dedicated ED25519 private key for CI/CD deploys |
| `DEPLOY_SSH_HOST` | Yes | Hostname or IP address of the target server |
| `DEPLOY_SSH_PORT` | No | SSH port (defaults to `22`; e.g., `65002` on Hostinger) |
| `DEPLOY_SSH_USER` | Yes | SSH login user |
| `DEPLOY_SSH_KNOWN_HOSTS` | Yes | Output of `ssh-keyscan -p <port> -H <host>` |
| `STAGING_BASIC_AUTH` | No | `username:password` for authenticated staging smoke checks (`basic_auth` mode) |
| `CF_ACCESS_CLIENT_ID` | No | Cloudflare Zero Trust Service Token ID (`cf_zero_trust` mode) |
| `CF_ACCESS_CLIENT_SECRET` | No | Cloudflare Zero Trust Service Token Secret (`cf_zero_trust` mode) |

## Cross-Organization Reusable Workflow Constraint

GitHub Actions **does not allow `secrets: inherit`** when a caller workflow in one organization invokes a reusable workflow in another organization (even when the platform repository is public).

Because client storefronts typically live in separate GitHub organizations:
1. All 5 reusable workflows declare explicit `on.workflow_call.secrets`.
2. All caller wrappers pass explicit `secrets:` mappings (`DEPLOY_SSH_KEY: ${{ secrets.DEPLOY_SSH_KEY }}`, etc.).
3. **Store secrets as Repository Secrets** in each client repository so the caller job can evaluate `${{ secrets.* }}` and pass them across the `workflow_call` boundary.
4. Continue using **GitHub Environments** (`staging`, `production`) for approval gates, deployment URLs, and allowed-branch policies.

## Server-Side MySQL Option Files (`.my.cnf`)

When using `db_dump_mode: 'mysqldump_cnf'` (recommended default across all hosts):

```ini
# ~/.config/backup/wp.my.cnf (and staging.my.cnf) — chmod 600
[client]
user=backup_ro_user
password=STRONG_RANDOM_PASSWORD
host=localhost
```

- Enforce `chmod 700 ~/.config/backup` and `chmod 600 ~/.config/backup/*.my.cnf`.
- On cPanel/Smarthost/Hostinger, prefer a dedicated **read-only** MySQL user (`SELECT`, `SHOW VIEW`, `LOCK TABLES` or `--single-transaction` without locks, `EVENT`, `TRIGGER`, plus `SHOW ROUTINE` on MySQL 8 or `SELECT` on `mysql.proc` on MariaDB/MySQL 5.7 because backups run with `--routines --triggers`) for Production dumps.
- Staging backups must use a separate user/file that has **no access** to the Production database.
