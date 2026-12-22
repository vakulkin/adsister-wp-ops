# Global MCP Read-Only Guard

Operator reference for enforcing physical read-only access across all MCP servers on a local macOS workstation using a fail-closed, default-deny Antigravity `PreToolUse` hook.

## 1. Architecture & Protected Files

| File | Purpose |
| :--- | :--- |
| `~/.gemini/config/hooks.json` | Global `PreToolUse` hook (`matcher: "*"`) — intercepts all tool calls before execution |
| `~/.gemini/config/scripts/mcp-readonly-guard.py` | Fail-closed, default-deny Python guard script (emits `deny` with `exit 0` on any internal error) |
| `~/.gemini/config/plugins/*/mcp_config.json` | Plugin MCP server configurations (locked against edits with `chflags uchg`) |

## 2. Access Policy Summary

- **Built-in non-MCP tools** (`read_file`, `edit_file`, `write_file`, `run_command`, etc.): allowed by this hook.
- **Any other tool** (including eager MCP tools without an `mcp_` prefix): checked against strict allowlists.
- **Cloudflare (`cloudflare`):**
  - Allowed: `dns_records`, `docs`, `search`, `whoami`, `workers_diagram`, `d1_studio` (single read-only SQL statement only; `/*!...*/` and `PRAGMA ... = ...` are blocked).
  - Blocked: `execute`, `submit_feedback`, and everything else.
- **BaseLinker (`baselinker`):**
  - Allowed: `run_api_call_readonly` only, with `method` strictly matching `^get[A-Z][A-Za-z0-9_]*$`.
  - Blocked: `run_api_call_all`, `ask_agent`, and any non-`get*` method.
- **Klaviyo (`klaviyo`):**
  - Allowed: `^klaviyo_get_[a-z0-9_]+$` only (plus `READ_ONLY=true` in plugin config).
- **GitHub (`github`):**
  - `/mcp/readonly` endpoint + `get_*`, `list_*`, `search_*`, `*_read`, `run_secret_scanning` only.
- **MySQL / Local DB (`mysql` / `local-db`):**
  - Allowed: `mysql_query` / `query` / `read_query` with a single read-only SQL statement (`SELECT`, `SHOW`, `DESCRIBE`, `DESC`, `EXPLAIN`, `WITH`).
  - Blocked: multi-statement (`;`), `/*!...*/`, `FOR UPDATE`, `LOCK IN SHARE MODE`, `INTO @`, `PREPARE`, `EXECUTE`, `FLUSH`, `KILL`, `RESET`, `PURGE`, `SHUTDOWN`, `HANDLER`, `DO`, and all DML/DDL.
- **Any future/unknown MCP server (default-deny):**
  - Blocks all mutating verbs (`create`, `update`, `delete`, `write`, `execute`, `send`, `deploy`, etc.) and anything outside the narrow read-only allowlist.

> **Outside MCP hook scope:** CLI plugins such as `gsheets` / `gdrive` (invoked via `run_command`) and provider-side API token scopes (Klaviyo, GitHub, Cloudflare) are managed separately.

## 3. macOS Management Commands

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

### Quick sanity test (verify writes are denied)
```bash
echo '{"toolCall":{"name":"call_mcp_tool","args":{"ServerName":"cloudflare_cloudflare","ToolName":"execute","Arguments":{"code":"async () => 1"}}}}' \
  | python3 -B ~/.gemini/config/scripts/mcp-readonly-guard.py
```
Expected output: `{"decision": "deny", "reason": "Blocked by global MCP read-only guard ..."}`.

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
