#!/usr/bin/env bash
set -euo pipefail

# Validates YAML syntax, reusable workflow contracts, base rsync excludes sync,
# tag pinning, cross-org explicit secrets, and public anonymization rules.
# Bash 3.2+ compatible.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

parse_yaml_file() {
	local file="$1"
	if command -v ruby >/dev/null 2>&1; then
		ruby -ryaml -e 'YAML.load_file(ARGV[0])' "$file"
	elif python3 -c 'import yaml' >/dev/null 2>&1; then
		python3 -c 'import sys, yaml; yaml.safe_load(open(sys.argv[1], encoding="utf-8"))' "$file"
	else
		echo "ERR: Neither ruby nor PyYAML is available to parse YAML" >&2
		exit 1
	fi
}

FAIL=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1" >&2; FAIL=1; }

# 1. YAML syntax check on all workflow and template workflow files
YAML_COUNT=0
for f in "${REPO_ROOT}"/.github/workflows/*.yml "${REPO_ROOT}"/templates/workflows/*.yml; do
	if parse_yaml_file "$f"; then
		YAML_COUNT=$((YAML_COUNT + 1))
	else
		fail "Invalid YAML: ${f}"
	fi
done
pass "YAML syntax valid (${YAML_COUNT} workflow files)"

# 2. All 5 reusable workflows must define workflow_call and zero secrets: inherit
for wf in ci.yml deploy-staging.yml deploy-prod.yml rollback-prod.yml wp-core-update.yml; do
	path="${REPO_ROOT}/.github/workflows/${wf}"
	if grep -qE '^  workflow_call:' "$path"; then
		pass "${wf} exposes on.workflow_call"
	else
		fail "${wf} missing on.workflow_call"
	fi
done

if grep -rnE 'secrets:[[:space:]]*inherit' "${REPO_ROOT}/.github/workflows" "${REPO_ROOT}/templates/workflows" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#'; then
	fail "Found forbidden 'secrets: inherit' (breaks cross-org reusable workflows)"
else
	pass "Zero 'secrets: inherit' occurrences"
fi

# 3. Safety guards in deploy/rollback/core-update workflows
grep -q 'DEPLOY-PROD' "${REPO_ROOT}/.github/workflows/deploy-prod.yml" \
	&& pass "deploy-prod.yml requires DEPLOY-PROD" || fail "deploy-prod.yml missing DEPLOY-PROD"
grep -q 'workflow_dispatch' "${REPO_ROOT}/.github/workflows/deploy-prod.yml" \
	&& pass "deploy-prod.yml enforces workflow_dispatch" || fail "deploy-prod.yml missing workflow_dispatch"
grep -q 'Ensure maintenance mode deactivated' "${REPO_ROOT}/.github/workflows/deploy-prod.yml" \
	&& pass "deploy-prod.yml includes guaranteed maintenance deactivation" || fail "deploy-prod.yml missing maintenance cleanup"
grep -q 'Cleanup SSH key' "${REPO_ROOT}/.github/workflows/deploy-prod.yml" \
	&& pass "deploy-prod.yml cleans up SSH key" || fail "deploy-prod.yml missing SSH cleanup"

grep -q 'ROLLBACK-PROD' "${REPO_ROOT}/.github/workflows/rollback-prod.yml" \
	&& pass "rollback-prod.yml requires ROLLBACK-PROD" || fail "rollback-prod.yml missing ROLLBACK-PROD"
grep -q '\[0-9\]{8}_\[0-9\]{6}_\[0-9a-fA-F\]{7,40}' "${REPO_ROOT}/.github/workflows/rollback-prod.yml" \
	&& pass "rollback-prod.yml validates release identifier regex" || fail "rollback-prod.yml missing release regex"

grep -q 'UPDATE-PROD' "${REPO_ROOT}/.github/workflows/wp-core-update.yml" \
	&& pass "wp-core-update.yml requires UPDATE-PROD" || fail "wp-core-update.yml missing UPDATE-PROD"

# 4. Template caller workflows must pin @v1 (never @main or @master)
for f in "${REPO_ROOT}"/templates/workflows/*.yml; do
	if grep -qE 'uses:.*@(main|master)' "$f"; then
		fail "Template pins floating branch: ${f}"
	fi
	if ! grep -qE 'uses:.*@v1' "$f"; then
		fail "Template missing @v1 pin: ${f}"
	fi
done
pass "All template caller workflows pin @v1"

# 4b. Template caller with:/secrets:/uses: must match target reusable workflow_call contract
verify_caller_contract() {
	local target_file="$1" caller_file="$2" wf_name="$3"
	if command -v ruby >/dev/null 2>&1; then
		ruby -ryaml -e '
			target = YAML.load_file(ARGV[0])
			caller = YAML.load_file(ARGV[1])
			wf_name = ARGV[2]
			wc = (target["on"] || target[true] || {})["workflow_call"] || {}
			inputs = wc["inputs"] || {}
			secrets = wc["secrets"] || {}
			allowed_inputs = inputs.keys
			allowed_secrets = secrets.keys
			req_inputs = inputs.select { |_k, v| v.is_a?(Hash) && v["required"] == true }.keys
			req_secrets = secrets.select { |_k, v| v.is_a?(Hash) && v["required"] == true }.keys
			jobs = caller["jobs"] || {}
			if jobs.empty?
				warn "No jobs defined in #{ARGV[1]}"
				exit 1
			end
			jobs.each do |jname, job|
				uses_ref = job["uses"].to_s
				unless uses_ref.match?(%r{/\.github/workflows/#{Regexp.escape(wf_name)}@v1$})
					warn "Bad uses target in #{ARGV[1]} job #{jname}: #{uses_ref}"
					exit 1
				end
				c_in = (job["with"] || {}).keys
				c_sec = (job["secrets"] || {}).keys
				bad_in = c_in - allowed_inputs
				bad_sec = c_sec - allowed_secrets
				miss_in = req_inputs - c_in
				miss_sec = req_secrets - c_sec
				unless bad_in.empty? && bad_sec.empty? && miss_in.empty? && miss_sec.empty?
					warn "Contract mismatch in #{ARGV[1]}: unknown with=#{bad_in} secrets=#{bad_sec} missing with=#{miss_in} secrets=#{miss_sec}"
					exit 1
				end
			end
		' "$target_file" "$caller_file" "$wf_name"
	elif command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' >/dev/null 2>&1; then
		python3 - "$target_file" "$caller_file" "$wf_name" <<'PY'
import re, sys, yaml
target = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
caller = yaml.safe_load(open(sys.argv[2], encoding="utf-8"))
wf_name = sys.argv[3]
on_sec = target.get("on") or target.get(True) or {}
wc = on_sec.get("workflow_call") or {}
inputs = wc.get("inputs") or {}
secrets = wc.get("secrets") or {}
allowed_in = set(inputs.keys())
allowed_sec = set(secrets.keys())
req_in = {k for k, v in inputs.items() if isinstance(v, dict) and v.get("required") is True}
req_sec = {k for k, v in secrets.items() if isinstance(v, dict) and v.get("required") is True}
jobs = caller.get("jobs") or {}
if not jobs:
    sys.exit(f"No jobs defined in {sys.argv[2]}")
pat = re.compile(rf"/\.github/workflows/{re.escape(wf_name)}@v1$")
for jname, job in jobs.items():
    uses_ref = str(job.get("uses") or "")
    if not pat.search(uses_ref):
        sys.exit(f"Bad uses target in {sys.argv[2]} job {jname}: {uses_ref}")
    c_in = set((job.get("with") or {}).keys())
    c_sec = set((job.get("secrets") or {}).keys())
    bad_in, bad_sec = sorted(c_in - allowed_in), sorted(c_sec - allowed_sec)
    miss_in, miss_sec = sorted(req_in - c_in), sorted(req_sec - c_sec)
    if bad_in or bad_sec or miss_in or miss_sec:
        sys.exit(f"Contract mismatch in {sys.argv[2]}: unknown with={bad_in} secrets={bad_sec} missing with={miss_in} secrets={miss_sec}")
PY
	else
		echo "ERROR: Neither ruby+yaml nor python3+PyYAML available for contract verification" >&2
		return 1
	fi
}

for wf in ci.yml deploy-staging.yml deploy-prod.yml rollback-prod.yml wp-core-update.yml; do
	if verify_caller_contract "${REPO_ROOT}/.github/workflows/${wf}" "${REPO_ROOT}/templates/workflows/${wf}" "$wf"; then
		pass "Template ${wf} matches reusable workflow_call contract"
	else
		fail "Template ${wf} violates reusable workflow_call contract"
	fi
done

# 4c. Hardening assertions for CI & deploy workflows
if grep -q 'awk '\''\$1 == "120000"' "${REPO_ROOT}/.github/workflows/ci.yml"; then
	pass "ci.yml rejects tracked symlinks (120000)"
else
	fail "ci.yml missing tracked symlink (120000) check"
fi
if grep -q 'sha256sum -c -' "${REPO_ROOT}/.github/workflows/ci.yml" && grep -q 'sha256sum -c -' "${REPO_ROOT}/.github/workflows/self-ci.yml"; then
	pass "ci.yml and self-ci.yml verify SHA-256 checksums"
else
	fail "Missing SHA-256 checksum verification in ci.yml or self-ci.yml"
fi
if grep -q -- '--safe-links' "${REPO_ROOT}/.github/workflows/deploy-staging.yml" && grep -q -- '--safe-links' "${REPO_ROOT}/.github/workflows/deploy-prod.yml" && grep -q -- '--safe-links' "${REPO_ROOT}/.github/workflows/rollback-prod.yml"; then
	pass "Deploy and rollback workflows pass --safe-links to rsync"
else
	fail "Deploy or rollback workflows missing --safe-links in rsync"
fi
SSH_NO_DD=""
for wf in deploy-staging.yml deploy-prod.yml rollback-prod.yml wp-core-update.yml; do
	hit="$(grep -nE '^[[:space:]]*"\$\{DEPLOY_SSH_USER\}@\$\{DEPLOY_SSH_HOST\}"' "${REPO_ROOT}/.github/workflows/${wf}" || true)"
	if [[ -n "$hit" ]]; then
		SSH_NO_DD="${SSH_NO_DD}${wf}:${hit}"$'\n'
	fi
done
if [[ -z "$SSH_NO_DD" ]]; then
	pass "All 4 SSH workflows pass -- before user@host"
else
	fail "SSH call missing -- before user@host: ${SSH_NO_DD}"
fi
if grep -q -- "--proto '=https' --proto-redir '=https'" "${REPO_ROOT}/.github/workflows/deploy-prod.yml" \
	&& grep -q -- "--proto '=https' --proto-redir '=https'" "${REPO_ROOT}/.github/workflows/rollback-prod.yml" \
	&& grep -q -- "--proto '=https' --proto-redir '=https'" "${REPO_ROOT}/.github/workflows/wp-core-update.yml"; then
	pass "Prod smoke checks enforce HTTPS-only (--proto/--proto-redir)"
else
	fail "Prod smoke checks missing HTTPS-only --proto/--proto-redir"
fi
if grep -q 'for var in DEPLOY_SSH_USER DEPLOY_SSH_HOST;' "${REPO_ROOT}/.github/workflows/deploy-prod.yml"; then
	pass "deploy-prod.yml validates DEPLOY_SSH_USER and DEPLOY_SSH_HOST"
else
	fail "deploy-prod.yml missing DEPLOY_SSH_USER/DEPLOY_SSH_HOST validation"
fi

# 5. Embedded rsync excludes in deploy workflows must match config/rsync-excludes-base.txt
BASE_EXCLUDES="$(grep -vE '^[[:space:]]*(#|$)' "${REPO_ROOT}/config/rsync-excludes-base.txt" | sort)"
for wf in deploy-staging.yml deploy-prod.yml; do
	path="${REPO_ROOT}/.github/workflows/${wf}"
	EXTRACTED="$(awk '
		/cat > "\$EXCLUDES_FILE" <<'\''EOF'\''/ { in_block=1; next }
		in_block && /^[[:space:]]*EOF[[:space:]]*$/ { in_block=0; next }
		in_block { gsub(/^[[:space:]]+/, ""); if ($0 != "" && $0 !~ /^#/) print }
	' "$path" | sort)"
	if [[ -z "$EXTRACTED" ]]; then
		fail "${wf} extracted empty excludes list"
	elif [[ "$BASE_EXCLUDES" == "$EXTRACTED" ]]; then
		pass "${wf} embedded excludes match config/rsync-excludes-base.txt"
	else
		fail "${wf} embedded excludes drifted from config/rsync-excludes-base.txt"
		diff -u <(printf '%s\n' "$BASE_EXCLUDES") <(printf '%s\n' "$EXTRACTED") >&2 || true
	fi
done

# 6. Public anonymization checks (no private keys, no non-TEST-NET literal IPv4s)
if grep -rnE 'BEGIN (OPENSSH|RSA|EC|DSA) PRIVATE KEY' "${REPO_ROOT}" --exclude-dir=.git --exclude='test-workflows.sh'; then
	fail "Private key header detected in repository"
else
	pass "No private key headers detected"
fi

# Allow only RFC 5737 TEST-NET-1/2/3 (192.0.2.x, 198.51.100.x, 203.0.113.x) and 127.0.0.1 / 0.0.0.0
scan_bad_ips() {
	grep -rnEo '(^|[^0-9.])([0-9]{1,3}\.){3}[0-9]{1,3}([^0-9.]|$)' "${REPO_ROOT}" \
		--exclude-dir=.git \
		--exclude='test-workflows.sh' \
		| while IFS= read -r hit; do
			body="${hit#*:}"
			body="${body#*:}"
			ip="$(printf '%s' "$body" | grep -Eo '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -n 1)"
			ok=1
			old_ifs="$IFS"
			IFS='.'
			set -- $ip
			IFS="$old_ifs"
			for oct in "$@"; do
				if (( 10#$oct > 255 )); then ok=0; fi
			done
			[[ "$ok" -eq 1 ]] || continue
			case "$ip" in
				127.0.0.1|0.0.0.0|192.0.2.*|198.51.100.*|203.0.113.*) ;;
				*) printf '%s\n' "$hit" ;;
			esac
		done || true
}
BAD_IPS="$(scan_bad_ips)"
if [[ -n "$BAD_IPS" ]]; then
	fail "Potential real IPv4 address detected:"
	printf '%s\n' "$BAD_IPS" >&2
else
	pass "No non-TEST-NET IPv4 addresses detected"
fi

if [[ "$FAIL" -ne 0 ]]; then
	exit 1
fi
