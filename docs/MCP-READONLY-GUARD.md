# Global MCP & CLI Guard (Programmatic 3-Tier Gate)

Operator reference for enforcing programmatic access control across all MCP servers and sensitive shell/file actions on a local macOS workstation using a fail-closed Antigravity `PreToolUse` hook.

## 1. Architecture & Protected Files

| File | Purpose |
| :--- | :--- |
| `~/.gemini/config/hooks.json` | Global `PreToolUse` hook (`matcher: "*"`) using absolute paths to `/usr/bin/python3` and `~/.gemini/config/scripts/mcp-readonly-guard.py` |
| `~/.gemini/config/scripts/mcp-readonly-guard.py` | Fail-closed Python guard enforcing 3 tiers (`allow`, `force_ask`, `deny`) with duplicate-key JSON rejection, 1 MB stdin cap, quote-aware SQL lexer, camelCase verb checks, and shell tokenization |
| `~/.gemini/config/plugins/*/mcp_config.json` | Plugin MCP server configurations (locked against edits with `chflags uchg`) |

## 2. Three-Tier Programmatic Policy

1. **`allow` (automatic, zero prompts):**
   - Built-in non-MCP read/UI/orchestration tools (`read_file`, `search_web`, `list_resources`, `read_resource`, etc.) and workspace file writes outside `~/.gemini/config/` and `~/.ssh/`.
   - Local sandboxed `run_command` calls that do not invoke guarded remote/external CLIs.
   - Verified read-only MCP calls:
     - **Cloudflare (`cloudflare`):** `dns_records`, `docs`, `search`, `whoami`, `workers_diagram`, `d1_studio` (single read-only SQL or allowlisted read-only `PRAGMA` only).
     - **BaseLinker (`baselinker`):** `run_api_call_readonly` with `method` matching `^get[A-Z][A-Za-z0-9_]*$`.
     - **Klaviyo (`klaviyo`):** `^klaviyo_get_[a-z0-9_]+$` with no mutating verb (also kept `READ_ONLY=true` in plugin config).
     - **GitHub (`github`):** `get_*`, `list_*`, `search_*`, `*_read` (with no mutating verb), plus exact read-only exception `run_secret_scanning` (also kept on the `/mcp/readonly` endpoint in plugin config).
     - **SQL DBs (`mysql` / `postgres` / `mariadb` / `sqlite` / `local-db`):** `mysql_query` / `query` / `read_query` / `execute_sql` / `run_sql` / `sql_query` with a single read-only SQL statement (evaluated before all other server rules).
     - **Any other / future MCP server (e.g., Hostinger):** narrow read-only allowlist (`get_*`, `list_*`, `read_*`, `search_*`, `find_*`, `describe_*`, `inspect_*`, `show_*`, `fetch_*`, `check_*`, `whoami`, `docs`, `status`, `ping`, and matching `*_get`/`*_list`/`*_read`/`*_readonly`/`*_status`/`*_info`/`*_search` suffixes) with no mutating verb.
2. **`force_ask` (mandatory human confirmation, ignores cached "Always Allow"):**
   - Every non-read-only, camelCase-mutating, or non-allowlisted MCP call across all current and future servers (Cloudflare `execute`, `submit_feedback`; BaseLinker `run_api_call_all`, `ask_agent`, non-`get*` methods; Klaviyo/GitHub/Hostinger/Stripe/any future write tool).
   - Every `run_command` call with `BypassSandbox=true`.
   - Every tokenized `run_command` invocation of `ssh`, `scp`, `sftp`, `rsync`, `gh`, `wrangler`, `cf`, `gsheets`, `gdrive`, `curl`, `wget`, `nc`, `ncat`, `netcat`, `chflags`, `eval`, or `git push`/`tag`/`remote`/`config` (even inside the sandbox, including via `env`, `sudo`, `npx`, `bash -c`, `$(...)`, or quoted binary names).
   - Any `write_file` / `edit_file` targeting `~/.ssh/`.
3. **`deny` (hard block, cannot be approved):**
   - Malformed, oversized (>1 MB), non-object, or duplicate case-folded JSON payloads, or any internal script error (fail-closed, `exit 0`).
   - Invalid/non-object MCP `Arguments` JSON or non-list `steps`.
   - Any `write_file` / `edit_file` targeting `~/.gemini/config/`.
   - Destructive, commented, multi-statement, or non-allowlisted SQL (rejects `--`, `/*`, `#`, `;` followed by SQL, PostgreSQL dollar-quoting `$$...$$` / `$tag$...$tag$`, and ambiguous `\'`/`\"`/`\\` backslash sequences across all dialects so SQLite/PostgreSQL/MySQL `NO_BACKSLASH_ESCAPES` cannot smuggle a second statement):
     - **`d1_studio` (Cloudflare D1 / SQLite):** allows only schema keys (`account_id`, `database_id`, `sql`, `steps`, `title`, `query`, `statement`; step keys `sql`, `query`, `statement`, `title`, `note`), starts with `SELECT`/`WITH`/`VALUES`/`EXPLAIN` or allowlisted read-only `PRAGMA` (`table_info`, `table_xinfo`, `table_list`, `index_list`, `index_info`, `index_xinfo`, `foreign_key_list`, `database_list`, `compile_options`, `collation_list` without `=`), and rejects `INSERT`, `UPDATE`, `DELETE`, `DROP`, `ALTER`, `CREATE`, `REPLACE`, `TRUNCATE`, `ATTACH`, `DETACH`, `VACUUM`, `ANALYZE`, `REINDEX`, `BEGIN`, `COMMIT`, `ROLLBACK`, `SAVEPOINT`, `RELEASE`, `PRAGMA`, `GRANT`, `REVOKE`.
     - **SQL DB tools (`mysql` / `postgres` / `mariadb` / `sqlite` / `local-db`):** accepts only allowlisted keys (`sql`, `query`, `statement`, `database`, `schema`, `connection`, `database_id`, `account_id`, `limit`, `timeout`), requires exactly one SQL key (`sql`/`query`/`statement`), starts with `SELECT`/`SHOW`/`DESCRIBE`/`DESC`/`EXPLAIN`/`WITH`, and rejects all `d1_studio` forbidden keywords plus `RENAME`, `LOCK`, `UNLOCK`, `CALL`, `LOAD`, `INTO`, `SET`, `FOR UPDATE`, `FOR SHARE`, `LOCK IN SHARE MODE`, `PREPARE`, `EXECUTE`, `FLUSH`, `KILL`, `RESET`, `PURGE`, `SHUTDOWN`, `HANDLER`, `DO`, `GET_LOCK`, `RELEASE_LOCK`, `SLEEP`, `BENCHMARK`, `EXPLAIN ANALYZE` / `EXPLAIN (ANALYZE)`, `:=`, and mutating PG functions (`set_config`, `pg_terminate_backend`, `pg_cancel_backend`, `pg_reload_conf`, `lo_import`, `lo_export`, `nextval`, `setval`).

> **Outside hook scope:** Provider-side API token scopes (Klaviyo, GitHub, Cloudflare, Hostinger) are managed separately in each provider dashboard. Note that `list_resources` / `read_resource` are allowed globally as read-only MCP resource reads.

## 3. Per-Site Hostinger MCP Isolation

For separate client Hostinger accounts, create one disabled-by-default plugin per client (see `ARCHITECTURE.md` Layer 4):
- Directory: `~/.gemini/config/plugins/<site-slug>-hostinger/`
- `plugin.json`: set `"disabled": true` so you enable it only while working on that storefront.
- `mcp_config.json`: invoke `npx -y hostinger-api-mcp` with that client's `API_TOKEN` (for a single shared account, use `https://mcp.hostinger.com` with OAuth instead).

Read-only tools run automatically (`allow`); every write/destructive call triggers `force_ask`.

## 4. macOS Management Commands

### Lock files (after installing `hooks.json` and `mcp-readonly-guard.py`)
```bash
chmod 555 ~/.gemini/config/scripts/mcp-readonly-guard.py && \
chmod 444 ~/.gemini/config/hooks.json ~/.gemini/config/plugins/*/mcp_config.json && \
chflags uchg ~/.gemini/config/hooks.json ~/.gemini/config/scripts/mcp-readonly-guard.py ~/.gemini/config/plugins/*/mcp_config.json
```

### Check lock status (verify `uchg` flag)
```bash
ls -lO ~/.gemini/config/hooks.json ~/.gemini/config/scripts/mcp-readonly-guard.py ~/.gemini/config/plugins/*/mcp_config.json
```

### Quick sanity test (verify write returns `force_ask` and destructive SQL returns `deny`)
```bash
echo '{"toolCall":{"name":"call_mcp_tool","args":{"ServerName":"cloudflare_cloudflare","ToolName":"execute","Arguments":{"code":"async () => 1"}}}}' \
  | /usr/bin/python3 -B ~/.gemini/config/scripts/mcp-readonly-guard.py
echo '{"toolCall":{"name":"call_mcp_tool","args":{"ServerName":"example-local-db","ToolName":"mysql_query","Arguments":{"sql":"DROP TABLE wp_options"}}}}' \
  | /usr/bin/python3 -B ~/.gemini/config/scripts/mcp-readonly-guard.py
```

### Unlock (when editing rules or MCP configs)
```bash
chflags nouchg ~/.gemini/config/hooks.json ~/.gemini/config/scripts/mcp-readonly-guard.py ~/.gemini/config/plugins/*/mcp_config.json && \
chmod 644 ~/.gemini/config/hooks.json ~/.gemini/config/plugins/*/mcp_config.json && \
chmod 755 ~/.gemini/config/scripts/mcp-readonly-guard.py
```

### Re-lock after editing
```bash
chmod 555 ~/.gemini/config/scripts/mcp-readonly-guard.py && \
chmod 444 ~/.gemini/config/hooks.json ~/.gemini/config/plugins/*/mcp_config.json && \
chflags uchg ~/.gemini/config/hooks.json ~/.gemini/config/scripts/mcp-readonly-guard.py ~/.gemini/config/plugins/*/mcp_config.json
```

### Temporarily disable the hook
1. Unlock the files (command above).
2. In `~/.gemini/config/hooks.json`, set `"enabled": false` under `"mcp-readonly-guard"`.
3. **Restart Antigravity or open a new chat** so the updated `hooks.json` takes effect.

> **Important:** After initial installation or any edit to `hooks.json` / `mcp-readonly-guard.py`, restart Antigravity or start a new chat to ensure the configuration is reloaded.
