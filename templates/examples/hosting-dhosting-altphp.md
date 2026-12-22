# Profile: dhosting (Alt-PHP + LiteSpeed)

Typical configuration for a dhosting-style shared/managed server using Alt-PHP binaries and a `wp-cli.phar` wrapper.

## Key Characteristics
- SSH port: `22`
- WP-CLI command: `/opt/alt/php83/usr/bin/php -d memory_limit=512M /usr/local/bin/wp-cli.phar`
- DB backup mode: `mysqldump_cnf` if available, or `wp_cli` (`wp db export`) as fallback
- Deploy strategy: `direct_maintenance` initially until confirming `$HOME/deploy-cache` and `public_html` share a filesystem for `cp -al`
- Staging guard: `basic_auth` (`401` + `X-Robots-Tag`)
- Optional WP locale: pass `locale: 'pl_PL'` to `wp-core-update.yml` when keeping a localized core package

## Example `deploy-prod.yml` Caller Parameters
```yaml
with:
  confirm: ${{ inputs.confirm }}
  remote_path: '/home/deployuser/example-store.com/public_html'
  site_url: 'https://example-store.com'
  wp_cli_cmd: '/opt/alt/php83/usr/bin/php -d memory_limit=512M /usr/local/bin/wp-cli.phar'
  deploy_strategy: 'direct_maintenance'
  maintenance_mode: ${{ inputs.maintenance_mode || true }}
  db_dump_mode: 'wp_cli'
  min_dump_bytes: 1048576
  smoke_routes: '/ /cart/'
  expect_cf_ray: false
  expect_ext_object_cache: false
  purge_litespeed: true
```

Optional overrides: `run_db_updates: ${{ inputs.run_db_updates || false }}`, `test_script: 'scripts/ci-test.sh'`, and `db_cnf_path: '$HOME/.config/backup/wp.my.cnf'` when switching to `db_dump_mode: 'mysqldump_cnf'`.
