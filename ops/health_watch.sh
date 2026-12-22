#!/usr/bin/env bash
set -euo pipefail

# Universal WordPress/WooCommerce server health monitor (Bash 3.2+ compatible).
# Reads per-site settings from HEALTH_WATCH_ENV_FILE (default: ~/.config/backup/health_watch.env).

HEALTH_WATCH_ENV_FILE="${HEALTH_WATCH_ENV_FILE:-$HOME/.config/backup/health_watch.env}"
TEST_ALERT=0
DRY_RUN=0
VERBOSE=0

usage() {
	cat <<'USAGE'
Usage: health_watch.sh [options]
  --env-file <path>  Path to env config file (default: ~/.config/backup/health_watch.env)
  --test-alert       Send a synthetic Telegram test alert and exit
  --dry-run          Print alert payload to stdout without calling Telegram or Healthchecks
  --verbose          Print check metrics to stdout
  -h, --help         Show this help message
USAGE
}

while [[ $# -gt 0 ]]; do
	case "$1" in
		--env-file)
			[[ $# -ge 2 ]] || { echo "ERR: --env-file requires a path" >&2; exit 2; }
			HEALTH_WATCH_ENV_FILE="$2"
			shift 2
			;;
		--test-alert)
			TEST_ALERT=1
			shift
			;;
		--dry-run)
			DRY_RUN=1
			shift
			;;
		--verbose)
			VERBOSE=1
			shift
			;;
		-h|--help)
			usage
			exit 0
			;;
		*)
			echo "ERR: Unknown option: $1" >&2
			usage >&2
			exit 2
			;;
	esac
done

load_env_file() {
	local file="$1"
	if [[ -L "$file" ]]; then
		echo "ERR: Refusing symlink env file: ${file}" >&2
		exit 2
	fi
	if [[ ! -f "$file" ]]; then
		return 0
	fi
	if [[ ! -O "$file" ]]; then
		echo "ERR: Env file must be owned by current user: ${file}" >&2
		exit 2
	fi
	local mode=""
	if mode="$(stat -f '%Lp' "$file" 2>/dev/null)"; then
		:
	elif mode="$(stat -c '%a' "$file" 2>/dev/null)"; then
		:
	else
		echo "ERR: Unable to determine permissions for env file: ${file}" >&2
		exit 2
	fi
	if ! [[ "$mode" =~ ^[0-7]+$ ]] || (( (8#$mode & 8#077) != 0 )); then
		echo "ERR: Env file must not be group/world accessible (got mode ${mode}, expected 600 or 400): ${file}" >&2
		exit 2
	fi
	local line key val first_ch last_ch
	while IFS= read -r line || [[ -n "$line" ]]; do
		line="${line%$'\r'}"
		# Skip blank lines and comments
		if [[ "$line" =~ ^[[:space:]]*$ || "$line" =~ ^[[:space:]]*# ]]; then
			continue
		fi
		if [[ "$line" != *=* ]]; then
			echo "ERR: Malformed line in env file: ${file}" >&2
			exit 2
		fi
		key="${line%%=*}"
		val="${line#*=}"
		# Trim surrounding whitespace on key
		key="${key#"${key%%[![:space:]]*}"}"
		key="${key%"${key##*[![:space:]]}"}"
		# Strip matching surrounding quotes without eval/expansion
		if [[ ${#val} -ge 2 ]]; then
			first_ch="${val:0:1}"
			last_ch="${val:$((${#val}-1)):1}"
			if [[ ( "$first_ch" == '"' && "$last_ch" == '"' ) || ( "$first_ch" == "'" && "$last_ch" == "'" ) ]]; then
				val="${val:1:$((${#val}-2))}"
			fi
		fi
		case "$key" in
			SITE_NAME) SITE_NAME="$val" ;;
			WP_PATH) WP_PATH="$val" ;;
			STATE_DIR) STATE_DIR="$val" ;;
			LSPHP_MAX) LSPHP_MAX="$val" ;;
			LOAD_MAX) LOAD_MAX="$val" ;;
			DISK_TARGET) DISK_TARGET="$val" ;;
			DISK_MAX_PCT) DISK_MAX_PCT="$val" ;;
			ERROR_LOGS) ERROR_LOGS="$val" ;;
			GROWTH_LOGS) GROWTH_LOGS="$val" ;;
			DEFAULT_LOG_GROWTH_MAX_BYTES) DEFAULT_LOG_GROWTH_MAX_BYTES="$val" ;;
			TELEGRAM_BOT_TOKEN) TELEGRAM_BOT_TOKEN="$val" ;;
			TELEGRAM_CHAT_ID) TELEGRAM_CHAT_ID="$val" ;;
			TELEGRAM_API_BASE) TELEGRAM_API_BASE="$val" ;;
			HC_PING_URL) HC_PING_URL="$val" ;;
			LOADAVG_FILE) LOADAVG_FILE="$val" ;;
			*)
				echo "ERR: Disallowed key '${key}' in env file: ${file}" >&2
				exit 2
				;;
		esac
	done < "$file"
}

load_env_file "$HEALTH_WATCH_ENV_FILE"

SITE_NAME="${SITE_NAME:-site}"
WP_PATH="${WP_PATH:-}"
STATE_DIR="${STATE_DIR:-$HOME/.local/state/adsister-health-watch-${SITE_NAME}}"
LSPHP_MAX="${LSPHP_MAX:-40}"
LOAD_MAX="${LOAD_MAX:-12.0}"
DISK_TARGET="${DISK_TARGET:-/}"
DISK_MAX_PCT="${DISK_MAX_PCT:-80}"
if [[ -z "${ERROR_LOGS+x}" ]]; then
	if [[ -n "$WP_PATH" ]]; then
		ERROR_LOGS="${WP_PATH%/}/error_log:${WP_PATH%/}/wp-content/debug.log"
	else
		ERROR_LOGS=""
	fi
fi
GROWTH_LOGS="${GROWTH_LOGS:-}"
DEFAULT_LOG_GROWTH_MAX_BYTES="${DEFAULT_LOG_GROWTH_MAX_BYTES:-1048576}"
TELEGRAM_BOT_TOKEN="${TELEGRAM_BOT_TOKEN:-}"
TELEGRAM_CHAT_ID="${TELEGRAM_CHAT_ID:-}"
TELEGRAM_API_BASE="${TELEGRAM_API_BASE:-https://api.telegram.org}"
HC_PING_URL="${HC_PING_URL:-}"
LOADAVG_FILE="${LOADAVG_FILE:-/proc/loadavg}"

reject_crlf() {
	local label="$1" val="$2"
	if [[ "$val" == *$'\n'* || "$val" == *$'\r'* ]]; then
		echo "ERR: ${label} must not contain CR/LF characters" >&2
		return 2
	fi
}

curl_escape_config_val() {
	printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

send_telegram() {
	local msg="$1"
	if [[ "$DRY_RUN" -eq 1 ]]; then
		printf '%s\n' "$msg"
		return 0
	fi
	if [[ -z "$TELEGRAM_BOT_TOKEN" || -z "$TELEGRAM_CHAT_ID" ]]; then
		echo "ERR: TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_ID are required" >&2
		return 2
	fi
	reject_crlf "TELEGRAM_API_BASE" "$TELEGRAM_API_BASE" || return 2
	reject_crlf "TELEGRAM_BOT_TOKEN" "$TELEGRAM_BOT_TOKEN" || return 2
	reject_crlf "TELEGRAM_CHAT_ID" "$TELEGRAM_CHAT_ID" || return 2
	if ! [[ "$TELEGRAM_API_BASE" =~ ^https://[^[:space:]]+$ ]]; then
		echo "ERR: TELEGRAM_API_BASE must use https:// with no whitespace" >&2
		return 2
	fi
	if ! [[ "$TELEGRAM_BOT_TOKEN" =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]]; then
		echo "ERR: Invalid TELEGRAM_BOT_TOKEN format" >&2
		return 2
	fi
	local api_url esc_chat_id esc_msg_file msg_file rc=0
	api_url="$(curl_escape_config_val "${TELEGRAM_API_BASE%/}/bot${TELEGRAM_BOT_TOKEN}/sendMessage")"
	esc_chat_id="$(curl_escape_config_val "$TELEGRAM_CHAT_ID")"
	msg_file="$(umask 077 && mktemp)"
	printf '%s' "$msg" > "$msg_file"
	esc_msg_file="$(curl_escape_config_val "$msg_file")"
	{
		printf 'url = "%s"\n' "$api_url"
		printf 'data-urlencode = "chat_id=%s"\n' "$esc_chat_id"
		printf 'data-urlencode = "text@%s"\n' "$esc_msg_file"
		printf 'data-urlencode = "disable_web_page_preview=true"\n'
	} | curl -fsS --max-time 15 -X POST -K - >/dev/null || rc=$?
	rm -f "$msg_file"
	return "$rc"
}

ping_healthchecks() {
	local status="$1"
	if [[ -z "$HC_PING_URL" || "$DRY_RUN" -eq 1 ]]; then
		return 0
	fi
	if ! reject_crlf "HC_PING_URL" "$HC_PING_URL" || ! [[ "$HC_PING_URL" =~ ^https://[^[:space:]]+$ ]]; then
		echo "ERR: HC_PING_URL must use https:// with no whitespace or control characters" >&2
		return 0
	fi
	local target="${HC_PING_URL%/}"
	if [[ "$status" == "fail" ]]; then
		target="${target}/fail"
	fi
	local escaped_target
	escaped_target="$(curl_escape_config_val "$target")"
	printf 'url = "%s"\n' "$escaped_target" | curl -fsS --max-time 10 -o /dev/null -K - || true
}

state_key() {
	printf '%s' "$1" | cksum | awk '{print $1}'
}

HOST_LABEL="$(hostname -s 2>/dev/null || echo 'host')"

if [[ "$TEST_ALERT" -eq 1 ]]; then
	send_telegram "[SYNTHETIC TEST] ${SITE_NAME} health_watch.sh alert delivery check on ${HOST_LABEL} at $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
	echo "OK: Synthetic alert sent"
	exit 0
fi

mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR" 2>/dev/null || true

ALERTS=()

# 1. lsphp worker process count
ps_out=""
if ps_out="$(ps -eo comm= 2>/dev/null || ps -e -o comm= 2>/dev/null)"; then
	lsphp_count="$(printf '%s\n' "$ps_out" | grep -c 'lsphp' || true)"
	lsphp_count="${lsphp_count:-0}"
	if (( lsphp_count > LSPHP_MAX )); then
		ALERTS+=("lsphp count=${lsphp_count} (threshold > ${LSPHP_MAX})")
	fi
else
	lsphp_count="unknown"
fi

# 2. Load average (1-minute)
load1=""
if [[ -r "$LOADAVG_FILE" ]]; then
	load1="$(awk '{print $1}' "$LOADAVG_FILE")"
else
	load1="$(uptime | sed -E 's/.*load averages?:[[:space:]]*([0-9]+([.,][0-9]+)?).*/\1/' | tr ',' '.')"
fi
if [[ -n "$load1" ]] && awk -v a="$load1" -v b="$LOAD_MAX" 'BEGIN { exit !(a + 0 > b + 0) }'; then
	ALERTS+=("Load Average=${load1} (threshold > ${LOAD_MAX})")
fi

# 3. Disk usage percentage
disk_pct="$(df -P "$DISK_TARGET" 2>/dev/null | awk 'NR==2 {gsub(/%/, "", $5); print $5}' || true)"
if [[ "$disk_pct" =~ ^[0-9]+$ ]] && (( disk_pct > DISK_MAX_PCT )); then
	ALERTS+=("Disk ${DISK_TARGET} usage=${disk_pct}% (threshold > ${DISK_MAX_PCT}%)")
fi

# 4. Offset-tracked Fatal / OOM / Parse / Uncaught error scan
if [[ -n "$ERROR_LOGS" ]]; then
	IFS=':' read -r -a err_log_list <<< "$ERROR_LOGS"
	for log_file in "${err_log_list[@]}"; do
		[[ -n "$log_file" && -f "$log_file" ]] || continue
		key="$(state_key "$log_file")"
		offset_file="${STATE_DIR}/${key}.error.offset"
		current_size="$(wc -c < "$log_file" | tr -d '[:space:]')"

		if [[ ! -f "$offset_file" ]]; then
			printf '%s\n' "$current_size" > "$offset_file"
			continue
		fi

		saved_offset="$(cat "$offset_file" 2>/dev/null || echo 0)"
		[[ "$saved_offset" =~ ^[0-9]+$ ]] || saved_offset=0

		# Handle log truncation/rotation
		if (( current_size < saved_offset )); then
			saved_offset=0
		fi

		if (( current_size > saved_offset )); then
			delta=$((current_size - saved_offset))
			chunk="$(tail -c "+$((saved_offset + 1))" "$log_file" | head -c "$delta")"
			matches="$(grep -E '(Fatal error|Allowed memory size.*exhausted|Out of memory|Parse error|Uncaught (Error|Exception))' <<< "$chunk" || true)"
			if [[ -n "$matches" ]]; then
				match_count="$(wc -l <<< "$matches" | tr -d '[:space:]')"
				sample="$(head -n 2 <<< "$matches" | tr '\n' ' ' | cut -c 1-220)"
				ALERTS+=("Fatal/OOM in $(basename "$log_file") (+${match_count}): ${sample}")
			fi
		fi

		printf '%s\n' "$current_size" > "$offset_file"
	done
fi

# 5. Offset-tracked log growth check (supports "path" or "path|max_bytes")
if [[ -n "$GROWTH_LOGS" ]]; then
	IFS=':' read -r -a growth_log_list <<< "$GROWTH_LOGS"
	for entry in "${growth_log_list[@]}"; do
		[[ -n "$entry" ]] || continue
		log_file="${entry%%|*}"
		threshold="$DEFAULT_LOG_GROWTH_MAX_BYTES"
		if [[ "$entry" == *"|"* ]]; then
			custom_threshold="${entry#*|}"
			if [[ "$custom_threshold" =~ ^[0-9]+$ ]]; then
				threshold="$custom_threshold"
			fi
		fi
		[[ -n "$log_file" && -f "$log_file" ]] || continue
		key="$(state_key "$log_file")"
		offset_file="${STATE_DIR}/${key}.growth.offset"
		current_size="$(wc -c < "$log_file" | tr -d '[:space:]')"

		if [[ ! -f "$offset_file" ]]; then
			printf '%s\n' "$current_size" > "$offset_file"
			continue
		fi

		saved_offset="$(cat "$offset_file" 2>/dev/null || echo 0)"
		[[ "$saved_offset" =~ ^[0-9]+$ ]] || saved_offset=0

		if (( current_size < saved_offset )); then
			saved_offset=0
		fi

		if (( current_size > saved_offset )); then
			delta=$((current_size - saved_offset))
			if (( delta >= threshold )); then
				ALERTS+=("Log growth $(basename "$log_file"): +${delta} bytes (threshold >= ${threshold})")
			fi
		fi

		printf '%s\n' "$current_size" > "$offset_file"
	done
fi

if [[ "$VERBOSE" -eq 1 ]]; then
	echo "site=${SITE_NAME} lsphp=${lsphp_count} load1=${load1:-unknown} disk_pct=${disk_pct:-unknown}% alerts=${#ALERTS[@]}"
fi

if [[ ${#ALERTS[@]} -gt 0 ]]; then
	payload="[${SITE_NAME} ALERT | ${HOST_LABEL} | $(date -u '+%Y-%m-%d %H:%M UTC')]"
	for item in "${ALERTS[@]}"; do
		payload="${payload}"$'\n'"- ${item}"
	done
	send_telegram "$payload"
	ping_healthchecks "fail"
else
	ping_healthchecks "ok"
fi
