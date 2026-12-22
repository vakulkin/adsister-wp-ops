# Profile: Hostinger Cloud (LiteSpeed Enterprise)

Typical configuration for a Hostinger Cloud WordPress/WooCommerce storefront behind Cloudflare.

## Key Characteristics
- SSH port: `65002` (set `DEPLOY_SSH_PORT = 65002`)
- WP-CLI path: `/usr/local/bin/wp` (`proc_open()` may be disabled, so use `db_dump_mode: 'mysqldump_cnf'`)
- Deploy strategy: `two_phase_hardlink` (`~/deploy-cache/prod` and `public_html` share the same filesystem)
- Staging guard: `basic_auth` (`401` + `X-Robots-Tag`)
- Object cache: Redis/Memcached (`expect_ext_object_cache: true`)
- Site-specific excludes in `scripts/rsync-excludes.txt`:
  ```text
  hostinger-auto-updates.php
  hostinger-preview-domain.php
  ```

## Example `deploy-prod.yml` Caller Parameters
```yaml
with:
  confirm: ${{ inputs.confirm }}
  remote_path: '/home/u123456789/domains/example-store.com/public_html'
  site_url: 'https://example-store.com'
  wp_cli_cmd: '/usr/local/bin/wp'
  deploy_strategy: 'two_phase_hardlink'
  maintenance_mode: ${{ inputs.maintenance_mode || false }}
  db_dump_mode: 'mysqldump_cnf'
  db_cnf_path: '$HOME/.config/backup/wp.my.cnf'
  min_dump_bytes: 3145728
  smoke_routes: '/ /wp-json/'
  expect_cf_ray: true
  expect_ext_object_cache: true
  purge_litespeed: true
```
*(Placeholder IP example for SSH host secret: `203.0.113.10`.)*
