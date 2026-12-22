#!/usr/bin/env bash
set -euo pipefail

# Unit tests for ops/health_watch.sh using temp dirs and --dry-run (Bash 3.2+ compatible).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
WATCH="${REPO_ROOT}/ops/health_watch.sh"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

ERR_LOG="${TMP_DIR}/error.log"
GROW_LOG="${TMP_DIR}/bad_query.log"
STATE_DIR="${TMP_DIR}/state"
ENV_FILE="${TMP_DIR}/health_watch.env"
LOAD_FILE="${TMP_DIR}/loadavg"

printf '0.10 0.10 0.10 1/100 1\n' > "$LOAD_FILE"
printf 'normal startup line\n' > "$ERR_LOG"
: > "$GROW_LOG"

cat > "$ENV_FILE" <<EOF
SITE_NAME="test-store"
STATE_DIR="${STATE_DIR}"
LSPHP_MAX=9999
LOAD_MAX=999.0
DISK_TARGET="/"
DISK_MAX_PCT=100
ERROR_LOGS="${ERR_LOG}"
GROWTH_LOGS="${GROW_LOG}|10"
LOADAVG_FILE="${LOAD_FILE}"
EOF
chmod 600 "$ENV_FILE"

assert_contains() {
	local haystack="$1" needle="$2" label="$3"
	if printf '%s' "$haystack" | grep -Fq "$needle"; then
		echo "PASS: ${label}"
	else
		echo "FAIL: ${label} (missing '${needle}' in: ${haystack})" >&2
		exit 1
	fi
}

assert_empty() {
	local val="$1" label="$2"
	if [[ -z "$val" ]]; then
		echo "PASS: ${label}"
	else
		echo "FAIL: ${label} (expected empty, got: ${val})" >&2
		exit 1
	fi
}

# 1. Synthetic test alert
OUT="$(bash "$WATCH" --env-file "$ENV_FILE" --test-alert --dry-run)"
assert_contains "$OUT" "[SYNTHETIC TEST] test-store" "test-alert contains SITE_NAME"

# 2. Baseline run initializes offsets with 0 alerts
OUT="$(bash "$WATCH" --env-file "$ENV_FILE" --dry-run)"
assert_empty "$OUT" "baseline run emits 0 alerts"

# 3. Fatal error triggers alert once, then stays silent on unchanged log
printf 'PHP Fatal error: Call to undefined function foo() in test.php\n' >> "$ERR_LOG"
OUT="$(bash "$WATCH" --env-file "$ENV_FILE" --dry-run)"
assert_contains "$OUT" "[test-store ALERT" "fatal error triggers alert header"
assert_contains "$OUT" "Fatal/OOM in error.log (+1)" "fatal error count reported"

OUT="$(bash "$WATCH" --env-file "$ENV_FILE" --dry-run)"
assert_empty "$OUT" "re-run on unchanged error log emits 0 alerts"

# 4. Log rotation (truncation) resets offset and catches new OOM error
printf 'Allowed memory size of 134217728 bytes exhausted\n' > "$ERR_LOG"
OUT="$(bash "$WATCH" --env-file "$ENV_FILE" --dry-run)"
assert_contains "$OUT" "Fatal/OOM in error.log (+1)" "log rotation handled and OOM caught"

# 5. Growth threshold triggers alert when delta >= 10 bytes
printf 'SELECT * FROM huge_table;\n' >> "$GROW_LOG"
OUT="$(bash "$WATCH" --env-file "$ENV_FILE" --dry-run)"
assert_contains "$OUT" "Log growth bad_query.log" "growth threshold triggers alert"

# 6. Load average threshold triggers alert and --verbose prints summary
printf '999.50 500.00 100.00 1/100 1\n' > "$LOAD_FILE"
OUT="$(bash "$WATCH" --env-file "$ENV_FILE" --dry-run --verbose)"
assert_contains "$OUT" "site=test-store" "verbose prints site summary"
assert_contains "$OUT" "Load Average=999.50" "load threshold triggers alert"

# 7. Non-dry-run without TELEGRAM_BOT_TOKEN exits 2
set +e
bash "$WATCH" --env-file "$ENV_FILE" --test-alert >/dev/null 2>&1
RC=$?
set -e
if [[ "$RC" -ne 2 ]]; then
	echo "FAIL: Expected exit 2 without Telegram credentials (got ${RC})" >&2
	exit 1
fi
echo "PASS: missing Telegram credentials exits 2"

# 8. Symlink env file is rejected
SYM_ENV="${TMP_DIR}/sym.env"
ln -s "$ENV_FILE" "$SYM_ENV"
if bash "$WATCH" --env-file "$SYM_ENV" --dry-run >/dev/null 2>&1; then
	echo "FAIL: Expected symlink env file to be rejected" >&2
	exit 1
fi
echo "PASS: symlink env file rejected"

# 9. Command substitution in env file is NOT executed
MARKER="${TMP_DIR}/should_not_exist"
SAFE_ENV="${TMP_DIR}/safe.env"
cat > "$SAFE_ENV" <<EOF
SITE_NAME="\$(touch ${MARKER})"
STATE_DIR="${STATE_DIR}"
LOADAVG_FILE="${LOAD_FILE}"
EOF
chmod 600 "$SAFE_ENV"
printf '0.10 0.10 0.10 1/100 1\n' > "$LOAD_FILE"
bash "$WATCH" --env-file "$SAFE_ENV" --dry-run >/dev/null
if [[ -e "$MARKER" ]]; then
	echo "FAIL: Env file executed embedded command substitution" >&2
	exit 1
fi
echo "PASS: env file parser does not execute command substitution"

# 10. Group/world-readable or writable env files (0644, 0666) are rejected
for bad_mode in 644 666; do
	BAD_ENV="${TMP_DIR}/bad_${bad_mode}.env"
	printf 'SITE_NAME="test-store"\n' > "$BAD_ENV"
	chmod "$bad_mode" "$BAD_ENV"
	if bash "$WATCH" --env-file "$BAD_ENV" --dry-run >/dev/null 2>&1; then
		echo "FAIL: Expected mode ${bad_mode} env file to be rejected" >&2
		exit 1
	fi
done
echo "PASS: env files with mode 0644/0666 rejected"

# 11. Mocked curl verifies Telegram & Healthchecks delivery use -K - with zero secrets/msg in argv
MOCK_BIN="${TMP_DIR}/bin"
mkdir -p "$MOCK_BIN"
CURL_ARGV_LOG="${TMP_DIR}/curl_argv.log"
CURL_STDIN_LOG="${TMP_DIR}/curl_stdin.log"
cat > "${MOCK_BIN}/curl" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${CURL_ARGV_LOG}"
cat >> "${CURL_STDIN_LOG}"
printf -- '---\n' >> "${CURL_STDIN_LOG}"
exit 0
EOF
chmod 755 "${MOCK_BIN}/curl"

MOCK_ENV="${TMP_DIR}/mock.env"
cat > "$MOCK_ENV" <<EOF
SITE_NAME="mock-store"
STATE_DIR="${TMP_DIR}/mock_state"
LSPHP_MAX=9999
LOAD_MAX=999.0
DISK_TARGET="/"
DISK_MAX_PCT=100
LOADAVG_FILE="${LOAD_FILE}"
TELEGRAM_BOT_TOKEN="123456:TESTTOKEN_ABCXYZ"
TELEGRAM_CHAT_ID="-100999888777"
HC_PING_URL="https://hc-ping.example.test/check-1"
EOF
chmod 600 "$MOCK_ENV"

printf '0.10 0.10 0.10 1/100 1\n' > "$LOAD_FILE"
PATH="${MOCK_BIN}:${PATH}" bash "$WATCH" --env-file "$MOCK_ENV" --test-alert
if grep -Fq "TESTTOKEN_ABCXYZ" "$CURL_ARGV_LOG" || grep -Fq -- "-100999888777" "$CURL_ARGV_LOG" || grep -Fq "SYNTHETIC TEST" "$CURL_ARGV_LOG"; then
	echo "FAIL: Telegram secrets or alert text leaked into curl argv" >&2
	exit 1
fi
grep -Fq 'bot123456:TESTTOKEN_ABCXYZ/sendMessage' "$CURL_STDIN_LOG"
grep -Fq 'data-urlencode = "chat_id=-100999888777"' "$CURL_STDIN_LOG"
grep -Fq 'data-urlencode = "text@' "$CURL_STDIN_LOG"
echo "PASS: Telegram uses -K - stdin with zero secrets/msg in curl argv"

: > "$CURL_STDIN_LOG"
PATH="${MOCK_BIN}:${PATH}" bash "$WATCH" --env-file "$MOCK_ENV"
grep -Fq 'url = "https://hc-ping.example.test/check-1"' "$CURL_STDIN_LOG"
: > "$CURL_STDIN_LOG"
printf '999.50 500.00 100.00 1/100 1\n' > "$LOAD_FILE"
PATH="${MOCK_BIN}:${PATH}" bash "$WATCH" --env-file "$MOCK_ENV"
grep -Fq 'url = "https://hc-ping.example.test/check-1/fail"' "$CURL_STDIN_LOG"
echo "PASS: Healthchecks OK and /fail pings verified via -K -"

# 12. ops/health_watch.env.example contains zero unexpanded $VAR placeholders
if grep -vE '^[[:space:]]*(#|$)' "${REPO_ROOT}/ops/health_watch.env.example" | grep -q '\$'; then
	echo "FAIL: ops/health_watch.env.example contains unexpanded \$VAR reference" >&2
	exit 1
fi
echo "PASS: ops/health_watch.env.example uses literal paths (no \$VAR)"
