# Profile: cPanel + LiteSpeed Enterprise

Typical configuration for a cPanel/Smarthost LiteSpeed storefront with Cloudflare Zero Trust on Staging and a large database.

## Key Characteristics
- SSH port: `22`
- WP-CLI path: `wp` (expected on `$HOME/bin` or system `$PATH`)
- DB backup user: dedicated read-only MySQL user in `~/.config/backup/wp.my.cnf` (`chmod 600`)
- Large DB threshold: increase `min_dump_bytes` (e.g., `104857600` for ~100 MiB compressed dumps)
- Staging guard: `cf_zero_trust` (`302` to Cloudflare Access or `401`/`403`; optional service token secrets)
- Deploy strategy: `two_phase_hardlink` (confirm `cp -al` works on the same mount before switching from `direct_maintenance`)

## Example `deploy-prod.yml` Caller Parameters
```yaml
with:
  confirm: ${{ inputs.confirm }}
  remote_path: '/home/deployuser/public_html/example-store.com'
  site_url: 'https://example-store.com'
  wp_cli_cmd: 'wp'
  deploy_strategy: 'two_phase_hardlink'
  maintenance_mode: ${{ inputs.maintenance_mode || false }}
  db_dump_mode: 'mysqldump_cnf'
  db_cnf_path: '$HOME/.config/backup/wp.my.cnf'
  min_dump_bytes: 104857600
  smoke_routes: '/ /cart/'
  expect_cf_ray: true
  expect_ext_object_cache: false
  purge_litespeed: true
```
